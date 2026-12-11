defmodule JamShowcase.MixProject do
  use Mix.Project

  def project do
    [
      app: :jam_showcase,
      version: "0.1.0",
      elixir: "~> 1.17",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  def application do
    [
      mod: {JamShowcase.Application, []},
      extra_applications: [:logger, :runtime_tools, :crypto, :inets, :ssl]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", Path.expand("../../examples", __DIR__), "test/support"]
  defp elixirc_paths(_), do: ["lib", Path.expand("../../examples", __DIR__)]

  defp deps do
    [
      {:jamixir_sdk, path: "../.."},
      {:phoenix, "~> 1.7.20"},
      {:phoenix_html, "~> 4.2"},
      {:phoenix_live_view, "~> 1.0"},
      {:bandit, "~> 1.6"},
      {:jason, "~> 1.4"},
      {:lazy_html, ">= 0.1.0", only: :test}
    ]
  end
end
