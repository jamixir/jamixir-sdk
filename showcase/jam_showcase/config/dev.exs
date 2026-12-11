import Config

port = String.to_integer(System.get_env("PORT") || "4001")

config :jam_showcase, JamShowcaseWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: port],
  check_origin: false,
  code_reloader: false,
  debug_errors: true,
  secret_key_base:
    "jam_showcase_dev_secret_key_base_0123456789abcdef0123456789abcdef0123456789abcdef",
  watchers: []

config :jam_showcase,
  rpc_url: System.get_env("JAM_RPC_URL") || "http://127.0.0.1:19800/rpc",
  toaster_rpc_url: System.get_env("TOASTER_RPC_URL") || "http://127.0.0.1:19856/rpc",
  poll_enabled: true
