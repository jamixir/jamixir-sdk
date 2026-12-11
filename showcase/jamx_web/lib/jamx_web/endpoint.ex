defmodule JamXWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :jamx_web

  @session_options [
    store: :cookie,
    key: "_jamx_web_key",
    signing_salt: "jamx_cookie_salt",
    same_site: "Lax"
  ]

  socket "/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [session: @session_options]],
    longpoll: false

  # Serve Phoenix & LiveView static JS directly from deps (zero Node/esbuild needed!)
  plug Plug.Static,
    at: "/vendor/phoenix",
    from: {:phoenix, "priv/static"},
    gzip: false,
    only: ~w(phoenix.min.js)

  plug Plug.Static,
    at: "/vendor/live_view",
    from: {:phoenix_live_view, "priv/static"},
    gzip: false,
    only: ~w(phoenix_live_view.min.js)

  plug Plug.Static,
    at: "/",
    from: :jamx_web,
    gzip: false,
    only: ~w(assets favicon.ico)

  plug Plug.RequestId
  plug Plug.Parsers,
    parsers: [:urlencoded, :multipart, :json],
    pass: ["*/*"],
    json_decoder: Phoenix.json_library()

  plug Plug.MethodOverride
  plug Plug.Head
  plug Plug.Session, @session_options
  plug JamXWeb.Router
end
