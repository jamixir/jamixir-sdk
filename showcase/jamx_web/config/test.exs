import Config

config :jamx_web, JamXWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base:
    "jamx_test_secret_key_base_0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
  server: false

config :jamx_web,
  rpc_url: "http://127.0.0.1:19899/rpc",
  service_id: 7,
  auto_seed: false

config :logger, level: :warning
