defmodule JamixirSDK.Compiler.TypeSystem do
  @moduledoc """
  Static type representation, Rust type mapping, copy-semantics analysis, and
  coercion helpers for the Elixir → Rust (`jam-pvm-common 0.2.0`) compiler.
  """

  alias JamixirSDK.Compiler.IR.{EnumSpec, ModuleIR, SchemaSpec}

  @int_types [:wide, :u8, :u16, :u32, :u64, :i64, :usize]

  @doc "Resolves a user-facing type atom/tuple into an internal canonical compiler type."
  def resolve_type(type, %ModuleIR{} = ir) do
    case JamixirSDK.Schema.canonical_type(type) do
      t
      when t in [
             :u8,
             :u16,
             :u32,
             :u64,
             :i64,
             :usize,
             :bool,
             :bytes,
             :hash32,
             :sig64,
             :memo,
             :unit,
             :any
           ] ->
        t

      {:fixed_bytes, n} ->
        {:fixed_bytes, n}

      {:option, inner} ->
        {:option, resolve_type(inner, ir)}

      {:list, inner} ->
        {:list, resolve_type(inner, ir)}

      {:range, inner} ->
        {:range, resolve_type(inner, ir)}

      {:tuple, list} ->
        {:tuple, Enum.map(list, &resolve_type(&1, ir))}

      {:result, ok_t, err_t} ->
        {:result, resolve_type(ok_t, ir), resolve_type(err_t, ir)}

      {:struct, name} ->
        {:struct, name}

      {:enum, name} ->
        {:enum, name}

      name when is_atom(name) ->
        cond do
          Map.has_key?(ir.schemas, name) ->
            {:struct, name}

          Map.has_key?(ir.enums, name) ->
            {:enum, name}

          name in [
            :refine_ctx,
            :accumulate_ctx,
            :authorize_ctx,
            :work_item,
            :transfer,
            :service_info
          ] ->
            {:struct, name}

          name in [:accumulate_item, :work_error, :api_error] ->
            {:enum, name}

          true ->
            :any
        end
    end
  end

  @doc "Maps an internal compiler type to its exact Rust type expression."
  def rust_type(type, %ModuleIR{} = ir) do
    case type do
      :u8 ->
        "u8"

      :u16 ->
        "u16"

      :u32 ->
        "u32"

      :u64 ->
        "u64"

      :i64 ->
        "i64"

      :wide ->
        "i128"

      :usize ->
        "usize"

      :bool ->
        "bool"

      :unit ->
        "()"

      :atom ->
        "&'static [u8]"

      :bytes ->
        "Vec<u8>"

      :hash32 ->
        "[u8; 32]"

      :sig64 ->
        "[u8; 64]"

      :memo ->
        "[u8; 128]"

      {:fixed_bytes, n} ->
        "[u8; #{n}]"

      {:option, inner} ->
        "Option<#{rust_type(inner, ir)}>"

      {:map, k, v} ->
        "alloc::collections::BTreeMap<#{rust_type(k, ir)}, #{rust_type(v, ir)}>"

      {:set, t} ->
        "alloc::collections::BTreeSet<#{rust_type(t, ir)}>"

      {:function, args, ret} ->
        "alloc::rc::Rc<dyn Fn(#{Enum.map_join(args, ", ", &rust_type(&1, ir))}) -> #{rust_type(ret, ir)}>"

      {:list, inner} ->
        "Vec<#{rust_type(inner, ir)}>"

      {:range, inner} ->
        "core::ops::RangeInclusive<#{rust_type(inner, ir)}>"

      {:tuple, items} ->
        "(#{Enum.map_join(items, ", ", &rust_type(&1, ir))})"

      {:result, ok_t, err_t} ->
        "Result<#{rust_type(ok_t, ir)}, #{rust_type(err_t, ir)}>"

      {:struct, :refine_ctx} ->
        "__jam_rt::RefineCtx"

      {:struct, :accumulate_ctx} ->
        "__jam_rt::AccumulateCtx"

      {:struct, :authorize_ctx} ->
        "__jam_rt::AuthorizeCtx"

      {:struct, :work_item} ->
        "__jam_rt::ElixirWorkItem"

      {:struct, :transfer} ->
        "__jam_rt::ElixirTransfer"

      {:struct, :service_info} ->
        "jam_types::ServiceInfo"

      {:struct, name} ->
        Map.fetch!(ir.schemas, name).rust_name

      {:enum, :accumulate_item} ->
        "__jam_rt::ElixirAccumulateItem"

      {:enum, :work_error} ->
        "jam_types::WorkError"

      {:enum, :api_error} ->
        "jam_pvm_common::ApiError"

      {:enum, :math_error} ->
        "__jam_rt::MathError"

      {:enum, :decode_error} ->
        "__jam_rt::DecodeError"

      {:enum, name} ->
        Map.fetch!(ir.enums, name).rust_name

      :any ->
        "u64"
    end
  end

  @doc "Returns true if the Rust representation implements `Copy`."
  def copy_type?(t)
      when t in [:wide, :u8, :u16, :u32, :u64, :i64, :usize, :bool, :unit, :hash32, :sig64, :memo],
      do: true

  def copy_type?({:fixed_bytes, _}), do: true
  def copy_type?({:enum, :math_error}), do: true
  def copy_type?({:enum, :decode_error}), do: true
  def copy_type?(_), do: false

  def int_type?(t), do: t in @int_types
  def bytes_like?(t), do: t in [:bytes, :hash32, :sig64, :memo] or match?({:fixed_bytes, _}, t)

  @doc "Computes a unified type from two branch types."
  def unify(:any, b), do: b
  def unify(a, :any), do: a
  def unify(a, a), do: a

  def unify({:option, :any}, {:option, b}), do: {:option, b}
  def unify({:option, a}, {:option, :any}), do: {:option, a}
  def unify({:option, a}, {:option, b}), do: {:option, unify(a, b)}

  def unify({:option, inner}, :unit), do: {:option, inner}
  def unify(:unit, {:option, inner}), do: {:option, inner}

  def unify({:result, a1, e1}, {:result, a2, e2}) do
    {:result, unify(a1, a2), unify(e1, e2)}
  end

  def unify({:list, a}, {:list, b}), do: {:list, unify(a, b)}
  def unify({:map, k1, v1}, {:map, k2, v2}), do: {:map, unify(k1, k2), unify(v1, v2)}
  def unify({:set, a}, {:set, b}), do: {:set, unify(a, b)}

  def unify({:tuple, l1}, {:tuple, l2}) when length(l1) == length(l2) do
    {:tuple, Enum.zip_with(l1, l2, &unify/2)}
  end

  def unify(a, b)
      when a in [:bytes, :hash32, :sig64, :memo] and b in [:bytes, :hash32, :sig64, :memo],
      do: :bytes

  def unify({:fixed_bytes, _}, b) when b in [:bytes, :hash32, :sig64, :memo], do: :bytes
  def unify(a, {:fixed_bytes, _}) when a in [:bytes, :hash32, :sig64, :memo], do: :bytes

  def unify(a, b) when a in @int_types and b in @int_types do
    cond do
      a in [:i64, :wide] or b in [:i64, :wide] -> :wide
      a == :u64 or b == :u64 -> :u64
      a == :usize or b == :usize -> :u64
      a == :u32 or b == :u32 -> :u32
      a == :u16 or b == :u16 -> :u16
      true -> :u8
    end
  end

  def unify({:option, inner}, other), do: {:option, unify(inner, other)}
  def unify(other, {:option, inner}), do: {:option, unify(other, inner)}
  def unify(:unit, other), do: other
  def unify(other, :unit), do: other
  def unify(a, _b), do: a

  @doc """
  Coerces a generated Rust expression of `actual` type to match `expected` type cleanly.
  """
  def coerce(code, actual, expected) do
    cond do
      expected == :any or actual == expected ->
        code

      match?({:tuple, _}, actual) and match?({:tuple, _}, expected) ->
        fields =
          Enum.zip(elem(actual, 1), elem(expected, 1))
          |> Enum.with_index()
          |> Enum.map_join(", ", fn {{a, b}, i} -> coerce("__fields.#{i}", a, b) end)

        "{ let __fields = #{code}; (#{fields},) }"

      expected == :unit ->
        "{ let _ = #{code}; () }"

      match?({:function, _, _}, actual) and match?({:function, _, _}, expected) and
          length(elem(actual, 1)) == length(elem(expected, 1)) ->
        {:function, from_args, from_ret} = actual
        {:function, to_args, to_ret} = expected
        # An unknown result is a u64 in Rust (see rust_type/2)
        to_ret = if to_ret == :any, do: :u64, else: to_ret
        ir = %JamixirSDK.Compiler.IR.ModuleIR{}
        names = for i <- 1..length(to_args)//1, do: "__p#{i}"
        params = Enum.zip_with(names, to_args, &"#{&1}: #{rust_type(&2, ir)}") |> Enum.join(", ")

        call =
          Enum.zip_with([names, to_args, from_args], fn [n, t, f] -> coerce(n, t, f) end)
          |> Enum.join(", ")

        "{ let __f = #{code}; alloc::rc::Rc::new(move |#{params}| #{coerce("__f(#{call})", from_ret, to_ret)}) as #{rust_type(expected, ir)} }"

      expected == :bytes and actual in [:hash32, :sig64, :memo] ->
        "(#{code}).to_vec()"

      expected == :bytes and match?({:fixed_bytes, _}, actual) ->
        "(#{code}).to_vec()"

      expected == :hash32 and actual == :bytes ->
        "__jam_rt::to_hash32(&(#{code}))"

      expected == :sig64 and actual == :bytes ->
        "__jam_rt::to_sig64(&(#{code}))"

      expected == :memo and actual == :bytes ->
        "__jam_rt::to_memo(&(#{code}))"

      int_type?(expected) and match?({:option, _}, actual) ->
        coerce("(#{code}).unwrap()", elem(actual, 1), expected)

      int_type?(expected) and int_type?(actual) ->
        "((#{code}) as #{rust_primitive(expected)})"

      actual == :unit and match?({:option, _}, expected) ->
        "{ let _ = #{code}; None }"

      match?({:option, _}, expected) and not match?({:option, _}, actual) ->
        {:option, inner} = expected
        "Some(#{coerce(code, actual, inner)})"

      match?({:option, :hash32}, expected) and actual == {:option, :bytes} ->
        "(#{code}).map(|__b| __jam_rt::to_hash32(&__b))"

      true ->
        code
    end
  end

  @doc "Emits a Rust slice expression `&[u8]` from a bytes-like expression."
  def as_slice(code, actual) do
    case actual do
      :bytes -> "&(#{code})[..]"
      :hash32 -> "&(#{code})[..]"
      :sig64 -> "&(#{code})[..]"
      :memo -> "&(#{code})[..]"
      {:fixed_bytes, _} -> "&(#{code})[..]"
      _ -> "&(#{code})"
    end
  end

  @doc "Looks up field type on built-in or user-defined structs."
  def field_type({:struct, :refine_ctx}, :core_index, _ir), do: :u16
  def field_type({:struct, :refine_ctx}, :item_index, _ir), do: :u64
  def field_type({:struct, :refine_ctx}, :service_id, _ir), do: :u32
  def field_type({:struct, :refine_ctx}, :package_hash, _ir), do: :hash32

  def field_type({:struct, :accumulate_ctx}, :slot, _ir), do: :u32
  def field_type({:struct, :accumulate_ctx}, :service_id, _ir), do: :u32
  def field_type({:struct, :accumulate_ctx}, :item_count, _ir), do: :u64

  def field_type({:struct, :authorize_ctx}, :core_index, _ir), do: :u16

  def field_type({:struct, :work_item}, :package, _ir), do: :hash32
  def field_type({:struct, :work_item}, :exports_root, _ir), do: :hash32
  def field_type({:struct, :work_item}, :authorizer_hash, _ir), do: :hash32
  def field_type({:struct, :work_item}, :payload_hash, _ir), do: :hash32
  def field_type({:struct, :work_item}, :gas_limit, _ir), do: :u64
  def field_type({:struct, :work_item}, :result, _ir), do: {:result, :bytes, {:enum, :work_error}}
  def field_type({:struct, :work_item}, :auth_output, _ir), do: :bytes

  def field_type({:struct, :transfer}, :source, _ir), do: :u32
  def field_type({:struct, :transfer}, :destination, _ir), do: :u32
  def field_type({:struct, :transfer}, :to_supervisor, _ir), do: :bool
  def field_type({:struct, :transfer}, :amount, _ir), do: :u64
  def field_type({:struct, :transfer}, :memo, _ir), do: :memo
  def field_type({:struct, :transfer}, :gas_limit, _ir), do: :u64

  def field_type({:struct, :service_info}, :code_hash, _ir), do: :hash32
  def field_type({:struct, :service_info}, :supervisor, _ir), do: :u32
  def field_type({:struct, :service_info}, :supervisor_creation_slot, _ir), do: :u32
  def field_type({:struct, :service_info}, :balance, _ir), do: :u64
  def field_type({:struct, :service_info}, :supervisor_balance, _ir), do: :u64
  def field_type({:struct, :service_info}, :threshold, _ir), do: :u64
  def field_type({:struct, :service_info}, :min_item_gas, _ir), do: :u64
  def field_type({:struct, :service_info}, :min_memo_gas, _ir), do: :u64
  def field_type({:struct, :service_info}, :bytes, _ir), do: :u64
  def field_type({:struct, :service_info}, :items, _ir), do: :u32
  def field_type({:struct, :service_info}, :deposit_offset, _ir), do: :u64
  def field_type({:struct, :service_info}, :creation_slot, _ir), do: :u32
  def field_type({:struct, :service_info}, :last_accumulation_slot, _ir), do: :u32
  def field_type({:struct, :service_info}, :parent_service, _ir), do: :u32

  def field_type({:struct, name}, field_name, %ModuleIR{schemas: schemas} = ir) do
    case Map.get(schemas, name) do
      %SchemaSpec{fields: fields} ->
        case Enum.find(fields, &(&1.name == field_name)) do
          nil -> :any
          f -> resolve_type(f.type, ir)
        end

      nil ->
        :any
    end
  end

  def field_type(_other, _field_name, _ir), do: :any

  @doc "Resolves an Elixir struct alias (like `Account` or `MyService.Account`) to a `SchemaSpec`."
  def resolve_schema_alias({:__aliases__, _, parts}, %ModuleIR{schemas: schemas}) do
    last = parts |> List.last() |> Atom.to_string()

    Enum.find_value(schemas, fn {_k, %SchemaSpec{rust_name: rn} = s} ->
      if rn == last, do: s
    end)
  end

  def resolve_schema_alias(mod, %ModuleIR{schemas: schemas}) when is_atom(mod) do
    Enum.find_value(schemas, fn {_k, %SchemaSpec{elixir_module: em} = s} ->
      if em == mod, do: s
    end)
  end

  def resolve_schema_alias(_, _), do: nil

  @doc "Finds an enum & variant matching a tag atom."
  def find_enum_variant(tag, %ModuleIR{enums: enums}) when is_atom(tag) do
    Enum.find_value(enums, fn {_ename, %EnumSpec{variants: variants} = espec} ->
      case Enum.find(variants, &(&1.name == tag)) do
        nil -> nil
        v -> {espec, v}
      end
    end)
  end

  defp rust_primitive(:u8), do: "u8"
  defp rust_primitive(:u16), do: "u16"
  defp rust_primitive(:u32), do: "u32"
  defp rust_primitive(:u64), do: "u64"
  defp rust_primitive(:wide), do: "i128"
  defp rust_primitive(:i64), do: "i64"
  defp rust_primitive(:usize), do: "usize"
end
