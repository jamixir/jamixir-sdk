defmodule Mix.Tasks.Jam.Build do
  @shortdoc "Compiles JamixirSDK Elixir services and authorizers into GP v0.8.1 .jam PVM blobs"

  @moduledoc """
  Compiles Elixir modules using `JamixirSDK.Service` or `JamixirSDK.Authorizer` into
  deterministic PolkaVM `.jam` program blobs using Parity's Rust SDK
  (`jam-pvm-common 0.2.0` + `cargo-jam-build 0.2.0`).

  ## Usage

      mix jam.build                         # Build all discovered services & authorizers
      mix jam.build HashChainService        # Build a specific module
      mix jam.build --gp 0.8.0              # Target GP v0.8.0 (e.g. Parity public JAM Toaster)
      mix jam.build --out-dir blobs         # Custom output directory (default: priv/jam)
      mix jam.build --emit-rust             # Print generated Rust source without compiling PVM
      mix jam.build --logging               # Enable PVM host-call logging feature
  """

  use Mix.Task

  alias JamixirSDK.Builder

  @impl Mix.Task
  def run(argv) do
    Mix.Task.run("compile")

    {opts, positional, _invalid} =
      OptionParser.parse(argv,
        strict: [
          gp: :string,
          out_dir: :string,
          work_dir: :string,
          emit_rust: :boolean,
          logging: :boolean,
          profile: :string
        ]
      )

    gp = Keyword.get(opts, :gp, "0.8.1")
    modules = resolve_modules(positional)

    if modules == [] do
      Mix.shell().error(
        "No JamixirSDK.Service or JamixirSDK.Authorizer modules found. " <>
          "Create one with `use JamixirSDK.Service` or run `mix jam.new my_service`."
      )

      exit({:shutdown, 1})
    end

    if Keyword.get(opts, :emit_rust, false) do
      Enum.each(modules, fn mod ->
        Mix.shell().info("=== Generated Rust for #{inspect(mod)} (GP v#{gp}) ===")
        Mix.shell().info(Builder.emit_rust(mod, gp: gp))
      end)
    else
      build_opts = Keyword.take(opts, [:gp, :out_dir, :work_dir, :logging, :profile])
      Builder.prepare_workspace(modules, build_opts)

      Mix.shell().info("Building #{length(modules)} JAM PVM module(s) (GP v#{gp})...\n")

      results =
        Enum.map(modules, fn mod ->
          kind = mod.__jam_kind__()
          Mix.shell().info("  -> Compiling #{inspect(mod)} (#{kind})...")

          case Builder.build(mod, build_opts) do
            {:ok, res} ->
              print_success(res)
              res

            {:error, reason} ->
              Mix.shell().error("\nBuild failed for #{inspect(mod)}:\n#{reason}")
              exit({:shutdown, 1})
          end
        end)

      Mix.shell().info("\nBuilt #{length(results)} JAM blob(s) successfully.")

      if first = List.first(results) do
        rel = Path.relative_to_cwd(first.jam_path)
        Mix.shell().info("Next step: `mix jam.deploy #{rel}` or `mix jam.inspect #{rel}`")
      end
    end
  end

  defp resolve_modules([]) do
    Builder.discover_modules()
  end

  defp resolve_modules(names) do
    Enum.map(names, fn name ->
      mod = Module.concat([name])

      unless Builder.jam_module?(mod) do
        Mix.raise(
          "Module #{inspect(mod)} not found or does not use `JamixirSDK.Service` / `JamixirSDK.Authorizer`."
        )
      end

      mod
    end)
  end

  defp print_success(res) do
    insp = res.inspection
    rel_jam = Path.relative_to_cwd(res.jam_path)
    kb = Float.round(res.size_bytes / 1024, 2)

    Mix.shell().info(
      "     OK  #{rel_jam} (#{res.size_bytes} bytes / #{kb} KiB)\n" <>
        "         code_hash: 0x#{res.code_hash}\n" <>
        "         layout:    ro=#{insp.ro_data_bytes}B rw=#{insp.rw_data_bytes}B " <>
        "zero_pages=#{insp.zero_pages} stack=#{insp.stack_bytes}B " <>
        "code=#{insp.pvm_instructions_bytes}B jump_table=#{length(insp.jump_table)} entries"
    )
  end
end
