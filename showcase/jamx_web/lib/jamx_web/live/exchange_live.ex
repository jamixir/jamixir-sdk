defmodule JamXWeb.ExchangeLive do
  use JamXWeb, :live_view

  alias JamixirSDK.Crypto
  alias JamX.JamEngine

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: JamEngine.subscribe()
    snap = JamEngine.snapshot()

    {:ok,
     socket
     |> assign(:snap, snap)
     |> assign(:tab, "trade")
     |> assign(:active_persona, "alice")
     |> assign(:show_setup_modal, false)
     |> assign(:toast, nil)
     |> assign(:rpc_form_url, snap.rpc_url)
     |> assign(:rpc_form_service_id, Integer.to_string(snap.service_id))
     |> assign(:rpc_form_core, Integer.to_string(snap.core))}
  end

  @impl true
  def handle_info({:jam_state_updated, snap}, socket) do
    {:noreply, assign(socket, :snap, snap)}
  end

  # --- Navigation & Modal ---

  @impl true
  def handle_event("switch_tab", %{"tab" => tab}, socket) do
    {:noreply, assign(socket, :tab, tab)}
  end

  def handle_event("select_persona", %{"persona" => persona}, socket) do
    {:noreply, assign(socket, :active_persona, persona)}
  end

  def handle_event("open_setup_modal", _params, socket) do
    {:noreply, assign(socket, :show_setup_modal, true)}
  end

  def handle_event("close_setup_modal", _params, socket) do
    {:noreply, assign(socket, :show_setup_modal, false)}
  end

  def handle_event("dismiss_toast", _params, socket) do
    {:noreply, assign(socket, :toast, nil)}
  end

  # --- Backend Connection & Sandbox Controls (inside Setup Modal) ---

  def handle_event("connect_rpc", %{"rpc_url" => url, "service_id" => sid_str, "core" => core_str}, socket) do
    sid = parse_int(sid_str, 7)
    core = parse_int(core_str, 0)

    case JamEngine.connect_rpc(String.trim(url), sid, core) do
      {:ok, snap} ->
        {:noreply,
         socket
         |> assign(:snap, snap)
         |> assign(:rpc_form_url, url)
         |> assign(:rpc_form_service_id, sid_str)
         |> assign(:rpc_form_core, core_str)
         |> assign(:show_setup_modal, false)
         |> put_toast(:ok, "Connected to live backend at #{url}.")}

      {:error, reason} ->
        {:noreply,
         socket
         |> assign(:rpc_form_url, url)
         |> put_toast(:error, "Could not reach backend at #{url} (#{inspect(reason)}). Continuing in Sandbox Mode.")}
    end
  end

  def handle_event("switch_local", _params, socket) do
    {:ok, snap} = JamEngine.switch_local()
    {:noreply, socket |> assign(:snap, snap) |> put_toast(:ok, "Switched to Sandbox Mode.")}
  end

  def handle_event("seed_demo", _params, socket) do
    {:ok, snap} = JamEngine.reset_and_seed()
    {:noreply, socket |> assign(:snap, snap) |> put_toast(:ok, "Demo market reset with sample BRL/BTC balances, open orders, and an active Pix escrow.")}
  end

  def handle_event("advance_slots", %{"n" => n_str}, socket) do
    n = parse_int(n_str, 100)
    {:ok, snap} = JamEngine.advance_slots(n)
    {:noreply, socket |> assign(:snap, snap) |> put_toast(:ok, "Fast-forwarded sandbox clock by +#{n} cycles.")}
  end

  # --- Tab 1: Trade (Order Book & Fair Single-Price Settlement) ---

  def handle_event("queue_order", params, socket) do
    account = params["account"] || socket.assigns.active_persona
    signer = if params["signer"] in [nil, ""], do: account, else: params["signer"]
    side = parse_int(params["side"], 0)
    base_asset = parse_int(params["base_asset"], 2)
    quote_asset = parse_int(params["quote_asset"], 1)
    qty = parse_int(params["qty"], 10)
    price_num = parse_int(params["price_num"], 500)

    {:ok, _entry} =
      JamEngine.queue_order(%{
        account: account,
        signer: signer,
        side: side,
        base_asset: base_asset,
        quote_asset: quote_asset,
        qty: max(qty, 1),
        price_num: max(price_num, 1),
        price_den: 1
      })

    side_lbl = if side == 0, do: "Buy", else: "Sell"
    base_sym = token_symbol(socket.assigns.snap.tokens, base_asset)
    quote_sym = token_symbol(socket.assigns.snap.tokens, quote_asset)

    {:noreply,
     socket
     |> assign(:snap, JamEngine.snapshot())
     |> put_toast(:ok, "#{side_lbl} order placed: #{qty} #{base_sym} at #{price_num} #{quote_sym}.")}
  end

  def handle_event("clear_pending_orders", _params, socket) do
    :ok = JamEngine.clear_pending_orders()
    {:noreply, socket |> assign(:snap, JamEngine.snapshot()) |> put_toast(:ok, "Cleared open order book.")}
  end

  def handle_event("execute_batch", params, socket) do
    base_asset = parse_int(params["base_asset"], 2)
    quote_asset = parse_int(params["quote_asset"], 1)
    fee_bps = parse_int(params["fee_bps"], 20)

    case JamEngine.execute_batch_auction(base_asset, quote_asset, fee_bps) do
      {:ok, rec} ->
        msg =
          if rec.receipt_kind == :ok do
            "Orders matched & settled at a single fair clearing price!"
          else
            rec.receipt_text
          end

        {:noreply,
         socket
         |> assign(:snap, JamEngine.snapshot())
         |> put_toast(rec.receipt_kind, msg)}

      {:error, :no_orders} ->
        {:noreply, put_toast(socket, :error, "Place at least one buy and one sell order first.")}

      {:error, reason} ->
        {:noreply, put_toast(socket, :error, "Could not settle orders: #{inspect(reason)}")}
    end
  end

  # --- Tab 2: Wallet & Assets ---

  def handle_event("create_token", params, socket) do
    symbol = String.trim(params["symbol"] || "USD") |> String.upcase()
    attestor_id = params["attestor"] || "attestor"
    initial_cap = parse_int(params["initial_cap"], 100_000)
    actor = socket.assigns.active_persona

    op =
      {:create_token,
       %{symbol: symbol, attestor: JamEngine.pubkey_for(attestor_id), initial_cap: initial_cap}}

    submit_and_toast(socket, actor, actor, op, "Asset #{symbol} created (reserve cap #{format_num(initial_cap)})")
  end

  def handle_event("set_cap", params, socket) do
    asset_id = parse_int(params["asset_id"], 1)
    new_cap = parse_int(params["new_cap"], 500_000)
    actor = socket.assigns.active_persona

    submit_and_toast(
      socket,
      actor,
      actor,
      {:set_cap, %{asset_id: asset_id, new_cap: new_cap}},
      "Reserve cap updated to #{format_num(new_cap)}"
    )
  end

  def handle_event("accept_asset", %{"asset_id" => id_str}, socket) do
    asset_id = parse_int(id_str, 1)
    actor = socket.assigns.active_persona
    sym = token_symbol(socket.assigns.snap.tokens, asset_id)

    submit_and_toast(socket, actor, actor, {:accept_asset, %{asset_id: asset_id}}, "Enabled #{sym} in wallet")
  end

  def handle_event("toggle_freeze_asset", %{"asset_id" => id_str, "frozen" => frozen_str}, socket) do
    asset_id = parse_int(id_str, 1)
    frozen = frozen_str == "true"
    actor = socket.assigns.active_persona
    sym = token_symbol(socket.assigns.snap.tokens, asset_id)

    submit_and_toast(
      socket,
      actor,
      actor,
      {:freeze_asset, %{asset_id: asset_id, frozen: frozen}},
      "#{if frozen, do: "Paused", else: "Resumed"} #{sym} transfers"
    )
  end

  def handle_event("mint_token", params, socket) do
    asset_id = parse_int(params["asset_id"], 1)
    to_persona = params["to"] || "alice"
    amount = parse_int(params["amount"], 1_000)
    actor = socket.assigns.active_persona
    sym = token_symbol(socket.assigns.snap.tokens, asset_id)

    op = {:mint, %{asset_id: asset_id, to: JamEngine.pubkey_for(to_persona), amount: amount}}
    submit_and_toast(socket, actor, actor, op, "Issued #{format_num(amount)} #{sym} to #{persona_name(socket, to_persona)}")
  end

  def handle_event("transfer_token", params, socket) do
    asset_id = parse_int(params["asset_id"], 1)
    to_persona = params["to"] || "bob"
    amount = parse_int(params["amount"], 500)
    actor = socket.assigns.active_persona
    sym = token_symbol(socket.assigns.snap.tokens, asset_id)

    op = {:transfer, %{asset_id: asset_id, to: JamEngine.pubkey_for(to_persona), amount: amount}}
    submit_and_toast(socket, actor, actor, op, "Sent #{format_num(amount)} #{sym} to #{persona_name(socket, to_persona)}")
  end

  # --- Tab 3: Pix Escrow ---

  def handle_event("open_deal", params, socket) do
    buyer = socket.assigns.active_persona
    seller = params["seller"] || "bob"
    oracle = params["oracle"] || "oracle"
    asset_id = parse_int(params["asset_id"], 1)
    amount = parse_int(params["amount"], 5_000)
    bond = parse_int(params["bond"], 500)
    offset = parse_int(params["deadline_offset"], 150)
    ref_str = String.trim(params["payment_ref"] || "PIX-#{socket.assigns.snap.slot}")
    sym = token_symbol(socket.assigns.snap.tokens, asset_id)

    op =
      {:open_deal,
       %{
         seller: JamEngine.pubkey_for(seller),
         oracle: JamEngine.pubkey_for(oracle),
         asset_id: asset_id,
         amount: amount,
         bond: bond,
         deadline_slot: socket.assigns.snap.slot + max(offset, 1),
         payment_ref: Crypto.blake2b_256(ref_str)
       }}

    submit_and_toast(socket, buyer, buyer, op, "Protected Pix deal created (#{format_num(amount)} #{sym}, ref #{ref_str})")
  end

  def handle_event("oracle_verdict", %{"deal_id" => id_str, "arrived" => arrived_str, "oracle" => oracle_persona}, socket) do
    deal_id = parse_int(id_str, 1)
    arrived = arrived_str == "true"

    submit_and_toast(
      socket,
      oracle_persona,
      oracle_persona,
      {:oracle_verdict, %{deal_id: deal_id, arrived: arrived}},
      if(arrived,
        do: "Pix payment confirmed for Deal ##{deal_id} — funds released to seller",
        else: "Pix payment failed for Deal ##{deal_id} — buyer refunded"
      )
    )
  end

  def handle_event("timeout_deal", %{"deal_id" => id_str}, socket) do
    deal_id = parse_int(id_str, 1)
    actor = socket.assigns.active_persona

    submit_and_toast(socket, actor, actor, {:timeout_deal, %{deal_id: deal_id}}, "Refund claimed for expired Deal ##{deal_id}")
  end

  # --- Tab 4: Security Vault ---

  def handle_event("set_policy", params, socket) do
    actor = socket.assigns.active_persona
    trader = params["trader_key"] || "trader"
    guardian = params["guardian"] || "guardian"
    daily_limit = parse_int(params["daily_limit"], 50_000)

    op =
      {:set_policy,
       %{
         trader_key: JamEngine.pubkey_for(trader),
         guardian: JamEngine.pubkey_for(guardian),
         daily_limit: daily_limit
       }}

    submit_and_toast(socket, actor, actor, op, "Security vault policy saved (daily limit #{format_num(daily_limit)})")
  end

  def handle_event("freeze_account", params, socket) do
    target = params["target"] || "alice"
    duration = parse_int(params["duration_slots"], 500)
    guardian = socket.assigns.active_persona

    op = {:freeze_account, %{target: JamEngine.pubkey_for(target), duration_slots: duration}}
    submit_and_toast(socket, guardian, guardian, op, "Emergency freeze activated on #{persona_name(socket, target)}'s account")
  end

  def handle_event("unfreeze_account", %{"target" => target}, socket) do
    guardian = socket.assigns.active_persona
    op = {:unfreeze_account, %{target: JamEngine.pubkey_for(target)}}
    submit_and_toast(socket, guardian, guardian, op, "Unfroze #{persona_name(socket, target)}'s account")
  end

  def handle_event("announce_upgrade", params, socket) do
    actor = socket.assigns.active_persona
    label = String.trim(params["version_tag"] || "jamx-v0.2.0")
    hash = Crypto.blake2b_256(label)

    submit_and_toast(
      socket,
      actor,
      actor,
      {:announce_upgrade, %{code_hash: hash}},
      "Scheduled protocol upgrade (#{label}) with mandatory public notice period"
    )
  end

  def handle_event("execute_upgrade", _params, socket) do
    actor = socket.assigns.active_persona
    submit_and_toast(socket, actor, actor, :execute_upgrade, "Activated scheduled protocol upgrade")
  end

  # --- Helpers ---

  defp submit_and_toast(socket, acct, signer, op, success_msg) do
    case JamEngine.submit_signed_op(acct, signer, op, success_msg) do
      {:ok, rec} ->
        msg = if rec.receipt_kind == :ok, do: success_msg, else: rec.receipt_text

        {:noreply,
         socket
         |> assign(:snap, JamEngine.snapshot())
         |> put_toast(rec.receipt_kind, msg)}

      {:error, reason} ->
        {:noreply, put_toast(socket, :error, "Request failed: #{inspect(reason)}")}
    end
  end

  defp put_toast(socket, kind, message) do
    assign(socket, :toast, %{kind: kind, message: message})
  end

  defp parse_int(nil, default), do: default
  defp parse_int("", default), do: default

  defp parse_int(str, default) when is_binary(str) do
    case Integer.parse(String.trim(str)) do
      {n, _} -> n
      :error -> default
    end
  end

  defp parse_int(n, _default) when is_integer(n), do: n

  defp token_symbol(tokens, id) do
    case Enum.find(tokens, &(&1.id == id)) do
      %{symbol: sym} -> sym
      _ -> "Asset ##{id}"
    end
  end

  defp persona_name(socket, id) do
    case Enum.find(socket.assigns.snap.personas, &(&1.id == id)) do
      %{label: lbl} -> lbl
      _ -> String.capitalize(to_string(id))
    end
  end

  defp format_num(n) when is_integer(n) do
    n
    |> Integer.to_string()
    |> String.reverse()
    |> String.replace(~r/(\d{3})(?=\d)/, "\\1,")
    |> String.reverse()
  end

  defp format_num(other), do: to_string(other)

  # --- Render ---

  @impl true
  def render(assigns) do
    active_acct =
      Map.get(assigns.snap.accounts, assigns.active_persona, %{
        nonce: 0,
        balances: %{},
        policy: %{frozen: false, daily_limit: 0, spent_today: 0, guardian_name: "none", trader_name: "none"}
      })

    active_persona_meta = Enum.find(assigns.snap.personas, &(&1.id == assigns.active_persona))

    bids =
      assigns.snap.pending_orders
      |> Enum.filter(&(&1.signed_order.order.side == 0))
      |> Enum.sort_by(&(-&1.signed_order.order.price_num / max(&1.signed_order.order.price_den, 1)))

    asks =
      assigns.snap.pending_orders
      |> Enum.filter(&(&1.signed_order.order.side == 1))
      |> Enum.sort_by(&(&1.signed_order.order.price_num / max(&1.signed_order.order.price_den, 1)))

    last_price =
      case assigns.snap.auctions do
        [latest | _] -> latest.clear_price
        [] -> nil
      end

    assigns =
      assigns
      |> assign(:active_acct, active_acct)
      |> assign(:active_persona_meta, active_persona_meta)
      |> assign(:bids, bids)
      |> assign(:asks, asks)
      |> assign(:last_price, last_price)

    ~H"""
    <div class="min-h-screen bg-slate-950 text-slate-100">
      <!-- Clean Consumer Exchange Header -->
      <header class="border-b border-slate-800/80 bg-slate-900/80 backdrop-blur sticky top-0 z-30">
        <div class="max-w-6xl mx-auto px-4 py-3.5 flex flex-wrap items-center justify-between gap-3">
          <div class="flex items-center gap-3">
            <div class="w-9 h-9 rounded-xl bg-gradient-to-br from-emerald-400 to-cyan-500 flex items-center justify-center font-black text-slate-950 text-lg shadow-lg shadow-emerald-500/20">
              JX
            </div>
            <div>
              <div class="flex items-center gap-2.5">
                <h1 class="text-lg font-bold tracking-tight text-white">JamX</h1>
                <span class="text-xs text-slate-400 hidden sm:inline">Non-Custodial Exchange</span>
              </div>
              <p class="text-[11px] text-slate-500">
                Your keys, your funds · Fair single-price batch matching
              </p>
            </div>
          </div>

          <div class="flex items-center gap-2.5 text-xs">
            <%= if @last_price do %>
              <div class="hidden md:flex items-center gap-2 px-3 py-1.5 rounded-lg bg-slate-950 border border-slate-800">
                <span class="text-slate-400">BTC / BRL</span>
                <span class="font-mono font-bold text-emerald-400"><%= @last_price %></span>
              </div>
            <% end %>

            <button phx-click="open_setup_modal"
              class={[
                "px-3 py-1.5 rounded-lg border font-medium flex items-center gap-2 transition",
                @snap.mode == :jamixir_rpc && "bg-emerald-500/15 border-emerald-500/40 text-emerald-300 hover:bg-emerald-500/25",
                @snap.mode != :jamixir_rpc && "bg-slate-800/80 border-slate-700 text-slate-200 hover:bg-slate-700"
              ]}>
              <span class={[
                "w-2 h-2 rounded-full",
                @snap.mode == :jamixir_rpc && "bg-emerald-400 animate-pulse",
                @snap.mode != :jamixir_rpc && "bg-amber-400"
              ]}></span>
              <span><%= if @snap.mode == :jamixir_rpc, do: "Live Network", else: "Sandbox Mode" %></span>
              <span class="text-slate-400 text-[11px]">· Setup</span>
            </button>
          </div>
        </div>
      </header>

      <div class="max-w-6xl mx-auto px-4 py-6 space-y-6">
        <!-- Toast Banner -->
        <%= if @toast do %>
          <div class={[
            "rounded-xl px-4 py-3 border flex items-center justify-between text-sm shadow-lg",
            @toast.kind == :ok && "bg-emerald-950/70 border-emerald-500/40 text-emerald-200",
            @toast.kind != :ok && "bg-rose-950/70 border-rose-500/40 text-rose-200"
          ]}>
            <div class="flex items-center gap-2.5">
              <span class="font-bold"><%= if @toast.kind == :ok, do: "✓", else: "!" %></span>
              <span><%= @toast.message %></span>
            </div>
            <button phx-click="dismiss_toast" class="text-slate-400 hover:text-white px-2">✕</button>
          </div>
        <% end %>

        <!-- Account Switcher & Portfolio Strip -->
        <section class="rounded-2xl bg-slate-900/70 border border-slate-800 p-4 space-y-4">
          <div class="flex flex-wrap items-center justify-between gap-2">
            <span class="text-xs font-medium text-slate-400">Active Demo Account</span>
            <div class="flex flex-wrap gap-1.5">
              <%= for p <- @snap.personas do %>
                <button phx-click="select_persona" phx-value-persona={p.id}
                  class={[
                    "px-3 py-1.5 rounded-lg text-xs font-medium border transition",
                    @active_persona == p.id && "bg-emerald-500 text-slate-950 border-emerald-400 font-bold shadow shadow-emerald-500/20",
                    @active_persona != p.id && "bg-slate-950/80 text-slate-300 border-slate-800 hover:border-slate-600"
                  ]}>
                  <%= p.label %>
                </button>
              <% end %>
            </div>
          </div>

          <div class="grid grid-cols-1 md:grid-cols-3 gap-3">
            <div class="rounded-xl bg-slate-950/80 border border-slate-800/80 p-3.5">
              <div class="text-xs text-slate-400">Signed In As</div>
              <div class="text-base font-bold text-white mt-0.5"><%= @active_persona_meta.label %></div>
              <div class="text-xs text-slate-400 mt-0.5"><%= @active_persona_meta.role %></div>
            </div>

            <div class="rounded-xl bg-slate-950/80 border border-slate-800/80 p-3.5">
              <div class="text-xs text-slate-400 mb-2">Available Balances</div>
              <div class="flex flex-wrap gap-2">
                <%= if map_size(@active_acct.balances) == 0 do %>
                  <span class="text-xs text-slate-500">No assets enabled yet</span>
                <% else %>
                  <%= for {tid, info} <- Enum.sort(@active_acct.balances) do %>
                    <div class="px-2.5 py-1.5 rounded-lg bg-slate-900 border border-slate-800 text-xs flex items-center gap-2">
                      <span class="font-mono font-bold text-white"><%= format_num(info.balance) %></span>
                      <span class="text-emerald-400 font-semibold"><%= info.symbol %></span>
                      <%= unless info.accepted do %>
                        <button phx-click="accept_asset" phx-value-asset_id={tid}
                          class="text-[10px] px-1.5 py-0.5 rounded bg-amber-500/20 text-amber-300 hover:bg-amber-500/30">
                          Enable
                        </button>
                      <% end %>
                    </div>
                  <% end %>
                <% end %>
              </div>
            </div>

            <div class="rounded-xl bg-slate-950/80 border border-slate-800/80 p-3.5 text-xs space-y-1.5">
              <div class="flex items-center justify-between">
                <span class="text-slate-400">Account Protection</span>
                <%= if @active_acct.policy.frozen do %>
                  <span class="px-2 py-0.5 rounded-full bg-rose-500/20 text-rose-300 font-semibold">FROZEN</span>
                <% else %>
                  <span class="px-2 py-0.5 rounded-full bg-emerald-500/15 text-emerald-300 font-semibold">Active</span>
                <% end %>
              </div>
              <div class="flex items-center justify-between">
                <span class="text-slate-400">Guardian:</span>
                <span class="text-slate-200 capitalize"><%= @active_acct.policy.guardian_name %></span>
              </div>
              <div class="flex items-center justify-between">
                <span class="text-slate-400">Daily Spend Limit:</span>
                <span class="text-slate-200 font-mono">
                  <%= if @active_acct.policy.daily_limit > 0, do: "#{format_num(@active_acct.policy.spent_today)} / #{format_num(@active_acct.policy.daily_limit)}", else: "No limit set" %>
                </span>
              </div>
            </div>
          </div>
        </section>

        <!-- 4 Consumer-Friendly Navigation Tabs -->
        <nav class="flex flex-wrap gap-2 border-b border-slate-800 pb-3">
          <%= for {id, label, badge} <- [
            {"trade", "Trade", length(@snap.pending_orders)},
            {"wallet", "Wallet & Assets", length(@snap.tokens)},
            {"escrow", "Pix Escrow", length(@snap.deals)},
            {"vault", "Security Vault", nil}
          ] do %>
            <button phx-click="switch_tab" phx-value-tab={id}
              class={[
                "px-4 py-2 rounded-xl text-sm font-medium border transition flex items-center gap-2",
                @tab == id && "bg-slate-800 text-white border-emerald-500/60 shadow-sm",
                @tab != id && "bg-slate-900/40 text-slate-400 border-slate-800/80 hover:text-slate-200 hover:bg-slate-900"
              ]}>
              <span><%= label %></span>
              <%= if badge && badge > 0 do %>
                <span class="px-1.5 py-0.5 text-[11px] font-mono rounded-md bg-slate-950 text-emerald-400"><%= badge %></span>
              <% end %>
            </button>
          <% end %>
        </nav>

        <!-- TAB 1: TRADE -->
        <%= if @tab == "trade" do %>
          <div class="grid grid-cols-1 lg:grid-cols-3 gap-5">
            <div class="lg:col-span-2 space-y-5">
              <div class="rounded-2xl bg-slate-900/70 border border-slate-800 p-5 space-y-4">
                <div class="flex flex-wrap items-center justify-between gap-3">
                  <div>
                    <h2 class="text-base font-bold text-white">Order Book (BTC / BRL)</h2>
                    <p class="text-xs text-slate-400">
                      Orders settle together at one fair clearing price — no front-running or hidden spreads.
                    </p>
                  </div>
                  <div class="flex items-center gap-2">
                    <button phx-click="clear_pending_orders"
                      class="px-3 py-2 rounded-xl text-xs bg-slate-800 hover:bg-slate-700 text-slate-300 border border-slate-700">
                      Clear
                    </button>
                    <button phx-click="execute_batch" phx-value-base_asset="2" phx-value-quote_asset="1" phx-value-fee_bps="20"
                      class="px-4 py-2 rounded-xl text-xs font-bold bg-gradient-to-r from-emerald-500 to-cyan-500 hover:from-emerald-400 hover:to-cyan-400 text-slate-950 shadow-lg shadow-emerald-500/20 transition">
                      Match & Settle Orders
                    </button>
                  </div>
                </div>

                <div class="grid grid-cols-1 md:grid-cols-2 gap-4">
                  <div class="rounded-xl bg-slate-950/90 border border-emerald-500/20 p-3.5">
                    <div class="text-xs font-semibold text-emerald-400 uppercase tracking-wider mb-2 flex justify-between">
                      <span>Buy Orders</span>
                      <span><%= length(@bids) %> open</span>
                    </div>
                    <%= if @bids == [] do %>
                      <p class="text-xs text-slate-500 py-5 text-center">No open buy orders</p>
                    <% else %>
                      <div class="space-y-1.5 font-mono text-xs">
                        <%= for entry <- @bids do %>
                          <% o = entry.signed_order.order %>
                          <div class="flex items-center justify-between px-3 py-2 rounded-lg bg-emerald-500/10 border border-emerald-500/20">
                            <span class="text-slate-200 font-sans font-medium capitalize"><%= entry.account_persona %></span>
                            <span class="text-emerald-300"><%= o.qty %> <%= token_symbol(@snap.tokens, o.base_asset) %></span>
                            <span class="text-white font-bold"><%= o.price_num %> <%= token_symbol(@snap.tokens, o.quote_asset) %></span>
                          </div>
                        <% end %>
                      </div>
                    <% end %>
                  </div>

                  <div class="rounded-xl bg-slate-950/90 border border-rose-500/20 p-3.5">
                    <div class="text-xs font-semibold text-rose-400 uppercase tracking-wider mb-2 flex justify-between">
                      <span>Sell Orders</span>
                      <span><%= length(@asks) %> open</span>
                    </div>
                    <%= if @asks == [] do %>
                      <p class="text-xs text-slate-500 py-5 text-center">No open sell orders</p>
                    <% else %>
                      <div class="space-y-1.5 font-mono text-xs">
                        <%= for entry <- @asks do %>
                          <% o = entry.signed_order.order %>
                          <div class="flex items-center justify-between px-3 py-2 rounded-lg bg-rose-500/10 border border-rose-500/20">
                            <span class="text-slate-200 font-sans font-medium capitalize"><%= entry.account_persona %></span>
                            <span class="text-rose-300"><%= o.qty %> <%= token_symbol(@snap.tokens, o.base_asset) %></span>
                            <span class="text-white font-bold"><%= o.price_num %> <%= token_symbol(@snap.tokens, o.quote_asset) %></span>
                          </div>
                        <% end %>
                      </div>
                    <% end %>
                  </div>
                </div>
              </div>

              <!-- Recent Trades -->
              <div class="rounded-2xl bg-slate-900/70 border border-slate-800 p-5">
                <h3 class="text-sm font-bold text-white mb-3">Recent Settled Batches</h3>
                <%= if @snap.auctions == [] do %>
                  <p class="text-xs text-slate-500">No completed trades yet.</p>
                <% else %>
                  <div class="overflow-x-auto">
                    <table class="w-full text-xs">
                      <thead class="text-slate-400 border-b border-slate-800 text-left">
                        <tr>
                          <th class="py-2">Batch</th>
                          <th class="py-2">Market</th>
                          <th class="py-2">Clearing Price</th>
                          <th class="py-2">Volume Traded</th>
                          <th class="py-2">Matched Orders</th>
                        </tr>
                      </thead>
                      <tbody class="divide-y divide-slate-800/60 font-mono">
                        <%= for au <- @snap.auctions do %>
                          <tr>
                            <td class="py-2.5 text-emerald-400 font-bold">#<%= au.round_id %></td>
                            <td class="py-2.5 text-white font-sans font-medium"><%= token_symbol(@snap.tokens, au.base_asset) %> / <%= token_symbol(@snap.tokens, au.quote_asset) %></td>
                            <td class="py-2.5 text-cyan-300 font-bold"><%= au.clear_price %> <%= token_symbol(@snap.tokens, au.quote_asset) %></td>
                            <td class="py-2.5 text-white"><%= format_num(au.matched_volume) %> <%= token_symbol(@snap.tokens, au.base_asset) %></td>
                            <td class="py-2.5 text-slate-300"><%= au.fills_count %></td>
                          </tr>
                        <% end %>
                      </tbody>
                    </table>
                  </div>
                <% end %>
              </div>
            </div>

            <!-- Place Order Card -->
            <div class="rounded-2xl bg-slate-900/70 border border-slate-800 p-5 h-fit">
              <h3 class="text-sm font-bold text-white mb-1">Place Limit Order</h3>
              <p class="text-xs text-slate-400 mb-4">
                Trading from <span class="text-emerald-400 font-semibold"><%= @active_persona_meta.label %></span>'s account.
              </p>
              <form phx-submit="queue_order" class="space-y-3 text-xs">
                <input type="hidden" name="account" value={@active_persona} />
                <div>
                  <label class="block text-slate-400 mb-1">Action</label>
                  <select name="side" class="w-full px-3 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white">
                    <option value="0">Buy</option>
                    <option value="1">Sell</option>
                  </select>
                </div>
                <div class="grid grid-cols-2 gap-2">
                  <div>
                    <label class="block text-slate-400 mb-1">Asset</label>
                    <select name="base_asset" class="w-full px-2.5 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white">
                      <%= for t <- @snap.tokens do %>
                        <option value={t.id} selected={t.id == 2}><%= t.symbol %></option>
                      <% end %>
                    </select>
                  </div>
                  <div>
                    <label class="block text-slate-400 mb-1">Priced In</label>
                    <select name="quote_asset" class="w-full px-2.5 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white">
                      <%= for t <- @snap.tokens do %>
                        <option value={t.id} selected={t.id == 1}><%= t.symbol %></option>
                      <% end %>
                    </select>
                  </div>
                </div>
                <div class="grid grid-cols-2 gap-2">
                  <div>
                    <label class="block text-slate-400 mb-1">Quantity</label>
                    <input type="number" name="qty" value="10" min="1"
                      class="w-full px-3 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white font-mono" />
                  </div>
                  <div>
                    <label class="block text-slate-400 mb-1">Limit Price</label>
                    <input type="number" name="price_num" value="515" min="1"
                      class="w-full px-3 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white font-mono" />
                  </div>
                </div>
                <div>
                  <label class="block text-slate-400 mb-1">Authorization</label>
                  <select name="signer" class="w-full px-3 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white">
                    <option value={@active_persona}>Owner Key (<%= @active_persona_meta.label %>)</option>
                    <option value="trader">Delegated Trading Bot</option>
                  </select>
                </div>
                <button type="submit"
                  class="w-full py-2.5 rounded-xl bg-emerald-500 hover:bg-emerald-400 text-slate-950 font-bold transition">
                  Place Order
                </button>
              </form>
            </div>
          </div>
        <% end %>

        <!-- TAB 2: WALLET & ASSETS -->
        <%= if @tab == "wallet" do %>
          <div class="space-y-5">
            <div class="rounded-2xl bg-slate-900/70 border border-slate-800 p-5">
              <h2 class="text-base font-bold text-white mb-1">Registered Assets & Audited Reserves</h2>
              <p class="text-xs text-slate-400 mb-4">
                Issuers can never mint above the independent Auditor's reserve cap and can never move your funds.
              </p>
              <div class="overflow-x-auto">
                <table class="w-full text-xs">
                  <thead class="text-slate-400 border-b border-slate-800 text-left">
                    <tr>
                      <th class="py-2">Asset</th>
                      <th class="py-2">Issuer</th>
                      <th class="py-2">Auditor</th>
                      <th class="py-2">Circulating / Reserve Cap</th>
                      <th class="py-2">Status</th>
                      <th class="py-2 text-right">Actions</th>
                    </tr>
                  </thead>
                  <tbody class="divide-y divide-slate-800/60">
                    <%= for t <- @snap.tokens do %>
                      <% pct = if t.mint_cap > 0, do: min(round(t.supply * 100 / t.mint_cap), 100), else: 0 %>
                      <tr>
                        <td class="py-3 text-white font-bold"><%= t.symbol %></td>
                        <td class="py-3 text-emerald-300 capitalize"><%= t.issuer_name %></td>
                        <td class="py-3 text-amber-300 capitalize"><%= t.attestor_name %></td>
                        <td class="py-3 font-mono">
                          <div class="flex items-center gap-2">
                            <span><%= format_num(t.supply) %> / <%= format_num(t.mint_cap) %></span>
                            <div class="w-24 h-1.5 rounded-full bg-slate-800 overflow-hidden">
                              <div class="h-full bg-emerald-400" style={"width: #{pct}%"}></div>
                            </div>
                          </div>
                        </td>
                        <td class="py-3">
                          <%= if t.frozen do %>
                            <span class="px-2 py-0.5 rounded-full bg-rose-500/20 text-rose-300 font-medium">Paused</span>
                          <% else %>
                            <span class="px-2 py-0.5 rounded-full bg-emerald-500/15 text-emerald-300 font-medium">Active</span>
                          <% end %>
                        </td>
                        <td class="py-3 text-right space-x-1.5">
                          <button phx-click="accept_asset" phx-value-asset_id={t.id}
                            class="px-2.5 py-1 rounded-lg bg-sky-500/20 hover:bg-sky-500/30 text-sky-300 border border-sky-500/30">
                            Enable
                          </button>
                          <button phx-click="toggle_freeze_asset" phx-value-asset_id={t.id} phx-value-frozen={to_string(!t.frozen)}
                            class="px-2.5 py-1 rounded-lg bg-rose-500/20 hover:bg-rose-500/30 text-rose-300 border border-rose-500/30">
                            <%= if t.frozen, do: "Resume", else: "Pause" %>
                          </button>
                        </td>
                      </tr>
                    <% end %>
                  </tbody>
                </table>
              </div>
            </div>

            <div class="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-4 gap-4 text-xs">
              <form phx-submit="transfer_token" class="rounded-2xl bg-slate-900/70 border border-slate-800 p-4 space-y-2.5">
                <h3 class="font-bold text-white text-sm">Send Funds</h3>
                <p class="text-slate-400">Instant transfer subject to daily spend limit & vault lock.</p>
                <select name="asset_id" class="w-full px-2.5 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white">
                  <%= for t <- @snap.tokens do %>
                    <option value={t.id}><%= t.symbol %></option>
                  <% end %>
                </select>
                <select name="to" class="w-full px-2.5 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white">
                  <%= for p <- @snap.personas do %>
                    <option value={p.id} selected={p.id == "bob"}>To: <%= p.label %></option>
                  <% end %>
                </select>
                <input type="number" name="amount" value="5000"
                  class="w-full px-2.5 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white font-mono" />
                <button type="submit" class="w-full py-2 rounded-xl bg-emerald-500 hover:bg-emerald-400 text-slate-950 font-bold">
                  Send Transfer
                </button>
              </form>

              <form phx-submit="mint_token" class="rounded-2xl bg-slate-900/70 border border-slate-800 p-4 space-y-2.5">
                <h3 class="font-bold text-white text-sm">Issue / Mint Funds</h3>
                <p class="text-slate-400">Switch to <strong class="text-emerald-300">Bank</strong> to issue within reserve cap.</p>
                <select name="asset_id" class="w-full px-2.5 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white">
                  <%= for t <- @snap.tokens do %>
                    <option value={t.id}><%= t.symbol %></option>
                  <% end %>
                </select>
                <select name="to" class="w-full px-2.5 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white">
                  <%= for p <- @snap.personas do %>
                    <option value={p.id} selected={p.id == "alice"}>To: <%= p.label %></option>
                  <% end %>
                </select>
                <input type="number" name="amount" value="25000"
                  class="w-full px-2.5 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white font-mono" />
                <button type="submit" class="w-full py-2 rounded-xl bg-cyan-500/20 hover:bg-cyan-500/30 text-cyan-300 border border-cyan-500/40 font-bold">
                  Mint Funds
                </button>
              </form>

              <form phx-submit="set_cap" class="rounded-2xl bg-slate-900/70 border border-slate-800 p-4 space-y-2.5">
                <h3 class="font-bold text-white text-sm">Update Reserve Cap</h3>
                <p class="text-slate-400">Switch to <strong class="text-amber-300">Auditor</strong> to adjust the cap.</p>
                <select name="asset_id" class="w-full px-2.5 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white">
                  <%= for t <- @snap.tokens do %>
                    <option value={t.id}><%= t.symbol %></option>
                  <% end %>
                </select>
                <input type="number" name="new_cap" value="2000000"
                  class="w-full px-2.5 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white font-mono" />
                <button type="submit" class="w-full py-2 rounded-xl bg-amber-500/20 hover:bg-amber-500/30 text-amber-300 border border-amber-500/40 font-bold">
                  Set Reserve Cap
                </button>
              </form>

              <form phx-submit="create_token" class="rounded-2xl bg-slate-900/70 border border-slate-800 p-4 space-y-2.5">
                <h3 class="font-bold text-white text-sm">Create New Asset</h3>
                <p class="text-slate-400">Issued by <strong class="text-emerald-300"><%= @active_persona_meta.label %></strong>.</p>
                <input type="text" name="symbol" value="USDX" placeholder="Symbol (e.g. USDX)"
                  class="w-full px-2.5 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white font-mono" />
                <select name="attestor" class="w-full px-2.5 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white">
                  <option value="attestor">Auditor: Auditor</option>
                  <option value="bank">Auditor: Bank</option>
                </select>
                <input type="number" name="initial_cap" value="500000" placeholder="Initial Cap"
                  class="w-full px-2.5 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white font-mono" />
                <button type="submit" class="w-full py-2 rounded-xl bg-slate-800 hover:bg-slate-700 text-white border border-slate-700 font-bold">
                  Create Asset
                </button>
              </form>
            </div>
          </div>
        <% end %>

        <!-- TAB 3: PIX ESCROW -->
        <%= if @tab == "escrow" do %>
          <div class="grid grid-cols-1 lg:grid-cols-3 gap-5">
            <div class="lg:col-span-2 rounded-2xl bg-slate-900/70 border border-slate-800 p-5">
              <h2 class="text-base font-bold text-white mb-1">Protected Pix Escrow Deals</h2>
              <p class="text-xs text-slate-400 mb-4">
                Funds are held safely in escrow alongside a seller deposit until the Pix payment is confirmed — or refunded automatically if it fails or expires.
              </p>

              <%= if @snap.deals == [] do %>
                <p class="text-xs text-slate-500">No active deals yet.</p>
              <% else %>
                <div class="space-y-3">
                  <%= for d <- @snap.deals do %>
                    <div class="rounded-xl bg-slate-950/90 border border-slate-800 p-4 flex flex-wrap items-center justify-between gap-3 text-xs">
                      <div class="space-y-1">
                        <div class="flex items-center gap-2">
                          <span class="text-white font-bold text-sm">Deal #<%= d.id %></span>
                          <span class={[
                            "px-2.5 py-0.5 rounded-full text-[11px] font-medium",
                            d.status == 0 && "bg-amber-500/20 text-amber-300",
                            d.status == 1 && "bg-emerald-500/20 text-emerald-300",
                            d.status == 2 && "bg-rose-500/20 text-rose-300"
                          ]}>
                            <%= d.status_label %>
                          </span>
                        </div>
                        <div class="text-slate-300">
                          Buyer <strong class="text-sky-300 capitalize"><%= d.buyer_name %></strong> →
                          Seller <strong class="text-violet-300 capitalize"><%= d.seller_name %></strong> ·
                          Amount: <strong class="text-white font-mono"><%= format_num(d.amount) %> <%= token_symbol(@snap.tokens, d.asset_id) %></strong>
                          (Seller Deposit: <strong class="text-amber-300 font-mono"><%= format_num(d.bond) %></strong>)
                        </div>
                        <div class="text-slate-500 font-mono text-[11px]">
                          Verifier: <%= d.oracle_name %> · Reference: <%= d.ref_hex %>
                        </div>
                      </div>

                      <%= if d.status == 0 do %>
                        <div class="flex flex-wrap gap-2">
                          <button phx-click="oracle_verdict" phx-value-deal_id={d.id} phx-value-arrived="true" phx-value-oracle={d.oracle_name}
                            class="px-3 py-1.5 rounded-lg bg-emerald-500/20 hover:bg-emerald-500/30 text-emerald-300 border border-emerald-500/40 font-semibold">
                            Confirm Pix Received ✓
                          </button>
                          <button phx-click="oracle_verdict" phx-value-deal_id={d.id} phx-value-arrived="false" phx-value-oracle={d.oracle_name}
                            class="px-3 py-1.5 rounded-lg bg-rose-500/20 hover:bg-rose-500/30 text-rose-300 border border-rose-500/40 font-semibold">
                            Mark Failed ✗
                          </button>
                          <button phx-click="timeout_deal" phx-value-deal_id={d.id}
                            class="px-3 py-1.5 rounded-lg bg-slate-800 hover:bg-slate-700 text-slate-300 border border-slate-700">
                            Claim Refund
                          </button>
                        </div>
                      <% end %>
                    </div>
                  <% end %>
                </div>
              <% end %>
            </div>

            <form phx-submit="open_deal" class="rounded-2xl bg-slate-900/70 border border-slate-800 p-5 space-y-3 text-xs h-fit">
              <h3 class="text-sm font-bold text-white">Start Protected Pix Deal</h3>
              <p class="text-slate-400">Buyer: <strong class="text-emerald-300"><%= @active_persona_meta.label %></strong></p>
              <div class="grid grid-cols-2 gap-2">
                <div>
                  <label class="block text-slate-400 mb-1">Seller</label>
                  <select name="seller" class="w-full px-2.5 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white">
                    <option value="bob">Bob</option>
                    <option value="alice">Alice</option>
                  </select>
                </div>
                <div>
                  <label class="block text-slate-400 mb-1">Payment Verifier</label>
                  <select name="oracle" class="w-full px-2.5 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white">
                    <option value="oracle">Pix Verifier</option>
                    <option value="attestor">Auditor</option>
                  </select>
                </div>
              </div>
              <div>
                <label class="block text-slate-400 mb-1">Asset</label>
                <select name="asset_id" class="w-full px-2.5 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white">
                  <%= for t <- @snap.tokens do %>
                    <option value={t.id}><%= t.symbol %></option>
                  <% end %>
                </select>
              </div>
              <div class="grid grid-cols-2 gap-2">
                <div>
                  <label class="block text-slate-400 mb-1">Amount</label>
                  <input type="number" name="amount" value="8000"
                    class="w-full px-2.5 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white font-mono" />
                </div>
                <div>
                  <label class="block text-slate-400 mb-1">Seller Deposit</label>
                  <input type="number" name="bond" value="800"
                    class="w-full px-2.5 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white font-mono" />
                </div>
              </div>
              <div>
                <label class="block text-slate-400 mb-1">Pix E2E Reference</label>
                <input type="text" name="payment_ref" value={"PIX-#{@snap.slot}"}
                  class="w-full px-2.5 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white font-mono" />
              </div>
              <input type="hidden" name="deadline_offset" value="150" />
              <button type="submit" class="w-full py-2.5 rounded-xl bg-cyan-500 hover:bg-cyan-400 text-slate-950 font-bold transition">
                Lock Escrow Deal
              </button>
            </form>
          </div>
        <% end %>

        <!-- TAB 4: SECURITY VAULT -->
        <%= if @tab == "vault" do %>
          <div class="grid grid-cols-1 md:grid-cols-3 gap-5 text-xs">
            <form phx-submit="set_policy" class="rounded-2xl bg-slate-900/70 border border-slate-800 p-5 space-y-3">
              <h3 class="text-sm font-bold text-white">Bank-Grade Account Security</h3>
              <p class="text-slate-400">
                Separate your roles: a Trading Bot can trade without withdrawing, and a Guardian can freeze your account in an emergency without ever spending your funds.
              </p>
              <div>
                <label class="block text-slate-400 mb-1">Delegated Trading Account</label>
                <select name="trader_key" class="w-full px-2.5 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white">
                  <option value="trader">Trading Bot</option>
                  <option value="bob">Bob</option>
                </select>
              </div>
              <div>
                <label class="block text-slate-400 mb-1">Emergency Guardian</label>
                <select name="guardian" class="w-full px-2.5 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white">
                  <option value="guardian">Guardian</option>
                  <option value="bank">Bank</option>
                </select>
              </div>
              <div>
                <label class="block text-slate-400 mb-1">Daily Spending Limit (0 = no limit)</label>
                <input type="number" name="daily_limit" value="50000"
                  class="w-full px-2.5 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white font-mono" />
              </div>
              <button type="submit" class="w-full py-2.5 rounded-xl bg-emerald-500 hover:bg-emerald-400 text-slate-950 font-bold">
                Save Protection Policy
              </button>
            </form>

            <div class="rounded-2xl bg-slate-900/70 border border-slate-800 p-5 space-y-3">
              <h3 class="text-sm font-bold text-white">Emergency Account Freeze</h3>
              <p class="text-slate-400">
                Switch active account to <strong class="text-rose-300">Guardian</strong> to instantly freeze or unfreeze a protected user's funds.
              </p>
              <form phx-submit="freeze_account" class="space-y-2.5">
                <select name="target" class="w-full px-2.5 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white">
                  <option value="alice">Protected Account: Alice</option>
                  <option value="bob">Protected Account: Bob</option>
                </select>
                <input type="hidden" name="duration_slots" value="500" />
                <button type="submit" class="w-full py-2.5 rounded-xl bg-rose-500/20 hover:bg-rose-500/30 text-rose-300 border border-rose-500/40 font-bold">
                  Emergency Freeze Account
                </button>
              </form>
              <button phx-click="unfreeze_account" phx-value-target="alice"
                class="w-full py-2 rounded-xl bg-slate-800 hover:bg-slate-700 text-slate-200 border border-slate-700 font-medium">
                Unfreeze Alice
              </button>
            </div>

            <div class="rounded-2xl bg-slate-900/70 border border-slate-800 p-5 space-y-3">
              <h3 class="text-sm font-bold text-white">Transparent Upgrade Timelock</h3>
              <p class="text-slate-400">
                No silent updates: every exchange upgrade requires a public waiting period before taking effect so users can always inspect changes first.
              </p>
              <%= if @snap.upgrade do %>
                <div class="p-3 rounded-xl bg-cyan-950/50 border border-cyan-500/30 space-y-1">
                  <div class="text-cyan-300 font-semibold">Pending Upgrade Scheduled</div>
                  <div class="font-mono text-[11px] text-slate-300">Fingerprint: <%= @snap.upgrade.code_hash_short %></div>
                  <div class="text-slate-400">Ready at cycle <%= @snap.upgrade.activate_slot %> (current: <%= @snap.slot %>)</div>
                </div>
              <% end %>
              <form phx-submit="announce_upgrade" class="space-y-2">
                <input type="text" name="version_tag" value="jamx-v0.2.0"
                  class="w-full px-2.5 py-2 rounded-lg bg-slate-950 border border-slate-700 text-white font-mono" />
                <button type="submit" class="w-full py-2 rounded-xl bg-cyan-500/20 hover:bg-cyan-500/30 text-cyan-300 border border-cyan-500/40 font-bold">
                  Announce Upgrade
                </button>
              </form>
              <button phx-click="execute_upgrade"
                class="w-full py-2 rounded-xl bg-amber-500/20 hover:bg-amber-500/30 text-amber-300 border border-amber-500/40 font-bold">
                Activate Scheduled Upgrade
              </button>
            </div>
          </div>
        <% end %>
      </div>

      <!-- Backend & Setup Modal (All JAM details neatly tucked here!) -->
      <%= if @show_setup_modal do %>
        <div class="fixed inset-0 z-50 bg-slate-950/80 backdrop-blur-sm flex items-center justify-center p-4"
          phx-window-keydown="close_setup_modal" phx-key="escape">
          <div class="w-full max-w-2xl max-h-[90vh] overflow-y-auto rounded-2xl bg-slate-900 border border-slate-700 shadow-2xl p-6 space-y-5 text-xs">
            <div class="flex items-start justify-between gap-4 border-b border-slate-800 pb-4">
              <div>
                <h2 class="text-base font-bold text-white">Backend Connection & Setup</h2>
                <p class="text-slate-400 mt-1">
                  JamX runs transparently on a decentralized JAM backend. All you need in production is <strong class="text-slate-200">any single JAM JIP-2 JSON-RPC endpoint</strong> reachable over HTTP and your deployed Service ID.
                </p>
              </div>
              <button phx-click="close_setup_modal" class="text-slate-400 hover:text-white text-base px-2">✕</button>
            </div>

            <!-- Live RPC Connection Form -->
            <form phx-submit="connect_rpc" class="rounded-xl bg-slate-950/90 border border-slate-800 p-4 space-y-3">
              <div class="flex items-center justify-between">
                <span class="font-semibold text-white">Connect to a Live JAM RPC Endpoint</span>
                <span class={[
                  "px-2 py-0.5 rounded-full text-[11px] font-medium",
                  @snap.mode == :jamixir_rpc && "bg-emerald-500/20 text-emerald-300",
                  @snap.mode != :jamixir_rpc && "bg-amber-500/20 text-amber-300"
                ]}>
                  <%= if @snap.mode == :jamixir_rpc, do: "Connected to Live RPC", else: "Running in Local Sandbox" %>
                </span>
              </div>

              <div class="grid grid-cols-1 sm:grid-cols-6 gap-2">
                <div class="sm:col-span-4">
                  <label class="block text-slate-400 mb-1">JAM JIP-2 RPC URL</label>
                  <input type="text" name="rpc_url" value={@rpc_form_url}
                    class="w-full px-3 py-2 rounded-lg bg-slate-900 border border-slate-700 text-white font-mono" />
                </div>
                <div>
                  <label class="block text-slate-400 mb-1">Service ID</label>
                  <input type="number" name="service_id" value={@rpc_form_service_id}
                    class="w-full px-2.5 py-2 rounded-lg bg-slate-900 border border-slate-700 text-white font-mono" />
                </div>
                <div>
                  <label class="block text-slate-400 mb-1">Core</label>
                  <input type="number" name="core" value={@rpc_form_core}
                    class="w-full px-2.5 py-2 rounded-lg bg-slate-900 border border-slate-700 text-white font-mono" />
                </div>
              </div>

              <div class="flex flex-wrap items-center gap-2 pt-1">
                <button type="submit"
                  class="px-4 py-2 rounded-lg bg-emerald-500 hover:bg-emerald-400 text-slate-950 font-bold">
                  Connect Live RPC
                </button>
                <%= if @snap.mode == :jamixir_rpc do %>
                  <button type="button" phx-click="switch_local"
                    class="px-3 py-2 rounded-lg bg-slate-800 hover:bg-slate-700 text-slate-200 border border-slate-700">
                    Switch to Sandbox
                  </button>
                <% else %>
                  <button type="button" phx-click="seed_demo"
                    class="px-3 py-2 rounded-lg bg-slate-800 hover:bg-slate-700 text-slate-200 border border-slate-700">
                    Reset Demo Data
                  </button>
                  <button type="button" phx-click="advance_slots" phx-value-n="100"
                    class="px-3 py-2 rounded-lg bg-slate-800 hover:bg-slate-700 text-slate-200 border border-slate-700">
                    Fast-Forward Clock (+100)
                  </button>
                <% end %>
              </div>
            </form>

            <!-- Quickstart: How to run your own JAM backend -->
            <div class="rounded-xl bg-slate-950/90 border border-slate-800 p-4 space-y-3">
              <div class="font-semibold text-white">How to Run Your Own JAM Backend (2 Commands)</div>
              <div class="space-y-2 text-slate-300">
                <div>
                  <div class="text-slate-400 mb-1">1. Launch a local 6-node Jamixir network with <strong class="text-white">jamboree</strong> (exposes JIP-2 RPC on <code class="text-emerald-400">127.0.0.1:19800</code>):</div>
                  <pre class="p-2.5 rounded-lg bg-slate-900 border border-slate-800 font-mono text-[11px] overflow-x-auto text-emerald-300"><%= "jamboree --nodes 6 --cmd 'cd ~/jamixir && ./node.sh {i}'" %></pre>
                </div>
                <div>
                  <div class="text-slate-400 mb-1">2. Deploy the compiled <code class="text-cyan-300">JamXService</code> in pure Elixir (no external CLI needed):</div>
                  <pre class="p-2.5 rounded-lg bg-slate-900 border border-slate-800 font-mono text-[11px] overflow-x-auto text-cyan-300">mix jam.deploy priv/jam/jam_x_service.jam --rpc http://127.0.0.1:19800/rpc</pre>
                </div>
                <div class="text-slate-400">
                  3. Paste the printed <strong class="text-white">Service ID</strong> above and click <strong class="text-white">Connect Live RPC</strong>. No node needs to run on this machine — any remote JIP-2 RPC URL works.
                </div>
              </div>
            </div>

            <!-- Collapsible Developer / Protocol Inspector -->
            <details class="rounded-xl bg-slate-950/90 border border-slate-800 p-4">
              <summary class="cursor-pointer font-semibold text-slate-200 select-none">
                Developer Inspector (Compiled .jam Blob, Work Packages & Storage KV)
              </summary>
              <div class="mt-3 space-y-3 font-mono text-[11px]">
                <div class="grid grid-cols-2 gap-2 p-2.5 rounded-lg bg-slate-900 border border-slate-800">
                  <div>Service Blob: <span class="text-white"><%= @snap.blob_info.size_kib %> KiB</span></div>
                  <div>PVM Stack: <span class="text-white"><%= div(@snap.blob_info.stack_size, 1024) %> KiB</span></div>
                  <div>Current Slot: <span class="text-emerald-400"><%= @snap.slot %></span></div>
                  <div>Storage Keys: <span class="text-violet-300"><%= length(@snap.raw_storage) %></span></div>
                  <div class="col-span-2 truncate">Code Hash: <span class="text-cyan-300">0x<%= @snap.blob_info.code_hash_hex %></span></div>
                </div>

                <div class="space-y-1.5 max-h-48 overflow-y-auto">
                  <%= for wp <- Enum.take(@snap.work_packages, 8) do %>
                    <div class="p-2 rounded bg-slate-900 border border-slate-800 flex items-center justify-between gap-2">
                      <div class="truncate">
                        <span class="text-white font-bold">#<%= wp.seq %></span>
                        <span class="text-slate-300"> <%= wp.label %></span>
                        <span class="text-slate-500"> (0x<%= String.slice(wp.wp_hash_hex, 0, 10) %>…)</span>
                      </div>
                      <button id={"copy-cli-#{wp.seq}"} phx-hook="CopyText" data-copy={wp.cli_cmd}
                        class="shrink-0 px-2 py-0.5 rounded bg-slate-800 hover:bg-slate-700 text-slate-200">
                        Copy CLI
                      </button>
                    </div>
                  <% end %>
                </div>
              </div>
            </details>
          </div>
        </div>
      <% end %>
    </div>
    """
  end
end
