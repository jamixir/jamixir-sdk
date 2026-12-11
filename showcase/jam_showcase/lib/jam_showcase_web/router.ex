defmodule JamShowcaseWeb.Router do
  use JamShowcaseWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {JamShowcaseWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", JamShowcaseWeb do
    pipe_through :browser

    live "/", ShowcaseLive, :index
  end

  scope "/api", JamShowcaseWeb do
    pipe_through :api

    get "/state", ApiController, :state
  end
end
