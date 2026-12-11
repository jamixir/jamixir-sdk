import Config

config :jamx_web, JamXWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: JamXWeb.ErrorHTML, json: JamXWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: JamXWeb.PubSub,
  live_view: [signing_salt: "jamx_live_salt_2026"]

config :phoenix, :json_library, Jason

config :logger, :console,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

import_config "#{config_env()}.exs"
