defmodule JamixirSDK.Service do
  @moduledoc """
  The primary DSL for defining Polkadot JAM Services in pure Elixir (GP v0.8.1).

  Think Phoenix/Ecto for JAM: declare typed `schema` structs, `enum` commands,
  and persistent `storage` tables, then implement `refine/2` and `accumulate/2`
  (or the Rails-style `handle_work_item/2` and `handle_transfer/2` handlers).

  ## Example

      defmodule HashChainService do
        use JamixirSDK.Service

        @rounds 1000

        storage do
          table :hashes, key: :hash32, value: :hash32, prefix: :none
        end

        @impl true
        def refine(_ctx, payload) do
          Enum.reduce(1..@rounds, payload, fn _round, acc ->
            Crypto.blake2b_256(acc)
          end)
        end

        @impl true
        def accumulate(_ctx, items) do
          for {:work_item, item} <- items, {:ok, digest} <- [item.result] do
            Storage.put(:hashes, item.payload_hash, digest)
            Host.yield_hash(digest)
          end

          :ok
        end
      end

  ## Options

  - `stack:` — stack bytes, a multiple of 4096 (default 4194304, at most 16773120). Pending calls to service and helper functions are limited to one per 4096 bytes; a function calling itself in tail position runs as a loop and does not count.
  - `name:` — human-readable metadata name baked into the `.jam` blob (defaults to module basename)
  - `version:` — semver string for blob metadata (default `"0.1.0"`)
  - `license:` — SPDX license for blob metadata (default `"AGPL-3.0-or-later"`)
  - `authors:` — list of author strings for blob metadata (default `["JamixirSDK"]`)
  """

  alias JamixirSDK.Compiler.IR.{ClauseSpec, FunctionSpec, ModuleIR}

  @callback refine(JamixirSDK.Types.RefineContext.t(), binary()) :: binary()
  @callback accumulate(JamixirSDK.Types.AccumulateContext.t(), list()) ::
              :ok | nil | {:yield, <<_::256>>}
  @callback handle_work_item(
              JamixirSDK.Types.AccumulateContext.t(),
              JamixirSDK.Types.WorkItem.t()
            ) ::
              :ok | nil | {:yield, <<_::256>>}
  @callback handle_transfer(JamixirSDK.Types.AccumulateContext.t(), JamixirSDK.Types.Transfer.t()) ::
              :ok | nil | {:yield, <<_::256>>}

  @optional_callbacks refine: 2, accumulate: 2, handle_work_item: 2, handle_transfer: 2

  defmacro __using__(opts) do
    quote do
      @behaviour JamixirSDK.Service

      @type u8 :: non_neg_integer()
      @type u16 :: non_neg_integer()
      @type u32 :: non_neg_integer()
      @type u64 :: non_neg_integer()
      @type i64 :: integer()
      @type bytes :: binary()
      @type hash32 :: <<_::256>>
      @type sig64 :: <<_::512>>
      @type memo :: <<_::1024>>
      @type service_id :: non_neg_integer()
      @type slot :: non_neg_integer()
      @type balance :: non_neg_integer()
      @type gas :: non_neg_integer()

      alias JamixirSDK.{Bytes, Codec, Crypto, Host, Math, Storage}
      alias JamixirSDK.Types.{AccumulateContext, RefineContext, ServiceInfo, Transfer, WorkItem}

      import JamixirSDK.Schema, only: [schema: 2, enum: 2, storage: 1]
      import Bitwise, only: [&&&: 2, |||: 2, "^^^": 2, <<<: 2, >>>: 2]

      Module.register_attribute(__MODULE__, :jam_schemas, accumulate: true)
      Module.register_attribute(__MODULE__, :jam_enums, accumulate: true)
      Module.register_attribute(__MODULE__, :jam_storage, accumulate: true)
      Module.register_attribute(__MODULE__, :jam_clauses, accumulate: true)

      import Kernel, except: [def: 2, defp: 2]
      import JamixirSDK.Compiler.Definition, only: [def: 2, defp: 2]
      @jam_opts unquote(opts)
      @on_definition {JamixirSDK.Service, :__on_definition__}
      @before_compile JamixirSDK.Service
    end
  end

  @doc false
  def __on_definition__(env, kind, name, args, guards, body)
      when kind in [:def, :defp] do
    # Skip SDK-generated helper functions
    unless name in [
             :__jam_ir__,
             :__jam_kind__,
             :__jam_storage__,
             :__jam_registry__,
             :encode,
             :decode
           ] do
      source =
        case Module.get_attribute(env.module, :jam_source) do
          {ast} -> ast
          nil -> body[:do]
        end

      resolved_body = inline_module_attrs(source, env.module) |> JamixirSDK.Helpers.resolve(env)
      resolved_guards = Enum.map(guards, &inline_module_attrs(&1, env.module))

      clause = %ClauseSpec{
        args: args,
        guards: resolved_guards,
        body: resolved_body,
        line: env.line
      }

      Module.put_attribute(
        env.module,
        :jam_clauses,
        {kind, name, length(args), env.file, env.line, clause}
      )
    end
  end

  def __on_definition__(_env, _kind, _name, _args, _guards, _body), do: :ok

  @doc false
  defmacro __before_compile__(env) do
    mod = env.module
    opts = Module.get_attribute(mod, :jam_opts) || []

    schemas_list = Module.get_attribute(mod, :jam_schemas) |> Enum.reverse()
    enums_list = Module.get_attribute(mod, :jam_enums) |> Enum.reverse()
    storage_list = Module.get_attribute(mod, :jam_storage) |> Enum.reverse()
    raw_clauses = Module.get_attribute(mod, :jam_clauses) |> Enum.reverse()
    raw_specs = Module.get_attribute(mod, :spec) || []

    schemas = Map.new(schemas_list, &{&1.name, &1})
    enums = Map.new(enums_list, &{&1.name, &1})
    storage = Map.new(storage_list, &{&1.name, &1})

    functions = group_clauses(raw_clauses, raw_specs) ++ JamixirSDK.Helpers.linked(mod)

    has_refine = Enum.any?(functions, &(&1.name == :refine and &1.arity == 2))
    has_accumulate = Enum.any?(functions, &(&1.name == :accumulate and &1.arity == 2))
    has_work_item = Enum.any?(functions, &(&1.name == :handle_work_item and &1.arity == 2))
    has_transfer = Enum.any?(functions, &(&1.name == :handle_transfer and &1.arity == 2))

    # Synthesize pass-through refine/2 if omitted
    {functions, extra_refine_ast} =
      if has_refine do
        {functions, nil}
      else
        body = {:payload, [line: 1], nil}

        fn_spec = %FunctionSpec{
          name: :refine,
          arity: 2,
          visibility: :def,
          file: env.file,
          line: 1,
          clauses: [
            %ClauseSpec{
              args: [{:_ctx, [line: 1], nil}, {:payload, [line: 1], nil}],
              guards: [],
              body: body,
              line: 1
            }
          ]
        }

        ast =
          quote do
            @impl true
            def refine(_ctx, payload), do: payload
          end

        {[fn_spec | functions], ast}
      end

    # Synthesize accumulate/2 from handle_work_item/2 & handle_transfer/2 if omitted
    {functions, extra_accumulate_ast} =
      cond do
        has_accumulate ->
          {functions, nil}

        has_work_item or has_transfer ->
          synth = synthesize_accumulate(has_work_item, has_transfer, env.file)
          {functions ++ [synth.fn_spec], synth.ast}

        true ->
          body = :ok

          fn_spec = %FunctionSpec{
            name: :accumulate,
            arity: 2,
            visibility: :def,
            file: env.file,
            line: 1,
            clauses: [
              %ClauseSpec{
                args: [{:_ctx, [line: 1], nil}, {:_items, [line: 1], nil}],
                guards: [],
                body: body,
                line: 1
              }
            ]
          }

          ast =
            quote do
              @impl true
              def accumulate(_ctx, _items), do: :ok
            end

          {functions ++ [fn_spec], ast}
      end

    mod_name = mod |> Module.split() |> List.last()
    crate_name = Keyword.get(opts, :crate_name, Macro.underscore(mod_name))

    uses_ed25519 = uses_crypto_fn?(functions, [:ed25519_verify])
    uses_sha256 = uses_crypto_fn?(functions, [:sha256, :sha256d])

    ir = %ModuleIR{
      module: mod,
      name: Keyword.get(opts, :name, mod_name),
      crate_name: crate_name,
      kind: :service,
      file: env.file,
      version: Keyword.get(opts, :version, "0.1.0"),
      license: Keyword.get(opts, :license, "AGPL-3.0-or-later"),
      authors: Keyword.get(opts, :authors, ["JamixirSDK"]),
      schemas: schemas,
      enums: enums,
      storage: storage,
      functions: functions,
      specs: parse_specs(raw_specs),
      uses_crypto: uses_crypto?(functions),
      uses_ed25519: uses_ed25519,
      uses_sha256: uses_sha256,
      min_stack_size: JamixirSDK.Runtime.stack(opts)
    }

    # Compile-time validation — catch BEAM-only / invalid-phase constructs early!
    JamixirSDK.Compiler.Validator.validate!(ir)
    JamixirSDK.Compiler.RustCodegen.generate(ir)

    registry = %{schemas: schemas, enums: enums}
    escaped_ir = Macro.escape(ir)
    escaped_storage = Macro.escape(storage)
    escaped_registry = Macro.escape(registry)

    quote do
      unquote(extra_refine_ast)
      unquote(extra_accumulate_ast)

      @doc false
      def __jam_kind__, do: :service

      @doc false
      def __jam_ir__, do: unquote(escaped_ir)

      @doc false
      def __jam_storage__, do: unquote(escaped_storage)

      @doc false
      def __jam_registry__, do: unquote(escaped_registry)

      @doc "Encodes a value of declared schema/enum or built-in type into JAM wire bytes."
      def encode(type_name, value) do
        JamixirSDK.Codec.encode(type_name, value, __jam_registry__())
      end

      @doc "Decodes JAM wire bytes into a declared schema/enum or built-in type."
      def decode(type_name, binary) when is_binary(binary) do
        JamixirSDK.Codec.decode(type_name, binary, __jam_registry__())
      end
    end
  end

  # --- Shared Compile-Time Helpers (also used by JamixirSDK.Authorizer) ---

  @doc false
  def inline_module_attrs(ast, module) do
    Macro.prewalk(ast, fn
      {:@, meta, [{attr_name, _, nil}]} = node
      when is_atom(attr_name) and
             attr_name not in [:doc, :moduledoc, :spec, :type, :typep, :impl, :behaviour, :derive] ->
        case Module.get_attribute(module, attr_name) do
          nil -> node
          val -> Macro.escape(val, unquote: false) |> maybe_attach_line(meta)
        end

      other ->
        other
    end)
  end

  defp maybe_attach_line({form, m, args}, meta) when is_list(m),
    do: {form, Keyword.merge(meta, m), args}

  defp maybe_attach_line(literal, _meta), do: literal

  @doc false
  def group_clauses(raw_clauses, raw_specs) do
    specs_map = parse_specs(raw_specs)

    raw_clauses
    |> Enum.flat_map(&expand_defaults/1)
    |> Enum.reduce([], fn {kind, name, arity, file, line, clause}, acc ->
      key = {name, arity}

      case List.keyfind(acc, key, 0) do
        nil ->
          spec = %FunctionSpec{
            name: name,
            arity: arity,
            visibility: kind,
            spec: Map.get(specs_map, key),
            clauses: [clause],
            file: file,
            line: line
          }

          acc ++ [{key, spec}]

        {^key, existing} ->
          updated = %{existing | clauses: existing.clauses ++ [clause]}
          List.keyreplace(acc, key, 0, {key, updated})
      end
    end)
    |> Enum.map(&elem(&1, 1))
  end

  defp expand_defaults({kind, name, arity, file, line, clause}) do
    defaults = for {{:\\, _, [_, v]}, i} <- Enum.with_index(clause.args), do: {i, v}

    args =
      Enum.map(clause.args, fn
        {:\\, _, [var, _]} -> var
        arg -> arg
      end)

    full = {kind, name, arity, file, line, %{clause | args: args}}

    wrappers =
      for n <- 1..length(defaults)//1 do
        omitted = defaults |> Enum.take(-n) |> Map.new()
        vars = Enum.with_index(args, fn _, i -> {:"__arg#{i}", [line: line], nil} end)
        passed = for {var, i} <- Enum.with_index(vars), not Map.has_key?(omitted, i), do: var
        call = Enum.with_index(vars, fn var, i -> Map.get(omitted, i, var) end)

        {kind, name, arity - n, file, line,
         %ClauseSpec{args: passed, guards: [], line: line, body: {name, [line: line], call}}}
      end

    [full | wrappers]
  end

  @doc false
  def parse_specs(raw_specs) do
    Enum.reduce(raw_specs, %{}, fn {:spec, spec_ast, _env}, acc ->
      case extract_spec(spec_ast) do
        {key, parsed} -> Map.put(acc, key, parsed)
        nil -> acc
      end
    end)
  end

  defp extract_spec({:"::", _, [{name, _, args}, ret_ast]})
       when is_atom(name) and is_list(args) do
    arg_types = Enum.map(args, &spec_type_from_ast/1)
    ret_type = spec_type_from_ast(ret_ast)
    {{name, length(args)}, %{args: arg_types, return: ret_type}}
  end

  defp extract_spec(_), do: nil

  defp spec_type_from_ast({name, _, []}) when is_atom(name),
    do: JamixirSDK.Schema.canonical_type(name)

  defp spec_type_from_ast({name, _, nil}) when is_atom(name),
    do: JamixirSDK.Schema.canonical_type(name)

  defp spec_type_from_ast(:ok), do: :unit
  defp spec_type_from_ast(atom) when is_atom(atom), do: JamixirSDK.Schema.canonical_type(atom)
  defp spec_type_from_ast({:non_neg_integer, _, _}), do: :u64
  defp spec_type_from_ast({:pos_integer, _, _}), do: :u64
  defp spec_type_from_ast({:integer, _, _}), do: :i64
  defp spec_type_from_ast({:boolean, _, _}), do: :bool
  defp spec_type_from_ast({:binary, _, _}), do: :bytes
  defp spec_type_from_ast({:list, _, [inner]}), do: {:list, spec_type_from_ast(inner)}
  defp spec_type_from_ast({:option, _, [inner]}), do: {:option, spec_type_from_ast(inner)}
  defp spec_type_from_ast({:|, _, [inner, nil]}), do: {:option, spec_type_from_ast(inner)}
  defp spec_type_from_ast({:|, _, [nil, inner]}), do: {:option, spec_type_from_ast(inner)}
  defp spec_type_from_ast({:{}, _, [:ok, ok_t]}), do: {:result, spec_type_from_ast(ok_t), :unit}
  defp spec_type_from_ast(_), do: :any

  @doc false
  def uses_crypto?(functions) do
    uses_crypto_fn?(functions, :any)
  end

  @doc false
  def uses_crypto_fn?(functions, allowed_funs) do
    Enum.any?(functions, fn %FunctionSpec{clauses: clauses} ->
      Enum.any?(clauses, fn %ClauseSpec{body: body} ->
        {_, found} =
          Macro.prewalk(body, false, fn
            {{:., _, [{:__aliases__, _, parts}, fun]}, _, _} = node, acc ->
              is_crypto =
                List.last(parts) == :Crypto and
                  (allowed_funs == :any or fun in allowed_funs)

              {node, acc or is_crypto}

            node, acc ->
              {node, acc}
          end)

        found
      end)
    end)
  end

  @doc false
  def __maybe_yield__({:yield, h}), do: JamixirSDK.Host.yield_hash(h)
  def __maybe_yield__(_), do: :ok

  defp synthesize_accumulate(has_work_item, has_transfer, file) do
    ir_work_clause =
      if has_work_item do
        quote do
          {:work_item, item} ->
            case handle_work_item(ctx, item) do
              {:yield, h} -> JamixirSDK.Host.yield_hash(h)
              _ -> :ok
            end
        end
      else
        quote do
          {:work_item, _item} -> :ok
        end
      end

    ir_transfer_clause =
      if has_transfer do
        quote do
          {:transfer, tx} ->
            case handle_transfer(ctx, tx) do
              {:yield, h} -> JamixirSDK.Host.yield_hash(h)
              _ -> :ok
            end
        end
      else
        quote do
          {:transfer, _tx} -> :ok
        end
      end

    ir_body_ast =
      quote do
        Enum.each(items, fn item ->
          case item do
            unquote(ir_work_clause ++ ir_transfer_clause)
          end
        end)

        :ok
      end

    beam_work_clause =
      if has_work_item do
        quote do
          {:work_item, item} -> JamixirSDK.Service.__maybe_yield__(handle_work_item(ctx, item))
        end
      else
        quote do
          {:work_item, _item} -> :ok
        end
      end

    beam_transfer_clause =
      if has_transfer do
        quote do
          {:transfer, tx} -> JamixirSDK.Service.__maybe_yield__(handle_transfer(ctx, tx))
        end
      else
        quote do
          {:transfer, _tx} -> :ok
        end
      end

    fn_spec = %FunctionSpec{
      name: :accumulate,
      arity: 2,
      visibility: :def,
      file: file,
      line: 1,
      clauses: [
        %ClauseSpec{
          args: [{:ctx, [line: 1], nil}, {:items, [line: 1], nil}],
          guards: [],
          body: ir_body_ast,
          line: 1
        }
      ]
    }

    def_ast =
      quote do
        @impl true
        def accumulate(ctx, items) do
          Enum.each(items, fn item ->
            case item do
              unquote(beam_work_clause ++ beam_transfer_clause)
            end
          end)

          :ok
        end
      end

    %{fn_spec: fn_spec, ast: def_ast}
  end
end
