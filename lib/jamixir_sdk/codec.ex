defmodule JamixirSDK.Codec do
  @moduledoc """
  GP v0.8.1 JAM binary codec — 100% wire-compatible with Rust `jam-codec 0.1.2`.

  Implements:
  - GP Appendix C general natural (`compact`) encoding/decoding
  - Fixed-width little-endian integers (`:u8`, `:u16`, `:u32`, `:u64`, `:i64`)
  - Booleans (`0x00` / `0x01`)
  - Fixed-length byte arrays (`:hash32`, `:memo`, `{:fixed_bytes, n}`)
  - Length-prefixed byte vectors (`:bytes`, `:string`)
  - Options (`0x00` for `nil`, `0x01 <> encoded` for `Some`)
  - Results (`0x00 <> ok`, `0x01 <> err`)
  - Lists (general natural length prefix + concatenated elements)
  - Tuples (concatenated fields)
  - User-defined `schema` structs (concatenated fields in declaration order)
  - User-defined `enum` tagged unions (`u8` variant discriminant + variant fields)
  """

  import Bitwise

  @type type_spec ::
          :u8
          | :u16
          | :u32
          | :u64
          | :i64
          | :usize
          | :bool
          | :bytes
          | :string
          | :binary
          | :hash32
          | :sig64
          | :memo
          | :service_id
          | :slot
          | :core_index
          | :balance
          | :gas
          | :unit
          | {:fixed_bytes, pos_integer()}
          | {:option, type_spec()}
          | {:list, type_spec()}
          | {:tuple, [type_spec()]}
          | {:result, type_spec(), type_spec()}
          | {:schema, atom()}
          | {:enum, atom()}
          | atom()

  # --- GP Appendix C General Natural (jam-codec Compact) ---

  @doc """
  Encodes a non-negative integer `x` (`0 <= x < 2^64`) using GP general natural encoding.
  Matches `jam-codec::Compact` byte-for-byte.
  """
  @spec encode_natural(non_neg_integer()) :: binary()
  def encode_natural(x) when is_integer(x) and x >= 0 and x < 0x1_0000_0000_0000_0000 do
    l = compact_extra_bytes(x)

    if l == 8 do
      <<0xFF, x::little-unsigned-64>>
    else
      prefix = bor(band(bnot(bsr(0xFF, l)), 0xFF), bsr(x, 8 * l))
      tail_bits = 8 * l
      tail = band(x, bsl(1, tail_bits) - 1)
      <<prefix::8, tail::little-unsigned-size(tail_bits)>>
    end
  end

  @doc """
  Decodes a GP general natural integer from the start of `binary`, returning `{:ok, value, rest}`
  or `{:error, reason}`. Enforces canonical encoding matching `jam-codec 0.1.2`.
  """
  @spec decode_natural(binary()) :: {:ok, non_neg_integer(), binary()} | {:error, atom()}
  def decode_natural(<<prefix::8, rest::binary>>) do
    l = leading_ones(prefix)

    if byte_size(rest) < l do
      {:error, :unexpected_eof}
    else
      tail_bits = 8 * l
      <<tail::little-unsigned-size(^tail_bits), remaining::binary>> = rest

      high =
        if l == 8 do
          0
        else
          bsl(band(prefix, bsr(0x7F, l)), tail_bits)
        end

      x = bor(tail, high)

      if compact_extra_bytes(x) != l do
        {:error, :non_canonical_natural}
      else
        {:ok, x, remaining}
      end
    end
  end

  def decode_natural(<<>>), do: {:error, :unexpected_eof}

  defp compact_extra_bytes(x) do
    cond do
      x < bsl(1, 7) -> 0
      x < bsl(1, 14) -> 1
      x < bsl(1, 21) -> 2
      x < bsl(1, 28) -> 3
      x < bsl(1, 35) -> 4
      x < bsl(1, 42) -> 5
      x < bsl(1, 49) -> 6
      x < bsl(1, 56) -> 7
      true -> 8
    end
  end

  defp leading_ones(byte), do: do_leading_ones(byte, 0)

  defp do_leading_ones(byte, acc) when acc < 8 do
    if band(byte, bsl(1, 7 - acc)) != 0 do
      do_leading_ones(byte, acc + 1)
    else
      acc
    end
  end

  defp do_leading_ones(_byte, acc), do: acc

  # --- Generic Typed Encode / Decode ---

  @doc """
  Encodes `value` according to `type` and an optional schema registry map `registry`
  (`%{schemas: %{name => schema_spec}, enums: %{name => enum_spec}}`).
  """
  @spec encode(type_spec(), term(), map()) :: binary()
  def encode(type, value, registry \\ %{schemas: %{}, enums: %{}})

  def encode(:u8, v, _reg) when is_integer(v), do: <<v::unsigned-8>>
  def encode(:u16, v, _reg) when is_integer(v), do: <<v::little-unsigned-16>>
  def encode(:core_index, v, _reg) when is_integer(v), do: <<v::little-unsigned-16>>
  def encode(:u32, v, _reg) when is_integer(v), do: <<v::little-unsigned-32>>
  def encode(:service_id, v, _reg) when is_integer(v), do: <<v::little-unsigned-32>>
  def encode(:slot, v, _reg) when is_integer(v), do: <<v::little-unsigned-32>>
  def encode(:u64, v, _reg) when is_integer(v), do: <<v::little-unsigned-64>>
  def encode(:balance, v, _reg) when is_integer(v), do: <<v::little-unsigned-64>>
  def encode(:gas, v, _reg) when is_integer(v), do: <<v::little-unsigned-64>>
  def encode(:usize, v, _reg) when is_integer(v), do: <<v::little-unsigned-64>>
  def encode(:i64, v, _reg) when is_integer(v), do: <<v::little-signed-64>>
  def encode(:bool, false, _reg), do: <<0>>
  def encode(:bool, true, _reg), do: <<1>>
  def encode(:unit, _v, _reg), do: <<>>

  def encode(:hash32, v, _reg) when is_binary(v) and byte_size(v) == 32, do: v

  def encode(:hash32, v, _reg) when is_binary(v) do
    JamixirSDK.Bytes.to_hash32(v)
  end

  def encode(:sig64, v, _reg) when is_binary(v) and byte_size(v) == 64, do: v

  def encode(:sig64, v, _reg) when is_binary(v) do
    JamixirSDK.Bytes.to_sig64(v)
  end

  def encode(:memo, v, _reg) when is_binary(v) and byte_size(v) == 128, do: v

  def encode(:memo, v, _reg) when is_binary(v) do
    JamixirSDK.Bytes.to_memo(v)
  end

  def encode({:fixed_bytes, n}, v, _reg) when is_binary(v) and byte_size(v) == n, do: v

  def encode({:fixed_bytes, n}, v, _reg) when is_binary(v) do
    JamixirSDK.Bytes.pad_right(v, n)
  end

  def encode(t, v, _reg) when t in [:bytes, :string, :binary] and is_binary(v) do
    <<encode_natural(byte_size(v))::binary, v::binary>>
  end

  def encode({:option, _inner}, nil, _reg), do: <<0>>

  def encode({:option, inner}, value, reg) do
    <<1, encode(inner, value, reg)::binary>>
  end

  def encode({:result, ok_t, _err_t}, {:ok, v}, reg) do
    <<0, encode(ok_t, v, reg)::binary>>
  end

  def encode({:result, _ok_t, err_t}, {:error, e}, reg) do
    <<1, encode(err_t, e, reg)::binary>>
  end

  def encode({:list, inner}, list, reg) when is_list(list) do
    body =
      list
      |> Enum.map(&encode(inner, &1, reg))
      |> IO.iodata_to_binary()

    <<encode_natural(length(list))::binary, body::binary>>
  end

  def encode({:tuple, types}, tuple, reg) when is_tuple(tuple) do
    types
    |> Enum.with_index()
    |> Enum.map(fn {t, i} -> encode(t, elem(tuple, i), reg) end)
    |> IO.iodata_to_binary()
  end

  def encode({:schema, name}, value, reg) do
    encode_schema(name, value, reg)
  end

  def encode({:struct, name}, value, reg) do
    encode_schema(name, value, reg)
  end

  def encode({:enum, name}, value, reg) do
    encode_enum(name, value, reg)
  end

  def encode(name, value, reg) when is_atom(name) do
    cond do
      Map.has_key?(reg.schemas, name) ->
        encode_schema(name, value, reg)

      Map.has_key?(reg.enums, name) ->
        encode_enum(name, value, reg)

      true ->
        raise ArgumentError, "Unknown JamixirSDK.Codec type: #{inspect(name)}"
    end
  end

  defp encode_schema(name, value, reg) do
    schema = Map.fetch!(reg.schemas, name)

    schema.fields
    |> Enum.map(fn field ->
      field_val =
        case Map.fetch(value, field.name) do
          {:ok, v} -> v
          :error -> field.default
        end

      encode(field.type, field_val, reg)
    end)
    |> IO.iodata_to_binary()
  end

  defp encode_enum(name, value, reg) do
    enum_spec = Map.fetch!(reg.enums, name)

    {tag, payload} =
      case value do
        atom when is_atom(atom) -> {atom, :unit}
        {atom, p} when is_atom(atom) -> {atom, p}
      end

    {variant, idx} =
      enum_spec.variants
      |> Enum.with_index()
      |> Enum.find(fn {v, _i} -> v.name == tag end)
      |> case do
        nil -> raise ArgumentError, "Unknown variant #{inspect(tag)} for enum #{inspect(name)}"
        found -> found
      end

    encoded_payload =
      case variant.kind do
        :unit ->
          <<>>

        :tuple ->
          encode(variant.payload_type, payload, reg)

        :struct ->
          variant.fields
          |> Enum.map(fn f ->
            fv =
              case Map.fetch(payload, f.name) do
                {:ok, v} -> v
                :error -> f.default
              end

            encode(f.type, fv, reg)
          end)
          |> IO.iodata_to_binary()
      end

    <<idx::unsigned-8, encoded_payload::binary>>
  end

  @doc """
  Decodes an entire `binary` according to `type` and `registry`.
  Returns `{:ok, value}` or `{:error, reason}` (failing if trailing bytes remain).
  """
  @spec decode(type_spec(), binary(), map()) :: {:ok, term()} | {:error, atom()}
  def decode(type, binary, registry \\ %{schemas: %{}, enums: %{}}) when is_binary(binary) do
    case decode_prefix(type, binary, registry) do
      {:ok, val, <<>>} -> {:ok, val}
      {:ok, _val, _trailing} -> {:error, :trailing_bytes}
      {:error, _} = err -> err
    end
  end

  @doc """
  Decodes a value of `type` from the prefix of `binary`, returning `{:ok, value, rest}`.
  """
  @spec decode_prefix(type_spec(), binary(), map()) ::
          {:ok, term(), binary()} | {:error, atom()}
  def decode_prefix(type, binary, registry \\ %{schemas: %{}, enums: %{}})

  def decode_prefix(:u8, <<v::unsigned-8, rest::binary>>, _reg), do: {:ok, v, rest}
  def decode_prefix(:u16, <<v::little-unsigned-16, rest::binary>>, _reg), do: {:ok, v, rest}

  def decode_prefix(:core_index, <<v::little-unsigned-16, rest::binary>>, _reg),
    do: {:ok, v, rest}

  def decode_prefix(:u32, <<v::little-unsigned-32, rest::binary>>, _reg), do: {:ok, v, rest}

  def decode_prefix(:service_id, <<v::little-unsigned-32, rest::binary>>, _reg),
    do: {:ok, v, rest}

  def decode_prefix(:slot, <<v::little-unsigned-32, rest::binary>>, _reg), do: {:ok, v, rest}
  def decode_prefix(:u64, <<v::little-unsigned-64, rest::binary>>, _reg), do: {:ok, v, rest}
  def decode_prefix(:balance, <<v::little-unsigned-64, rest::binary>>, _reg), do: {:ok, v, rest}
  def decode_prefix(:gas, <<v::little-unsigned-64, rest::binary>>, _reg), do: {:ok, v, rest}
  def decode_prefix(:usize, <<v::little-unsigned-64, rest::binary>>, _reg), do: {:ok, v, rest}
  def decode_prefix(:i64, <<v::little-signed-64, rest::binary>>, _reg), do: {:ok, v, rest}
  def decode_prefix(:bool, <<0, rest::binary>>, _reg), do: {:ok, false, rest}
  def decode_prefix(:bool, <<1, rest::binary>>, _reg), do: {:ok, true, rest}
  def decode_prefix(:bool, <<_, _::binary>>, _reg), do: {:error, :invalid_bool}
  def decode_prefix(:unit, rest, _reg), do: {:ok, :ok, rest}

  def decode_prefix(:hash32, <<h::binary-size(32), rest::binary>>, _reg), do: {:ok, h, rest}
  def decode_prefix(:sig64, <<s::binary-size(64), rest::binary>>, _reg), do: {:ok, s, rest}
  def decode_prefix(:memo, <<m::binary-size(128), rest::binary>>, _reg), do: {:ok, m, rest}

  def decode_prefix({:fixed_bytes, n}, bin, _reg) when byte_size(bin) >= n do
    <<b::binary-size(^n), rest::binary>> = bin
    {:ok, b, rest}
  end

  def decode_prefix(t, bin, _reg) when t in [:bytes, :string, :binary] do
    with {:ok, len, rest} <- decode_natural(bin) do
      if byte_size(rest) >= len do
        <<bytes::binary-size(^len), rem::binary>> = rest
        {:ok, bytes, rem}
      else
        {:error, :unexpected_eof}
      end
    end
  end

  def decode_prefix({:option, _inner}, <<0, rest::binary>>, _reg), do: {:ok, nil, rest}

  def decode_prefix({:option, inner}, <<1, rest::binary>>, reg) do
    decode_prefix(inner, rest, reg)
  end

  def decode_prefix({:option, _}, <<_, _::binary>>, _reg), do: {:error, :invalid_option}

  def decode_prefix({:result, ok_t, _err_t}, <<0, rest::binary>>, reg) do
    with {:ok, v, rem} <- decode_prefix(ok_t, rest, reg), do: {:ok, {:ok, v}, rem}
  end

  def decode_prefix({:result, _ok_t, err_t}, <<1, rest::binary>>, reg) do
    with {:ok, e, rem} <- decode_prefix(err_t, rest, reg), do: {:ok, {:error, e}, rem}
  end

  def decode_prefix({:result, _, _}, <<_, _::binary>>, _reg), do: {:error, :invalid_result}

  def decode_prefix({:list, inner}, bin, reg) do
    with {:ok, count, rest} <- decode_natural(bin) do
      decode_n_items(count, inner, rest, reg, [])
    end
  end

  def decode_prefix({:tuple, types}, bin, reg) do
    decode_tuple_items(types, bin, reg, [])
  end

  def decode_prefix({:schema, name}, bin, reg), do: decode_schema(name, bin, reg)
  def decode_prefix({:struct, name}, bin, reg), do: decode_schema(name, bin, reg)
  def decode_prefix({:enum, name}, bin, reg), do: decode_enum(name, bin, reg)

  def decode_prefix(name, bin, reg) when is_atom(name) do
    cond do
      Map.has_key?(reg.schemas, name) -> decode_schema(name, bin, reg)
      Map.has_key?(reg.enums, name) -> decode_enum(name, bin, reg)
      true -> {:error, :unexpected_eof}
    end
  end

  def decode_prefix(_type, _bin, _reg), do: {:error, :unexpected_eof}

  defp decode_n_items(0, _inner, rest, _reg, acc), do: {:ok, Enum.reverse(acc), rest}

  defp decode_n_items(n, inner, bin, reg, acc) do
    with {:ok, item, rest} <- decode_prefix(inner, bin, reg) do
      decode_n_items(n - 1, inner, rest, reg, [item | acc])
    end
  end

  defp decode_tuple_items([], rest, _reg, acc),
    do: {:ok, acc |> Enum.reverse() |> List.to_tuple(), rest}

  defp decode_tuple_items([t | ts], bin, reg, acc) do
    with {:ok, item, rest} <- decode_prefix(t, bin, reg) do
      decode_tuple_items(ts, rest, reg, [item | acc])
    end
  end

  defp decode_schema(name, bin, reg) do
    schema = Map.fetch!(reg.schemas, name)

    result =
      Enum.reduce_while(schema.fields, {:ok, %{}, bin}, fn field, {:ok, map, rem} ->
        case decode_prefix(field.type, rem, reg) do
          {:ok, val, next_rem} -> {:cont, {:ok, Map.put(map, field.name, val), next_rem}}
          {:error, _} = err -> {:halt, err}
        end
      end)

    case result do
      {:ok, fields_map, rem} ->
        struct_val =
          if schema.elixir_module && Code.ensure_loaded?(schema.elixir_module) do
            struct!(schema.elixir_module, fields_map)
          else
            fields_map
          end

        {:ok, struct_val, rem}

      {:error, _} = err ->
        err
    end
  end

  defp decode_enum(name, <<idx::unsigned-8, rest::binary>>, reg) do
    enum_spec = Map.fetch!(reg.enums, name)

    case Enum.at(enum_spec.variants, idx) do
      nil ->
        {:error, :invalid_enum_variant}

      %{kind: :unit, name: vname} ->
        {:ok, vname, rest}

      %{kind: :tuple, name: vname, payload_type: ptype} ->
        with {:ok, val, rem} <- decode_prefix(ptype, rest, reg) do
          {:ok, {vname, val}, rem}
        end

      %{kind: :struct, name: vname, fields: fields} ->
        res =
          Enum.reduce_while(fields, {:ok, %{}, rest}, fn f, {:ok, map, rem} ->
            case decode_prefix(f.type, rem, reg) do
              {:ok, val, next_rem} -> {:cont, {:ok, Map.put(map, f.name, val), next_rem}}
              {:error, _} = err -> {:halt, err}
            end
          end)

        case res do
          {:ok, map, rem} -> {:ok, {vname, map}, rem}
          {:error, _} = err -> err
        end
    end
  end

  defp decode_enum(_name, <<>>, _reg), do: {:error, :unexpected_eof}
end
