defmodule JamixirSDK.MixProject do
  use Mix.Project

  @version "0.1.0"
  @source_url "https://github.com/jamixir/jamixir-sdk"

  def project do
    if String.to_integer(System.otp_release()) < 27 do
      Mix.raise("JamixirSDK requires Erlang/OTP 27 or later for :json. Please upgrade Erlang.")
    end

    [
      app: :jamixir_sdk,
      version: @version,
      elixir: "~> 1.17",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      name: "JamixirSDK",
      source_url: @source_url,
      homepage_url: @source_url,
      description:
        "The Elixir framework for building Polkadot JAM services and authorizers (GP v0.8.1)",
      package: package(),
      docs: docs(),
      aliases: aliases()
    ]
  end

  defp package do
    [
      licenses: ["AGPL-3.0-or-later"],
      links: %{"GitHub" => @source_url},
      files:
        ~w(lib priv/native priv/pvm.py scripts/install-pvm.sh native/jam_builder/Cargo.toml native/jam_builder/Cargo.lock native/jam_builder/rust-toolchain.toml native/jam_builder/guest-*.lock native/jam_builder/src docs mix.exs README.md LICENSE)
    ]
  end

  def application do
    [
      extra_applications: [:logger, :crypto, :inets, :ssl]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "examples", "test/support"]
  defp elixirc_paths(:dev), do: ["lib", "examples"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:ex_doc, "~> 0.37", only: :dev, runtime: false}
    ]
  end

  defp docs do
    [
      main: "readme",
      source_ref: "v#{@version}",
      extras: [
        "README.md": [title: "Overview"],
        "docs/LANGUAGE.md": [title: "Elixir language support"],
        "docs/TUTORIAL.md": [title: "End-to-End Tutorial"],
        "docs/HOST_CALLS.md": [title: "Host Calls Reference"],
        "docs/ARCHITECTURE.md": [title: "System Architecture"],
        LICENSE: [title: "License"]
      ],
      groups_for_extras: [
        Guides: [
          "docs/TUTORIAL.md",
          "docs/LANGUAGE.md",
          "docs/HOST_CALLS.md",
          "docs/ARCHITECTURE.md"
        ]
      ],
      groups_for_modules: [
        "Service & Authorizer DSL": [
          JamixirSDK,
          JamixirSDK.Service,
          JamixirSDK.Authorizer,
          JamixirSDK.Schema,
          JamixirSDK.Types,
          JamixirSDK.Types.AccumulateContext,
          JamixirSDK.Types.AuthorizeContext,
          JamixirSDK.Types.RefineContext,
          JamixirSDK.Types.ServiceInfo,
          JamixirSDK.Types.Transfer,
          JamixirSDK.Types.WorkItem,
          JamixirSDK.CompileError
        ],
        "PVM Host Calls & Storage": [
          JamixirSDK.Host,
          JamixirSDK.Storage
        ],
        "Cryptography, Math & Codec": [
          JamixirSDK.Crypto,
          JamixirSDK.Math,
          JamixirSDK.Bytes,
          JamixirSDK.Codec
        ],
        "Networking, Deployment & Work Packages": [
          JamixirSDK.RPC,
          JamixirSDK.WorkPackage,
          JamixirSDK.WorkPackage.Context,
          JamixirSDK.WorkPackage.Item,
          JamixirSDK.Deployer,
          JamixirSDK.Bootstrap,
          JamixirSDK.BlobInspector
        ],
        "Testing & BEAM Simulator": [
          JamixirSDK.Test,
          JamixirSDK.Simulator,
          JamixirSDK.Simulator.RejectedError
        ],
        "Compiler & Build Pipeline": [
          JamixirSDK.Builder,
          JamixirSDK.Compiler.IR,
          JamixirSDK.Compiler.IR.ModuleIR,
          JamixirSDK.Compiler.Validator,
          JamixirSDK.Compiler.TypeSystem,
          JamixirSDK.Compiler.RustCodegen,
          JamixirSDK.Compiler.CrateWriter
        ],
        "Mix CLI Tasks": [
          Mix.Tasks.Jam.New,
          Mix.Tasks.Jam.Build,
          Mix.Tasks.Jam.Deploy,
          Mix.Tasks.Jam.Inspect
        ],
        "Example Services & Authorizers": [
          JamixirSDK.Examples.JamXService,
          JamixirSDK.Examples.AmmPoolService,
          JamixirSDK.Examples.DaoGovernanceService,
          JamixirSDK.Examples.EscrowService,
          JamixirSDK.Examples.TokenService,
          JamixirSDK.Examples.CounterService,
          JamixirSDK.Examples.CasesService,
          JamixirSDK.Examples.HashChainService,
          JamixirSDK.Examples.NestedRefineService,
          JamixirSDK.Examples.AllowListAuthorizer
        ]
      ],
      before_closing_body_tag: &mermaid_config/1
    ]
  end

  defp mermaid_config(:html) do
    """
    <script defer src="https://cdn.jsdelivr.net/npm/mermaid@11/dist/mermaid.min.js"></script>
    <script>
      document.addEventListener("DOMContentLoaded", function () {
        if (!window.mermaid) return;
        mermaid.initialize({ startOnLoad: false, theme: document.body.className.includes("dark") ? "dark" : "default" });
        let id = 0;
        for (const codeEl of document.querySelectorAll("pre code.mermaid")) {
          const preEl = codeEl.parentElement;
          const graphDefinition = codeEl.textContent;
          const graphEl = document.createElement("div");
          const graphId = "mermaid-graph-" + id++;
          mermaid.render(graphId, graphDefinition).then(({ svg, bindFunctions }) => {
            graphEl.innerHTML = svg;
            bindFunctions?.(graphEl);
            preEl.insertAdjacentElement("afterend", graphEl);
            preEl.remove();
          });
        }
      });
    </script>
    """
  end

  defp mermaid_config(_), do: ""

  def cli, do: [preferred_envs: ["test.e2e": :test, "test.unit": :test]]

  defp aliases do
    [
      "test.unit": ["test --exclude e2e"],
      "test.e2e": ["test --only e2e"]
    ]
  end
end
