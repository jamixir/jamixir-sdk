defmodule JamXWeb.ConnCase do
  use ExUnit.CaseTemplate

  using do
    quote do
      @endpoint JamXWeb.Endpoint
      import Plug.Conn
      import Phoenix.ConnTest
      import Phoenix.LiveViewTest
    end
  end

  setup do
    {:ok, _} = JamX.JamEngine.reset_and_seed()
    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end
end
