defmodule JamShowcaseWeb.ShowcaseLiveTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint JamShowcaseWeb.Endpoint

  test "renders overview, switches tabs across all 7 services & public testnet, and opens setup modal" do
    conn = build_conn()
    {:ok, view, html} = live(conn, "/")

    assert html =~ "Elixir Services Live Showcase"
    assert html =~ "Counter"
    assert html =~ "Verifiable Hash"
    assert html =~ "Token Ledger"
    assert html =~ "Swap Pool"
    assert html =~ "DAO Treasury"
    assert html =~ "Signed Escrow"
    assert html =~ "JamX Exchange"
    assert html =~ "Parity Public Testnet"

    # Switch to Counter tab
    html = view |> element("button[phx-value-tab='counter']") |> render_click()
    assert html =~ "Stateful Counter"

    # Switch to Public Testnet tab
    html =
      view
      |> element("button[phx-value-tab='toaster'][phx-click='select_tab']", ~r/^\s*Public Testnet\s*$/)
      |> render_click()
    assert html =~ "Parity 10-Core Public JAM Testnet"

    # Open Setup Modal & Developer Inspector
    html = view |> element("button[phx-click='open_setup']") |> render_click()
    assert html =~ "Network &amp; Backend Setup"

    html = view |> element("button[phx-click='toggle_dev_details']") |> render_click()
    assert html =~ "Service ID"
  end

  test "GET /api/state returns JSON status" do
    conn = get(build_conn(), "/api/state")
    assert conn.status == 200
    body = Jason.decode!(conn.resp_body)
    assert Map.has_key?(body, "rpc_url")
    assert Map.has_key?(body, "toaster")
  end
end
