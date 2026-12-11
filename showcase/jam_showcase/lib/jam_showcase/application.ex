defmodule JamShowcase.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    children = [
      {Phoenix.PubSub, name: JamShowcase.PubSub},
      JamShowcase.Hub,
      JamShowcaseWeb.Endpoint
    ]

    opts = [strategy: :one_for_one, name: JamShowcase.Supervisor]
    Supervisor.start_link(children, opts)
  end

  @impl true
  def config_change(changed, _new, removed) do
    JamShowcaseWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
