defmodule JamixirSDK.WorkPackage do
  @moduledoc """
  GP v0.8.1 Work Package builder & binary encoder for submitting Elixir service
  work items to a **Jamixir** network (via JIP-2 `submitWorkPackage` or Jamixir's
  JAMNP-S `jamixir builder submit` CLI over CE 129 / CE 133).

  Encodes GP v0.8.1 Appendix C formulas:
  - `(C.27)` `RefinementContext`
  - `(C.34)` `WorkItem`
  - `(C.35)` `WorkPackage`
  """

  alias JamixirSDK.{Bootstrap, Bytes, Codec, Crypto, RPC}

  defmodule Item do
    @moduledoc "A GP v0.8.1 WorkItem inside a WorkPackage."
    @type t :: %__MODULE__{}
    defstruct service: 0,
              code_hash: <<0::256>>,
              refine_gas_limit: 50_000_000,
              accumulate_gas_limit: 5_000_000,
              export_count: 0,
              payload: <<>>,
              import_segments: [],
              extrinsics: []
  end

  defmodule Context do
    @moduledoc "A GP v0.8.1 RefinementContext anchoring a WorkPackage to a recent block."
    @type t :: %__MODULE__{}
    defstruct anchor: <<0::256>>,
              anchor_timeslot: 0,
              state_root: <<0::256>>,
              beefy_root: <<0::256>>,
              lookup_anchor: <<0::256>>,
              timeslot: 0,
              lookup_anchor_state_root: <<0::256>>,
              prerequisites: []
  end

  defstruct service: 0,
            authorization_code_hash: <<0::256>>,
            context: nil,
            authorization_token: <<>>,
            parameterization_blob: <<>>,
            work_items: []

  @type t :: %__MODULE__{}

  @doc "Encodes a GP v0.8.1 `WorkPackage` into canonical binary bytes matching Jamixir's `WorkPackage.decode/1`."
  @spec encode(t()) :: binary()
  def encode(%__MODULE__{} = wp) do
    ctx_bin = encode_context(wp.context)
    items_bin = wp.work_items |> Enum.map(&encode_item/1) |> IO.iodata_to_binary()

    <<
      wp.service::little-unsigned-32,
      Bytes.to_hash32(wp.authorization_code_hash)::binary-size(32),
      ctx_bin::binary,
      Codec.encode_natural(byte_size(wp.authorization_token))::binary,
      wp.authorization_token::binary,
      Codec.encode_natural(byte_size(wp.parameterization_blob))::binary,
      wp.parameterization_blob::binary,
      Codec.encode_natural(length(wp.work_items))::binary,
      items_bin::binary
    >>
  end

  @doc "Computes the BLAKE2b-256 work-package hash `H(E(p))`."
  @spec hash(t()) :: <<_::256>>
  def hash(%__MODULE__{} = wp), do: wp |> encode() |> Crypto.blake2b_256()

  @doc "Encodes a GP v0.8.1 `RefinementContext` (Formula C.27)."
  @spec encode_context(Context.t()) :: binary()
  def encode_context(%Context{} = c) do
    prereqs =
      c.prerequisites
      |> Enum.map(&Bytes.to_hash32/1)
      |> Enum.sort()
      |> IO.iodata_to_binary()

    <<
      Bytes.to_hash32(c.anchor)::binary-size(32),
      c.anchor_timeslot::little-unsigned-32,
      Bytes.to_hash32(c.state_root)::binary-size(32),
      Bytes.to_hash32(c.beefy_root)::binary-size(32),
      Bytes.to_hash32(c.lookup_anchor)::binary-size(32),
      c.timeslot::little-unsigned-32,
      Bytes.to_hash32(c.lookup_anchor_state_root)::binary-size(32),
      Codec.encode_natural(length(c.prerequisites))::binary,
      prereqs::binary
    >>
  end

  @doc "Encodes a GP v0.8.1 `WorkItem` (Formula C.34)."
  @spec encode_item(Item.t()) :: binary()
  def encode_item(%Item{} = wi) do
    imports_bin =
      wi.import_segments
      |> Enum.map(fn
        {{:tagged, h}, idx} ->
          <<Bytes.to_hash32(h)::binary-size(32), idx + 0x8000::little-unsigned-16>>

        {h, idx} ->
          <<Bytes.to_hash32(h)::binary-size(32), idx::little-unsigned-16>>
      end)
      |> IO.iodata_to_binary()

    exts_bin =
      wi.extrinsics
      |> Enum.map(fn {h, len} ->
        <<Bytes.to_hash32(h)::binary-size(32), len::little-unsigned-32>>
      end)
      |> IO.iodata_to_binary()

    <<
      wi.service::little-unsigned-32,
      Bytes.to_hash32(wi.code_hash)::binary-size(32),
      wi.refine_gas_limit::little-unsigned-64,
      wi.accumulate_gas_limit::little-unsigned-64,
      wi.export_count::little-unsigned-16,
      Codec.encode_natural(byte_size(wi.payload))::binary,
      wi.payload::binary,
      Codec.encode_natural(length(wi.import_segments))::binary,
      imports_bin::binary,
      Codec.encode_natural(length(wi.extrinsics))::binary,
      exts_bin::binary
    >>
  end

  @doc """
  Builds a single-item GP v0.8.1 `WorkPackage` anchored on the live Jamixir node's
  `bestBlock`, `stateRoot`, and `beefyRoot`, and submits it via JIP-2 `submitWorkPackage`.

  ## Options
  - `:core` — core index (default `0`)
  - `:service_id` — target service ID (required)
  - `:code_hash` — 32-byte service code hash (if omitted, read from `serviceData`)
  - `:payload` — binary work item payload (required)
  - `:auth_code_hash` — 32-byte authorizer code hash (required)
  - `:auth_code_host` — service ID hosting the authorizer code (default `0`)
  - `:auth_token` — authorization token bytes (default `<<>>`)
  - `:auth_config` — parameterization blob bytes (default `<<>>`)
  - `:refine_gas` — refine gas limit (default `50_000_000`)
  - `:accumulate_gas` — accumulate gas limit (default `10_000_000`)
  """
  @spec build_and_submit_rpc(RPC.t(), keyword()) ::
          {:ok, %{wp_hash: <<_::256>>, wp: t()}} | {:error, term()}
  def build_and_submit_rpc(%RPC{} = client, opts) do
    core = Keyword.get(opts, :core, 0)
    service_id = Keyword.fetch!(opts, :service_id)
    payload = Keyword.fetch!(opts, :payload)
    auth_code_hash = Keyword.get(opts, :auth_code_hash, Bootstrap.null_authorizer_code_hash())

    with {:ok, %{header_hash: anchor, slot: slot}} <- RPC.best_block(client),
         {:ok, state_root} when is_binary(state_root) <- RPC.state_root(client, anchor),
         {:ok, beefy_root} <- RPC.beefy_root(client, anchor),
         {:ok, code_hash} <- resolve_code_hash(client, anchor, service_id, opts[:code_hash]) do
      {lookup_anchor, lookup_slot, lookup_state_root} =
        resolve_lookup_anchor(client, anchor, slot, state_root)

      wp = %__MODULE__{
        service: Keyword.get(opts, :auth_code_host, 0),
        authorization_code_hash: auth_code_hash,
        authorization_token: Keyword.get(opts, :auth_token, <<>>),
        parameterization_blob: Keyword.get(opts, :auth_config, <<>>),
        context: %Context{
          anchor: anchor,
          anchor_timeslot: slot,
          state_root: state_root,
          beefy_root: beefy_root || Bytes.zero_hash(),
          lookup_anchor: lookup_anchor,
          timeslot: lookup_slot,
          lookup_anchor_state_root: lookup_state_root,
          prerequisites: []
        },
        work_items: [
          %Item{
            service: service_id,
            code_hash: code_hash,
            refine_gas_limit: Keyword.get(opts, :refine_gas, 50_000_000),
            accumulate_gas_limit: Keyword.get(opts, :accumulate_gas, 5_000_000),
            payload: payload
          }
        ]
      }

      wp_blob = encode(wp)
      wp_hash = Crypto.blake2b_256(wp_blob)

      case RPC.submit_work_package(client, core, wp_blob, []) do
        {:ok, _} -> {:ok, %{wp_hash: wp_hash, wp: wp, slot: slot, blob: wp_blob}}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  @doc """
  Formats the exact `jamixir builder submit` CLI command for submitting a payload over
  JAMNP-S (CE 129 state fetch + CE 133 guarantor submission).
  """
  @spec jamixir_builder_command(keyword()) :: String.t()
  def jamixir_builder_command(opts) do
    rpc = Keyword.get(opts, :rpc, "http://127.0.0.1:19800/rpc")
    node = Keyword.get(opts, :node, "::1:40000")
    core = Keyword.get(opts, :core, 0)
    service = Keyword.fetch!(opts, :service_id)

    auth_hash =
      opts
      |> Keyword.get(:auth_code_hash, Bootstrap.null_authorizer_code_hash())
      |> Base.encode16(case: :lower)

    payload_hex = opts |> Keyword.get(:payload, <<>>) |> Base.encode16(case: :lower)
    auth_host = Keyword.get(opts, :auth_code_host, 0)

    "jamixir builder submit --rpc #{rpc} --node #{node} --core #{core} --service #{service} " <>
      "--auth-code-host #{auth_host} --auth-code-hash #{auth_hash} --payload #{payload_hex}"
  end

  defp resolve_lookup_anchor(client, fallback_anchor, fallback_slot, fallback_state_root) do
    with {:ok, %{header_hash: fin_hash, slot: fin_slot}} when is_binary(fin_hash) <-
           RPC.finalized_block(client),
         {:ok, fin_state_root} when is_binary(fin_state_root) <-
           RPC.state_root(client, fin_hash) do
      {fin_hash, fin_slot, fin_state_root}
    else
      _ -> {fallback_anchor, fallback_slot, fallback_state_root}
    end
  end

  defp resolve_code_hash(_client, _anchor, _sid, hash)
       when is_binary(hash) and byte_size(hash) == 32 do
    {:ok, hash}
  end

  # GP v0.8.1 Formula (D.2): ServiceAccount encoding begins with version byte `0x00`
  # followed immediately by the 32-byte `code_hash`.
  defp resolve_code_hash(client, anchor, service_id, _nil) do
    case RPC.service_data(client, anchor, service_id) do
      {:ok, <<0::8, code_hash::binary-size(32), _rest::binary>>} -> {:ok, code_hash}
      {:ok, <<code_hash::binary-size(32)>>} -> {:ok, code_hash}
      {:ok, nil} -> {:error, {:service_not_found, service_id}}
      {:error, _} = err -> err
    end
  end
end
