defmodule JamixirSDK.Deployer do
  @moduledoc """
  Pure-Elixir service deployer for Polkadot JAM networks (Jamixir, PolkaJam, and any
  GP v0.8.1 JIP-2 compliant node) — **zero external `jamt` dependency**.

  Deploys any compiled `.jam` blob (or `JamixirSDK.Service` / `JamixirSDK.Authorizer` module)
  in 4 automated steps over JIP-2 JSON-RPC:

  1. Encodes a `Bootstrap.encode_create_service/1` payload containing the blob's BLAKE2b-256
     `code_hash`, byte length, gas thresholds, and optional endowment/memo/ID.
  2. Wraps it into a canonical GP v0.8.1 `WorkPackage` targeting the Bootstrap service
     (`service_id = 0` by default, authorized by the standard NULL Authorizer) and submits it
     via JIP-2 `submitWorkPackage`.
  3. Polls Bootstrap storage (`InstructionResults`) until accumulation succeeds and extracts
     the newly assigned on-chain `service_id`.
  4. Uploads the `.jam` code preimage to the newly created service via JIP-2 `submitPreimage`
     and optionally waits for preimage availability (`serviceRequest`).
  """

  alias JamixirSDK.{BlobInspector, Bootstrap, Builder, Crypto, RPC, WorkPackage}

  @default_poll_interval_ms 1_000
  @default_timeout_ms 90_000

  @doc """
  Deploys a `.jam` binary, `.jam` file path, or `JamixirSDK` module onto a live JAM node
  using only pure-Elixir JIP-2 JSON-RPC calls.

  ## Options
  - `:core` — core index to submit the deployment WorkPackage to (default `0`)
  - `:bootstrap_service` — Bootstrap service ID (default `0`)
  - `:auth_code_host` — service hosting the authorizer preimage (default `0`)
  - `:auth_code_hash` — 32-byte authorizer code hash (default `Bootstrap.null_authorizer_code_hash()`)
  - `:amount` / `:endowment` — initial balance transferred to the new service (default `0`)
  - `:memo` — transfer memo binary (default `<<>>`)
  - `:min_item_gas` — minimum accumulate gas per work item (default `10_000`)
  - `:min_memo_gas` — minimum on-transfer gas per incoming transfer (default `10_000`)
  - `:deposit_offset` — deposit offset (default `0`)
  - `:id` — optional specific service ID `< 65536` (default `nil`)
  - `:register` — optional registry name for the Bootstrap service (default `nil`)
  - `:refine_gas` — refine gas limit for the Bootstrap work item (default `50_000_000`)
  - `:accumulate_gas` — accumulate gas limit for the Bootstrap work item (default `50_000_000`)
  - `:wait` — wait for accumulation + submit preimage + wait for availability (default `true`)
  - `:wait_preimage` — wait for `serviceRequest` confirmation after `submitPreimage` (default `true`)
  - `:poll_interval_ms` — polling interval in milliseconds (default `1_000`)
  - `:timeout_ms` — max wait time in milliseconds (default `90_000`)
  - `:on_progress` — optional `fn msg -> ... end` callback for CLI/UI logging
  """
  @spec deploy(RPC.t(), binary() | module(), keyword()) :: {:ok, map()} | {:error, term()}
  def deploy(%RPC{} = client, target, opts \\ []) do
    progress = Keyword.get(opts, :on_progress, fn _ -> :ok end)
    bootstrap_id = Keyword.get(opts, :bootstrap_service, 0)
    core = Keyword.get(opts, :core, 0)
    auth_host = Keyword.get(opts, :auth_code_host, bootstrap_id)
    auth_hash = Keyword.get(opts, :auth_code_hash, Bootstrap.null_authorizer_code_hash())
    wait? = Keyword.get(opts, :wait, true)
    wait_preimage? = Keyword.get(opts, :wait_preimage, true)
    poll_ms = Keyword.get(opts, :poll_interval_ms, @default_poll_interval_ms)
    timeout_ms = Keyword.get(opts, :timeout_ms, @default_timeout_ms)

    with {:ok, blob, source_label} <- load_target_blob(target),
         {:ok, info} <- BlobInspector.inspect_bytes(blob) do
      code_hash = info.code_hash
      code_len = byte_size(blob)

      progress.("Loaded #{source_label} (#{code_len} bytes, code_hash: 0x#{info.code_hash_hex})")

      payload =
        Bootstrap.encode_create_service(
          code_hash: code_hash,
          code_len: code_len,
          min_item_gas: Keyword.get(opts, :min_item_gas, 10_000),
          min_memo_gas: Keyword.get(opts, :min_memo_gas, 10_000),
          endowment: Keyword.get(opts, :amount, Keyword.get(opts, :endowment, 0)),
          memo: Keyword.get(opts, :memo, <<>>),
          registration: Keyword.get(opts, :register),
          deposit_offset: Keyword.get(opts, :deposit_offset, 0),
          service_id: Keyword.get(opts, :id),
          salt: Keyword.get(opts, :salt)
        )

      progress.(
        "Submitting CreateService WorkPackage to Bootstrap service ##{bootstrap_id} on core #{core}..."
      )

      with {:ok, %{wp_hash: wp_hash, slot: submit_slot}} <-
             WorkPackage.build_and_submit_rpc(client,
               core: core,
               service_id: bootstrap_id,
               auth_code_host: auth_host,
               auth_code_hash: auth_hash,
               payload: payload,
               refine_gas: Keyword.get(opts, :refine_gas, 50_000_000),
               accumulate_gas: Keyword.get(opts, :accumulate_gas, 50_000_000)
             ) do
        wp_hash_hex = Base.encode16(wp_hash, case: :lower)
        progress.("WorkPackage 0x#{wp_hash_hex} submitted at slot #{submit_slot}.")

        if wait? do
          progress.("Waiting for Bootstrap service ##{bootstrap_id} accumulation...")

          with {:ok, new_service_id} <-
                 await_created_service_id(client, bootstrap_id, wp_hash, poll_ms, timeout_ms) do
            progress.(
              "Service ##{new_service_id} (0x#{Integer.to_string(new_service_id, 16)}) created on-chain!"
            )

            progress.("Uploading .jam code preimage (#{code_len} bytes) via submitPreimage...")

            with {:ok, _} <- RPC.submit_preimage(client, new_service_id, blob) do
              preimage_slot =
                if wait_preimage? do
                  progress.("Waiting for preimage confirmation on service ##{new_service_id}...")

                  case await_preimage_available(
                         client,
                         new_service_id,
                         code_hash,
                         code_len,
                         poll_ms,
                         timeout_ms
                       ) do
                    {:ok, slot} -> slot
                    {:error, _} -> nil
                  end
                else
                  nil
                end

              {:ok,
               %{
                 service_id: new_service_id,
                 code_hash: code_hash,
                 code_hash_hex: info.code_hash_hex,
                 code_len: code_len,
                 wp_hash: wp_hash,
                 wp_hash_hex: wp_hash_hex,
                 submit_slot: submit_slot,
                 preimage_slot: preimage_slot,
                 preimage_submitted: true
               }}
            end
          end
        else
          {:ok,
           %{
             service_id: nil,
             code_hash: code_hash,
             code_hash_hex: info.code_hash_hex,
             code_len: code_len,
             wp_hash: wp_hash,
             wp_hash_hex: wp_hash_hex,
             submit_slot: submit_slot,
             preimage_slot: nil,
             preimage_submitted: false
           }}
        end
      end
    end
  end

  @doc """
  Submits a single WorkItem payload to an already-deployed service over JIP-2 JSON-RPC
  (replaces `jamt item`).
  """
  @spec submit_item(RPC.t(), non_neg_integer(), binary(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def submit_item(%RPC{} = client, service_id, payload, opts \\ [])
      when is_integer(service_id) and is_binary(payload) do
    WorkPackage.build_and_submit_rpc(client,
      core: Keyword.get(opts, :core, 0),
      service_id: service_id,
      code_hash: Keyword.get(opts, :code_hash),
      auth_code_host: Keyword.get(opts, :auth_code_host, 0),
      auth_code_hash: Keyword.get(opts, :auth_code_hash, Bootstrap.null_authorizer_code_hash()),
      auth_token: Keyword.get(opts, :auth_token, <<>>),
      auth_config: Keyword.get(opts, :auth_config, <<>>),
      payload: payload,
      refine_gas: Keyword.get(opts, :refine_gas, 50_000_000),
      accumulate_gas: Keyword.get(opts, :accumulate_gas, 10_000_000)
    )
  end

  @doc """
  Transfers balance from the Bootstrap service to `destination_service_id` over JIP-2 JSON-RPC
  (replaces `jamt transfer`).
  """
  @spec transfer(RPC.t(), non_neg_integer(), non_neg_integer(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def transfer(%RPC{} = client, destination_service_id, amount, opts \\ [])
      when is_integer(destination_service_id) and is_integer(amount) and amount >= 0 do
    bootstrap_id = Keyword.get(opts, :bootstrap_service, 0)

    payload =
      Bootstrap.encode_transfer(
        destination: destination_service_id,
        amount: amount,
        gas_limit: Keyword.get(opts, :gas_limit, 10_000),
        memo: Keyword.get(opts, :memo, <<>>),
        salt: Keyword.get(opts, :salt)
      )

    WorkPackage.build_and_submit_rpc(client,
      core: Keyword.get(opts, :core, 0),
      service_id: bootstrap_id,
      auth_code_host: Keyword.get(opts, :auth_code_host, bootstrap_id),
      auth_code_hash: Keyword.get(opts, :auth_code_hash, Bootstrap.null_authorizer_code_hash()),
      payload: payload,
      refine_gas: Keyword.get(opts, :refine_gas, 50_000_000),
      accumulate_gas: Keyword.get(opts, :accumulate_gas, 50_000_000)
    )
  end

  # --- Polling Helpers ---

  defp await_created_service_id(client, bootstrap_id, wp_hash, poll_ms, timeout_ms) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    key = Bootstrap.instruction_results_key(wp_hash, 0)
    poll_instruction_result(client, bootstrap_id, key, poll_ms, deadline)
  end

  defp poll_instruction_result(client, bootstrap_id, key, poll_ms, deadline) do
    with {:ok, %{header_hash: hh}} <- RPC.best_block(client),
         {:ok, raw} <- RPC.service_value(client, hh, bootstrap_id, key) do
      case raw do
        nil ->
          if System.monotonic_time(:millisecond) >= deadline do
            {:error, :timeout_waiting_for_accumulation}
          else
            Process.sleep(poll_ms)
            poll_instruction_result(client, bootstrap_id, key, poll_ms, deadline)
          end

        bytes when is_binary(bytes) ->
          case Bootstrap.decode_instruction_results(bytes) do
            {:ok, [{:ok, {:service_id, id}} | _]} -> {:ok, id}
            {:ok, [{:error, reason} | _]} -> {:error, {:bootstrap_error, reason}}
            {:ok, other} -> {:error, {:unexpected_bootstrap_result, other}}
            {:error, _} = err -> err
          end
      end
    end
  end

  defp await_preimage_available(client, service_id, code_hash, code_len, poll_ms, deadline) do
    with {:ok, %{header_hash: hh}} <- RPC.best_block(client),
         {:ok, slots} <- RPC.service_request(client, hh, service_id, code_hash, code_len) do
      case slots do
        [provided_slot | _] when is_integer(provided_slot) ->
          {:ok, provided_slot}

        _ ->
          if System.monotonic_time(:millisecond) >= deadline do
            {:error, :timeout_waiting_for_preimage}
          else
            Process.sleep(poll_ms)
            await_preimage_available(client, service_id, code_hash, code_len, poll_ms, deadline)
          end
      end
    end
  end

  defp load_target_blob(mod) when is_atom(mod) do
    if Builder.jam_module?(mod) do
      case Builder.build(mod) do
        {:ok, res} ->
          {:ok, File.read!(res.jam_path), Path.relative_to_cwd(res.jam_path)}

        {:error, reason} ->
          {:error, {:build_failed, reason}}
      end
    else
      {:error, {:not_a_jam_module, mod}}
    end
  end

  defp load_target_blob(path_or_bytes) when is_binary(path_or_bytes) do
    if String.valid?(path_or_bytes) and File.exists?(path_or_bytes) do
      {:ok, File.read!(path_or_bytes), path_or_bytes}
    else
      if byte_size(path_or_bytes) > 16 and not String.ends_with?(path_or_bytes, ".jam") do
        {:ok, path_or_bytes,
         "in-memory blob (#{Crypto.blake2b_256(path_or_bytes) |> Base.encode16(case: :lower) |> String.slice(0, 10)})"}
      else
        {:error, {:blob_not_found, path_or_bytes}}
      end
    end
  end
end
