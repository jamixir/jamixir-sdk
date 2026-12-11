import Config

config :jam_showcase, JamShowcaseWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: JamShowcaseWeb.ErrorHTML, json: JamShowcaseWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: JamShowcase.PubSub,
  live_view: [signing_salt: "jam_showcase_live_salt_2026"]

config :phoenix, :json_library, Jason

config :logger, :console,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

import_config "#{config_env()}.exs"
