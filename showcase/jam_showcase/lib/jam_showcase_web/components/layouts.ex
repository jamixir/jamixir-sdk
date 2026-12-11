defmodule JamShowcaseWeb.Layouts do
  use JamShowcaseWeb, :html

  def root(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en" class="dark h-full bg-slate-950 text-slate-100 antialiased">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="csrf-token" content={Plug.CSRFProtection.get_csrf_token()} />
        <title>Elixir Services Live — JamixirSDK Showcase</title>
        <script src="https://cdn.tailwindcss.com"></script>
        <script>
          tailwind.config = {
            darkMode: 'class',
            theme: {
              extend: {
                fontFamily: {
                  sans: ['Inter', 'system-ui', 'sans-serif'],
                  mono: ['JetBrains Mono', 'ui-monospace', 'SFMono-Regular', 'monospace']
                }
              }
            }
          }
        </script>
        <script defer src="/vendor/phoenix/phoenix.min.js"></script>
        <script defer src="/vendor/live_view/phoenix_live_view.min.js"></script>
        <script defer src="/assets/app.js"></script>
      </head>
      <body class="min-h-full bg-slate-950 text-slate-100 selection:bg-emerald-500/30 selection:text-emerald-200">
        <%= @inner_content %>
      </body>
    </html>
    """
  end

  def app(assigns) do
    ~H"""
    <main class="min-h-screen">
      <%= @inner_content %>
    </main>
    """
  end
end
