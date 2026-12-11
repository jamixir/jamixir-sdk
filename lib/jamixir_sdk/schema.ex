defmodule JamixirSDK.Schema do
  @moduledoc """
  Ecto-inspired declarative macros for JAM schemas, tagged enums, and typed storage.

  ## Examples

      schema :account do
        field :balance, :u64, default: 0
        field :nonce, :u32, default: 0
      end

      enum :action do
        variant :mint, to: :hash32, amount: :u64
        variant :transfer, from: :hash32, to: :hash32, amount: :u64
        variant :reset
      end

      storage do
        singleton :total_supply, :u64, default: 0
        table :accounts, key: :hash32, value: :account
        table :hashes, key: :hash32, value: :hash32, prefix: :none
      end
  """

  alias JamixirSDK.Compiler.IR.{EnumSpec, FieldSpec, SchemaSpec, StorageSpec, VariantSpec}

  @doc """
  Declares a typed struct schema that compiles to both an Elixir struct module
  and a `#[derive(Encode, Decode)]` Rust struct with identical JAM wire layout.
  """
  defmacro schema(name, do: block) when is_atom(name) do
    fields = extract_schema_fields(block)
    camel = camelize(name)
    struct_mod_ast = {:__aliases__, [], [String.to_atom(camel)]}

    struct_defaults =
      Enum.map(fields, fn %FieldSpec{name: fname, type: ftype, default: fdef} ->
        default_val =
          if fdef == :__no_default__ do
            default_for_type(ftype)
          else
            fdef
          end

        {fname, Macro.escape(default_val)}
      end)

    escaped_fields = Macro.escape(fields)

    quote do
      defmodule unquote(struct_mod_ast) do
        defstruct unquote(struct_defaults)
      end

      alias __MODULE__.unquote(struct_mod_ast)

      @type unquote({name, [], nil}) :: %__MODULE__.unquote(struct_mod_ast){}

      @jam_schemas %SchemaSpec{
        name: unquote(name),
        rust_name: unquote(camel),
        elixir_module: Module.concat(__MODULE__, unquote(camel)),
        fields: unquote(escaped_fields)
      }
    end
  end

  @doc """
  Declares a tagged union (`enum`) that compiles to Elixir tagged tuples/atoms
  and a `#[derive(Encode, Decode)]` Rust `enum` with identical JAM wire layout.
  """
  defmacro enum(name, do: block) when is_atom(name) do
    variants = extract_enum_variants(block)
    camel = camelize(name)
    escaped_variants = Macro.escape(variants)

    quote do
      @type unquote({name, [], nil}) :: term()

      @jam_enums %EnumSpec{
        name: unquote(name),
        rust_name: unquote(camel),
        variants: unquote(escaped_variants)
      }
    end
  end

  @doc """
  Declares typed persistent on-chain storage entries (`singleton`, `table`, or `field`).
  """
  defmacro storage(do: block) do
    entries = extract_storage_entries(block)
    escaped_entries = Macro.escape(entries)

    quote do
      for entry <- unquote(escaped_entries) do
        @jam_storage entry
      end
    end
  end

  # --- AST Extraction Helpers ---

  defp extract_schema_fields({:__block__, _, exprs}), do: Enum.map(exprs, &parse_schema_field/1)
  defp extract_schema_fields(single), do: [parse_schema_field(single)]

  defp parse_schema_field({:field, _, [name, type]}) when is_atom(name) do
    %FieldSpec{name: name, type: normalize_type_ast(type), default: :__no_default__}
  end

  defp parse_schema_field({:field, _, [name, type, opts]}) when is_atom(name) and is_list(opts) do
    norm_type = normalize_type_ast(type)

    default =
      if Keyword.has_key?(opts, :default) do
        eval_const(Keyword.fetch!(opts, :default))
      else
        :__no_default__
      end

    %FieldSpec{name: name, type: norm_type, default: default}
  end

  defp parse_schema_field(other) do
    raise CompileError,
      description:
        "Invalid schema declaration: #{Macro.to_string(other)}. Expected `field :name, :type`."
  end

  defp extract_enum_variants({:__block__, _, exprs}), do: Enum.map(exprs, &parse_enum_variant/1)
  defp extract_enum_variants(single), do: [parse_enum_variant(single)]

  defp parse_enum_variant({:variant, _, [name]}) when is_atom(name) do
    %VariantSpec{name: name, rust_name: camelize(name), kind: :unit}
  end

  defp parse_enum_variant({:variant, _, [name, fields_kw]})
       when is_atom(name) and is_list(fields_kw) do
    if Keyword.keyword?(fields_kw) and fields_kw != [] do
      fields =
        Enum.map(fields_kw, fn {fname, ftype} ->
          norm = normalize_type_ast(ftype)
          %FieldSpec{name: fname, type: norm, default: default_for_type(norm)}
        end)

      %VariantSpec{name: name, rust_name: camelize(name), kind: :struct, fields: fields}
    else
      raise CompileError,
        description:
          "Invalid enum variant fields for #{inspect(name)}: expected keyword list like `to: :hash32, amount: :u64`."
    end
  end

  defp parse_enum_variant({:variant, _, [name, payload_type]}) when is_atom(name) do
    %VariantSpec{
      name: name,
      rust_name: camelize(name),
      kind: :tuple,
      payload_type: normalize_type_ast(payload_type)
    }
  end

  defp parse_enum_variant(other) do
    raise CompileError,
      description:
        "Invalid enum declaration: #{Macro.to_string(other)}. Expected `variant :name` or `variant :name, ...`."
  end

  defp extract_storage_entries({:__block__, _, exprs}) do
    exprs
    |> Enum.with_index()
    |> Enum.map(fn {expr, idx} -> parse_storage_entry(expr, idx) end)
  end

  defp extract_storage_entries(single), do: [parse_storage_entry(single, 0)]

  defp parse_storage_entry({:singleton, _, [name, type]}, idx) when is_atom(name) do
    parse_storage_entry({:singleton, [], [name, type, []]}, idx)
  end

  defp parse_storage_entry({:singleton, _, [name, type, opts]}, idx)
       when is_atom(name) and is_list(opts) do
    val_type = normalize_type_ast(type)
    has_default = Keyword.has_key?(opts, :default)
    default = if has_default, do: eval_const(Keyword.fetch!(opts, :default)), else: nil

    prefix =
      case Keyword.get(opts, :key, :auto) do
        :auto -> <<idx::unsigned-8>>
        bin when is_binary(bin) -> bin
        other -> eval_const(other)
      end

    %StorageSpec{
      name: name,
      kind: :singleton,
      key_type: nil,
      value_type: val_type,
      prefix: prefix,
      default: default,
      has_default: has_default
    }
  end

  defp parse_storage_entry({tag, _, [name, opts]}, idx)
       when tag in [:table, :field] and is_atom(name) and is_list(opts) do
    if Keyword.has_key?(opts, :key) do
      key_type = normalize_type_ast(Keyword.fetch!(opts, :key))
      val_type = normalize_type_ast(Keyword.fetch!(opts, :value))
      has_default = Keyword.has_key?(opts, :default)
      default = if has_default, do: eval_const(Keyword.fetch!(opts, :default)), else: nil

      prefix =
        case Keyword.get(opts, :prefix, :auto) do
          :auto -> <<idx::unsigned-8>>
          :none -> <<>>
          bin when is_binary(bin) -> bin
          other -> eval_const(other)
        end

      %StorageSpec{
        name: name,
        kind: :table,
        key_type: key_type,
        value_type: val_type,
        prefix: prefix,
        default: default,
        has_default: has_default
      }
    else
      # `field :counter, :u64, default: 0` shorthand inside storage block
      raise CompileError,
        description:
          "Storage table #{inspect(name)} requires `key: <type>, value: <type>`. For single values use `singleton #{inspect(name)}, <type>`."
    end
  end

  defp parse_storage_entry({:field, _, [name, type]}, idx) when is_atom(name) do
    parse_storage_entry({:singleton, [], [name, type, []]}, idx)
  end

  defp parse_storage_entry({:field, _, [name, type, opts]}, idx)
       when is_atom(name) and is_list(opts) do
    parse_storage_entry({:singleton, [], [name, type, opts]}, idx)
  end

  defp parse_storage_entry(other, _idx) do
    raise CompileError,
      description:
        "Invalid storage entry: #{Macro.to_string(other)}. Use `singleton :name, :type` or `table :name, key: :k, value: :v`."
  end

  @doc false
  def normalize_type_ast(atom) when is_atom(atom), do: canonical_type(atom)

  def normalize_type_ast({tag, inner}) when tag in [:option, :list] do
    {tag, normalize_type_ast(inner)}
  end

  def normalize_type_ast({:fixed_bytes, n}) when is_integer(n) and n > 0 do
    {:fixed_bytes, n}
  end

  def normalize_type_ast({:{}, _, [:result, ok_t, err_t]}) do
    {:result, normalize_type_ast(ok_t), normalize_type_ast(err_t)}
  end

  def normalize_type_ast({:tuple, list}) when is_list(list) do
    {:tuple, Enum.map(list, &normalize_type_ast/1)}
  end

  def normalize_type_ast(other), do: eval_const(other)

  @doc false
  def canonical_type(:service_id), do: :u32
  def canonical_type(:slot), do: :u32
  def canonical_type(:core_index), do: :u16
  def canonical_type(:balance), do: :u64
  def canonical_type(:gas), do: :u64
  def canonical_type(:string), do: :bytes
  def canonical_type(:binary), do: :bytes
  def canonical_type(other), do: other

  @doc false
  def default_for_type(t) when t in [:u8, :u16, :u32, :u64, :i64, :usize], do: 0
  def default_for_type(:bool), do: false
  def default_for_type(:bytes), do: <<>>
  def default_for_type(:hash32), do: <<0::256>>
  def default_for_type(:sig64), do: <<0::512>>
  def default_for_type(:memo), do: <<0::1024>>
  def default_for_type({:fixed_bytes, n}), do: :binary.copy(<<0>>, n)
  def default_for_type({:option, _}), do: nil
  def default_for_type({:list, _}), do: []
  def default_for_type(_), do: nil

  @doc false
  def camelize(atom) when is_atom(atom) do
    atom
    |> Atom.to_string()
    |> String.split("_")
    |> Enum.map_join("", &String.capitalize/1)
  end

  defp eval_const(ast) do
    {val, _} = Code.eval_quoted(ast)
    val
  end
end
