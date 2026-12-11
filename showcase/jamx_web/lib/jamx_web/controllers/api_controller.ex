defmodule JamXWeb.ApiController do
  use JamXWeb, :controller

  alias JamX.JamEngine

  def health(conn, _params) do
    snap = JamEngine.snapshot()

    json(conn, %{
      status: "ok",
      service: "JamXService",
      mode: snap.mode,
      service_id: snap.service_id,
      slot: snap.slot,
      blob_size_bytes: snap.blob_info.size_bytes,
      code_hash: "0x" <> snap.blob_info.code_hash_hex
    })
  end

  def state(conn, _params) do
    snap = JamEngine.snapshot()

    json(conn, %{
      mode: snap.mode,
      rpc_url: snap.rpc_url,
      rpc_status: snap.rpc_status,
      service_id: snap.service_id,
      slot: snap.slot,
      tokens:
        Enum.map(snap.tokens, fn t ->
          %{
            id: t.id,
            symbol: t.symbol,
            supply: t.supply,
            mint_cap: t.mint_cap,
            frozen: t.frozen,
            issuer: t.issuer_name,
            attestor: t.attestor_name
          }
        end),
      auctions: snap.auctions,
      deals_count: length(snap.deals),
      pending_orders_count: length(snap.pending_orders),
      work_packages_count: length(snap.work_packages),
      storage_keys_count: length(snap.raw_storage)
    })
  end

  def work_packages(conn, _params) do
    snap = JamEngine.snapshot()
    json(conn, %{work_packages: snap.work_packages})
  end
end
