import Config

port = String.to_integer(System.get_env("PORT") || "4000")

config :jamx_web, JamXWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: port],
  check_origin: false,
  code_reloader: false,
  debug_errors: true,
  secret_key_base:
    "jamx_dev_secret_key_base_0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
  watchers: []

config :jamx_web,
  rpc_url: System.get_env("JAM_RPC_URL") || "http://127.0.0.1:19800/rpc",
  service_id: String.to_integer(System.get_env("JAMX_SERVICE_ID") || "7"),
  auto_seed: true
