defmodule Mix.Tasks.Jam.Deploy do
  @shortdoc "Deploys a compiled .jam service blob directly over JIP-2 JSON-RPC (no jamt required)"

  @moduledoc """
  Deploys a `JamixirSDK` service directly to a running JAM node (**Jamixir**, **PolkaJam**,
  or any GP v0.8.1 JIP-2 node) in **100% pure Elixir** — no external `jamt` binary required.

  Accepts either a `.jam` file path or a module name (automatically building it first!).

  ## Usage

      mix jam.deploy JamXService
      mix jam.deploy JamXService --rpc http://127.0.0.1:19800/rpc --amount 1000000000
      mix jam.deploy priv/jam/jam_x_service.jam --core 0 --min-item-gas 100000
      mix jam.deploy priv/jam/jam_x_service.jam --no-wait --raw

  ## Options

  - `--rpc` — JIP-2 HTTP JSON-RPC endpoint (default `"http://127.0.0.1:19800/rpc"`)
  - `--core` — Core index to submit the Bootstrap WorkPackage to (default `0`)
  - `--bootstrap-service` — Bootstrap service ID (default `0`)
  - `--auth-code-host` — Service hosting the authorizer preimage (default `0`)
  - `--auth-code-hash` — Hex authorizer code hash (default: GP v0.8.1 NULL Authorizer)
  - `--amount` — Initial balance endowment transferred to the new service (default `0`)
  - `--memo` — Initial transfer memo string (default `""`)
  - `--min-item-gas` — Minimum accumulate gas per work item (default `10_000`)
  - `--min-memo-gas` — Minimum on-transfer gas per incoming transfer (default `10_000`)
  - `--deposit-offset` — Storage deposit offset balance (default `0`)
  - `--id` — Optional requested service ID `< 65536`
  - `--register` — Optional registry name in the Bootstrap service
  - `--no-wait` — Return immediately after submitting the `CreateService` WorkPackage
  - `--timeout` — Max seconds to wait for accumulation and preimage confirmation (default `90`)
  - `--raw` — Print only the created service ID to stdout (progress goes to stderr)
  """

  use Mix.Task

  alias JamixirSDK.{Bootstrap, Builder, Deployer, RPC}

  @impl Mix.Task
  def run(argv) do
    {opts, positional, invalid} =
      OptionParser.parse(argv,
        strict: [
          rpc: :string,
          core: :integer,
          bootstrap_service: :integer,
          auth_code_host: :integer,
          auth_code_hash: :string,
          amount: :integer,
          memo: :string,
          min_item_gas: :integer,
          min_memo_gas: :integer,
          deposit_offset: :integer,
          id: :integer,
          register: :string,
          wait: :boolean,
          timeout: :integer,
          raw: :boolean
        ]
      )

    if invalid != [] do
      Mix.raise("Unknown options: #{inspect(invalid)}")
    end

    target_arg =
      case positional do
        [t] -> t
        _ -> Mix.raise("Usage: mix jam.deploy <ModuleName | path/to/service.jam> [options]")
      end

    rpc_url = Keyword.get(opts, :rpc, "http://127.0.0.1:19800/rpc")
    raw? = Keyword.get(opts, :raw, false)
    target = resolve_target(target_arg)

    auth_hash =
      case Keyword.get(opts, :auth_code_hash) do
        nil ->
          Bootstrap.null_authorizer_code_hash()

        hex ->
          hex
          |> String.trim_leading("0x")
          |> Base.decode16!(case: :mixed)
      end

    progress = fn msg ->
      if raw?, do: IO.puts(:stderr, msg), else: Mix.shell().info("  -> #{msg}")
    end

    unless raw? do
      Mix.shell().info("Deploying #{target_arg} to #{rpc_url} (pure-Elixir JIP-2 deployer)...")
    end

    client = RPC.new(rpc_url)

    deploy_opts = [
      core: Keyword.get(opts, :core, 0),
      bootstrap_service: Keyword.get(opts, :bootstrap_service, 0),
      auth_code_host:
        Keyword.get(opts, :auth_code_host, Keyword.get(opts, :bootstrap_service, 0)),
      auth_code_hash: auth_hash,
      amount: Keyword.get(opts, :amount, 0),
      memo: Keyword.get(opts, :memo, <<>>),
      min_item_gas: Keyword.get(opts, :min_item_gas, 10_000),
      min_memo_gas: Keyword.get(opts, :min_memo_gas, 10_000),
      deposit_offset: Keyword.get(opts, :deposit_offset, 0),
      id: Keyword.get(opts, :id),
      register: Keyword.get(opts, :register),
      wait: Keyword.get(opts, :wait, true),
      timeout_ms: Keyword.get(opts, :timeout, 90) * 1_000,
      on_progress: progress
    ]

    case Deployer.deploy(client, target, deploy_opts) do
      {:ok, %{service_id: nil, wp_hash_hex: wp_hex, code_hash_hex: ch_hex}} ->
        if raw? do
          IO.puts("0x#{wp_hex}")
        else
          Mix.shell().info("\nSubmitted CreateService WorkPackage 0x#{wp_hex}")
          Mix.shell().info("Code hash: 0x#{ch_hex}")
        end

      {:ok, res} ->
        if raw? do
          IO.puts(res.service_id)
        else
          Mix.shell().info("\nDeployed successfully!")

          Mix.shell().info(
            "  Service ID: #{res.service_id} (0x#{Integer.to_string(res.service_id, 16)})"
          )

          Mix.shell().info("  Code Hash:  0x#{res.code_hash_hex}")
          Mix.shell().info("  WP Hash:    0x#{res.wp_hash_hex}")
          Mix.shell().info("  Size:       #{res.code_len} bytes")

          if res.preimage_slot do
            Mix.shell().info("  Preimage:   Confirmed available at slot #{res.preimage_slot}")
          end
        end

      {:error, reason} ->
        Mix.raise("Deploy failed: #{inspect(reason)}")
    end
  end

  defp resolve_target(path) do
    if String.ends_with?(path, ".jam") or File.exists?(path) do
      unless File.exists?(path), do: Mix.raise("JAM blob not found: #{path}")
      path
    else
      Mix.Task.run("compile")
      mod = Module.concat([path])

      unless Builder.jam_module?(mod) do
        Mix.raise("Module #{inspect(mod)} is not a JamixirSDK.Service or JamixirSDK.Authorizer.")
      end

      mod
    end
  end
end
