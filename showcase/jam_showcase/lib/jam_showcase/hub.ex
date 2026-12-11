defmodule JamShowcase.Hub do
  @moduledoc """
  Real-time coordinator for the Elixir Services Live Showcase.

  Connects to any JIP-2 JSON-RPC endpoint (PolkaJam, Jamixir, or Parity's Public JAM Toaster),
  auto-discovers deployed JamixirSDK example services by matching on-chain code hashes,
  reads live on-chain state from the State Trie, submits real transactions, and monitors
  Parity's 10-core Public JAM Toaster validator health in parallel.
  """

  use GenServer

  alias JamixirSDK.{Codec, Crypto, Deployer, RPC}

  alias JamixirSDK.Examples.{
    AmmPoolService,
    CounterService,
    DaoGovernanceService,
    EscrowService,
    HashChainService,
    JamXService,
    TokenService
  }

  @topic "jam_showcase:updates"
  @poll_ms 2_500

  @service_catalog [
    %{
      key: :counter,
      name: "Counter",
      subtitle: "Stateful Counter & Transfers",
      module: CounterService,
      blob: "counter_service.jam",
      endowment: 1_000_000_000
    },
    %{
      key: :hash_chain,
      name: "Verifiable Hash",
      subtitle: "1,000x BLAKE2b Compute",
      module: HashChainService,
      blob: "hash_chain_service.jam",
      endowment: 1_000_000_000
    },
    %{
      key: :token,
      name: "Token Ledger",
      subtitle: "Fungible Accounts & Supply",
      module: TokenService,
      blob: "token_service.jam",
      endowment: 1_000_000_000
    },
    %{
      key: :amm,
      name: "Swap Pool (AMM)",
      subtitle: "Constant-Product x*y=k DEX",
      module: AmmPoolService,
      blob: "amm_pool_service.jam",
      endowment: 1_000_000_000
    },
    %{
      key: :dao,
      name: "DAO Treasury",
      subtitle: "Weighted Governance & Grants",
      module: DaoGovernanceService,
      blob: "dao_governance_service.jam",
      endowment: 5_000_000_000
    },
    %{
      key: :escrow,
      name: "Signed Escrow",
      subtitle: "Ed25519 Arbiter Payouts",
      module: EscrowService,
      blob: "escrow_service.jam",
      endowment: 5_000_000_000
    },
    %{
      key: :jamx,
      name: "JamX Exchange",
      subtitle: "Signed Assets & Batch Auctions",
      module: JamXService,
      blob: "jam_x_service.jam",
      endowment: 5_000_000_000
    }
  ]

  # --- Public API ---

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  def subscribe do
    Phoenix.PubSub.subscribe(JamShowcase.PubSub, @topic)
  end

  def catalog, do: @service_catalog

  def snapshot do
    GenServer.call(__MODULE__, :snapshot, 10_000)
  end

  def set_rpc_url(url) when is_binary(url) do
    GenServer.call(__MODULE__, {:set_rpc_url, String.trim(url)}, 10_000)
  end

  def set_toaster_url(url) when is_binary(url) do
    GenServer.call(__MODULE__, {:set_toaster_url, String.trim(url)}, 10_000)
  end

  def refresh_now do
    GenServer.cast(__MODULE__, :poll_now)
  end

  def deploy_all_services do
    GenServer.call(__MODULE__, :deploy_all_services, 10_000)
  end

  def submit_counter(action, amount \\ 0) do
    GenServer.call(__MODULE__, {:submit_counter, action, amount}, 10_000)
  end

  def submit_hash_chain(message) when is_binary(message) do
    GenServer.call(__MODULE__, {:submit_hash_chain, message}, 10_000)
  end

  def submit_token(action, params) do
    GenServer.call(__MODULE__, {:submit_token, action, params}, 10_000)
  end

  def submit_amm(action, params) do
    GenServer.call(__MODULE__, {:submit_amm, action, params}, 10_000)
  end

  def submit_dao(action, params) do
    GenServer.call(__MODULE__, {:submit_dao, action, params}, 10_000)
  end

  def submit_escrow(action, params) do
    GenServer.call(__MODULE__, {:submit_escrow, action, params}, 10_000)
  end

  def submit_jamx(action, params) do
    GenServer.call(__MODULE__, {:submit_jamx, action, params}, 10_000)
  end

  # Deterministic demo accounts for frictionless testing
  def demo_keys do
    alice_id = Crypto.blake2b_256("demo:alice")
    bob_id = Crypto.blake2b_256("demo:bob")
    {arb_pub, arb_priv} = :crypto.generate_key(:eddsa, :ed25519, Crypto.blake2b_256("demo:arbiter"))

    {admin_pub, admin_priv} =
      :crypto.generate_key(:eddsa, :ed25519, Crypto.blake2b_256("demo:jamx_admin"))

    {alice_ed_pub, alice_ed_priv} =
      :crypto.generate_key(:eddsa, :ed25519, Crypto.blake2b_256("demo:jamx_alice"))

    {bob_ed_pub, bob_ed_priv} =
      :crypto.generate_key(:eddsa, :ed25519, Crypto.blake2b_256("demo:jamx_bob"))

    %{
      alice: alice_id,
      bob: bob_id,
      arbiter_pub: arb_pub,
      arbiter_priv: arb_priv,
      jamx_admin_pub: admin_pub,
      jamx_admin_priv: admin_priv,
      jamx_alice_pub: alice_ed_pub,
      jamx_alice_priv: alice_ed_priv,
      jamx_bob_pub: bob_ed_pub,
      jamx_bob_priv: bob_ed_priv
    }
  end

  # --- GenServer Callbacks ---

  @impl true
  def init(_opts) do
    rpc_url = Application.get_env(:jam_showcase, :rpc_url, "http://127.0.0.1:19800/rpc")

    toaster_url =
      Application.get_env(:jam_showcase, :toaster_rpc_url, "http://127.0.0.1:19856/rpc")

    poll_enabled? = Application.get_env(:jam_showcase, :poll_enabled, true)

    known_hashes = load_known_code_hashes()

    state = %{
      rpc_url: rpc_url,
      toaster_rpc_url: toaster_url,
      known_hashes: known_hashes,
      network: empty_network(),
      toaster: empty_toaster(),
      services: %{},
      state_data: empty_service_state(),
      tracked_messages: ["hello jam"],
      activities: [],
      deploying: false,
      deploy_log: [],
      next_core: 0
    }

    if poll_enabled? do
      send(self(), :poll)
    end

    {:ok, state}
  end

  @impl true
  def handle_call(:snapshot, _from, state) do
    {:reply, public_snapshot(state), state}
  end

  def handle_call({:set_rpc_url, url}, _from, state) do
    new_state = %{
      state
      | rpc_url: url,
        services: %{},
        state_data: empty_service_state(),
        network: empty_network()
    }

    send(self(), :poll)
    broadcast(new_state)
    {:reply, :ok, new_state}
  end

  def handle_call({:set_toaster_url, url}, _from, state) do
    new_state = %{state | toaster_rpc_url: url, toaster: empty_toaster()}
    send(self(), :poll)
    broadcast(new_state)
    {:reply, :ok, new_state}
  end

  def handle_call(:deploy_all_services, _from, %{deploying: true} = state) do
    {:reply, {:error, "Deployment already in progress"}, state}
  end

  def handle_call(:deploy_all_services, _from, state) do
    rpc_url = state.rpc_url
    core_count = max(state.network.core_count || 2, 1)
    hub_pid = self()

    new_state = %{
      state
      | deploying: true,
        deploy_log: ["Starting pure-Elixir deployment to #{rpc_url}..."]
    }

    broadcast(new_state)

    Task.start(fn ->
      run_deploy_all(hub_pid, rpc_url, core_count)
    end)

    {:reply, :ok, new_state}
  end

  def handle_call({:submit_counter, action, amount}, _from, state) do
    with {:ok, sid} <- require_service(state, :counter) do
      op =
        case action do
          :increment -> {:increment, amount}
          :decrement -> {:decrement, amount}
          :set -> {:set, amount}
          :reset -> :reset
        end

      label =
        case op do
          {:increment, n} -> "Counter: Increment +#{n}"
          {:decrement, n} -> "Counter: Decrement -#{n}"
          {:set, n} -> "Counter: Set to #{n}"
          :reset -> "Counter: Reset to 0"
        end

      payload = CounterService.encode(:action, op)
      {reply, new_state} = enqueue_work_item(state, :counter, sid, label, payload)
      {:reply, reply, new_state}
    else
      err -> {:reply, err, state}
    end
  end

  def handle_call({:submit_hash_chain, message}, _from, state) do
    with {:ok, sid} <- require_service(state, :hash_chain) do
      msg = String.trim(message)

      if msg == "" do
        {:reply, {:error, "Please enter a non-empty message"}, state}
      else
        tracked = Enum.uniq([msg | state.tracked_messages]) |> Enum.take(12)
        state1 = %{state | tracked_messages: tracked}
        label = "Verifiable Hash: 1,000x BLAKE2b(\"#{String.slice(msg, 0, 24)}\")"
        {reply, new_state} = enqueue_work_item(state1, :hash_chain, sid, label, msg)
        {:reply, reply, new_state}
      end
    else
      err -> {:reply, err, state}
    end
  end

  def handle_call({:submit_token, action, params}, _from, state) do
    with {:ok, sid} <- require_service(state, :token) do
      keys = demo_keys()
      addr = fn name -> if name == "bob", do: keys.bob, else: keys.alice end

      {op, label} =
        case action do
          :mint ->
            to = params["to"] || "alice"
            amt = parse_pos_int(params["amount"], 1_000)
            {{:mint, %{to: addr.(to), amount: amt}}, "Token: Mint #{amt} to #{String.capitalize(to)}"}

          :transfer ->
            from = params["from"] || "alice"
            to = if from == "alice", do: "bob", else: "alice"
            amt = parse_pos_int(params["amount"], 500)

            {{:transfer, %{from: addr.(from), to: addr.(to), amount: amt}},
             "Token: Transfer #{amt} #{String.capitalize(from)} -> #{String.capitalize(to)}"}

          :burn ->
            from = params["from"] || "alice"
            amt = parse_pos_int(params["amount"], 250)
            {{:burn, %{from: addr.(from), amount: amt}}, "Token: Burn #{amt} from #{String.capitalize(from)}"}

          :freeze ->
            target = params["target"] || "bob"
            {{:freeze, %{target: addr.(target)}}, "Token: Freeze #{String.capitalize(target)}"}

          :unfreeze ->
            target = params["target"] || "bob"
            {{:unfreeze, %{target: addr.(target)}}, "Token: Unfreeze #{String.capitalize(target)}"}
        end

      payload = TokenService.encode(:action, op)
      {reply, new_state} = enqueue_work_item(state, :token, sid, label, payload)
      {:reply, reply, new_state}
    else
      err -> {:reply, err, state}
    end
  end

  def handle_call({:submit_amm, action, params}, _from, state) do
    with {:ok, sid} <- require_service(state, :amm) do
      keys = demo_keys()
      who = if params["actor"] == "bob", do: keys.bob, else: keys.alice

      {op, label} =
        case action do
          :add_liquidity ->
            a = parse_pos_int(params["amount_a"], 10_000)
            b = parse_pos_int(params["amount_b"], 20_000)
            {{:add_liquidity, %{provider: who, amount_a: a, amount_b: b}}, "AMM: Add Liquidity #{a} A + #{b} B"}

          :swap_a_for_b ->
            amt = parse_pos_int(params["amount_in"], 5_000)
            {{:swap_a_for_b, %{trader: who, amount_in: amt, min_out: 1}}, "AMM: Swap #{amt} Token A -> Token B"}

          :swap_b_for_a ->
            amt = parse_pos_int(params["amount_in"], 5_000)
            {{:swap_b_for_a, %{trader: who, amount_in: amt, min_out: 1}}, "AMM: Swap #{amt} Token B -> Token A"}
        end

      payload = AmmPoolService.encode(:action, op)
      {reply, new_state} = enqueue_work_item(state, :amm, sid, label, payload)
      {:reply, reply, new_state}
    else
      err -> {:reply, err, state}
    end
  end

  def handle_call({:submit_dao, action, params}, _from, state) do
    with {:ok, sid} <- require_service(state, :dao) do
      keys = demo_keys()
      member = fn name -> if name == "bob", do: keys.bob, else: keys.alice end

      {op, label} =
        case action do
          :grant ->
            who = params["member"] || "bob"
            weight = parse_pos_int(params["weight"], 120)

            {{:grant_voting_power, %{member: member.(who), weight: weight}},
             "DAO: Grant #{weight} votes to #{String.capitalize(who)}"}

          :propose ->
            who = params["proposer"] || "alice"
            amount = parse_pos_int(params["amount"], 100_000)
            memo = String.slice(String.trim(params["memo"] || "Ecosystem Grant"), 0, 64)
            recipient = Map.get(state.services, :counter, %{service_id: 0}).service_id

            {{:propose,
              %{proposer: member.(who), recipient_service: recipient, amount: amount, memo: memo}},
             "DAO: Propose \"#{memo}\" (#{amount})"}

          :vote ->
            pid = parse_pos_int(params["proposal_id"], 1)
            who = params["voter"] || "alice"
            support = params["support"] in [true, "true", "yes"]

            {{:vote, %{proposal_id: pid, voter: member.(who), support: support}},
             "DAO: #{String.capitalize(who)} voted #{if support, do: "YES", else: "NO"} on Proposal ##{pid}"}

          :execute ->
            pid = parse_pos_int(params["proposal_id"], 1)
            {{:execute, %{proposal_id: pid}}, "DAO: Execute Proposal ##{pid}"}
        end

      payload = DaoGovernanceService.encode(:action, op)
      {reply, new_state} = enqueue_work_item(state, :dao, sid, label, payload)
      {:reply, reply, new_state}
    else
      err -> {:reply, err, state}
    end
  end

  def handle_call({:submit_escrow, action, params}, _from, state) do
    with {:ok, sid} <- require_service(state, :escrow) do
      keys = demo_keys()
      buyer_sid = Map.get(state.services, :counter, %{service_id: 0}).service_id
      seller_sid = Map.get(state.services, :token, %{service_id: 0}).service_id
      slot = state.network.slot || 1

      {cmd, label} =
        case action do
          :create ->
            amount = parse_pos_int(params["amount"], 250_000)

            {{:create,
              %{
                buyer_service: buyer_sid,
                seller_service: seller_sid,
                arbiter_pubkey: keys.arbiter_pub,
                amount: amount,
                deadline_slot: slot + 500
              }}, "Escrow: Create milestone escrow (#{amount})"}

          :resolve ->
            eid = parse_pos_int(params["escrow_id"], 1)
            release? = params["release_to_seller"] in [true, "true"]
            msg = EscrowService.resolve_message(sid, eid, release?)
            sig = :crypto.sign(:eddsa, :none, msg, [keys.arbiter_priv, :ed25519])

            {{:resolve,
              %{
                escrow_id: eid,
                release_to_seller: release?,
                arbiter_pubkey: keys.arbiter_pub,
                sig: sig
              }},
             "Escrow ##{eid}: Ed25519 Signed #{if release?, do: "Release to Seller", else: "Refund to Buyer"}"}
        end

      payload = EscrowService.encode(:command, cmd)
      {reply, new_state} = enqueue_work_item(state, :escrow, sid, label, payload)
      {:reply, reply, new_state}
    else
      err -> {:reply, err, state}
    end
  end

  def handle_call({:submit_jamx, action, params}, _from, state) do
    with {:ok, sid} <- require_service(state, :jamx) do
      keys = demo_keys()
      jamx_data = state.state_data.jamx

      {actor_pub, actor_priv, nonce, op, label} =
        case action do
          :create_token ->
            symbol =
              params["symbol"]
              |> to_string()
              |> String.trim()
              |> String.upcase()
              |> String.slice(0, 8)

            symbol = if symbol == "", do: "USD", else: symbol
            cap = parse_pos_int(params["cap"], 50_000_000)
            op = {:create_token, %{symbol: symbol, attestor: keys.jamx_admin_pub, initial_cap: cap}}

            {keys.jamx_admin_pub, keys.jamx_admin_priv, jamx_data.admin_nonce, op,
             "JamX: Create signed token #{symbol} (cap #{cap})"}

          :accept_asset ->
            asset_id = parse_pos_int(params["asset_id"], 1)
            who = params["account"] || "alice"

            {pub, priv, n} =
              case who do
                "bob" -> {keys.jamx_bob_pub, keys.jamx_bob_priv, jamx_data.bob_nonce}
                "admin" -> {keys.jamx_admin_pub, keys.jamx_admin_priv, jamx_data.admin_nonce}
                _ -> {keys.jamx_alice_pub, keys.jamx_alice_priv, jamx_data.alice_nonce}
              end

            op = {:accept_asset, %{asset_id: asset_id}}
            {pub, priv, n, op, "JamX: #{String.capitalize(who)} opt-in to Asset ##{asset_id}"}

          :mint ->
            asset_id = parse_pos_int(params["asset_id"], 1)
            to_who = params["to"] || "admin"
            amt = parse_pos_int(params["amount"], 10_000)

            to_pub =
              case to_who do
                "bob" -> keys.jamx_bob_pub
                "alice" -> keys.jamx_alice_pub
                _ -> keys.jamx_admin_pub
              end

            op = {:mint, %{asset_id: asset_id, to: to_pub, amount: amt}}

            {keys.jamx_admin_pub, keys.jamx_admin_priv, jamx_data.admin_nonce, op,
             "JamX: Mint #{amt} of Asset ##{asset_id} to #{String.capitalize(to_who)}"}
        end

      msg = JamXService.op_signing_message(sid, actor_pub, nonce, op)
      sig = :crypto.sign(:eddsa, :none, msg, [actor_priv, :ed25519])

      payload =
        JamXService.encode(
          :payload,
          {:signed_op, %{account: actor_pub, signer: actor_pub, nonce: nonce, sig: sig, op: op}}
        )

      {reply, new_state} = enqueue_work_item(state, :jamx, sid, label, payload)
      {:reply, reply, new_state}
    else
      err -> {:reply, err, state}
    end
  end

  @impl true
  def handle_cast(:poll_now, state) do
    send(self(), :poll)
    {:noreply, state}
  end

  @impl true
  def handle_info(:poll, state) do
    {network, services, state_data} =
      poll_active_network(state.rpc_url, state.known_hashes, state.tracked_messages)

    toaster = poll_toaster(state.toaster_rpc_url)

    # Mark pending activities as confirmed once the chain advances 2+ slots after submission
    activities =
      Enum.map(state.activities, fn act ->
        cond do
          act.status == :submitted and is_integer(network.slot) and is_integer(act.submit_slot) and
              network.slot >= act.submit_slot + 2 ->
            %{act | status: :confirmed, confirmed_slot: network.slot}

          true ->
            act
        end
      end)

    new_state = %{
      state
      | network: network,
        services: services,
        state_data: state_data,
        toaster: toaster,
        activities: activities
    }

    broadcast(new_state)

    if Application.get_env(:jam_showcase, :poll_enabled, true) do
      Process.send_after(self(), :poll, @poll_ms)
    end

    {:noreply, new_state}
  end

  def handle_info({:activity_update, id, attrs}, state) do
    activities =
      Enum.map(state.activities, fn act ->
        if act.id == id, do: Map.merge(act, attrs), else: act
      end)

    new_state = %{state | activities: activities}
    broadcast(new_state)
    {:noreply, new_state}
  end

  def handle_info({:deploy_log, line}, state) do
    new_state = %{state | deploy_log: Enum.take([line | state.deploy_log], 30)}
    broadcast(new_state)
    {:noreply, new_state}
  end

  def handle_info(:deploy_finished, state) do
    new_state = %{state | deploying: false}
    send(self(), :poll)
    broadcast(new_state)
    {:noreply, new_state}
  end

  # --- Transaction Enqueue ---

  defp enqueue_work_item(state, service_key, sid, label, payload) do
    core_count = max(state.network.core_count || 2, 1)
    core = rem(state.next_core, core_count)
    act_id = System.unique_integer([:positive])

    activity = %{
      id: act_id,
      service_key: service_key,
      service_id: sid,
      label: label,
      status: :submitting,
      core: core,
      wp_hash: nil,
      submit_slot: nil,
      confirmed_slot: nil,
      error: nil,
      at: Calendar.strftime(DateTime.utc_now(), "%H:%M:%S")
    }

    new_state = %{
      state
      | next_core: state.next_core + 1,
        activities: Enum.take([activity | state.activities], 20)
    }

    rpc_url = state.rpc_url
    hub_pid = self()

    Task.start(fn ->
      client = RPC.new(rpc_url, timeout: 10_000)

      result =
        Enum.reduce_while(1..4, nil, fn attempt, _ ->
          try_core = rem(core + attempt - 1, core_count)

          case Deployer.submit_item(client, sid, payload,
                 core: try_core,
                 refine_gas: 50_000_000,
                 accumulate_gas: 5_000_000
               ) do
            {:ok, sub} ->
              {:halt, {:ok, sub, try_core}}

            {:error, reason} ->
              if attempt < 4, do: Process.sleep(2_000)
              {:cont, {:error, reason}}
          end
        end)

      case result do
        {:ok, sub, used_core} ->
          send(
            hub_pid,
            {:activity_update, act_id,
             %{
               status: :submitted,
               core: used_core,
               wp_hash: Base.encode16(sub.wp_hash, case: :lower),
               submit_slot: sub.slot
             }}
          )

        {:error, reason} ->
          send(
            hub_pid,
            {:activity_update, act_id, %{status: :failed, error: format_error(reason)}}
          )
      end
    end)

    broadcast(new_state)
    {:ok, new_state}
  end

  # --- Pure-Elixir Deploy All 7 Services ---

  defp run_deploy_all(hub_pid, rpc_url, core_count) do
    client = RPC.new(rpc_url, timeout: 15_000)

    Enum.each(Enum.with_index(@service_catalog), fn {spec, idx} ->
      blob_path = find_blob_path(spec.blob)
      core = rem(idx, max(core_count, 1))

      if blob_path do
        send(hub_pid, {:deploy_log, "Deploying #{spec.name} (#{Path.basename(blob_path)}) on core #{core}..."})

        case Deployer.deploy(client, blob_path,
               core: core,
               amount: spec.endowment,
               min_item_gas: 500_000,
               min_memo_gas: 100_000,
               timeout_ms: 90_000,
               on_progress: fn msg -> send(hub_pid, {:deploy_log, "[#{spec.name}] #{msg}"}) end
             ) do
          {:ok, res} ->
            send(hub_pid, {:deploy_log, "OK #{spec.name} deployed as Service ##{res.service_id}"})

          {:error, reason} ->
            send(hub_pid, {:deploy_log, "FAILED #{spec.name}: #{format_error(reason)}"})
        end
      else
        send(hub_pid, {:deploy_log, "Missing compiled blob #{spec.blob}; run `mix jam.build --gp 0.8.0` first."})
      end
    end)

    send(hub_pid, :deploy_finished)
  end

  # --- Polling Active Network & All 7 Services ---

  defp poll_active_network(rpc_url, known_hashes, tracked_messages) do
    client = RPC.new(rpc_url, timeout: 4_000)

    with {:ok, best} <- RPC.best_block(client) do
      fin =
        case RPC.finalized_block(client) do
          {:ok, f} -> f
          _ -> best
        end

      params =
        case RPC.parameters(client) do
          {:ok, %{"V1" => v1}} -> v1
          {:ok, map} when is_map(map) -> map
          _ -> %{}
        end

      all_sids =
        case RPC.list_services(client, best.header_hash) do
          {:ok, ids} when is_list(ids) -> ids
          _ -> []
        end

      services = discover_services(client, best.header_hash, all_sids, known_hashes)
      state_data = read_all_service_states(client, best.header_hash, services, tracked_messages)

      network = %{
        connected: true,
        slot: best.slot,
        finalized_slot: fin.slot,
        header_hash: Base.encode16(best.header_hash, case: :lower),
        core_count: params["core_count"] || 2,
        validator_count: params["val_count"] || 6,
        total_services: length(all_sids),
        error: nil
      }

      {network, services, state_data}
    else
      {:error, reason} ->
        {%{empty_network() | error: format_error(reason)}, %{}, empty_service_state()}
    end
  end

  defp discover_services(client, header_hash, sids, known_hashes) do
    sids
    |> Enum.reduce(%{}, fn sid, acc ->
      case RPC.service_data(client, header_hash, sid) do
        {:ok, <<0::8, code_hash::binary-size(32), balance::little-unsigned-64, _::binary>>} ->
          hex = Base.encode16(code_hash, case: :lower)

          case Map.get(known_hashes, hex) do
            nil ->
              acc

            %{key: key, gp: gp, size_bytes: sz} ->
              # Keep highest service ID if a service was deployed multiple times
              existing = Map.get(acc, key)

              if is_nil(existing) or sid > existing.service_id do
                Map.put(acc, key, %{
                  service_id: sid,
                  code_hash: hex,
                  balance: balance,
                  gp: gp,
                  size_bytes: sz
                })
              else
                acc
              end
          end

        _ ->
          acc
      end
    end)
  end

  defp read_all_service_states(client, hh, services, tracked_messages) do
    keys = demo_keys()
    opts = [header_hash: hh]

    counter =
      case Map.get(services, :counter) do
        %{service_id: sid} ->
          %{
            count: read_or(client, CounterService, sid, :count, nil, opts, 0),
            last_slot: read_or(client, CounterService, sid, :last_slot, nil, opts, 0),
            total_received: read_or(client, CounterService, sid, :total_received, nil, opts, 0)
          }

        nil ->
          %{count: 0, last_slot: 0, total_received: 0}
      end

    hash_chain =
      case Map.get(services, :hash_chain) do
        %{service_id: sid} ->
          entries =
            Enum.map(tracked_messages, fn msg ->
              key = Crypto.blake2b_256(msg)
              expected = hash_1000(msg) |> Base.encode16(case: :lower)

              on_chain =
                case RPC.read_storage(client, HashChainService, sid, :hashes, key, opts) do
                  {:ok, <<d::binary-size(32)>>} -> Base.encode16(d, case: :lower)
                  _ -> nil
                end

              %{
                message: msg,
                key_hex: Base.encode16(key, case: :lower),
                on_chain: on_chain,
                expected: expected,
                verified: on_chain != nil and on_chain == expected
              }
            end)

          %{entries: entries}

        nil ->
          %{entries: []}
      end

    token =
      case Map.get(services, :token) do
        %{service_id: sid} ->
          alice_acc =
            read_or(client, TokenService, sid, :accounts, keys.alice, opts, nil) ||
              %TokenService.Account{balance: 0, nonce: 0, frozen: false}

          bob_acc =
            read_or(client, TokenService, sid, :accounts, keys.bob, opts, nil) ||
              %TokenService.Account{balance: 0, nonce: 0, frozen: false}

          %{
            total_supply: read_or(client, TokenService, sid, :total_supply, nil, opts, 0),
            alice: alice_acc,
            bob: bob_acc
          }

        nil ->
          %{
            total_supply: 0,
            alice: %{balance: 0, nonce: 0, frozen: false},
            bob: %{balance: 0, nonce: 0, frozen: false}
          }
      end

    amm =
      case Map.get(services, :amm) do
        %{service_id: sid} ->
          pool =
            read_or(client, AmmPoolService, sid, :pool, nil, opts, nil) ||
              %AmmPoolService.PoolState{
                reserve_a: 0,
                reserve_b: 0,
                total_shares: 0,
                swap_count: 0
              }

          %{
            pool: pool,
            alice_shares: read_or(client, AmmPoolService, sid, :lp_shares, keys.alice, opts, 0),
            bob_shares: read_or(client, AmmPoolService, sid, :lp_shares, keys.bob, opts, 0),
            alice_last_out: read_or(client, AmmPoolService, sid, :last_output, keys.alice, opts, 0),
            bob_last_out: read_or(client, AmmPoolService, sid, :last_output, keys.bob, opts, 0)
          }

        nil ->
          %{
            pool: %{reserve_a: 0, reserve_b: 0, total_shares: 0, swap_count: 0},
            alice_shares: 0,
            bob_shares: 0,
            alice_last_out: 0,
            bob_last_out: 0
          }
      end

    dao =
      case Map.get(services, :dao) do
        %{service_id: sid} ->
          next_id = read_or(client, DaoGovernanceService, sid, :next_proposal_id, nil, opts, 1)

          proposals =
            if next_id > 1 do
              for pid <- max(1, next_id - 10)..(next_id - 1) do
                read_or(client, DaoGovernanceService, sid, :proposals, pid, opts, nil)
              end
              |> Enum.reject(&is_nil/1)
              |> Enum.reverse()
            else
              []
            end

          %{
            next_proposal_id: next_id,
            treasury_received:
              read_or(client, DaoGovernanceService, sid, :treasury_received, nil, opts, 0),
            alice_weight:
              read_or(client, DaoGovernanceService, sid, :weights, keys.alice, opts, 0),
            bob_weight: read_or(client, DaoGovernanceService, sid, :weights, keys.bob, opts, 0),
            proposals: proposals
          }

        nil ->
          %{
            next_proposal_id: 1,
            treasury_received: 0,
            alice_weight: 0,
            bob_weight: 0,
            proposals: []
          }
      end

    escrow =
      case Map.get(services, :escrow) do
        %{service_id: sid} ->
          next_id = read_or(client, EscrowService, sid, :next_escrow_id, nil, opts, 1)

          escrows =
            if next_id > 1 do
              for eid <- max(1, next_id - 10)..(next_id - 1) do
                read_or(client, EscrowService, sid, :escrows, eid, opts, nil)
              end
              |> Enum.reject(&is_nil/1)
              |> Enum.reverse()
            else
              []
            end

          %{next_escrow_id: next_id, escrows: escrows}

        nil ->
          %{next_escrow_id: 1, escrows: []}
      end

    jamx =
      case Map.get(services, :jamx) do
        %{service_id: sid} ->
          next_asset = read_or(client, JamXService, sid, :next_asset_id, nil, opts, 1)

          admin_pol = read_or(client, JamXService, sid, :policies, keys.jamx_admin_pub, opts, nil)
          alice_pol = read_or(client, JamXService, sid, :policies, keys.jamx_alice_pub, opts, nil)
          bob_pol = read_or(client, JamXService, sid, :policies, keys.jamx_bob_pub, opts, nil)

          tokens =
            if next_asset > 1 do
              for aid <- max(1, next_asset - 10)..(next_asset - 1) do
                case read_or(client, JamXService, sid, :tokens, aid, opts, nil) do
                  nil ->
                    nil

                  tok ->
                    %{
                      id: aid,
                      symbol: tok.symbol,
                      supply: tok.supply,
                      mint_cap: tok.mint_cap,
                      frozen: tok.frozen,
                      admin_bal:
                        read_or(
                          client,
                          JamXService,
                          sid,
                          :balances,
                          {keys.jamx_admin_pub, aid},
                          opts,
                          0
                        ),
                      alice_bal:
                        read_or(
                          client,
                          JamXService,
                          sid,
                          :balances,
                          {keys.jamx_alice_pub, aid},
                          opts,
                          0
                        ),
                      bob_bal:
                        read_or(
                          client,
                          JamXService,
                          sid,
                          :balances,
                          {keys.jamx_bob_pub, aid},
                          opts,
                          0
                        ),
                      alice_accepted:
                        read_or(
                          client,
                          JamXService,
                          sid,
                          :accepted,
                          {keys.jamx_alice_pub, aid},
                          opts,
                          false
                        ),
                      bob_accepted:
                        read_or(
                          client,
                          JamXService,
                          sid,
                          :accepted,
                          {keys.jamx_bob_pub, aid},
                          opts,
                          false
                        )
                    }
                end
              end
              |> Enum.reject(&is_nil/1)
            else
              []
            end

          %{
            next_asset_id: next_asset,
            admin_nonce: if(admin_pol, do: admin_pol.nonce, else: 0),
            alice_nonce: if(alice_pol, do: alice_pol.nonce, else: 0),
            bob_nonce: if(bob_pol, do: bob_pol.nonce, else: 0),
            tokens: tokens
          }

        nil ->
          %{next_asset_id: 1, admin_nonce: 0, alice_nonce: 0, bob_nonce: 0, tokens: []}
      end

    %{
      counter: counter,
      hash_chain: hash_chain,
      token: token,
      amm: amm,
      dao: dao,
      escrow: escrow,
      jamx: jamx
    }
  end

  # --- Live Parity Public JAM Toaster Monitor ---

  defp poll_toaster(toaster_url) do
    client = RPC.new(toaster_url, timeout: 3_000)

    with {:ok, best} <- RPC.best_block(client) do
      fin =
        case RPC.finalized_block(client) do
          {:ok, f} -> f
          _ -> best
        end

      params =
        case RPC.parameters(client) do
          {:ok, %{"V1" => v1}} -> v1
          {:ok, map} when is_map(map) -> map
          _ -> %{}
        end

      val_count = params["val_count"] || 30
      core_count = params["core_count"] || 10
      quorum = div(val_count * 2, 3) + 1

      validators =
        case RPC.call(client, "statistics", [best.header_hash_b64]) do
          {:ok, stats_b64} when is_binary(stats_b64) ->
            decode_validator_stats(Base.decode64!(stats_b64), val_count)

          _ ->
            []
        end

      online_count = Enum.count(validators, & &1.online)

      toaster_services =
        case RPC.list_services(client, best.header_hash) do
          {:ok, sids} when is_list(sids) ->
            Enum.map(sids, fn sid ->
              case RPC.service_data(client, best.header_hash, sid) do
                {:ok, <<0::8, ch::binary-size(32), bal::little-unsigned-64, _::binary>>} ->
                  %{
                    id: sid,
                    label: known_toaster_service_name(sid),
                    code_hash: Base.encode16(ch, case: :lower),
                    balance: bal
                  }

                _ ->
                  %{id: sid, label: "Service ##{sid}", code_hash: "", balance: 0}
              end
            end)

          _ ->
            []
        end

      %{
        connected: true,
        rpc_url: toaster_url,
        slot: best.slot,
        finalized_slot: fin.slot,
        header_hash: Base.encode16(best.header_hash, case: :lower),
        core_count: core_count,
        validator_count: val_count,
        online_validators: online_count,
        quorum_needed: quorum,
        availability_healthy: online_count >= quorum,
        validators: validators,
        services: toaster_services,
        error: nil
      }
    else
      {:error, reason} ->
        %{empty_toaster() | rpc_url: toaster_url, error: format_error(reason)}
    end
  end

  # Decodes GP ActivityRecord vector (leading compact length + val_count * 24 bytes)
  defp decode_validator_stats(bin, val_count) when is_binary(bin) do
    case Codec.decode_natural(bin) do
      {:ok, count, rest} when count == val_count and byte_size(rest) >= count * 24 ->
        curr_bytes = count * 24
        <<curr::binary-size(^curr_bytes), _::binary>> = rest

        for <<blocks::little-32, tickets::little-32, _pre::little-32, _pre_b::little-32,
              guar::little-32, assur::little-32 <- curr>> do
          %{
            blocks: blocks,
            tickets: tickets,
            guarantees: guar,
            assurances: assur,
            online: blocks > 0 or assur > 0 or tickets > 0
          }
        end
        |> Enum.with_index()
        |> Enum.map(fn {v, idx} -> Map.put(v, :index, idx) end)

      _ ->
        []
    end
  end

  defp known_toaster_service_name(0), do: "Bootstrap Service"
  defp known_toaster_service_name(1), do: "CoreVM · PolkaDoom #1"
  defp known_toaster_service_name(2), do: "CoreVM · PolkaDoom #2"
  defp known_toaster_service_name(3), do: "Reserved Slot #3"
  defp known_toaster_service_name(4), do: "CoreVM · PolkaDoom #3"
  defp known_toaster_service_name(5), do: "CoreVM · Video Stream #1"
  defp known_toaster_service_name(6), do: "CoreVM · Guest #6"
  defp known_toaster_service_name(7), do: "Witness Service"
  defp known_toaster_service_name(8), do: "CoreVM · Video Stream #2"
  defp known_toaster_service_name(9), do: "Reserved Slot #9"
  defp known_toaster_service_name(346_401_937), do: "CoreVM · Bank & JAM Radio"
  defp known_toaster_service_name(id), do: "Service ##{id}"

  # --- Helpers ---

  defp load_known_code_hashes do
    sdk_root = Path.expand("../..", File.cwd!())

    for {dir, gp} <- [{Path.join(sdk_root, "priv/jam_gp080"), "0.8.0"}, {Path.join(sdk_root, "priv/jam"), "0.8.1"}],
        spec <- @service_catalog,
        path = Path.join(dir, spec.blob),
        File.exists?(path),
        into: %{} do
      bytes = File.read!(path)
      hash_hex = bytes |> Crypto.blake2b_256() |> Base.encode16(case: :lower)
      {hash_hex, %{key: spec.key, gp: gp, size_bytes: byte_size(bytes), path: path}}
    end
  end

  defp find_blob_path(filename) do
    sdk_root = Path.expand("../..", File.cwd!())

    [
      Path.join([sdk_root, "priv", "jam_gp080", filename]),
      Path.join([sdk_root, "priv", "jam", filename])
    ]
    |> Enum.find(&File.exists?/1)
  end

  defp read_or(client, mod, sid, name, key, opts, fallback) do
    case RPC.read_storage(client, mod, sid, name, key, opts) do
      {:ok, nil} -> fallback
      {:ok, val} -> val
      _ -> fallback
    end
  end

  defp require_service(state, key) do
    case Map.get(state.services, key) do
      %{service_id: sid} -> {:ok, sid}
      nil -> {:error, "Service is not deployed on the connected network yet."}
    end
  end

  defp hash_1000(data) do
    Enum.reduce(1..1000, data, fn _, acc -> Crypto.blake2b_256(acc) end)
  end

  defp parse_pos_int(val, _default) when is_integer(val) and val > 0, do: val

  defp parse_pos_int(val, default) when is_binary(val) do
    case Integer.parse(String.trim(val)) do
      {n, ""} when n > 0 -> n
      _ -> default
    end
  end

  defp parse_pos_int(_, default), do: default

  defp format_error({:rpc_error, %{"message" => msg}}), do: msg
  defp format_error(reason) when is_binary(reason), do: reason
  defp format_error(reason), do: inspect(reason)

  defp public_snapshot(state) do
    %{
      rpc_url: state.rpc_url,
      toaster_rpc_url: state.toaster_rpc_url,
      network: state.network,
      toaster: state.toaster,
      services: state.services,
      state_data: state.state_data,
      activities: state.activities,
      deploying: state.deploying,
      deploy_log: state.deploy_log
    }
  end

  defp broadcast(state) do
    Phoenix.PubSub.broadcast(JamShowcase.PubSub, @topic, {:hub_update, public_snapshot(state)})
  end

  defp empty_network do
    %{
      connected: false,
      slot: nil,
      finalized_slot: nil,
      header_hash: nil,
      core_count: 2,
      validator_count: 6,
      total_services: 0,
      error: nil
    }
  end

  defp empty_toaster do
    %{
      connected: false,
      rpc_url: "http://127.0.0.1:19856/rpc",
      slot: nil,
      finalized_slot: nil,
      header_hash: nil,
      core_count: 10,
      validator_count: 30,
      online_validators: 0,
      quorum_needed: 21,
      availability_healthy: false,
      validators: [],
      services: [],
      error: nil
    }
  end

  defp empty_service_state do
    %{
      counter: %{count: 0, last_slot: 0, total_received: 0},
      hash_chain: %{entries: []},
      token: %{
        total_supply: 0,
        alice: %{balance: 0, nonce: 0, frozen: false},
        bob: %{balance: 0, nonce: 0, frozen: false}
      },
      amm: %{
        pool: %{reserve_a: 0, reserve_b: 0, total_shares: 0, swap_count: 0},
        alice_shares: 0,
        bob_shares: 0,
        alice_last_out: 0,
        bob_last_out: 0
      },
      dao: %{
        next_proposal_id: 1,
        treasury_received: 0,
        alice_weight: 0,
        bob_weight: 0,
        proposals: []
      },
      escrow: %{next_escrow_id: 1, escrows: []},
      jamx: %{next_asset_id: 1, admin_nonce: 0, alice_nonce: 0, bob_nonce: 0, tokens: []}
    }
  end
end
