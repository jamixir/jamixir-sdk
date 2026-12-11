defmodule JamixirSDK.Bootstrap do
  @moduledoc """
  Pure-Elixir codec for the standard JAM **Bootstrap Service** (`jam-bootstrap-service`,
  typically deployed at service ID `0` in GP v0.8.1 chainspecs such as Jamixir and PolkaJam).

  Allows `JamixirSDK.Deployer` and `mix jam.deploy` to create new services, transfer funds,
  and upgrade code directly over JIP-2 JSON-RPC with **zero dependency on `jamt`**.
  """

  alias JamixirSDK.{Bytes, Codec, Crypto}

  # BLAKE2b-256 of the standard 50-byte GP v0.8.1 NULL Authorizer preimage stored on service 0.
  @null_authorizer_code_hash Base.decode16!(
                               "f8d86b97d65319a078e5840f1614c296a5254217794dcc910e72ca174e3c2e86",
                               case: :lower
                             )

  @error_tags %{
    0 => :create_service_failed,
    1 => :solicit_failed,
    2 => :provision_failed,
    3 => :transfer_failed,
    4 => :query_failed,
    5 => :forget_failed,
    6 => :lookup_failed,
    7 => :zombify_failed,
    8 => :eject_failed,
    9 => :assign_failed,
    10 => :designate_failed,
    11 => :invalid_instruction,
    12 => :missing_output,
    13 => :accumulation_panicked
  }

  @doc """
  Returns the 32-byte BLAKE2b-256 code hash of the standard GP v0.8.1 NULL Authorizer.
  """
  @spec null_authorizer_code_hash() :: <<_::256>>
  def null_authorizer_code_hash, do: @null_authorizer_code_hash

  @doc """
  Encodes a `Bootstrap::Instructions` payload containing a single `Instruction::CreateService`.

  ## Options
  - `:code_hash` (required) — 32-byte BLAKE2b-256 hash of the `.jam` blob
  - `:code_len` (required) — byte length of the `.jam` blob
  - `:min_item_gas` — minimum accumulate gas per work item (default `10_000`)
  - `:min_memo_gas` — minimum on-transfer gas per incoming transfer (default `10_000`)
  - `:endowment` — initial balance transferred to the new service (default `0`)
  - `:memo` — binary memo padded/truncated to 128 bytes (default `<<>>`)
  - `:registration` — optional string/binary registry name (default `nil`)
  - `:deposit_offset` — deposit offset balance (default `0`)
  - `:service_id` — optional desired service ID `< 65536` (default `nil`)
  - `:salt` — 32-byte uniqueness salt (default random 32 bytes)
  """
  @spec encode_create_service(keyword()) :: binary()
  def encode_create_service(opts) when is_list(opts) do
    code_hash = opts |> Keyword.fetch!(:code_hash) |> Bytes.to_hash32()
    code_len = Keyword.fetch!(opts, :code_len)
    min_item_gas = Keyword.get(opts, :min_item_gas, 10_000)
    min_memo_gas = Keyword.get(opts, :min_memo_gas, 10_000)
    endowment = Keyword.get(opts, :endowment, 0)
    memo = opts |> Keyword.get(:memo, <<>>) |> Bytes.to_memo()
    deposit_offset = Keyword.get(opts, :deposit_offset, 0)

    reg_bin =
      case Keyword.get(opts, :registration) do
        nil ->
          <<0::8>>

        name when is_binary(name) ->
          <<1::8, Codec.encode_natural(byte_size(name))::binary, name::binary>>
      end

    maybe_id_bin =
      case Keyword.get(opts, :service_id) do
        nil -> <<0::8>>
        id when is_integer(id) and id >= 0 -> <<1::8, id::little-unsigned-32>>
      end

    instr =
      <<
        0::8,
        code_hash::binary-size(32),
        code_len::little-unsigned-64,
        min_item_gas::little-unsigned-64,
        min_memo_gas::little-unsigned-64,
        endowment::little-unsigned-64,
        memo::binary-size(128),
        reg_bin::binary,
        deposit_offset::little-unsigned-64,
        maybe_id_bin::binary
      >>

    encode_instructions([instr], Keyword.get(opts, :salt))
  end

  @doc """
  Encodes a `Bootstrap::Instructions` payload containing a single `Instruction::Transfer`.
  """
  @spec encode_transfer(keyword()) :: binary()
  def encode_transfer(opts) when is_list(opts) do
    destination = Keyword.fetch!(opts, :destination)
    amount = Keyword.fetch!(opts, :amount)
    gas_limit = Keyword.get(opts, :gas_limit, 10_000)
    memo = opts |> Keyword.get(:memo, <<>>) |> Bytes.to_memo()

    instr =
      <<
        2::8,
        destination::little-unsigned-32,
        amount::little-unsigned-64,
        gas_limit::little-unsigned-64,
        memo::binary-size(128)
      >>

    encode_instructions([instr], Keyword.get(opts, :salt))
  end

  @doc """
  Encodes a `Bootstrap::Instructions` payload containing a single `Instruction::Upgrade`.
  """
  @spec encode_upgrade(keyword()) :: binary()
  def encode_upgrade(opts) when is_list(opts) do
    code_hash = opts |> Keyword.fetch!(:code_hash) |> Bytes.to_hash32()
    min_item_gas = Keyword.get(opts, :min_item_gas, 10_000)
    min_memo_gas = Keyword.get(opts, :min_memo_gas, 10_000)

    instr =
      <<
        1::8,
        code_hash::binary-size(32),
        min_item_gas::little-unsigned-64,
        min_memo_gas::little-unsigned-64
      >>

    encode_instructions([instr], Keyword.get(opts, :salt))
  end

  @doc """
  Wraps one or more raw encoded `Instruction` binaries into a `Bootstrap::Instructions` payload.
  """
  @spec encode_instructions([binary()], binary() | nil) :: binary()
  def encode_instructions(instructions, salt \\ nil) when is_list(instructions) do
    salt_bin =
      case salt do
        <<_::binary-size(32)>> = s -> s
        nil -> :crypto.strong_rand_bytes(32)
        other when is_binary(other) -> Crypto.blake2b_256(other)
      end

    <<
      Codec.encode_natural(length(instructions))::binary,
      IO.iodata_to_binary(instructions)::binary,
      salt_bin::binary-size(32)
    >>
  end

  @doc """
  Returns the Bootstrap storage key `StorageKey::InstructionResults(wp_hash, item_index)`.
  """
  @spec instruction_results_key(<<_::256>>, non_neg_integer()) :: binary()
  def instruction_results_key(<<wp_hash::binary-size(32)>>, item_index \\ 0)
      when is_integer(item_index) and item_index >= 0 do
    <<2::8, wp_hash::binary-size(32), item_index::little-unsigned-16>>
  end

  @doc """
  Decodes `InstructionResults` (`Vec<Result<InstructionRet, InstructionError>>`) read from
  the Bootstrap service's storage.
  """
  @spec decode_instruction_results(binary()) ::
          {:ok, [{:ok, term()} | {:error, atom()}]} | {:error, term()}
  def decode_instruction_results(bin) when is_binary(bin) do
    with {:ok, count, rest} <- Codec.decode_natural(bin),
         {:ok, items, <<>>} <- decode_n_results(count, rest, []) do
      {:ok, items}
    else
      {:ok, _items, _trailing} -> {:error, :trailing_bytes}
      {:error, _} = err -> err
    end
  end

  defp decode_n_results(0, rest, acc), do: {:ok, Enum.reverse(acc), rest}

  defp decode_n_results(n, <<0::8, rest::binary>>, acc) do
    with {:ok, val, rest2} <- decode_ret(rest) do
      decode_n_results(n - 1, rest2, [{:ok, val} | acc])
    end
  end

  defp decode_n_results(n, <<1::8, err_tag::8, rest::binary>>, acc) do
    reason = Map.get(@error_tags, err_tag, {:unknown_error, err_tag})
    decode_n_results(n - 1, rest, [{:error, reason} | acc])
  end

  defp decode_n_results(_n, _bin, _acc), do: {:error, :invalid_instruction_results}

  defp decode_ret(<<0::8, rest::binary>>), do: {:ok, :unit, rest}

  defp decode_ret(<<1::8, id::little-unsigned-32, rest::binary>>),
    do: {:ok, {:service_id, id}, rest}

  defp decode_ret(<<2::8, len::little-unsigned-32, rest::binary>>),
    do: {:ok, {:length, len}, rest}

  defp decode_ret(
         <<3::8, dest::little-unsigned-32, amount::little-unsigned-64, memo::binary-size(128),
           rest::binary>>
       ) do
    {:ok, {:transferred, %{destination: dest, amount: amount, memo: memo}}, rest}
  end

  defp decode_ret(<<4::8, hash::binary-size(32), rest::binary>>), do: {:ok, {:hash, hash}, rest}

  defp decode_ret(<<5::8, rest::binary>>) do
    with {:ok, data, rest2} <- Codec.decode_prefix(:bytes, rest) do
      {:ok, {:data, data}, rest2}
    end
  end

  defp decode_ret(<<6::8, rest::binary>>) do
    with {:ok, list, rest2} <- Codec.decode_prefix({:list, :bytes}, rest) do
      {:ok, {:data_vec, list}, rest2}
    end
  end

  defp decode_ret(_), do: {:error, :invalid_instruction_ret}
end
