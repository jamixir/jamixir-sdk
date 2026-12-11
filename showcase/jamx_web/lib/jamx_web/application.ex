defmodule JamXWeb.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    children = [
      {Phoenix.PubSub, name: JamXWeb.PubSub},
      JamX.JamEngine,
      JamXWeb.Endpoint
    ]

    opts = [strategy: :one_for_one, name: JamXWeb.Supervisor]
    Supervisor.start_link(children, opts)
  end

  @impl true
  def config_change(changed, _new, removed) do
    JamXWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
