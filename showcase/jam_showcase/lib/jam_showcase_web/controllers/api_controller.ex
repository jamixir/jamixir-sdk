defmodule JamShowcaseWeb.ApiController do
  use JamShowcaseWeb, :controller

  alias JamShowcase.Hub

  def state(conn, _params) do
    snap = Hub.snapshot()

    json(conn, %{
      rpc_url: snap.rpc_url,
      connected: snap.network.connected,
      slot: snap.network.slot,
      finalized_slot: snap.network.finalized_slot,
      deployed_count: map_size(snap.services),
      toaster: %{
        connected: snap.toaster.connected,
        slot: snap.toaster.slot,
        finalized_slot: snap.toaster.finalized_slot,
        core_count: snap.toaster.core_count,
        validator_count: snap.toaster.validator_count,
        online_validators: snap.toaster.online_validators,
        quorum_needed: snap.toaster.quorum_needed,
        availability_healthy: snap.toaster.availability_healthy
      }
    })
  end
end
