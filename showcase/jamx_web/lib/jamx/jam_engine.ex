defmodule JamX.JamEngine do
  @moduledoc """
  Stateful JAM integration engine powering the full-stack `JamX` Phoenix LiveView app.

  Supports two live operating modes:

  1. **`:jamixir_rpc` (Live Jamixir Node Mode)** — connects to a live Jamixir node via
     JIP-2 JSON-RPC (`JamixirSDK.RPC`), polls chain head (`bestBlock`, `finalizedBlock`,
     `stateRoot`, `listServices`), reads typed `JamX.Service` storage directly from
     on-chain state (`serviceValue`), and builds + submits canonical GP v0.8.1
     `JamixirSDK.WorkPackage` binaries (`submitWorkPackage` + `jamixir builder submit` CLI).

  2. **`:local_sim` (Embedded Local JAM Node Mode)** — executes the real `JamX.Service`
     (`refine/2` with real Ed25519 signature verification + uniform-price batch auction
     clearing -> `accumulate/2` atomic settlement & KV storage) while still encoding real
     GP v0.8.1 `WorkPackage` binaries, BLAKE2b-256 package hashes, and inspecting the
     compiled `priv/jam/jam_x_service.jam` PVM blob!
  """

  use GenServer

  alias JamixirSDK.{BlobInspector, Bootstrap, Crypto, RPC, Simulator, WorkPackage}
  alias JamX.Service
  alias JamX.Service.{Order, SignedOrder}

  @topic "jamx:state"
  @poll_interval_ms 4_000

  @personas [
    %{id: "bank", label: "Bank", role: "Issues BRL & BTC assets", color: "emerald"},
    %{id: "attestor", label: "Auditor", role: "Sets audited reserve caps", color: "amber"},
    %{id: "alice", label: "Alice", role: "Personal account & Pix buyer", color: "sky"},
    %{id: "bob", label: "Bob", role: "Market maker & Pix seller", color: "violet"},
    %{id: "oracle", label: "Pix Verifier", role: "Confirms off-chain Pix payments", color: "cyan"},
    %{id: "guardian", label: "Guardian", role: "Emergency freeze & recovery", color: "rose"},
    %{id: "trader", label: "Trading Bot", role: "Delegated trade-only key", color: "indigo"},
    %{id: "fees", label: "Fee Treasury", role: "Receives exchange clearing fees", color: "slate"}
  ]

  @receipt_labels %{
    0 => {:ok, "Confirmed"},
    1 => {:error, "Unauthorized action"},
    2 => {:error, "Account or asset is frozen"},
    3 => {:error, "Insufficient balance"},
    4 => {:error, "Audited reserve cap exceeded"},
    5 => {:error, "Daily spending limit exceeded"},
    6 => {:error, "Recipient has not enabled this asset yet"},
    7 => {:error, "Record not found"},
    8 => {:error, "Invalid request or state"},
    10 => {:error, "Safety waiting period not finished yet"},
    11 => {:error, "No crossing buy & sell prices to match"}
  }

  # --- Public Client API ---

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  def subscribe do
    Phoenix.PubSub.subscribe(JamXWeb.PubSub, @topic)
  end

  def snapshot do
    GenServer.call(__MODULE__, :snapshot)
  end

  def personas do
    Enum.map(@personas, fn p ->
      {pub, _seed} = Crypto.dev_keypair(p.id)

      Map.merge(p, %{
        pubkey: pub,
        pubkey_hex: hex_short(pub),
        pubkey_full: Base.encode16(pub, case: :lower)
      })
    end)
  end

  def pubkey_for(persona_id) do
    {pub, _} = Crypto.dev_keypair(persona_id)
    pub
  end

  def receipt_label(code), do: Map.get(@receipt_labels, code, {:error, "Status (#{code})"})

  def connect_rpc(rpc_url, service_id, core \\ 0) do
    GenServer.call(__MODULE__, {:connect_rpc, rpc_url, service_id, core}, 15_000)
  end

  def switch_local do
    GenServer.call(__MODULE__, :switch_local)
  end

  def reset_and_seed do
    GenServer.call(__MODULE__, :reset_and_seed)
  end

  def reset_empty do
    GenServer.call(__MODULE__, :reset_empty)
  end

  def advance_slots(n) when is_integer(n) and n > 0 do
    GenServer.call(__MODULE__, {:advance_slots, n})
  end

  def submit_signed_op(account_persona, signer_persona, op, label \\ nil) do
    GenServer.call(__MODULE__, {:submit_signed_op, account_persona, signer_persona, op, label}, 15_000)
  end

  def queue_order(params) do
    GenServer.call(__MODULE__, {:queue_order, params})
  end

  def clear_pending_orders do
    GenServer.call(__MODULE__, :clear_pending_orders)
  end

  def execute_batch_auction(base_asset, quote_asset, fee_bps \\ 20) do
    GenServer.call(__MODULE__, {:execute_batch_auction, base_asset, quote_asset, fee_bps}, 15_000)
  end

  # --- GenServer Callbacks ---

  @impl true
  def init(_opts) do
    rpc_url = Application.get_env(:jamx_web, :rpc_url, "http://127.0.0.1:19800/rpc")
    service_id = Application.get_env(:jamx_web, :service_id, 7)
    auto_seed = Application.get_env(:jamx_web, :auto_seed, true)

    blob_info = load_blob_info()
    keypairs = build_keypairs()
    prefix_map = build_storage_prefix_map()

    state = %{
      mode: :local_sim,
      rpc_url: rpc_url,
      rpc_status: :disconnected,
      rpc_error: nil,
      rpc_head: nil,
      rpc_finalized: nil,
      rpc_services: [],
      rpc_params: nil,
      core: 0,
      service_id: service_id,
      blob_info: blob_info,
      keypairs: keypairs,
      prefix_map: prefix_map,
      sim: Simulator.new(Service, service_id: service_id, slot: 100),
      pending_orders: [],
      work_packages: [],
      wp_counter: 0,
      rpc_storage_cache: nil
    }

    state =
      case try_probe_rpc(rpc_url) do
        {:ok, head, finalized, services, params} ->
          %{
            state
            | mode: :jamixir_rpc,
              rpc_status: :connected,
              rpc_head: head,
              rpc_finalized: finalized,
              rpc_services: services,
              rpc_params: params
          }
          |> refresh_rpc_storage()

        {:error, _reason} ->
          if auto_seed do
            do_seed_demo(state)
          else
            state
          end
      end

    Process.send_after(self(), :poll_rpc, @poll_interval_ms)
    {:ok, state}
  end

  @impl true
  def handle_call(:snapshot, _from, state) do
    {:reply, build_snapshot(state), state}
  end

  def handle_call({:connect_rpc, rpc_url, service_id, core}, _from, state) do
    case try_probe_rpc(rpc_url) do
      {:ok, head, finalized, services, params} ->
        new_state =
          %{
            state
            | mode: :jamixir_rpc,
              rpc_url: rpc_url,
              service_id: service_id,
              core: core,
              rpc_status: :connected,
              rpc_error: nil,
              rpc_head: head,
              rpc_finalized: finalized,
              rpc_services: services,
              rpc_params: params
          }
          |> refresh_rpc_storage()

        broadcast(new_state)
        {:reply, {:ok, build_snapshot(new_state)}, new_state}

      {:error, reason} ->
        new_state = %{state | rpc_url: rpc_url, rpc_status: :error, rpc_error: inspect(reason)}
        broadcast(new_state)
        {:reply, {:error, reason}, new_state}
    end
  end

  def handle_call(:switch_local, _from, state) do
    new_state = %{state | mode: :local_sim, rpc_status: :disconnected, rpc_error: nil}
    broadcast(new_state)
    {:reply, {:ok, build_snapshot(new_state)}, new_state}
  end

  def handle_call(:reset_and_seed, _from, state) do
    fresh = %{
      state
      | mode: :local_sim,
        sim: Simulator.new(Service, service_id: state.service_id, slot: 100),
        pending_orders: [],
        work_packages: [],
        wp_counter: 0
    }

    seeded = do_seed_demo(fresh)
    broadcast(seeded)
    {:reply, {:ok, build_snapshot(seeded)}, seeded}
  end

  def handle_call(:reset_empty, _from, state) do
    fresh = %{
      state
      | mode: :local_sim,
        sim: Simulator.new(Service, service_id: state.service_id, slot: 100),
        pending_orders: [],
        work_packages: [],
        wp_counter: 0
    }

    broadcast(fresh)
    {:reply, {:ok, build_snapshot(fresh)}, fresh}
  end

  def handle_call({:advance_slots, n}, _from, state) do
    new_sim = %{state.sim | slot: state.sim.slot + n}
    new_state = %{state | sim: new_sim}
    broadcast(new_state)
    {:reply, {:ok, build_snapshot(new_state)}, new_state}
  end

  def handle_call({:submit_signed_op, account_persona, signer_persona, op, label}, _from, state) do
    {acct_pub, _} = Map.fetch!(state.keypairs, account_persona)
    {signer_pub, signer_seed} = Map.fetch!(state.keypairs, signer_persona)
    nonce = current_nonce(state, acct_pub)

    msg = Service.op_signing_message(state.service_id, acct_pub, nonce, op)
    sig = Crypto.ed25519_sign(signer_seed, msg)

    payload =
      Service.encode(
        :payload,
        {:signed_op, %{account: acct_pub, signer: signer_pub, nonce: nonce, op: op, sig: sig}}
      )

    op_name = if is_tuple(op), do: elem(op, 0), else: op
    op_label = label || "#{op_name} (#{account_persona})"
    {reply, new_state} = execute_work_item(state, op_label, payload, signer_persona)
    broadcast(new_state)
    {:reply, reply, new_state}
  end

  def handle_call({:queue_order, params}, _from, state) do
    account_id = params.account
    signer_id = Map.get(params, :signer, account_id)
    {acct_pub, _} = Map.fetch!(state.keypairs, account_id)
    {signer_pub, signer_seed} = Map.fetch!(state.keypairs, signer_id)

    pending_for_acct = Enum.count(state.pending_orders, &(&1.account_persona == account_id))
    nonce = current_nonce(state, acct_pub) + pending_for_acct

    order = %Order{
      account: acct_pub,
      signer: signer_pub,
      nonce: nonce,
      side: params.side,
      base_asset: params.base_asset,
      quote_asset: params.quote_asset,
      qty: params.qty,
      price_num: params.price_num,
      price_den: params.price_den,
      expiry_slot: current_slot(state) + 500
    }

    msg = Service.order_signing_message(state.service_id, order)
    sig = Crypto.ed25519_sign(signer_seed, msg)

    entry = %{
      id: System.unique_integer([:positive]),
      account_persona: account_id,
      signer_persona: signer_id,
      signed_order: %SignedOrder{order: order, sig: sig},
      sig_short: hex_short(sig),
      created_at: DateTime.utc_now()
    }

    new_state = %{state | pending_orders: state.pending_orders ++ [entry]}
    broadcast(new_state)
    {:reply, {:ok, entry}, new_state}
  end

  def handle_call(:clear_pending_orders, _from, state) do
    new_state = %{state | pending_orders: []}
    broadcast(new_state)
    {:reply, :ok, new_state}
  end

  def handle_call({:execute_batch_auction, base_asset, quote_asset, fee_bps}, _from, state) do
    matching =
      Enum.filter(state.pending_orders, fn e ->
        e.signed_order.order.base_asset == base_asset and
          e.signed_order.order.quote_asset == quote_asset
      end)

    if matching == [] do
      {:reply, {:error, :no_orders}, state}
    else
      {fee_pub, _} = Map.fetch!(state.keypairs, "fees")

      payload =
        Service.encode(
          :payload,
          {:batch_auction,
           %{
             base_asset: base_asset,
             quote_asset: quote_asset,
             fee_bps: fee_bps,
             fee_account: fee_pub,
             orders: Enum.map(matching, & &1.signed_order)
           }}
        )

      label = "batch_auction (#{length(matching)} signed orders)"
      {reply, new_state} = execute_work_item(state, label, payload, "bundler")

      remaining = state.pending_orders -- matching
      new_state = %{new_state | pending_orders: remaining}
      broadcast(new_state)
      {:reply, reply, new_state}
    end
  end

  @impl true
  def handle_info(:poll_rpc, %{mode: :jamixir_rpc} = state) do
    new_state =
      case try_probe_rpc(state.rpc_url) do
        {:ok, head, finalized, services, params} ->
          %{
            state
            | rpc_status: :connected,
              rpc_error: nil,
              rpc_head: head,
              rpc_finalized: finalized,
              rpc_services: services,
              rpc_params: params
          }
          |> refresh_rpc_storage()

        {:error, reason} ->
          %{state | rpc_status: :error, rpc_error: inspect(reason)}
      end

    broadcast(new_state)
    Process.send_after(self(), :poll_rpc, @poll_interval_ms)
    {:noreply, new_state}
  end

  def handle_info(:poll_rpc, state) do
    Process.send_after(self(), :poll_rpc, @poll_interval_ms)
    {:noreply, state}
  end

  # --- Core Execution Pipeline ---

  defp execute_work_item(%{mode: :local_sim} = state, label, payload, actor) do
    wp = build_canonical_work_package(state, payload)
    wp_bin = WorkPackage.encode(wp)
    wp_hash = Crypto.blake2b_256(wp_bin)

    {:ok, res, new_sim} = Simulator.submit(state.sim, payload)

    receipt = Simulator.read_storage(new_sim, :receipts, res.payload_hash)
    receipt_code = if receipt, do: receipt.status, else: 0
    {receipt_kind, receipt_text} = receipt_label(receipt_code)

    cli_cmd =
      WorkPackage.jamixir_builder_command(
        rpc: state.rpc_url,
        core: state.core,
        service_id: state.service_id,
        auth_code_hash: Bootstrap.null_authorizer_code_hash(),
        payload: payload
      )

    record = %{
      seq: state.wp_counter + 1,
      mode: :local_sim,
      slot: state.sim.slot,
      actor: actor,
      label: label,
      wp_hash_hex: Base.encode16(wp_hash, case: :lower),
      payload_hash_hex: Base.encode16(res.payload_hash, case: :lower),
      payload_bytes: byte_size(payload),
      wp_bytes: byte_size(wp_bin),
      payload_hex: Base.encode16(payload, case: :lower),
      wp_hex: Base.encode16(wp_bin, case: :lower),
      refine_output_hex: Base.encode16(res.refine_output, case: :lower),
      refine_output_bytes: byte_size(res.refine_output),
      yield_hash_hex: if(res.yielded, do: Base.encode16(res.yielded, case: :lower), else: nil),
      receipt_code: receipt_code,
      receipt_kind: receipt_kind,
      receipt_text: receipt_text,
      cli_cmd: cli_cmd,
      timestamp: DateTime.utc_now()
    }

    new_state = %{
      state
      | sim: new_sim,
        wp_counter: state.wp_counter + 1,
        work_packages: [record | Enum.take(state.work_packages, 24)]
    }

    {{:ok, record}, new_state}
  end

  defp execute_work_item(%{mode: :jamixir_rpc} = state, label, payload, actor) do
    client = RPC.new(state.rpc_url)

    cli_cmd =
      WorkPackage.jamixir_builder_command(
        rpc: state.rpc_url,
        core: state.core,
        service_id: state.service_id,
        auth_code_hash: Bootstrap.null_authorizer_code_hash(),
        payload: payload
      )

    case WorkPackage.build_and_submit_rpc(client,
           core: state.core,
           service_id: state.service_id,
           auth_code_hash: Bootstrap.null_authorizer_code_hash(),
           code_hash: state.blob_info.code_hash_bin,
           payload: payload,
           refine_gas: 50_000_000,
           accumulate_gas: 10_000_000
         ) do
      {:ok, %{wp: wp, wp_hash: wp_hash, blob: wp_bin}} ->
        record = %{
          seq: state.wp_counter + 1,
          mode: :jamixir_rpc,
          slot: wp.context.timeslot,
          actor: actor,
          label: label,
          wp_hash_hex: Base.encode16(wp_hash, case: :lower),
          payload_hash_hex: Base.encode16(Crypto.blake2b_256(payload), case: :lower),
          payload_bytes: byte_size(payload),
          wp_bytes: byte_size(wp_bin),
          payload_hex: Base.encode16(payload, case: :lower),
          wp_hex: Base.encode16(wp_bin, case: :lower),
          refine_output_hex: "(submitted to Jamixir core #{state.core})",
          refine_output_bytes: 0,
          yield_hash_hex: nil,
          receipt_code: 0,
          receipt_kind: :ok,
          receipt_text: "Submitted to Jamixir RPC (core #{state.core})",
          cli_cmd: cli_cmd,
          timestamp: DateTime.utc_now()
        }

        new_state =
          %{
            state
            | wp_counter: state.wp_counter + 1,
              work_packages: [record | Enum.take(state.work_packages, 24)]
          }
          |> refresh_rpc_storage()

        {{:ok, record}, new_state}

      {:error, reason} ->
        {{:error, reason}, state}
    end
  end

  defp build_canonical_work_package(state, payload) do
    anchor = Crypto.blake2b_256("jamx-anchor:#{state.sim.slot}")
    state_root = state.sim.storage |> :erlang.term_to_binary() |> Crypto.blake2b_256()

    %WorkPackage{
      service: 0,
      authorization_code_hash: <<0::256>>,
      authorization_token: <<>>,
      parameterization_blob: <<>>,
      context: %WorkPackage.Context{
        anchor: anchor,
        anchor_timeslot: state.sim.slot,
        state_root: state_root,
        beefy_root: Crypto.blake2b_256("beefy:#{state.sim.slot}"),
        lookup_anchor: anchor,
        timeslot: state.sim.slot,
        lookup_anchor_state_root: state_root,
        prerequisites: []
      },
      work_items: [
        %WorkPackage.Item{
          service: state.service_id,
          code_hash: state.blob_info.code_hash_bin,
          refine_gas_limit: 50_000_000,
          accumulate_gas_limit: 10_000_000,
          export_count: 0,
          payload: payload
        }
      ]
    }
  end

  # --- Demo Market Seeding ---

  defp do_seed_demo(state) do
    kp = state.keypairs
    {att_pub, _} = kp["attestor"]
    {alice_pub, _} = kp["alice"]
    {bob_pub, _} = kp["bob"]
    {oracle_pub, _} = kp["oracle"]
    {guard_pub, _} = kp["guardian"]
    {trader_pub, _} = kp["trader"]

    ops = [
      {"bank", "bank", {:create_token, %{symbol: "BRL", attestor: att_pub, initial_cap: 1_000_000}}, "Create BRL Token"},
      {"bank", "bank", {:create_token, %{symbol: "BTC", attestor: att_pub, initial_cap: 10_000}}, "Create BTC Token"},
      {"alice", "alice", {:accept_asset, %{asset_id: 1}}, "Alice Opt-In BRL"},
      {"alice", "alice", {:accept_asset, %{asset_id: 2}}, "Alice Opt-In BTC"},
      {"bob", "bob", {:accept_asset, %{asset_id: 1}}, "Bob Opt-In BRL"},
      {"bob", "bob", {:accept_asset, %{asset_id: 2}}, "Bob Opt-In BTC"},
      {"bank", "bank", {:mint, %{asset_id: 1, to: alice_pub, amount: 250_000}}, "Mint 250,000 BRL -> Alice"},
      {"bank", "bank", {:mint, %{asset_id: 2, to: bob_pub, amount: 500}}, "Mint 500 BTC -> Bob"},
      {"bank", "bank", {:mint, %{asset_id: 1, to: bob_pub, amount: 50_000}}, "Mint 50,000 BRL -> Bob"},
      {"alice", "alice",
       {:set_policy, %{trader_key: trader_pub, guardian: guard_pub, daily_limit: 100_000}},
       "Alice Vault Policy (Guardian + 100k Daily Limit)"}
    ]

    state =
      Enum.reduce(ops, state, fn {acct, signer, op, label}, acc ->
        {acct_pub, _} = acc.keypairs[acct]
        {signer_pub, signer_seed} = acc.keypairs[signer]
        nonce = current_nonce(acc, acct_pub)
        msg = Service.op_signing_message(acc.service_id, acct_pub, nonce, op)
        sig = Crypto.ed25519_sign(signer_seed, msg)

        payload =
          Service.encode(
            :payload,
            {:signed_op, %{account: acct_pub, signer: signer_pub, nonce: nonce, op: op, sig: sig}}
          )

        {_res, acc2} = execute_work_item(acc, label, payload, acct)
        acc2
      end)

    # Execute 1 initial uniform-price batch auction (20 BTC @ midpoint 500 BRL/BTC)
    {alice_pub, alice_sk} = kp["alice"]
    {bob_pub, bob_sk} = kp["bob"]
    {fee_pub, _} = kp["fees"]

    bid_ord = %Order{
      account: alice_pub,
      signer: alice_pub,
      nonce: current_nonce(state, alice_pub),
      side: 0,
      base_asset: 2,
      quote_asset: 1,
      qty: 20,
      price_num: 520,
      price_den: 1,
      expiry_slot: current_slot(state) + 500
    }

    ask_ord = %Order{
      account: bob_pub,
      signer: bob_pub,
      nonce: current_nonce(state, bob_pub),
      side: 1,
      base_asset: 2,
      quote_asset: 1,
      qty: 20,
      price_num: 480,
      price_den: 1,
      expiry_slot: current_slot(state) + 500
    }

    batch_payload =
      Service.encode(
        :payload,
        {:batch_auction,
         %{
           base_asset: 2,
           quote_asset: 1,
           fee_bps: 20,
           fee_account: fee_pub,
           orders: [
             %SignedOrder{
               order: bid_ord,
               sig: Crypto.ed25519_sign(alice_sk, Service.order_signing_message(state.service_id, bid_ord))
             },
             %SignedOrder{
               order: ask_ord,
               sig: Crypto.ed25519_sign(bob_sk, Service.order_signing_message(state.service_id, ask_ord))
             }
           ]
         }}
      )

    {_res, state} = execute_work_item(state, "Batch Auction #1 (20 BTC @ 500 BRL)", batch_payload, "bundler")

    # Open 1 live Pix Escrow deal awaiting Oracle verdict!
    pix_op =
      {:open_deal,
       %{
         seller: bob_pub,
         oracle: oracle_pub,
         asset_id: 1,
         amount: 10_000,
         bond: 1_000,
         deadline_slot: current_slot(state) + 250,
         payment_ref: Crypto.blake2b_256("PIX-E2E-JAMX-2026-0001")
       }}

    alice_nonce = current_nonce(state, alice_pub)
    pix_msg = Service.op_signing_message(state.service_id, alice_pub, alice_nonce, pix_op)
    pix_sig = Crypto.ed25519_sign(alice_sk, pix_msg)

    pix_payload =
      Service.encode(
        :payload,
        {:signed_op, %{account: alice_pub, signer: alice_pub, nonce: alice_nonce, op: pix_op, sig: pix_sig}}
      )

    {_res, state} = execute_work_item(state, "Open Pix Escrow #1 (10,000 BRL)", pix_payload, "alice")

    # Pre-queue 2 crossing signed orders ready to be bundled & cleared in one click!
    next_alice_nonce = current_nonce(state, alice_pub)
    next_bob_nonce = current_nonce(state, bob_pub)

    q_bid = %Order{
      account: alice_pub,
      signer: alice_pub,
      nonce: next_alice_nonce,
      side: 0,
      base_asset: 2,
      quote_asset: 1,
      qty: 15,
      price_num: 530,
      price_den: 1,
      expiry_slot: current_slot(state) + 500
    }

    q_ask = %Order{
      account: bob_pub,
      signer: bob_pub,
      nonce: next_bob_nonce,
      side: 1,
      base_asset: 2,
      quote_asset: 1,
      qty: 12,
      price_num: 490,
      price_den: 1,
      expiry_slot: current_slot(state) + 500
    }

    q_bid_sig = Crypto.ed25519_sign(alice_sk, Service.order_signing_message(state.service_id, q_bid))
    q_ask_sig = Crypto.ed25519_sign(bob_sk, Service.order_signing_message(state.service_id, q_ask))

    %{
      state
      | pending_orders: [
          %{
            id: System.unique_integer([:positive]),
            account_persona: "alice",
            signer_persona: "alice",
            signed_order: %SignedOrder{order: q_bid, sig: q_bid_sig},
            sig_short: hex_short(q_bid_sig),
            created_at: DateTime.utc_now()
          },
          %{
            id: System.unique_integer([:positive]),
            account_persona: "bob",
            signer_persona: "bob",
            signed_order: %SignedOrder{order: q_ask, sig: q_ask_sig},
            sig_short: hex_short(q_ask_sig),
            created_at: DateTime.utc_now()
          }
        ]
    }
  end

  # --- Snapshot Builder ---

  defp build_snapshot(state) do
    domain =
      case state.mode do
        :local_sim -> read_local_domain(state)
        :jamixir_rpc -> state.rpc_storage_cache || empty_domain()
      end

    %{
      mode: state.mode,
      rpc_url: state.rpc_url,
      rpc_status: state.rpc_status,
      rpc_error: state.rpc_error,
      rpc_head: state.rpc_head,
      rpc_finalized: state.rpc_finalized,
      rpc_services: state.rpc_services,
      rpc_params: state.rpc_params,
      core: state.core,
      service_id: state.service_id,
      slot: current_slot(state),
      blob_info: state.blob_info,
      personas: personas(),
      tokens: domain.tokens,
      auctions: domain.auctions,
      deals: domain.deals,
      accounts: domain.accounts,
      upgrade: domain.upgrade,
      admin_name: domain.admin_name,
      raw_storage: domain.raw_storage,
      pending_orders: state.pending_orders,
      work_packages: state.work_packages
    }
  end

  defp read_local_domain(state) do
    sim = state.sim
    slot = sim.slot
    next_asset = Simulator.read_storage(sim, :next_asset_id) || 1
    auction_round = Simulator.read_storage(sim, :auction_round) || 0
    next_deal = Simulator.read_storage(sim, :next_deal_id) || 1

    tokens =
      if next_asset > 1 do
        for id <- 1..(next_asset - 1),
            tok = Simulator.read_storage(sim, :tokens, id),
            not is_nil(tok) do
          Map.from_struct(tok)
          |> Map.put(:id, id)
          |> Map.put(:issuer_name, pubkey_label(state.keypairs, tok.issuer))
          |> Map.put(:attestor_name, pubkey_label(state.keypairs, tok.attestor))
        end
      else
        []
      end

    auctions =
      if auction_round > 0 do
        for round <- auction_round..1//-1,
            au = Simulator.read_storage(sim, :auctions, round),
            not is_nil(au) do
          price = if au.clear_den > 0, do: Float.round(au.clear_num / au.clear_den, 4), else: 0.0
          Map.from_struct(au) |> Map.put(:clear_price, price)
        end
      else
        []
      end

    deals =
      if next_deal > 1 do
        for id <- (next_deal - 1)..1//-1,
            d = Simulator.read_storage(sim, :deals, id),
            not is_nil(d) do
          Map.from_struct(d)
          |> Map.put(:id, id)
          |> Map.put(:buyer_name, pubkey_label(state.keypairs, d.buyer))
          |> Map.put(:seller_name, pubkey_label(state.keypairs, d.seller))
          |> Map.put(:oracle_name, pubkey_label(state.keypairs, d.oracle))
          |> Map.put(:ref_hex, hex_short(d.payment_ref))
          |> Map.put(:status_label, deal_status_label(d.status))
        end
      else
        []
      end

    accounts =
      Map.new(@personas, fn p ->
        {pub, _} = state.keypairs[p.id]
        pol = Simulator.read_storage(sim, :policies, pub)
        nonce = if pol, do: pol.nonce, else: 0

        balances =
          Map.new(tokens, fn t ->
            bal = Simulator.read_storage(sim, :balances, {pub, t.id}) || 0
            acc = Simulator.read_storage(sim, :accepted, {pub, t.id}) || false
            {t.id, %{symbol: t.symbol, balance: bal, accepted: acc}}
          end)

        policy_map =
          if pol do
            %{
              owner_name: pubkey_label(state.keypairs, pol.owner),
              trader_name: pubkey_label(state.keypairs, pol.trader_key),
              guardian_name: pubkey_label(state.keypairs, pol.guardian),
              frozen: pol.frozen_until > slot,
              frozen_until: pol.frozen_until,
              daily_limit: pol.daily_limit,
              spent_today: pol.spent_today
            }
          else
            %{
              owner_name: p.id,
              trader_name: "none",
              guardian_name: "none",
              frozen: false,
              frozen_until: 0,
              daily_limit: 0,
              spent_today: 0
            }
          end

        {p.id, %{nonce: nonce, balances: balances, policy: policy_map}}
      end)

    upgrade =
      case Simulator.read_storage(sim, :pending_upgrade) do
        nil -> nil
        u -> Map.from_struct(u) |> Map.put(:code_hash_short, hex_short(u.code_hash))
      end

    admin_name =
      case Simulator.read_storage(sim, :admin) do
        nil -> "uninitialized (first op claims)"
        pk -> pubkey_label(state.keypairs, pk)
      end

    raw_storage =
      sim.storage
      |> Enum.map(fn {k, v} ->
        %{
          key_hex: Base.encode16(k, case: :lower),
          val_hex: Base.encode16(v, case: :lower),
          key_bytes: byte_size(k),
          val_bytes: byte_size(v),
          table: classify_storage_key(state.prefix_map, k)
        }
      end)
      |> Enum.sort_by(& &1.key_hex)

    %{
      tokens: tokens,
      auctions: auctions,
      deals: deals,
      accounts: accounts,
      upgrade: upgrade,
      admin_name: admin_name,
      raw_storage: raw_storage
    }
  end

  defp refresh_rpc_storage(%{mode: :jamixir_rpc, rpc_head: %{header_hash: hh, slot: slot}} = state) do
    client = RPC.new(state.rpc_url)
    sid = state.service_id

    read = fn entry, key ->
      case RPC.read_storage(client, Service, sid, entry, key, header_hash: hh) do
        {:ok, val} -> val
        _ -> nil
      end
    end

    next_asset = read.(:next_asset_id, nil) || 1
    auction_round = read.(:auction_round, nil) || 0
    next_deal = read.(:next_deal_id, nil) || 1

    tokens =
      if next_asset > 1 do
        for id <- 1..min(next_asset - 1, 20), tok = read.(:tokens, id), not is_nil(tok) do
          Map.from_struct(tok)
          |> Map.put(:id, id)
          |> Map.put(:issuer_name, pubkey_label(state.keypairs, tok.issuer))
          |> Map.put(:attestor_name, pubkey_label(state.keypairs, tok.attestor))
        end
      else
        []
      end

    auctions =
      if auction_round > 0 do
        for r <- auction_round..max(auction_round - 10, 1)//-1,
            au = read.(:auctions, r),
            not is_nil(au) do
          price = if au.clear_den > 0, do: Float.round(au.clear_num / au.clear_den, 4), else: 0.0
          Map.from_struct(au) |> Map.put(:clear_price, price)
        end
      else
        []
      end

    deals =
      if next_deal > 1 do
        for id <- (next_deal - 1)..max(next_deal - 10, 1)//-1,
            d = read.(:deals, id),
            not is_nil(d) do
          Map.from_struct(d)
          |> Map.put(:id, id)
          |> Map.put(:buyer_name, pubkey_label(state.keypairs, d.buyer))
          |> Map.put(:seller_name, pubkey_label(state.keypairs, d.seller))
          |> Map.put(:oracle_name, pubkey_label(state.keypairs, d.oracle))
          |> Map.put(:ref_hex, hex_short(d.payment_ref))
          |> Map.put(:status_label, deal_status_label(d.status))
        end
      else
        []
      end

    accounts =
      Map.new(@personas, fn p ->
        {pub, _} = state.keypairs[p.id]
        pol = read.(:policies, pub)
        nonce = if pol, do: pol.nonce, else: 0

        balances =
          Map.new(tokens, fn t ->
            bal = read.(:balances, {pub, t.id}) || 0
            acc = read.(:accepted, {pub, t.id}) || false
            {t.id, %{symbol: t.symbol, balance: bal, accepted: acc}}
          end)

        policy_map =
          if pol do
            %{
              owner_name: pubkey_label(state.keypairs, pol.owner),
              trader_name: pubkey_label(state.keypairs, pol.trader_key),
              guardian_name: pubkey_label(state.keypairs, pol.guardian),
              frozen: pol.frozen_until > slot,
              frozen_until: pol.frozen_until,
              daily_limit: pol.daily_limit,
              spent_today: pol.spent_today
            }
          else
            %{
              owner_name: p.id,
              trader_name: "none",
              guardian_name: "none",
              frozen: false,
              frozen_until: 0,
              daily_limit: 0,
              spent_today: 0
            }
          end

        {p.id, %{nonce: nonce, balances: balances, policy: policy_map}}
      end)

    upgrade =
      case read.(:pending_upgrade, nil) do
        nil -> nil
        u -> Map.from_struct(u) |> Map.put(:code_hash_short, hex_short(u.code_hash))
      end

    admin_name =
      case read.(:admin, nil) do
        nil -> "uninitialized"
        pk -> pubkey_label(state.keypairs, pk)
      end

    %{
      state
      | rpc_storage_cache: %{
          tokens: tokens,
          auctions: auctions,
          deals: deals,
          accounts: accounts,
          upgrade: upgrade,
          admin_name: admin_name,
          raw_storage: []
        }
    }
  end

  defp refresh_rpc_storage(state), do: state

  defp empty_domain do
    %{
      tokens: [],
      auctions: [],
      deals: [],
      accounts: %{},
      upgrade: nil,
      admin_name: "n/a",
      raw_storage: []
    }
  end

  # --- Helpers ---

  defp try_probe_rpc(rpc_url) do
    client = RPC.new(rpc_url, timeout: 1_500)

    with {:ok, head} <- RPC.best_block(client),
         {:ok, finalized} <- RPC.finalized_block(client) do
      services =
        case RPC.list_services(client, head.header_hash) do
          {:ok, list} when is_list(list) -> list
          _ -> []
        end

      params =
        case RPC.parameters(client) do
          {:ok, p} -> p
          _ -> nil
        end

      {:ok, head, finalized, services, params}
    end
  end

  defp load_blob_info do
    path = Path.expand("../../priv/jam/jam_x_service.jam", __DIR__)

    case BlobInspector.inspect_file(path) do
      {:ok, info} ->
        %{
          path: path,
          size_bytes: info.total_bytes,
          size_kib: Float.round(info.total_bytes / 1024, 2),
          code_hash_hex: info.code_hash_hex,
          code_hash_bin: info.code_hash,
          stack_size: info.stack_bytes,
          jump_table_entries: length(info.jump_table),
          code_size: info.code_blob_bytes,
          metadata_name: (info.metadata && info.metadata[:name]) || "JamXService",
          metadata_version: (info.metadata && info.metadata[:version]) || "0.1.0"
        }

      _ ->
        h = Crypto.blake2b_256("JamXService")

        %{
          path: path,
          size_bytes: 0,
          size_kib: 0.0,
          code_hash_hex: Base.encode16(h, case: :lower),
          code_hash_bin: h,
          stack_size: 65_536,
          jump_table_entries: 0,
          code_size: 0,
          metadata_name: "JamXService",
          metadata_version: "0.1.0"
        }
    end
  end

  defp build_keypairs do
    Map.new(@personas, fn p -> {p.id, Crypto.dev_keypair(p.id)} end)
  end

  defp build_storage_prefix_map do
    Service.__jam_storage__()
    |> Enum.map(fn {name, spec} -> {spec.prefix, Atom.to_string(name)} end)
    |> Enum.sort_by(fn {prefix, _} -> -byte_size(prefix) end)
  end

  defp classify_storage_key(prefix_map, key) do
    case Enum.find(prefix_map, fn {prefix, _name} ->
           prefix != <<>> and String.starts_with?(key, prefix)
         end) do
      {_prefix, name} -> name
      nil -> "storage"
    end
  end

  defp current_slot(%{mode: :jamixir_rpc, rpc_head: %{slot: slot}}), do: slot
  defp current_slot(%{sim: sim}), do: sim.slot

  defp current_nonce(%{mode: :local_sim, sim: sim}, pub) do
    case Simulator.read_storage(sim, :policies, pub) do
      nil -> 0
      pol -> pol.nonce
    end
  end

  defp current_nonce(%{mode: :jamixir_rpc, rpc_head: %{header_hash: hh}} = state, pub) do
    client = RPC.new(state.rpc_url, timeout: 2_000)

    case RPC.read_storage(client, Service, state.service_id, :policies, pub, header_hash: hh) do
      {:ok, %{nonce: n}} when is_integer(n) -> n
      _ -> 0
    end
  end

  defp current_nonce(_state, _pub), do: 0

  defp pubkey_label(_kp, <<0::256>>), do: "none"

  defp pubkey_label(kp, pub) do
    case Enum.find(kp, fn {_id, {pk, _sk}} -> pk == pub end) do
      {id, _} -> id
      nil -> hex_short(pub)
    end
  end

  defp deal_status_label(0), do: "Awaiting Payment"
  defp deal_status_label(1), do: "Paid & Released"
  defp deal_status_label(2), do: "Refunded"
  defp deal_status_label(_), do: "Unknown"

  defp hex_short(bin) when is_binary(bin) and byte_size(bin) >= 6 do
    "0x" <>
      (bin |> binary_part(0, 4) |> Base.encode16(case: :lower)) <>
      "..." <>
      (bin |> binary_part(byte_size(bin) - 2, 2) |> Base.encode16(case: :lower))
  end

  defp hex_short(bin) when is_binary(bin), do: "0x" <> Base.encode16(bin, case: :lower)

  defp broadcast(state) do
    Phoenix.PubSub.broadcast(JamXWeb.PubSub, @topic, {:jam_state_updated, build_snapshot(state)})
  end
end
