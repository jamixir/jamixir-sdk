defmodule JamXWeb.Router do
  use JamXWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {JamXWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", JamXWeb do
    pipe_through :browser

    live "/", ExchangeLive, :index
  end

  scope "/api", JamXWeb do
    pipe_through :api

    get "/health", ApiController, :health
    get "/state", ApiController, :state
    get "/work_packages", ApiController, :work_packages
  end
end
