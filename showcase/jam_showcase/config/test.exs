import Config

config :jam_showcase, JamShowcaseWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base:
    "jam_showcase_test_secret_key_base_0123456789abcdef0123456789abcdef0123456789abcdef",
  server: false

config :jam_showcase,
  rpc_url: "http://127.0.0.1:19800/rpc",
  toaster_rpc_url: "http://127.0.0.1:19856/rpc",
  poll_enabled: false

config :logger, level: :warning
