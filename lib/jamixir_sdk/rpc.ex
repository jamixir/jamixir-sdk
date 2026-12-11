defmodule JamixirSDK.RPC do
  @moduledoc """
  Zero-dependency JIP-2 JSON-RPC 2.0 client for interacting with live **Jamixir**
  (and PolkaJam) nodes directly from Elixir and Phoenix applications.

  Uses OTP `:httpc` and Elixir's built-in `:json` encoder/decoder.

  ## Example

      client = JamixirSDK.RPC.new("http://127.0.0.1:19800/rpc")
      {:ok, best} = JamixirSDK.RPC.best_block(client)
      {:ok, supply} = JamixirSDK.RPC.read_storage(client, JamixirSDK.Examples.JamXService, 1, :next_asset_id)
  """

  alias JamixirSDK.{Codec, Storage}
  alias JamixirSDK.Compiler.IR.StorageSpec

  defstruct url: "http://127.0.0.1:19800/rpc", timeout: 10_000

  @type t :: %__MODULE__{url: String.t(), timeout: pos_integer()}

  @doc "Creates a new JIP-2 JSON-RPC client pointing at `url`."
  @spec new(String.t(), keyword()) :: t()
  def new(url \\ "http://127.0.0.1:19800/rpc", opts \\ []) do
    %__MODULE__{
      url: url,
      timeout: Keyword.get(opts, :timeout, 10_000)
    }
  end

  @doc "Returns JAM chain parameters (`parameters`)."
  def parameters(%__MODULE__{} = client), do: call(client, "parameters", [])

  @doc "Returns sync state (`syncState`)."
  def sync_state(%__MODULE__{} = client), do: call(client, "syncState", [])

  @doc "Returns the node's current best block `%{header_hash: binary(), slot: integer()}`."
  def best_block(%__MODULE__{} = client) do
    with {:ok, %{"header_hash" => h64, "slot" => slot}} <- call(client, "bestBlock", []),
         {:ok, hash} <- Base.decode64(h64) do
      {:ok, %{header_hash: hash, header_hash_b64: h64, slot: slot}}
    end
  end

  @doc "Returns the node's finalized block `%{header_hash: binary(), slot: integer()}`."
  def finalized_block(%__MODULE__{} = client) do
    with {:ok, %{"header_hash" => h64, "slot" => slot}} <- call(client, "finalizedBlock", []),
         {:ok, hash} <- Base.decode64(h64) do
      {:ok, %{header_hash: hash, header_hash_b64: h64, slot: slot}}
    end
  end

  @doc "Returns the posterior state root (32 bytes) at `header_hash`."
  def state_root(%__MODULE__{} = client, header_hash) when is_binary(header_hash) do
    case call(client, "stateRoot", [Base.encode64(header_hash)]) do
      {:ok, nil} -> {:ok, nil}
      {:ok, root64} when is_binary(root64) -> Base.decode64(root64)
      err -> err
    end
  end

  @doc "Returns the BEEFY root (32 bytes) at `header_hash`."
  def beefy_root(%__MODULE__{} = client, header_hash) when is_binary(header_hash) do
    case call(client, "beefyRoot", [Base.encode64(header_hash)]) do
      {:ok, nil} -> {:ok, nil}
      {:ok, root64} when is_binary(root64) -> Base.decode64(root64)
      err -> err
    end
  end

  @doc "Lists active service IDs at `header_hash`."
  def list_services(%__MODULE__{} = client, header_hash) when is_binary(header_hash) do
    call(client, "listServices", [Base.encode64(header_hash)])
  end

  @doc "Fetches raw encoded ServiceAccount data (`serviceData`) at `header_hash`."
  def service_data(%__MODULE__{} = client, header_hash, service_id)
      when is_binary(header_hash) and is_integer(service_id) do
    case call(client, "serviceData", [Base.encode64(header_hash), service_id]) do
      {:ok, nil} -> {:ok, nil}
      {:ok, val64} when is_binary(val64) -> Base.decode64(val64)
      err -> err
    end
  end

  @doc "Fetches a raw storage value (`serviceValue`) from `service_id` at `header_hash`."
  def service_value(%__MODULE__{} = client, header_hash, service_id, key)
      when is_binary(header_hash) and is_integer(service_id) and is_binary(key) do
    case call(client, "serviceValue", [Base.encode64(header_hash), service_id, Base.encode64(key)]) do
      {:ok, nil} -> {:ok, nil}
      {:ok, val64} when is_binary(val64) -> Base.decode64(val64)
      err -> err
    end
  end

  @doc """
  Typed storage reader for any `JamixirSDK.Service` deployed on a live Jamixir node!

  Automatically resolves the storage prefix and decodes the on-chain bytes using
  the service's declared `storage` & `schema` definitions.
  """
  def read_storage(
        %__MODULE__{} = client,
        service_mod,
        service_id,
        entry_name,
        key \\ nil,
        opts \\ []
      )
      when is_atom(service_mod) and is_integer(service_id) and is_atom(entry_name) do
    storage = service_mod.__jam_storage__()
    registry = service_mod.__jam_registry__()
    %StorageSpec{} = spec = Map.fetch!(storage, entry_name)

    raw_key =
      case spec.kind do
        :singleton -> spec.prefix
        :table -> Storage.table_key(spec, key, registry)
      end

    with {:ok, header_hash} <- resolve_header_hash(client, opts[:header_hash]),
         {:ok, raw_val} <- service_value(client, header_hash, service_id, raw_key) do
      case raw_val do
        nil ->
          {:ok, if(spec.has_default, do: spec.default, else: nil)}

        bin ->
          Codec.decode(spec.value_type, bin, registry)
      end
    end
  end

  @doc "Fetches a preimage blob (`servicePreimage`) stored under `service_id` at `header_hash`."
  def service_preimage(%__MODULE__{} = client, header_hash, service_id, hash)
      when is_binary(header_hash) and is_integer(service_id) and is_binary(hash) do
    case call(client, "servicePreimage", [
           Base.encode64(header_hash),
           service_id,
           Base.encode64(hash)
         ]) do
      {:ok, nil} -> {:ok, nil}
      {:ok, val64} when is_binary(val64) -> Base.decode64(val64)
      err -> err
    end
  end

  @doc "Fetches preimage request status slots (`serviceRequest`) for `{hash, length}` at `header_hash`."
  def service_request(%__MODULE__{} = client, header_hash, service_id, hash, length)
      when is_binary(header_hash) and is_integer(service_id) and is_binary(hash) and
             is_integer(length) do
    call(client, "serviceRequest", [
      Base.encode64(header_hash),
      service_id,
      Base.encode64(hash),
      length
    ])
  end

  @doc "Submits a preimage blob (`submitPreimage`) for `service_id`."
  def submit_preimage(%__MODULE__{} = client, service_id, blob)
      when is_integer(service_id) and is_binary(blob) do
    call(client, "submitPreimage", [service_id, Base.encode64(blob)])
  end

  @doc "Submits an encoded GP v0.8.1 WorkPackage (`submitWorkPackage`) to `core`."
  def submit_work_package(%__MODULE__{} = client, core, wp_blob, extrinsics \\ [])
      when is_integer(core) and is_binary(wp_blob) and is_list(extrinsics) do
    encoded_exts = Enum.map(extrinsics, &Base.encode64/1)
    call(client, "submitWorkPackage", [core, Base.encode64(wp_blob), encoded_exts])
  end

  @doc "Queries work-package status (`workPackageStatus`)."
  def work_package_status(%__MODULE__{} = client, header_hash, wp_hash, anchor)
      when is_binary(header_hash) and is_binary(wp_hash) and is_binary(anchor) do
    call(client, "workPackageStatus", [
      Base.encode64(header_hash),
      Base.encode64(wp_hash),
      Base.encode64(anchor)
    ])
  end

  @doc "Executes a raw JSON-RPC 2.0 request against the Jamixir node."
  @spec call(t(), String.t(), list()) :: {:ok, term()} | {:error, term()}
  def call(%__MODULE__{url: url, timeout: timeout}, method, params) do
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, _} = Application.ensure_all_started(:ssl)

    payload =
      %{
        "jsonrpc" => "2.0",
        "id" => System.unique_integer([:positive]),
        "method" => method,
        "params" => params
      }
      |> :json.encode()
      |> IO.iodata_to_binary()

    request = {String.to_charlist(url), [], ~c"application/json", payload}

    case :httpc.request(:post, request, [timeout: timeout, connect_timeout: min(timeout, 3_000)],
           body_format: :binary
         ) do
      {:ok, {{_, 200, _}, _headers, body}} ->
        case :json.decode(body) do
          %{"result" => result} -> {:ok, normalize_json_null(result)}
          %{"error" => err} -> {:error, {:rpc_error, err}}
          other -> {:error, {:unexpected_rpc_response, other}}
        end

      {:ok, {{_, status, _}, _headers, body}} ->
        {:error, {:http_error, status, body}}

      {:error, reason} ->
        {:error, {:connection_error, reason}}
    end
  end

  defp normalize_json_null(:null), do: nil
  defp normalize_json_null(list) when is_list(list), do: Enum.map(list, &normalize_json_null/1)

  defp normalize_json_null(map) when is_map(map),
    do: Map.new(map, fn {k, v} -> {k, normalize_json_null(v)} end)

  defp normalize_json_null(other), do: other

  defp resolve_header_hash(_client, hash) when is_binary(hash), do: {:ok, hash}

  defp resolve_header_hash(client, nil) do
    with {:ok, %{header_hash: h}} <- best_block(client), do: {:ok, h}
  end
end
