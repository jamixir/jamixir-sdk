defmodule JamShowcaseWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :jam_showcase

  @session_options [
    store: :cookie,
    key: "_jam_showcase_key",
    signing_salt: "jam_showcase_cookie_salt",
    same_site: "Lax"
  ]

  socket "/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [session: @session_options]],
    longpoll: false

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
    from: :jam_showcase,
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
  plug JamShowcaseWeb.Router
end
