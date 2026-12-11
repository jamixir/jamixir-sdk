defmodule JamXWeb.ExchangeLiveTest do
  use JamXWeb.ConnCase

  test "GET / mounts clean jargon-free JamX exchange and settles crossing orders", %{conn: conn} do
    {:ok, view, html} = live(conn, "/")

    assert html =~ "JamX"
    assert html =~ "Non-Custodial Exchange"
    assert html =~ "Sandbox Mode"
    assert html =~ "Order Book (BTC / BRL)"
    assert html =~ "Match &amp; Settle Orders"
    # Main UI stays clean and consumer-facing without JAM protocol jargon
    refute html =~ "GP v0.8.1"
    refute html =~ "Compiled PVM Blob"

    # Settle pre-queued crossing orders (Alice BUY 15 BTC @ 530 vs Bob SELL 12 BTC @ 490)
    html2 =
      view
      |> element("button[phx-click='execute_batch']")
      |> render_click()

    assert html2 =~ "single fair clearing price"
    assert html2 =~ "#2"
    assert html2 =~ "510.0"
  end

  test "full consumer flow: reserve cap check, Pix escrow confirmation, emergency freeze, and setup modal", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/")

    # 1. Wallet & Assets -> test reserve cap enforcement as Bank
    html = view |> element("button[phx-value-tab='wallet']") |> render_click()
    assert html =~ "Registered Assets &amp; Audited Reserves"
    assert html =~ "BRL"
    assert html =~ "BTC"

    view |> element("button[phx-value-persona='bank']") |> render_click()

    html_cap =
      view
      |> form("form[phx-submit='mint_token']", %{asset_id: "1", to: "alice", amount: "2000000"})
      |> render_submit()

    assert html_cap =~ "Audited reserve cap exceeded"

    # 2. Pix Escrow -> confirm Pix payment received
    html_esc = view |> element("button[phx-value-tab='escrow']") |> render_click()
    assert html_esc =~ "Deal #1"
    assert html_esc =~ "Awaiting Payment"

    html_settled =
      view
      |> element("button[phx-click='oracle_verdict'][phx-value-arrived='true']")
      |> render_click()

    assert html_settled =~ "Paid &amp; Released"

    # 3. Security Vault -> Guardian emergency freezes Alice
    view |> element("button[phx-value-tab='vault']") |> render_click()
    view |> element("button[phx-value-persona='guardian']") |> render_click()

    html_frozen =
      view
      |> form("form[phx-submit='freeze_account']", %{target: "alice"})
      |> render_submit()

    assert html_frozen =~ "Emergency freeze activated"

    html_alice = view |> element("button[phx-value-persona='alice']") |> render_click()
    assert html_alice =~ "FROZEN"

    # 4. Backend & Setup Modal -> explains jamboree + mix jam.deploy + RPC config + Developer Inspector
    html_modal = view |> element("button[phx-click='open_setup_modal']") |> render_click()
    assert html_modal =~ "Backend Connection &amp; Setup"
    assert html_modal =~ "jamboree --nodes 6"
    assert html_modal =~ "mix jam.deploy"
    assert html_modal =~ "Developer Inspector"
  end

  test "REST API endpoints return live telemetry, state, and work packages", %{conn: conn} do
    conn1 = get(conn, "/api/health")
    body1 = json_response(conn1, 200)
    assert body1["status"] == "ok"
    assert body1["service"] == "JamXService"
    assert is_integer(body1["blob_size_bytes"])

    conn2 = get(conn, "/api/state")
    body2 = json_response(conn2, 200)
    assert length(body2["tokens"]) == 2
    assert length(body2["auctions"]) == 1
    assert body2["storage_keys_count"] > 20

    conn3 = get(conn, "/api/work_packages")
    body3 = json_response(conn3, 200)
    assert length(body3["work_packages"]) >= 12
  end
end
