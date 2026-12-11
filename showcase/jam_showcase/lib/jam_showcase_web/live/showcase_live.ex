defmodule JamShowcaseWeb.ShowcaseLive do
  use JamShowcaseWeb, :live_view

  alias JamShowcase.Hub

  @tabs [
    %{id: "overview", label: "All Services"},
    %{id: "counter", label: "Counter"},
    %{id: "hash_chain", label: "Verifiable Hash"},
    %{id: "token", label: "Token Ledger"},
    %{id: "amm", label: "Swap Pool"},
    %{id: "dao", label: "DAO Treasury"},
    %{id: "escrow", label: "Signed Escrow"},
    %{id: "jamx", label: "JamX Exchange"},
    %{id: "toaster", label: "Public Testnet"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Hub.subscribe()
    snap = Hub.snapshot()

    socket =
      socket
      |> assign(:tabs, @tabs)
      |> assign(:catalog, Hub.catalog())
      |> assign(:active_tab, "overview")
      |> assign(:show_setup_modal, false)
      |> assign(:show_dev_details, false)
      |> assign(:toast, nil)
      |> assign(:rpc_input, snap.rpc_url)
      |> assign(:toaster_input, snap.toaster_rpc_url)
      |> assign_snapshot(snap)

    {:ok, socket}
  end

  @impl true
  def handle_info({:hub_update, snap}, socket) do
    {:noreply, assign_snapshot(socket, snap)}
  end

  def handle_info(:clear_toast, socket) do
    {:noreply, assign(socket, :toast, nil)}
  end

  # --- Navigation & Modal Events ---

  @impl true
  def handle_event("select_tab", %{"tab" => tab}, socket) do
    {:noreply, assign(socket, :active_tab, tab)}
  end

  def handle_event("open_setup", _params, socket) do
    {:noreply,
     socket
     |> assign(:show_setup_modal, true)
     |> assign(:rpc_input, socket.assigns.rpc_url)
     |> assign(:toaster_input, socket.assigns.toaster_rpc_url)}
  end

  def handle_event("close_setup", _params, socket) do
    {:noreply, assign(socket, :show_setup_modal, false)}
  end

  def handle_event("toggle_dev_details", _params, socket) do
    {:noreply, assign(socket, :show_dev_details, !socket.assigns.show_dev_details)}
  end

  def handle_event("save_network", %{"rpc_url" => rpc_url, "toaster_url" => toaster_url}, socket) do
    :ok = Hub.set_rpc_url(rpc_url)
    :ok = Hub.set_toaster_url(toaster_url)

    {:noreply,
     socket
     |> assign(:rpc_input, rpc_url)
     |> assign(:toaster_input, toaster_url)
     |> flash_toast(:info, "Network endpoints updated. Syncing live state...")}
  end

  def handle_event("use_preset", %{"url" => url}, socket) do
    :ok = Hub.set_rpc_url(url)

    {:noreply,
     socket
     |> assign(:rpc_input, url)
     |> flash_toast(:info, "Switched active network to #{url}")}
  end

  def handle_event("deploy_all", _params, socket) do
    case Hub.deploy_all_services() do
      :ok ->
        {:noreply, flash_toast(socket, :info, "Deploying all 7 Elixir services to active network...")}

      {:error, msg} ->
        {:noreply, flash_toast(socket, :error, msg)}
    end
  end

  # --- Service 1: Counter ---

  def handle_event("counter_inc", %{"amount" => amt}, socket) do
    handle_action(socket, Hub.submit_counter(:increment, String.to_integer(amt)), "Counter increment submitted")
  end

  def handle_event("counter_dec", %{"amount" => amt}, socket) do
    handle_action(socket, Hub.submit_counter(:decrement, String.to_integer(amt)), "Counter decrement submitted")
  end

  def handle_event("counter_set", %{"value" => val}, socket) do
    n =
      case Integer.parse(String.trim(val)) do
        {parsed, ""} when parsed >= 0 -> parsed
        _ -> 0
      end

    handle_action(socket, Hub.submit_counter(:set, n), "Counter set submitted")
  end

  def handle_event("counter_reset", _params, socket) do
    handle_action(socket, Hub.submit_counter(:reset), "Counter reset submitted")
  end

  # --- Service 2: Hash Chain ---

  def handle_event("hash_submit", %{"message" => msg}, socket) do
    handle_action(socket, Hub.submit_hash_chain(msg), "1,000x hash computation submitted")
  end

  # --- Service 3: Token Ledger ---

  def handle_event("token_mint", params, socket) do
    handle_action(socket, Hub.submit_token(:mint, params), "Token mint submitted")
  end

  def handle_event("token_transfer", params, socket) do
    handle_action(socket, Hub.submit_token(:transfer, params), "Token transfer submitted")
  end

  def handle_event("token_burn", params, socket) do
    handle_action(socket, Hub.submit_token(:burn, params), "Token burn submitted")
  end

  def handle_event("token_freeze", %{"target" => target, "frozen" => frozen}, socket) do
    act = if frozen == "true", do: :freeze, else: :unfreeze
    handle_action(socket, Hub.submit_token(act, %{"target" => target}), "Account status update submitted")
  end

  # --- Service 4: AMM Swap Pool ---

  def handle_event("amm_add_liquidity", params, socket) do
    handle_action(socket, Hub.submit_amm(:add_liquidity, params), "Liquidity deposit submitted")
  end

  def handle_event("amm_swap", %{"direction" => dir} = params, socket) do
    act = if dir == "b_to_a", do: :swap_b_for_a, else: :swap_a_for_b
    handle_action(socket, Hub.submit_amm(act, params), "Swap order submitted")
  end

  # --- Service 5: DAO Treasury ---

  def handle_event("dao_grant", params, socket) do
    handle_action(socket, Hub.submit_dao(:grant, params), "Voting power update submitted")
  end

  def handle_event("dao_propose", params, socket) do
    handle_action(socket, Hub.submit_dao(:propose, params), "Proposal submitted")
  end

  def handle_event("dao_vote", params, socket) do
    handle_action(socket, Hub.submit_dao(:vote, params), "Vote submitted")
  end

  def handle_event("dao_execute", %{"proposal_id" => pid}, socket) do
    handle_action(socket, Hub.submit_dao(:execute, %{"proposal_id" => pid}), "Execution submitted")
  end

  # --- Service 6: Signed Escrow ---

  def handle_event("escrow_create", params, socket) do
    handle_action(socket, Hub.submit_escrow(:create, params), "Escrow creation submitted")
  end

  def handle_event("escrow_resolve", params, socket) do
    handle_action(socket, Hub.submit_escrow(:resolve, params), "Ed25519-signed escrow resolution submitted")
  end

  # --- Service 7: JamX Exchange ---

  def handle_event("jamx_create_token", params, socket) do
    handle_action(socket, Hub.submit_jamx(:create_token, params), "Signed token listing submitted")
  end

  def handle_event("jamx_accept", params, socket) do
    handle_action(socket, Hub.submit_jamx(:accept_asset, params), "Asset opt-in submitted")
  end

  def handle_event("jamx_mint", params, socket) do
    handle_action(socket, Hub.submit_jamx(:mint, params), "Signed mint submitted")
  end

  # --- Helpers ---

  defp handle_action(socket, :ok, ok_msg) do
    {:noreply, flash_toast(socket, :success, ok_msg <> " — waiting for confirmation...")}
  end

  defp handle_action(socket, {:error, reason}, _ok_msg) do
    {:noreply, flash_toast(socket, :error, to_string(reason))}
  end

  defp flash_toast(socket, kind, msg) do
    Process.send_after(self(), :clear_toast, 4_500)
    assign(socket, :toast, %{kind: kind, msg: msg})
  end

  defp assign_snapshot(socket, snap) do
    socket
    |> assign(:rpc_url, snap.rpc_url)
    |> assign(:toaster_rpc_url, snap.toaster_rpc_url)
    |> assign(:network, snap.network)
    |> assign(:toaster, snap.toaster)
    |> assign(:services, snap.services)
    |> assign(:state_data, snap.state_data)
    |> assign(:activities, snap.activities)
    |> assign(:deploying, snap.deploying)
    |> assign(:deploy_log, snap.deploy_log)
  end

  defp fmt_num(n) when is_integer(n) do
    n
    |> Integer.to_string()
    |> String.reverse()
    |> String.replace(~r/(\d{3})(?=\d)/, "\\1,")
    |> String.reverse()
  end

  defp fmt_num(_), do: "0"

  defp short_hash(nil), do: "—"
  defp short_hash(""), do: "—"
  defp short_hash(h) when byte_size(h) > 14, do: "0x" <> String.slice(h, 0, 8) <> "..." <> String.slice(h, -6, 6)
  defp short_hash(h), do: "0x" <> h

  defp spot_price(%{reserve_a: a, reserve_b: b}) when a > 0 and b > 0 do
    :erlang.float_to_binary(b / a, decimals: 4)
  end

  defp spot_price(_), do: "0.0000"

  defp escrow_status_badge(0), do: {"Funded", "bg-amber-500/15 text-amber-300 border-amber-500/30"}
  defp escrow_status_badge(1), do: {"Released to Seller", "bg-emerald-500/15 text-emerald-300 border-emerald-500/30"}
  defp escrow_status_badge(2), do: {"Refunded to Buyer", "bg-sky-500/15 text-sky-300 border-sky-500/30"}
  defp escrow_status_badge(_), do: {"Unknown", "bg-slate-700 text-slate-300 border-slate-600"}

  # --- Template ---

  @impl true
  def render(assigns) do
    ~H"""
    <div class="min-h-screen bg-slate-950 text-slate-100">
      <!-- Top Bar -->
      <header class="sticky top-0 z-30 border-b border-slate-800/80 bg-slate-950/90 backdrop-blur">
        <div class="mx-auto flex max-w-7xl flex-wrap items-center justify-between gap-3 px-4 py-3.5 sm:px-6">
          <div class="flex items-center gap-3">
            <div class="flex h-10 w-10 items-center justify-center rounded-xl bg-gradient-to-br from-emerald-500 to-indigo-600 font-bold text-white shadow-lg shadow-emerald-500/20">
              JX
            </div>
            <div>
              <h1 class="text-base font-semibold tracking-tight text-white">
                Elixir Services Live Showcase
              </h1>
              <p class="text-xs text-slate-400">
                7 real Elixir services running live on-chain via JamixirSDK
              </p>
            </div>
          </div>

          <div class="flex flex-wrap items-center gap-2.5">
            <!-- Parity Public Testnet Live Pill -->
            <button
              type="button"
              phx-click="select_tab"
              phx-value-tab="toaster"
              class="flex items-center gap-2 rounded-full border border-slate-800 bg-slate-900/90 px-3 py-1.5 text-xs transition hover:border-indigo-500/50 hover:bg-slate-800"
            >
              <span class={[
                "h-2 w-2 rounded-full",
                if(@toaster.connected, do: if(@toaster.availability_healthy, do: "bg-emerald-400 animate-pulse", else: "bg-amber-400 animate-pulse"), else: "bg-slate-600")
              ]}></span>
              <span class="font-medium text-slate-200">Parity Public Testnet</span>
              <%= if @toaster.connected do %>
                <span class="font-mono text-slate-400">#{fmt_num(@toaster.slot)}</span>
                <span class={[
                  "rounded-full px-1.5 py-0.5 text-[10px] font-semibold",
                  if(@toaster.availability_healthy,
                    do: "bg-emerald-500/20 text-emerald-300",
                    else: "bg-amber-500/20 text-amber-300"
                  )
                ]}>
                  <%= @toaster.online_validators %>/<%= @toaster.validator_count %> online
                </span>
              <% else %>
                <span class="text-slate-500">Offline</span>
              <% end %>
            </button>

            <!-- Active Network Status & Setup Button -->
            <button
              type="button"
              phx-click="open_setup"
              class="flex items-center gap-2 rounded-full border border-slate-700/80 bg-slate-900 px-3.5 py-1.5 text-xs font-medium text-slate-100 transition hover:border-emerald-500/60 hover:bg-slate-800"
            >
              <span class={[
                "h-2 w-2 rounded-full",
                if(@network.connected, do: "bg-emerald-400 animate-pulse", else: "bg-rose-500")
              ]}></span>
              <%= if @network.connected do %>
                <span>Live · Block #<%= fmt_num(@network.slot) %></span>
                <span class="rounded bg-emerald-500/15 px-1.5 py-0.5 font-mono text-[10px] text-emerald-300">
                  <%= map_size(@services) %>/7 active
                </span>
              <% else %>
                <span class="text-rose-300">Disconnected</span>
              <% end %>
              <span class="text-slate-400">· Setup</span>
            </button>
          </div>
        </div>

        <!-- Tabs -->
        <div class="border-t border-slate-800/60 bg-slate-950/70">
          <div class="mx-auto flex max-w-7xl gap-1 overflow-x-auto px-4 py-2 sm:px-6">
            <%= for tab <- @tabs do %>
              <button
                type="button"
                phx-click="select_tab"
                phx-value-tab={tab.id}
                class={[
                  "whitespace-nowrap rounded-lg px-3 py-1.5 text-xs font-medium transition",
                  if(@active_tab == tab.id,
                    do: "bg-emerald-500/15 text-emerald-300 ring-1 ring-emerald-500/40",
                    else: "text-slate-400 hover:bg-slate-800/70 hover:text-slate-200"
                  )
                ]}
              >
                <%= tab.label %>
              </button>
            <% end %>
          </div>
        </div>
      </header>

      <!-- Toast Notification -->
      <%= if @toast do %>
        <div class="mx-auto mt-4 max-w-7xl px-4 sm:px-6">
          <div class={[
            "flex items-center justify-between rounded-xl border px-4 py-2.5 text-sm shadow-lg",
            case @toast.kind do
              :success -> "border-emerald-500/30 bg-emerald-500/10 text-emerald-200"
              :error -> "border-rose-500/30 bg-rose-500/10 text-rose-200"
              _ -> "border-sky-500/30 bg-sky-500/10 text-sky-200"
            end
          ]}>
            <span><%= @toast.msg %></span>
          </div>
        </div>
      <% end %>

      <!-- Main Workspace + Live Activity Feed -->
      <div class="mx-auto grid max-w-7xl grid-cols-1 gap-6 px-4 py-6 sm:px-6 lg:grid-cols-12">
        <section class="lg:col-span-8 xl:col-span-9">
          <%= case @active_tab do %>
            <% "overview" -> %>
              <.overview_panel
                catalog={@catalog}
                services={@services}
                state_data={@state_data}
                network={@network}
                toaster={@toaster}
              />
            <% "counter" -> %>
              <.counter_panel service={Map.get(@services, :counter)} data={@state_data.counter} />
            <% "hash_chain" -> %>
              <.hash_chain_panel service={Map.get(@services, :hash_chain)} data={@state_data.hash_chain} />
            <% "token" -> %>
              <.token_panel service={Map.get(@services, :token)} data={@state_data.token} />
            <% "amm" -> %>
              <.amm_panel service={Map.get(@services, :amm)} data={@state_data.amm} />
            <% "dao" -> %>
              <.dao_panel service={Map.get(@services, :dao)} data={@state_data.dao} current_slot={@network.slot || 0} />
            <% "escrow" -> %>
              <.escrow_panel service={Map.get(@services, :escrow)} data={@state_data.escrow} current_slot={@network.slot || 0} />
            <% "jamx" -> %>
              <.jamx_panel service={Map.get(@services, :jamx)} data={@state_data.jamx} />
            <% "toaster" -> %>
              <.toaster_panel toaster={@toaster} />
          <% end %>
        </section>

        <!-- Live Activity Sidebar -->
        <aside class="lg:col-span-4 xl:col-span-3">
          <div class="sticky top-32 rounded-2xl border border-slate-800 bg-slate-900/60 p-4">
            <div class="flex items-center justify-between border-b border-slate-800 pb-3">
              <div>
                <h2 class="text-sm font-semibold text-white">Live Activity</h2>
                <p class="text-[11px] text-slate-400">Real transactions confirmed on-chain</p>
              </div>
              <span class="rounded-full bg-slate-800 px-2 py-0.5 font-mono text-[11px] text-slate-300">
                <%= length(@activities) %>
              </span>
            </div>

            <div class="mt-3 space-y-2.5 max-h-[65vh] overflow-y-auto pr-1">
              <%= if @activities == [] do %>
                <div class="rounded-xl border border-dashed border-slate-800 p-4 text-center text-xs text-slate-500">
                  Click any action on the left to submit a live on-chain transaction and watch it confirm here.
                </div>
              <% else %>
                <%= for act <- @activities do %>
                  <div class="rounded-xl border border-slate-800/90 bg-slate-950/70 p-3 text-xs">
                    <div class="flex items-start justify-between gap-2">
                      <span class="font-medium text-slate-100 leading-snug"><%= act.label %></span>
                      <span class={[
                        "shrink-0 rounded-full px-2 py-0.5 text-[10px] font-semibold",
                        case act.status do
                          :confirmed -> "bg-emerald-500/15 text-emerald-300"
                          :submitted -> "bg-amber-500/15 text-amber-300 animate-pulse"
                          :submitting -> "bg-sky-500/15 text-sky-300 animate-pulse"
                          :failed -> "bg-rose-500/15 text-rose-300"
                        end
                      ]}>
                        <%= case act.status do %>
                          <% :confirmed -> %> Confirmed
                          <% :submitted -> %> Confirming...
                          <% :submitting -> %> Sending...
                          <% :failed -> %> Failed
                        <% end %>
                      </span>
                    </div>
                    <div class="mt-1.5 flex items-center justify-between text-[11px] text-slate-500 font-mono">
                      <span><%= act.at %></span>
                      <%= if act.confirmed_slot do %>
                        <span class="text-emerald-400/90">Block #<%= fmt_num(act.confirmed_slot) %></span>
                      <% else %>
                        <%= if act.submit_slot do %>
                          <span>Sent @ #<%= fmt_num(act.submit_slot) %></span>
                        <% end %>
                      <% end %>
                    </div>
                    <%= if act.error do %>
                      <p class="mt-1.5 rounded bg-rose-950/60 p-1.5 text-[11px] text-rose-300 break-all">
                        <%= act.error %>
                      </p>
                    <% end %>
                  </div>
                <% end %>
              <% end %>
            </div>
          </div>
        </aside>
      </div>

      <!-- Network & Setup Modal -->
      <%= if @show_setup_modal do %>
        <div class="fixed inset-0 z-50 flex items-center justify-center bg-slate-950/80 p-4 backdrop-blur-sm">
          <div class="max-h-[90vh] w-full max-w-2xl overflow-y-auto rounded-2xl border border-slate-700 bg-slate-900 p-6 shadow-2xl">
            <div class="flex items-start justify-between border-b border-slate-800 pb-4">
              <div>
                <h2 class="text-lg font-semibold text-white">Network & Backend Setup</h2>
                <p class="mt-0.5 text-xs text-slate-400">
                  This dashboard talks directly to any compatible node over standard JSON-RPC — no middleware or database required.
                </p>
              </div>
              <button
                type="button"
                phx-click="close_setup"
                class="rounded-lg p-1.5 text-slate-400 hover:bg-slate-800 hover:text-white"
              >
                ✕
              </button>
            </div>

            <!-- Active Connection Form -->
            <form phx-submit="save_network" class="mt-5 space-y-4">
              <div>
                <label class="block text-xs font-medium text-slate-300">Active Interactive Node RPC</label>
                <input
                  type="text"
                  name="rpc_url"
                  value={@rpc_input}
                  class="mt-1.5 w-full rounded-xl border border-slate-700 bg-slate-950 px-3 py-2 font-mono text-xs text-slate-100 focus:border-emerald-500 focus:outline-none"
                />
                <div class="mt-2 flex flex-wrap gap-2">
                  <button
                    type="button"
                    phx-click="use_preset"
                    phx-value-url="http://127.0.0.1:19800/rpc"
                    class="rounded-lg border border-slate-700 bg-slate-800 px-2.5 py-1 text-[11px] text-slate-200 hover:border-emerald-500/50"
                  >
                    Local Cluster (:19800)
                  </button>
                  <button
                    type="button"
                    phx-click="use_preset"
                    phx-value-url="http://127.0.0.1:19856/rpc"
                    class="rounded-lg border border-slate-700 bg-slate-800 px-2.5 py-1 text-[11px] text-slate-200 hover:border-indigo-500/50"
                  >
                    Parity Public Testnet (:19856)
                  </button>
                </div>
              </div>

              <div>
                <label class="block text-xs font-medium text-slate-300">Public Testnet Telemetry RPC</label>
                <input
                  type="text"
                  name="toaster_url"
                  value={@toaster_input}
                  class="mt-1.5 w-full rounded-xl border border-slate-700 bg-slate-950 px-3 py-2 font-mono text-xs text-slate-100 focus:border-indigo-500 focus:outline-none"
                />
              </div>

              <div class="flex items-center justify-between pt-1">
                <button
                  type="submit"
                  class="rounded-xl bg-emerald-600 px-4 py-2 text-xs font-semibold text-white hover:bg-emerald-500"
                >
                  Save & Reconnect
                </button>
                <button
                  type="button"
                  phx-click="deploy_all"
                  disabled={@deploying or not @network.connected}
                  class="rounded-xl bg-indigo-600 px-4 py-2 text-xs font-semibold text-white hover:bg-indigo-500 disabled:cursor-not-allowed disabled:opacity-50"
                >
                  <%= if @deploying, do: "Deploying Services...", else: "Deploy All 7 Services to Active Node" %>
                </button>
              </div>
            </form>

            <%= if @deploy_log != [] do %>
              <div class="mt-4 rounded-xl border border-slate-800 bg-slate-950 p-3 font-mono text-[11px] text-emerald-300 max-h-36 overflow-y-auto space-y-1">
                <%= for line <- Enum.reverse(@deploy_log) do %>
                  <div><%= line %></div>
                <% end %>
              </div>
            <% end %>

            <!-- Quick Setup Commands -->
            <div class="mt-5 space-y-3 rounded-xl border border-slate-800 bg-slate-950/70 p-4">
              <h3 class="text-xs font-semibold uppercase tracking-wider text-slate-400">
                How to Run Locally
              </h3>
              <div>
                <p class="text-xs text-slate-300">1. Connect to Parity's 10-core Public Testnet:</p>
                <div class="mt-1 flex items-center justify-between gap-2 rounded-lg bg-slate-900 px-3 py-2 font-mono text-[11px] text-slate-200">
                  <span class="truncate">polkajam --chain toaster:public run --temp --pvm-backend interpreter --rpc-port 19856</span>
                  <button
                    type="button"
                    id="copy-toaster-cmd"
                    phx-hook="CopyText"
                    data-copy="polkajam --chain toaster:public run --temp --pvm-backend interpreter --rpc-port 19856"
                    class="shrink-0 rounded bg-slate-800 px-2 py-0.5 text-[10px] text-emerald-300 hover:bg-slate-700"
                  >
                    Copy
                  </button>
                </div>
              </div>
              <div>
                <p class="text-xs text-slate-300">2. Or launch a local 6-node Jamixir cluster with Jamboree:</p>
                <div class="mt-1 flex items-center justify-between gap-2 rounded-lg bg-slate-900 px-3 py-2 font-mono text-[11px] text-slate-200">
                  <span class="truncate">jamboree up --validators 6 --rpc-port 19800</span>
                  <button
                    type="button"
                    id="copy-jamboree-cmd"
                    phx-hook="CopyText"
                    data-copy="jamboree up --validators 6 --rpc-port 19800"
                    class="shrink-0 rounded bg-slate-800 px-2 py-0.5 text-[10px] text-emerald-300 hover:bg-slate-700"
                  >
                    Copy
                  </button>
                </div>
              </div>
            </div>

            <!-- Collapsible Developer Inspector -->
            <div class="mt-4">
              <button
                type="button"
                phx-click="toggle_dev_details"
                class="flex w-full items-center justify-between rounded-xl border border-slate-800 bg-slate-950/60 px-4 py-2.5 text-xs font-medium text-slate-300 hover:bg-slate-800/60"
              >
                <span>Developer Inspector (Service IDs & Code Hashes)</span>
                <span><%= if @show_dev_details, do: "▲", else: "▼" %></span>
              </button>
              <%= if @show_dev_details do %>
                <div class="mt-2 overflow-x-auto rounded-xl border border-slate-800 bg-slate-950 p-3">
                  <table class="w-full text-left text-[11px] font-mono">
                    <thead class="text-slate-500">
                      <tr>
                        <th class="pb-2">Service</th>
                        <th class="pb-2">Service ID</th>
                        <th class="pb-2">Target</th>
                        <th class="pb-2">Code Hash</th>
                      </tr>
                    </thead>
                    <tbody class="divide-y divide-slate-800/60 text-slate-300">
                      <%= for spec <- @catalog do %>
                        <% svc = Map.get(@services, spec.key) %>
                        <tr>
                          <td class="py-1.5 font-sans font-medium text-white"><%= spec.name %></td>
                          <td class="py-1.5 text-emerald-300"><%= if svc, do: "##{svc.service_id}", else: "Not deployed" %></td>
                          <td class="py-1.5 text-slate-400"><%= if svc, do: "GP v#{svc.gp}", else: "—" %></td>
                          <td class="py-1.5 text-slate-400"><%= if svc, do: short_hash(svc.code_hash), else: "—" %></td>
                        </tr>
                      <% end %>
                    </tbody>
                  </table>
                </div>
              <% end %>
            </div>
          </div>
        </div>
      <% end %>
    </div>
    """
  end

  # --- Overview Panel ---

  defp overview_panel(assigns) do
    ~H"""
    <div class="space-y-6">
      <!-- Parity Public Testnet Live Banner -->
      <%= if @toaster.connected and not @toaster.availability_healthy do %>
        <div class="rounded-2xl border border-amber-500/30 bg-amber-500/10 p-4">
          <div class="flex flex-wrap items-center justify-between gap-3">
            <div>
              <h2 class="text-sm font-semibold text-amber-200">
                Parity Public Testnet Live Telemetry: <%= @toaster.online_validators %> of <%= @toaster.validator_count %> Validators Online
              </h2>
              <p class="mt-1 text-xs text-amber-100/80">
                Connected live to <span class="font-mono">jamtoaster.network/chainspec/public.json</span> (Block #<%= fmt_num(@toaster.slot) %>).
                Because <%= @toaster.quorum_needed %>/<%= @toaster.validator_count %> validators are required for availability, new public deployments are currently paused on Parity's cluster.
                All 7 Elixir services below are running live on a matching local 6-validator PolkaJam cluster so you can test every feature right now!
              </p>
            </div>
            <button
              type="button"
              phx-click="select_tab"
              phx-value-tab="toaster"
              class="shrink-0 rounded-xl border border-amber-400/40 bg-amber-500/20 px-3.5 py-2 text-xs font-semibold text-amber-100 hover:bg-amber-500/30"
            >
              Inspect Public Testnet →
            </button>
          </div>
        </div>
      <% end %>

      <!-- 7 Live Service Cards -->
      <div class="grid grid-cols-1 gap-4 sm:grid-cols-2 xl:grid-cols-3">
        <%= for spec <- @catalog do %>
          <% svc = Map.get(@services, spec.key) %>
          <div
            phx-click="select_tab"
            phx-value-tab={Atom.to_string(spec.key)}
            class="group cursor-pointer rounded-2xl border border-slate-800 bg-slate-900/60 p-5 transition hover:border-emerald-500/50 hover:bg-slate-900"
          >
            <div class="flex items-start justify-between">
              <div>
                <h3 class="text-base font-semibold text-white group-hover:text-emerald-300 transition">
                  <%= spec.name %>
                </h3>
                <p class="text-xs text-slate-400"><%= spec.subtitle %></p>
              </div>
              <span class={[
                "rounded-full px-2 py-0.5 text-[10px] font-semibold",
                if(svc, do: "bg-emerald-500/15 text-emerald-300", else: "bg-slate-800 text-slate-500")
              ]}>
                <%= if svc, do: "Live", else: "Pending" %>
              </span>
            </div>

            <div class="mt-5 rounded-xl border border-slate-800/80 bg-slate-950/70 p-3">
              <%= case spec.key do %>
                <% :counter -> %>
                  <div class="text-[11px] text-slate-400">Current Count</div>
                  <div class="mt-0.5 font-mono text-2xl font-bold text-white"><%= fmt_num(@state_data.counter.count) %></div>
                <% :hash_chain -> %>
                  <% verified_cnt = Enum.count(@state_data.hash_chain.entries, & &1.verified) %>
                  <div class="text-[11px] text-slate-400">Verified 1,000x Proofs</div>
                  <div class="mt-0.5 font-mono text-2xl font-bold text-emerald-300"><%= verified_cnt %></div>
                <% :token -> %>
                  <div class="text-[11px] text-slate-400">Total Supply</div>
                  <div class="mt-0.5 font-mono text-2xl font-bold text-white"><%= fmt_num(@state_data.token.total_supply) %></div>
                <% :amm -> %>
                  <div class="text-[11px] text-slate-400">Pool Reserves (A / B)</div>
                  <div class="mt-0.5 font-mono text-lg font-bold text-white">
                    <%= fmt_num(@state_data.amm.pool.reserve_a) %> / <%= fmt_num(@state_data.amm.pool.reserve_b) %>
                  </div>
                <% :dao -> %>
                  <div class="text-[11px] text-slate-400">Active Proposals</div>
                  <div class="mt-0.5 font-mono text-2xl font-bold text-white"><%= length(@state_data.dao.proposals) %></div>
                <% :escrow -> %>
                  <div class="text-[11px] text-slate-400">Milestone Escrows</div>
                  <div class="mt-0.5 font-mono text-2xl font-bold text-white"><%= length(@state_data.escrow.escrows) %></div>
                <% :jamx -> %>
                  <div class="text-[11px] text-slate-400">Listed Tokens</div>
                  <div class="mt-0.5 font-mono text-2xl font-bold text-white">
                    <%= if @state_data.jamx.tokens == [], do: "0", else: Enum.map_join(@state_data.jamx.tokens, ", ", & &1.symbol) %>
                  </div>
              <% end %>
            </div>

            <div class="mt-4 flex items-center justify-between text-xs">
              <span class="font-mono text-[11px] text-slate-500">
                <%= if svc, do: "ID ##{svc.service_id}", else: "Not deployed" %>
              </span>
              <span class="font-medium text-emerald-400 group-hover:translate-x-0.5 transition">
                Interact →
              </span>
            </div>
          </div>
        <% end %>
      </div>
    </div>
    """
  end

  # --- 1. Counter Panel ---

  defp counter_panel(assigns) do
    ~H"""
    <div class="rounded-2xl border border-slate-800 bg-slate-900/60 p-6">
      <div class="flex flex-wrap items-center justify-between gap-2 border-b border-slate-800 pb-4">
        <div>
          <h2 class="text-xl font-semibold text-white">Stateful Counter</h2>
          <p class="text-xs text-slate-400">Pure-Elixir service updating persistent on-chain storage with overflow-safe arithmetic.</p>
        </div>
        <.service_badge service={@service} />
      </div>

      <div class="mt-6 grid grid-cols-1 gap-4 sm:grid-cols-3">
        <div class="rounded-xl border border-slate-800 bg-slate-950 p-4 sm:col-span-2">
          <div class="text-xs text-slate-400">Live On-Chain Count</div>
          <div class="mt-1 font-mono text-5xl font-bold text-emerald-400"><%= fmt_num(@data.count) %></div>
        </div>
        <div class="rounded-xl border border-slate-800 bg-slate-950 p-4 flex flex-col justify-between">
          <div>
            <div class="text-xs text-slate-400">Last Updated Block</div>
            <div class="mt-1 font-mono text-lg text-white">#<%= fmt_num(@data.last_slot) %></div>
          </div>
          <div class="mt-3">
            <div class="text-xs text-slate-400">Transfers Received</div>
            <div class="font-mono text-sm text-slate-200"><%= fmt_num(@data.total_received) %></div>
          </div>
        </div>
      </div>

      <div class="mt-6 flex flex-wrap gap-3">
        <button type="button" phx-click="counter_inc" phx-value-amount="1" class="rounded-xl bg-emerald-600 px-5 py-2.5 text-sm font-semibold text-white hover:bg-emerald-500">
          + 1
        </button>
        <button type="button" phx-click="counter_inc" phx-value-amount="10" class="rounded-xl bg-emerald-600/80 px-5 py-2.5 text-sm font-semibold text-white hover:bg-emerald-500">
          + 10
        </button>
        <button type="button" phx-click="counter_dec" phx-value-amount="1" class="rounded-xl bg-slate-800 px-5 py-2.5 text-sm font-semibold text-slate-100 hover:bg-slate-700">
          - 1
        </button>
        <button type="button" phx-click="counter_reset" class="rounded-xl border border-rose-500/40 bg-rose-500/10 px-5 py-2.5 text-sm font-semibold text-rose-300 hover:bg-rose-500/20">
          Reset to 0
        </button>
      </div>

      <form phx-submit="counter_set" class="mt-5 flex max-w-sm gap-2">
        <input
          type="number"
          min="0"
          name="value"
          placeholder="Set exact value (e.g. 100)"
          class="w-full rounded-xl border border-slate-700 bg-slate-950 px-3 py-2 text-sm text-white focus:border-emerald-500 focus:outline-none"
        />
        <button type="submit" class="shrink-0 rounded-xl bg-indigo-600 px-4 py-2 text-sm font-semibold text-white hover:bg-indigo-500">
          Set Value
        </button>
      </form>
    </div>
    """
  end

  # --- 2. Hash Chain Panel ---

  defp hash_chain_panel(assigns) do
    ~H"""
    <div class="rounded-2xl border border-slate-800 bg-slate-900/60 p-6">
      <div class="flex flex-wrap items-center justify-between gap-2 border-b border-slate-800 pb-4">
        <div>
          <h2 class="text-xl font-semibold text-white">Verifiable Hash Chain (1,000x BLAKE2b)</h2>
          <p class="text-xs text-slate-400">Computes 1,000 iterative BLAKE2b-256 rounds off-chain in parallel, then stores the verified digest on-chain.</p>
        </div>
        <.service_badge service={@service} />
      </div>

      <form phx-submit="hash_submit" class="mt-6 flex flex-col gap-3 sm:flex-row">
        <input
          type="text"
          name="message"
          placeholder="Enter any message (e.g. hello elixir world)"
          required
          class="flex-1 rounded-xl border border-slate-700 bg-slate-950 px-4 py-2.5 text-sm text-white focus:border-emerald-500 focus:outline-none"
        />
        <button type="submit" class="rounded-xl bg-emerald-600 px-5 py-2.5 text-sm font-semibold text-white hover:bg-emerald-500">
          Compute &amp; Store On-Chain
        </button>
      </form>

      <div class="mt-6 space-y-3">
        <%= for entry <- @data.entries do %>
          <div class="rounded-xl border border-slate-800 bg-slate-950 p-4">
            <div class="flex flex-wrap items-center justify-between gap-2">
              <div class="font-medium text-white">Input: "<%= entry.message %>"</div>
              <span class={[
                "rounded-full px-2.5 py-0.5 text-[11px] font-semibold",
                if(entry.verified, do: "bg-emerald-500/15 text-emerald-300", else: "bg-amber-500/15 text-amber-300")
              ]}>
                <%= if entry.verified, do: "Verified On-Chain Match", else: "Waiting for On-Chain Proof..." %>
              </span>
            </div>
            <div class="mt-2 space-y-1 font-mono text-[11px]">
              <div class="text-slate-400">
                On-chain digest:
                <span class="text-emerald-300 break-all"><%= if entry.on_chain, do: "0x" <> entry.on_chain, else: "Pending..." %></span>
              </div>
              <div class="text-slate-500">
                Expected (local):
                <span class="break-all">0x<%= entry.expected %></span>
              </div>
            </div>
          </div>
        <% end %>
      </div>
    </div>
    """
  end

  # --- 3. Token Ledger Panel ---

  defp token_panel(assigns) do
    ~H"""
    <div class="rounded-2xl border border-slate-800 bg-slate-900/60 p-6 space-y-6">
      <div class="flex flex-wrap items-center justify-between gap-2 border-b border-slate-800 pb-4">
        <div>
          <h2 class="text-xl font-semibold text-white">Fungible Token Ledger</h2>
          <p class="text-xs text-slate-400">Overflow-safe balances, minting, transfers, burning, and account freeze controls.</p>
        </div>
        <.service_badge service={@service} />
      </div>

      <div class="grid grid-cols-1 gap-4 sm:grid-cols-3">
        <div class="rounded-xl border border-slate-800 bg-slate-950 p-4">
          <div class="text-xs text-slate-400">Total Supply</div>
          <div class="mt-1 font-mono text-2xl font-bold text-white"><%= fmt_num(@data.total_supply) %></div>
        </div>
        <div class="rounded-xl border border-slate-800 bg-slate-950 p-4">
          <div class="flex items-center justify-between">
            <span class="text-xs font-medium text-emerald-300">Alice</span>
            <%= if @data.alice.frozen do %>
              <span class="rounded bg-rose-500/20 px-1.5 py-0.5 text-[10px] text-rose-300">Frozen</span>
            <% end %>
          </div>
          <div class="mt-1 font-mono text-2xl font-bold text-white"><%= fmt_num(@data.alice.balance) %></div>
          <div class="mt-1 text-[11px] text-slate-500">Tx count: <%= @data.alice.nonce %></div>
        </div>
        <div class="rounded-xl border border-slate-800 bg-slate-950 p-4">
          <div class="flex items-center justify-between">
            <span class="text-xs font-medium text-indigo-300">Bob</span>
            <button
              type="button"
              phx-click="token_freeze"
              phx-value-target="bob"
              phx-value-frozen={to_string(!@data.bob.frozen)}
              class="rounded border border-slate-700 px-2 py-0.5 text-[10px] text-slate-300 hover:bg-slate-800"
            >
              <%= if @data.bob.frozen, do: "Unfreeze", else: "Freeze" %>
            </button>
          </div>
          <div class="mt-1 font-mono text-2xl font-bold text-white"><%= fmt_num(@data.bob.balance) %></div>
          <div class="mt-1 text-[11px] text-slate-500">Tx count: <%= @data.bob.nonce %></div>
        </div>
      </div>

      <div class="grid grid-cols-1 gap-4 md:grid-cols-3">
        <form phx-submit="token_mint" class="rounded-xl border border-slate-800 bg-slate-950/70 p-4 space-y-3">
          <h3 class="text-sm font-semibold text-white">Mint Tokens</h3>
          <select name="to" class="w-full rounded-lg border border-slate-700 bg-slate-900 px-3 py-2 text-xs text-white">
            <option value="alice">To: Alice</option>
            <option value="bob">To: Bob</option>
          </select>
          <input type="number" min="1" name="amount" value="2500" class="w-full rounded-lg border border-slate-700 bg-slate-900 px-3 py-2 text-xs text-white" />
          <button type="submit" class="w-full rounded-lg bg-emerald-600 py-2 text-xs font-semibold text-white hover:bg-emerald-500">Mint</button>
        </form>

        <form phx-submit="token_transfer" class="rounded-xl border border-slate-800 bg-slate-950/70 p-4 space-y-3">
          <h3 class="text-sm font-semibold text-white">Transfer</h3>
          <select name="from" class="w-full rounded-lg border border-slate-700 bg-slate-900 px-3 py-2 text-xs text-white">
            <option value="alice">Alice → Bob</option>
            <option value="bob">Bob → Alice</option>
          </select>
          <input type="number" min="1" name="amount" value="1000" class="w-full rounded-lg border border-slate-700 bg-slate-900 px-3 py-2 text-xs text-white" />
          <button type="submit" class="w-full rounded-lg bg-indigo-600 py-2 text-xs font-semibold text-white hover:bg-indigo-500">Transfer</button>
        </form>

        <form phx-submit="token_burn" class="rounded-xl border border-slate-800 bg-slate-950/70 p-4 space-y-3">
          <h3 class="text-sm font-semibold text-white">Burn Tokens</h3>
          <select name="from" class="w-full rounded-lg border border-slate-700 bg-slate-900 px-3 py-2 text-xs text-white">
            <option value="alice">From: Alice</option>
            <option value="bob">From: Bob</option>
          </select>
          <input type="number" min="1" name="amount" value="500" class="w-full rounded-lg border border-slate-700 bg-slate-900 px-3 py-2 text-xs text-white" />
          <button type="submit" class="w-full rounded-lg bg-rose-600/80 py-2 text-xs font-semibold text-white hover:bg-rose-500">Burn</button>
        </form>
      </div>
    </div>
    """
  end

  # --- 4. AMM Swap Pool Panel ---

  defp amm_panel(assigns) do
    ~H"""
    <div class="rounded-2xl border border-slate-800 bg-slate-900/60 p-6 space-y-6">
      <div class="flex flex-wrap items-center justify-between gap-2 border-b border-slate-800 pb-4">
        <div>
          <h2 class="text-xl font-semibold text-white">Constant-Product Swap Pool (AMM)</h2>
          <p class="text-xs text-slate-400">Uniswap-style x * y = k automated market maker with 0.30% swap fee and 128-bit safe math.</p>
        </div>
        <.service_badge service={@service} />
      </div>

      <div class="grid grid-cols-2 gap-4 sm:grid-cols-4">
        <div class="rounded-xl border border-slate-800 bg-slate-950 p-4">
          <div class="text-xs text-slate-400">Reserve Token A</div>
          <div class="mt-1 font-mono text-xl font-bold text-white"><%= fmt_num(@data.pool.reserve_a) %></div>
        </div>
        <div class="rounded-xl border border-slate-800 bg-slate-950 p-4">
          <div class="text-xs text-slate-400">Reserve Token B</div>
          <div class="mt-1 font-mono text-xl font-bold text-white"><%= fmt_num(@data.pool.reserve_b) %></div>
        </div>
        <div class="rounded-xl border border-slate-800 bg-slate-950 p-4">
          <div class="text-xs text-slate-400">Spot Price (B / A)</div>
          <div class="mt-1 font-mono text-xl font-bold text-emerald-400"><%= spot_price(@data.pool) %></div>
        </div>
        <div class="rounded-xl border border-slate-800 bg-slate-950 p-4">
          <div class="text-xs text-slate-400">Swaps Executed</div>
          <div class="mt-1 font-mono text-xl font-bold text-indigo-300"><%= fmt_num(@data.pool.swap_count) %></div>
        </div>
      </div>

      <div class="grid grid-cols-1 gap-4 md:grid-cols-2">
        <form phx-submit="amm_swap" class="rounded-xl border border-slate-800 bg-slate-950/70 p-4 space-y-3">
          <h3 class="text-sm font-semibold text-white">Execute Instant Swap</h3>
          <div class="grid grid-cols-2 gap-2">
            <select name="direction" class="rounded-lg border border-slate-700 bg-slate-900 px-3 py-2 text-xs text-white">
              <option value="a_to_b">Token A → Token B</option>
              <option value="b_to_a">Token B → Token A</option>
            </select>
            <select name="actor" class="rounded-lg border border-slate-700 bg-slate-900 px-3 py-2 text-xs text-white">
              <option value="alice">Trader: Alice</option>
              <option value="bob">Trader: Bob</option>
            </select>
          </div>
          <input type="number" min="1" name="amount_in" value="5000" class="w-full rounded-lg border border-slate-700 bg-slate-900 px-3 py-2 text-xs text-white" />
          <button type="submit" class="w-full rounded-lg bg-emerald-600 py-2 text-xs font-semibold text-white hover:bg-emerald-500">Swap Now</button>
          <p class="text-[11px] text-slate-400">
            Last swap output — Alice: <span class="font-mono text-slate-200"><%= fmt_num(@data.alice_last_out) %></span> · Bob: <span class="font-mono text-slate-200"><%= fmt_num(@data.bob_last_out) %></span>
          </p>
        </form>

        <form phx-submit="amm_add_liquidity" class="rounded-xl border border-slate-800 bg-slate-950/70 p-4 space-y-3">
          <h3 class="text-sm font-semibold text-white">Add Liquidity</h3>
          <div class="grid grid-cols-2 gap-2">
            <div>
              <label class="text-[11px] text-slate-400">Amount A</label>
              <input type="number" min="1" name="amount_a" value="25000" class="mt-1 w-full rounded-lg border border-slate-700 bg-slate-900 px-3 py-2 text-xs text-white" />
            </div>
            <div>
              <label class="text-[11px] text-slate-400">Amount B</label>
              <input type="number" min="1" name="amount_b" value="50000" class="mt-1 w-full rounded-lg border border-slate-700 bg-slate-900 px-3 py-2 text-xs text-white" />
            </div>
          </div>
          <input type="hidden" name="actor" value="alice" />
          <button type="submit" class="w-full rounded-lg bg-indigo-600 py-2 text-xs font-semibold text-white hover:bg-indigo-500">Deposit Liquidity</button>
          <p class="text-[11px] text-slate-400">
            Total LP Shares: <span class="font-mono text-slate-200"><%= fmt_num(@data.pool.total_shares) %></span> (Alice holds <%= fmt_num(@data.alice_shares) %>)
          </p>
        </form>
      </div>
    </div>
    """
  end

  # --- 5. DAO Treasury Panel ---

  defp dao_panel(assigns) do
    ~H"""
    <div class="rounded-2xl border border-slate-800 bg-slate-900/60 p-6 space-y-6">
      <div class="flex flex-wrap items-center justify-between gap-2 border-b border-slate-800 pb-4">
        <div>
          <h2 class="text-xl font-semibold text-white">DAO Governance &amp; Treasury</h2>
          <p class="text-xs text-slate-400">Weighted proposals, double-vote protection, quorum checks (100 votes), and native treasury disbursements.</p>
        </div>
        <.service_badge service={@service} />
      </div>

      <div class="grid grid-cols-1 gap-4 sm:grid-cols-3">
        <div class="rounded-xl border border-slate-800 bg-slate-950 p-4">
          <div class="text-xs text-slate-400">Alice Voting Power</div>
          <div class="mt-1 font-mono text-2xl font-bold text-emerald-400"><%= fmt_num(@data.alice_weight) %></div>
        </div>
        <div class="rounded-xl border border-slate-800 bg-slate-950 p-4">
          <div class="text-xs text-slate-400">Bob Voting Power</div>
          <div class="mt-1 font-mono text-2xl font-bold text-indigo-300"><%= fmt_num(@data.bob_weight) %></div>
        </div>
        <form phx-submit="dao_grant" class="rounded-xl border border-slate-800 bg-slate-950 p-4 flex flex-col justify-between gap-2">
          <div class="flex gap-2">
            <select name="member" class="rounded-lg border border-slate-700 bg-slate-900 px-2 py-1 text-xs text-white">
              <option value="bob">Bob</option>
              <option value="alice">Alice</option>
            </select>
            <input type="number" min="1" name="weight" value="120" class="w-full rounded-lg border border-slate-700 bg-slate-900 px-2 py-1 text-xs text-white" />
          </div>
          <button type="submit" class="rounded-lg bg-slate-800 py-1.5 text-xs font-semibold text-white hover:bg-slate-700">
            Grant Voting Power
          </button>
        </form>
      </div>

      <!-- Create Proposal -->
      <form phx-submit="dao_propose" class="rounded-xl border border-slate-800 bg-slate-950/70 p-4 flex flex-col gap-3 sm:flex-row">
        <input type="hidden" name="proposer" value="alice" />
        <input type="text" name="memo" placeholder="Proposal title (e.g. Developer Bounties Q2)" required class="flex-1 rounded-lg border border-slate-700 bg-slate-900 px-3 py-2 text-xs text-white" />
        <input type="number" min="1" name="amount" value="150000" class="w-36 rounded-lg border border-slate-700 bg-slate-900 px-3 py-2 text-xs text-white" />
        <button type="submit" class="rounded-lg bg-emerald-600 px-4 py-2 text-xs font-semibold text-white hover:bg-emerald-500">
          Create Proposal
        </button>
      </form>

      <!-- Proposals List -->
      <div class="space-y-3">
        <%= if @data.proposals == [] do %>
          <div class="rounded-xl border border-dashed border-slate-800 p-6 text-center text-xs text-slate-500">
            No proposals yet. Create one above!
          </div>
        <% else %>
          <%= for prop <- @data.proposals do %>
            <% closed? = @current_slot >= prop.deadline_slot %>
            <div class="rounded-xl border border-slate-800 bg-slate-950 p-4">
              <div class="flex flex-wrap items-center justify-between gap-2">
                <div>
                  <span class="font-mono text-xs text-slate-500">Proposal #<%= prop.id %></span>
                  <h4 class="text-sm font-semibold text-white"><%= prop.memo %></h4>
                </div>
                <div class="flex items-center gap-2">
                  <span class="font-mono text-xs text-emerald-300">Grant: <%= fmt_num(prop.amount) %></span>
                  <span class={[
                    "rounded-full px-2 py-0.5 text-[10px] font-semibold",
                    cond do
                      prop.executed -> "bg-emerald-500/20 text-emerald-300"
                      closed? -> "bg-indigo-500/20 text-indigo-300"
                      true -> "bg-amber-500/20 text-amber-300"
                    end
                  ]}>
                    <%= cond do %>
                      <% prop.executed -> %> Executed
                      <% closed? -> %> Voting Closed
                      <% true -> %> Open (ends #<%= fmt_num(prop.deadline_slot) %>)
                    <% end %>
                  </span>
                </div>
              </div>

              <div class="mt-3 flex flex-wrap items-center justify-between gap-3">
                <div class="flex gap-4 font-mono text-xs">
                  <span class="text-emerald-400">YES: <%= fmt_num(prop.yes_votes) %></span>
                  <span class="text-rose-400">NO: <%= fmt_num(prop.no_votes) %></span>
                  <span class="text-slate-500">Quorum: 100</span>
                </div>

                <%= if not prop.executed do %>
                  <div class="flex flex-wrap gap-2">
                    <%= if not closed? do %>
                      <button type="button" phx-click="dao_vote" phx-value-proposal_id={prop.id} phx-value-voter="alice" phx-value-support="true" class="rounded-lg bg-emerald-600/80 px-3 py-1 text-xs font-semibold text-white hover:bg-emerald-500">
                        Vote YES (Alice)
                      </button>
                      <button type="button" phx-click="dao_vote" phx-value-proposal_id={prop.id} phx-value-voter="bob" phx-value-support="false" class="rounded-lg bg-rose-600/70 px-3 py-1 text-xs font-semibold text-white hover:bg-rose-500">
                        Vote NO (Bob)
                      </button>
                    <% else %>
                      <button type="button" phx-click="dao_execute" phx-value-proposal_id={prop.id} class="rounded-lg bg-indigo-600 px-3 py-1 text-xs font-semibold text-white hover:bg-indigo-500">
                        Execute Payout
                      </button>
                    <% end %>
                  </div>
                <% end %>
              </div>
            </div>
          <% end %>
        <% end %>
      </div>
    </div>
    """
  end

  # --- 6. Signed Escrow Panel ---

  defp escrow_panel(assigns) do
    ~H"""
    <div class="rounded-2xl border border-slate-800 bg-slate-900/60 p-6 space-y-6">
      <div class="flex flex-wrap items-center justify-between gap-2 border-b border-slate-800 pb-4">
        <div>
          <h2 class="text-xl font-semibold text-white">Ed25519 Arbiter-Signed Escrow</h2>
          <p class="text-xs text-slate-400">Cryptographic arbiter verdicts verified in parallel off-chain before triggering atomic on-chain payouts.</p>
        </div>
        <.service_badge service={@service} />
      </div>

      <form phx-submit="escrow_create" class="rounded-xl border border-slate-800 bg-slate-950/70 p-4 flex flex-col gap-3 sm:flex-row sm:items-center">
        <div class="flex-1">
          <label class="text-xs text-slate-400">Escrow Milestone Amount</label>
          <input type="number" min="1" name="amount" value="300000" class="mt-1 w-full rounded-lg border border-slate-700 bg-slate-900 px-3 py-2 text-sm text-white" />
        </div>
        <button type="submit" class="sm:mt-5 rounded-xl bg-emerald-600 px-5 py-2.5 text-xs font-semibold text-white hover:bg-emerald-500">
          Create Milestone Escrow
        </button>
      </form>

      <div class="space-y-3">
        <%= if @data.escrows == [] do %>
          <div class="rounded-xl border border-dashed border-slate-800 p-6 text-center text-xs text-slate-500">
            No escrows yet. Create one above!
          </div>
        <% else %>
          <%= for esc <- @data.escrows do %>
            <% {status_label, badge_cls} = escrow_status_badge(esc.status) %>
            <div class="rounded-xl border border-slate-800 bg-slate-950 p-4 flex flex-wrap items-center justify-between gap-3">
              <div>
                <div class="flex items-center gap-2">
                  <span class="font-mono text-sm font-semibold text-white">Escrow #<%= esc.id %></span>
                  <span class={"rounded-full border px-2 py-0.5 text-[10px] font-semibold " <> badge_cls}>
                    <%= status_label %>
                  </span>
                </div>
                <div class="mt-1 font-mono text-xs text-slate-400">
                  Amount: <span class="text-emerald-300"><%= fmt_num(esc.amount) %></span> · Deadline: #<%= fmt_num(esc.deadline_slot) %>
                </div>
              </div>

              <%= if esc.status == 0 do %>
                <div class="flex gap-2">
                  <button
                    type="button"
                    phx-click="escrow_resolve"
                    phx-value-escrow_id={esc.id}
                    phx-value-release_to_seller="true"
                    class="rounded-lg bg-emerald-600 px-3 py-1.5 text-xs font-semibold text-white hover:bg-emerald-500"
                  >
                    Sign &amp; Release to Seller
                  </button>
                  <button
                    type="button"
                    phx-click="escrow_resolve"
                    phx-value-escrow_id={esc.id}
                    phx-value-release_to_seller="false"
                    class="rounded-lg bg-sky-600/80 px-3 py-1.5 text-xs font-semibold text-white hover:bg-sky-500"
                  >
                    Sign &amp; Refund Buyer
                  </button>
                </div>
              <% end %>
            </div>
          <% end %>
        <% end %>
      </div>
    </div>
    """
  end

  # --- 7. JamX Exchange Panel ---

  defp jamx_panel(assigns) do
    ~H"""
    <div class="rounded-2xl border border-slate-800 bg-slate-900/60 p-6 space-y-6">
      <div class="flex flex-wrap items-center justify-between gap-2 border-b border-slate-800 pb-4">
        <div>
          <h2 class="text-xl font-semibold text-white">JamX Non-Custodial Exchange</h2>
          <p class="text-xs text-slate-400">Full Ed25519-authenticated asset registry, opt-in policies, capped minting, and batch auction engine.</p>
        </div>
        <.service_badge service={@service} />
      </div>

      <form phx-submit="jamx_create_token" class="rounded-xl border border-slate-800 bg-slate-950/70 p-4 flex flex-col gap-3 sm:flex-row">
        <input type="text" name="symbol" placeholder="Symbol (e.g. BTC, USD)" maxlength="8" required class="sm:w-44 rounded-lg border border-slate-700 bg-slate-900 px-3 py-2 text-xs text-white uppercase" />
        <input type="number" min="1" name="cap" value="21000000" placeholder="Mint cap" class="flex-1 rounded-lg border border-slate-700 bg-slate-900 px-3 py-2 text-xs text-white" />
        <button type="submit" class="rounded-lg bg-emerald-600 px-4 py-2 text-xs font-semibold text-white hover:bg-emerald-500">
          List Signed Token
        </button>
      </form>

      <div class="space-y-3">
        <%= if @data.tokens == [] do %>
          <div class="rounded-xl border border-dashed border-slate-800 p-6 text-center text-xs text-slate-500">
            No tokens listed yet. Create one above!
          </div>
        <% else %>
          <%= for tok <- @data.tokens do %>
            <div class="rounded-xl border border-slate-800 bg-slate-950 p-4 space-y-3">
              <div class="flex flex-wrap items-center justify-between gap-2">
                <div>
                  <span class="font-mono text-xs text-slate-500">Asset #<%= tok.id %></span>
                  <h4 class="text-base font-bold text-white"><%= tok.symbol %></h4>
                </div>
                <div class="font-mono text-xs text-slate-300">
                  Supply: <span class="text-emerald-300"><%= fmt_num(tok.supply) %></span> / Cap: <%= fmt_num(tok.mint_cap) %>
                </div>
              </div>

              <div class="grid grid-cols-3 gap-2 rounded-lg bg-slate-900/70 p-2.5 text-center font-mono text-xs">
                <div>
                  <div class="text-[10px] text-slate-400">Issuer</div>
                  <div class="text-white"><%= fmt_num(tok.admin_bal) %></div>
                </div>
                <div>
                  <div class="text-[10px] text-slate-400">Alice</div>
                  <div class="text-white"><%= fmt_num(tok.alice_bal) %></div>
                </div>
                <div>
                  <div class="text-[10px] text-slate-400">Bob</div>
                  <div class="text-white"><%= fmt_num(tok.bob_bal) %></div>
                </div>
              </div>

              <div class="flex flex-wrap gap-2">
                <%= if not tok.alice_accepted do %>
                  <button type="button" phx-click="jamx_accept" phx-value-asset_id={tok.id} phx-value-account="alice" class="rounded-lg border border-indigo-500/40 bg-indigo-500/15 px-3 py-1.5 text-xs font-medium text-indigo-200 hover:bg-indigo-500/25">
                    Alice Opt-In
                  </button>
                <% else %>
                  <button type="button" phx-click="jamx_mint" phx-value-asset_id={tok.id} phx-value-to="alice" phx-value-amount="5000" class="rounded-lg bg-emerald-600/80 px-3 py-1.5 text-xs font-semibold text-white hover:bg-emerald-500">
                    Mint 5,000 → Alice
                  </button>
                <% end %>

                <button type="button" phx-click="jamx_mint" phx-value-asset_id={tok.id} phx-value-to="admin" phx-value-amount="10000" class="rounded-lg bg-slate-800 px-3 py-1.5 text-xs font-semibold text-slate-100 hover:bg-slate-700">
                  Mint 10,000 → Issuer
                </button>
              </div>
            </div>
          <% end %>
        <% end %>
      </div>
    </div>
    """
  end

  # --- 8. Parity Public Testnet Live Telemetry Panel ---

  defp toaster_panel(assigns) do
    ~H"""
    <div class="space-y-6">
      <div class="rounded-2xl border border-slate-800 bg-slate-900/60 p-6">
        <div class="flex flex-wrap items-start justify-between gap-3 border-b border-slate-800 pb-4">
          <div>
            <h2 class="text-xl font-semibold text-white">Parity 10-Core Public JAM Testnet</h2>
            <p class="mt-0.5 text-xs text-slate-400">
              Live telemetry synced directly from <span class="font-mono text-indigo-300">https://jamtoaster.network/chainspec/public.json</span>
            </p>
          </div>
          <span class={[
            "rounded-full px-3 py-1 text-xs font-semibold",
            cond do
              not @toaster.connected -> "bg-slate-800 text-slate-400"
              @toaster.availability_healthy -> "bg-emerald-500/15 text-emerald-300"
              true -> "bg-amber-500/15 text-amber-300"
            end
          ]}>
            <%= cond do %>
              <% not @toaster.connected -> %> Local Proxy Offline
              <% @toaster.availability_healthy -> %> Quorum Healthy — Ready for Deployments
              <% true -> %> Availability Paused (<%= @toaster.online_validators %>/<%= @toaster.quorum_needed %> Quorum)
            <% end %>
          </span>
        </div>

        <%= if @toaster.connected do %>
          <div class="mt-5 grid grid-cols-2 gap-4 sm:grid-cols-4">
            <div class="rounded-xl border border-slate-800 bg-slate-950 p-4">
              <div class="text-xs text-slate-400">Live Best Slot</div>
              <div class="mt-1 font-mono text-xl font-bold text-white">#<%= fmt_num(@toaster.slot) %></div>
            </div>
            <div class="rounded-xl border border-slate-800 bg-slate-950 p-4">
              <div class="text-xs text-slate-400">Finalized Slot</div>
              <div class="mt-1 font-mono text-xl font-bold text-emerald-400">#<%= fmt_num(@toaster.finalized_slot) %></div>
            </div>
            <div class="rounded-xl border border-slate-800 bg-slate-950 p-4">
              <div class="text-xs text-slate-400">Active Cores</div>
              <div class="mt-1 font-mono text-xl font-bold text-indigo-300"><%= @toaster.core_count %></div>
            </div>
            <div class="rounded-xl border border-slate-800 bg-slate-950 p-4">
              <div class="text-xs text-slate-400">Validators Online</div>
              <div class={[
                "mt-1 font-mono text-xl font-bold",
                if(@toaster.availability_healthy, do: "text-emerald-400", else: "text-amber-300")
              ]}>
                <%= @toaster.online_validators %> / <%= @toaster.validator_count %>
              </div>
            </div>
          </div>

          <!-- 30-Validator Live Health Grid -->
          <div class="mt-6">
            <div class="flex items-center justify-between text-xs">
              <span class="font-semibold text-slate-200">Live Validator Availability Matrix (Current Epoch)</span>
              <span class="text-slate-400">Need ≥ <%= @toaster.quorum_needed %>/<%= @toaster.validator_count %> online for work packages to accumulate</span>
            </div>
            <div class="mt-3 grid grid-cols-5 gap-2 sm:grid-cols-10">
              <%= for v <- @toaster.validators do %>
                <div
                  title={"Validator ##{v.index}: blocks=#{v.blocks}, assurances=#{v.assurances}"}
                  class={[
                    "rounded-lg border p-2 text-center font-mono text-[11px]",
                    if(v.online,
                      do: "border-emerald-500/40 bg-emerald-500/15 text-emerald-200",
                      else: "border-slate-800 bg-slate-950 text-slate-600"
                    )
                  ]}
                >
                  <div class="font-bold">V<%= v.index %></div>
                  <div class="text-[9px]"><%= if v.online, do: "ON", else: "OFF" %></div>
                </div>
              <% end %>
            </div>
          </div>

          <!-- Existing Services on Parity Public Testnet -->
          <div class="mt-6">
            <h3 class="text-xs font-semibold uppercase tracking-wider text-slate-400">
              Deployed Services on Parity Public Testnet (<%= length(@toaster.services) %>)
            </h3>
            <div class="mt-2.5 overflow-x-auto rounded-xl border border-slate-800 bg-slate-950">
              <table class="w-full text-left text-xs">
                <thead class="border-b border-slate-800 text-[11px] text-slate-500">
                  <tr>
                    <th class="px-4 py-2.5">Service</th>
                    <th class="px-4 py-2.5">ID</th>
                    <th class="px-4 py-2.5">Code Hash</th>
                  </tr>
                </thead>
                <tbody class="divide-y divide-slate-800/60">
                  <%= for svc <- @toaster.services do %>
                    <tr>
                      <td class="px-4 py-2 font-medium text-white"><%= svc.label %></td>
                      <td class="px-4 py-2 font-mono text-indigo-300">#<%= svc.id %></td>
                      <td class="px-4 py-2 font-mono text-slate-400"><%= short_hash(svc.code_hash) %></td>
                    </tr>
                  <% end %>
                </tbody>
              </table>
            </div>
          </div>
        <% else %>
          <div class="mt-6 rounded-xl border border-dashed border-slate-700 bg-slate-950/60 p-6 text-center text-xs text-slate-400">
            <p>Not connected to <span class="font-mono text-slate-200"><%= @toaster.rpc_url %></span>.</p>
            <p class="mt-2">Click <strong class="text-white">Setup</strong> in the top bar for the one-line command to connect a local node to Parity's public testnet.</p>
          </div>
        <% end %>
      </div>
    </div>
    """
  end

  defp service_badge(assigns) do
    ~H"""
    <%= if @service do %>
      <span class="rounded-full border border-emerald-500/30 bg-emerald-500/15 px-3 py-1 font-mono text-xs text-emerald-300">
        Live · ID #<%= @service.service_id %>
      </span>
    <% else %>
      <span class="rounded-full border border-slate-700 bg-slate-800 px-3 py-1 text-xs text-slate-400">
        Not Deployed
      </span>
    <% end %>
    """
  end
end
