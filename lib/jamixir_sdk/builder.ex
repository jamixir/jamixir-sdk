defmodule JamixirSDK.Builder do
  @moduledoc """
  Compiles `JamixirSDK.Service` and `JamixirSDK.Authorizer` modules into GP v0.8.1 `.jam`
  PVM blobs using Parity's official Rust SDK (`jam-pvm-common 0.2.0` + `cargo-jam-build 0.2.0`).
  """

  alias JamixirSDK.BlobInspector
  alias JamixirSDK.Compiler.{CrateWriter, RustCodegen, Validator}

  @doc """
  Pre-materializes Rust crates for a list of modules into the shared Cargo workspace
  before building so Cargo compiles `core`, `alloc`, and `jam-pvm-common` only once.
  """
  @spec prepare_workspace([module()], keyword()) :: :ok
  def prepare_workspace(modules, opts \\ []) when is_list(modules) do
    gp = Keyword.get(opts, :gp, "0.8.1")
    work_dir = Path.expand(Keyword.get(opts, :work_dir, default_work_dir(gp)))

    Enum.each(modules, fn mod ->
      if jam_module?(mod) do
        ir = mod.__jam_ir__()
        Validator.validate!(ir)
        {:ok, _} = CrateWriter.write_crate(ir, work_dir, gp: gp)
      end
    end)

    :ok
  end

  @doc """
  Compiles a single `JamixirSDK.Service` or `JamixirSDK.Authorizer` module to a `.jam` PVM blob.

  ## Options
  - `:gp` — Gray Paper target version: `"0.8.1"` (default, Jamixir / PolkaJam 0.2.0) or `"0.8.0"` (PolkaJam 0.1.29 / Parity public JAM Toaster)
  - `:out_dir` — directory where `<crate_name>.jam`, `.polkavm`, and `.hash` are written (default `"priv/jam"` for 0.8.1, `"priv/jam_gp080"` for 0.8.0)
  - `:work_dir` — directory for generated Rust crates & shared Cargo target cache (default `"_build/jam"` for 0.8.1, `"_build/jam_gp080"` for 0.8.0)
  - `:logging` — enable `jam-pvm-common/logging` feature (default `false`)
  - `:profile` — Cargo profile (default `"production"`)
  """
  @spec build(module(), keyword()) :: {:ok, map()} | {:error, term()}
  def build(module, opts \\ []) when is_atom(module) do
    unless jam_module?(module) do
      raise ArgumentError,
            "Module #{inspect(module)} is not a JamixirSDK.Service or JamixirSDK.Authorizer."
    end

    ir = module.__jam_ir__()
    Validator.validate!(ir)

    gp = Keyword.get(opts, :gp, "0.8.1")
    work_dir = Path.expand(Keyword.get(opts, :work_dir, default_work_dir(gp)))
    out_dir = Path.expand(Keyword.get(opts, :out_dir, default_out_dir(gp)))
    target_dir = Path.join(work_dir, "target")

    {:ok, written} = CrateWriter.write_crate(ir, work_dir, gp: gp)

    with {:ok, builder_bin} <- ensure_builder_binary(),
         {:ok, build_json} <-
           run_jam_builder(builder_bin, written.workspace_manifest, ir, target_dir, out_dir, opts),
         {:ok, inspection} <- BlobInspector.inspect_file(build_json["jam_path"]) do
      {:ok,
       %{
         module: module,
         name: ir.name,
         crate_name: ir.crate_name,
         kind: ir.kind,
         gp: gp,
         jam_path: build_json["jam_path"],
         polkavm_path: build_json["polkavm_path"],
         hash_path: build_json["hash_path"],
         size_bytes: build_json["size_bytes"],
         polkavm_size_bytes: build_json["polkavm_size_bytes"],
         code_hash: build_json["code_hash"],
         rust_path: written.lib_rs_path,
         rust_source: written.rust_source,
         inspection: inspection
       }}
    end
  end

  @doc """
  Generates the Rust `src/lib.rs` source string for `module` without running Cargo.
  """
  @spec emit_rust(module(), keyword()) :: String.t()
  def emit_rust(module, opts \\ []) when is_atom(module) do
    ir = module.__jam_ir__()
    Validator.validate!(ir)
    RustCodegen.generate(ir, opts)
  end

  defp default_work_dir("0.8.0"), do: "_build/jam_gp080"
  defp default_work_dir(_), do: "_build/jam"

  defp default_out_dir("0.8.0"), do: "priv/jam_gp080"
  defp default_out_dir(_), do: "priv/jam"

  @doc """
  Discovers all loaded or compiled modules in the current Mix project that use
  `JamixirSDK.Service` or `JamixirSDK.Authorizer`.
  """
  @spec discover_modules() :: [module()]
  def discover_modules do
    app_dirs =
      if function_exported?(Mix.Project, :compile_path, 0) do
        [Mix.Project.compile_path()]
      else
        []
      end

    beam_modules =
      app_dirs
      |> Enum.flat_map(fn dir ->
        dir |> Path.join("*.beam") |> Path.wildcard()
      end)
      |> Enum.map(fn beam ->
        beam |> Path.basename(".beam") |> String.to_atom()
      end)
      |> Enum.uniq()

    loaded_modules = Enum.map(:code.all_loaded(), &elem(&1, 0))

    (beam_modules ++ loaded_modules)
    |> Enum.uniq()
    |> Enum.filter(fn mod ->
      Code.ensure_loaded?(mod) and jam_module?(mod)
    end)
    |> Enum.sort()
  end

  @doc "Returns true if `module` uses `JamixirSDK.Service` or `JamixirSDK.Authorizer`."
  @spec jam_module?(module()) :: boolean()
  def jam_module?(module) when is_atom(module) do
    Code.ensure_loaded?(module) and
      function_exported?(module, :__jam_ir__, 0) and
      function_exported?(module, :__jam_kind__, 0)
  end

  @doc """
  Locates or builds the bundled `jam-builder` Rust binary wrapping `cargo-jam-build 0.2.0`.
  """
  @spec ensure_builder_binary() :: {:ok, String.t()} | {:error, term()}
  def ensure_builder_binary do
    builder_dir = builder_source_dir()
    bin_path = Path.join([builder_dir, "target", "release", "jam-builder"])

    if File.exists?(bin_path) do
      {:ok, bin_path}
    else
      manifest = Path.join(builder_dir, "Cargo.toml")

      unless File.exists?(manifest) do
        {:error, "Missing jam-builder Rust crate at #{manifest}"}
      else
        case System.cmd("cargo", ["build", "--release", "--manifest-path", manifest],
               stderr_to_stdout: true
             ) do
          {_out, 0} -> {:ok, bin_path}
          {out, status} -> {:error, "Failed to build jam-builder (exit #{status}):\n#{out}"}
        end
      end
    end
  end

  defp run_jam_builder(builder_bin, manifest_path, ir, target_dir, out_dir, opts) do
    File.mkdir_p!(target_dir)
    File.mkdir_p!(out_dir)

    args = [
      "--manifest-path",
      manifest_path,
      "--package",
      ir.crate_name,
      "--target-dir",
      target_dir,
      "--out-dir",
      out_dir,
      "--json"
    ]

    args =
      case Keyword.get(opts, :profile) do
        nil -> args
        prof -> args ++ ["--profile", prof]
      end

    args = if Keyword.get(opts, :logging, false), do: args ++ ["--logging"], else: args

    case System.cmd(builder_bin, args, stderr_to_stdout: true) do
      {output, 0} ->
        case extract_build_json(output) do
          {:ok, data} ->
            {:ok, data}

          :error ->
            {:error, "jam-builder succeeded but did not emit JAM_BUILD_RESULT:\n#{output}"}
        end

      {output, status} ->
        {:error, "Rust/PVM build failed for #{ir.name} (exit #{status}):\n#{output}"}
    end
  end

  defp extract_build_json(output) do
    output
    |> String.split("\n")
    |> Enum.find_value(:error, fn line ->
      case String.split(line, "JAM_BUILD_RESULT:", parts: 2) do
        [_, json_str] -> {:ok, :json.decode(json_str)}
        _ -> nil
      end
    end)
  end

  defp builder_source_dir do
    candidates = [
      Path.expand("../../native/jam_builder", __DIR__),
      case :code.priv_dir(:jamixir_sdk) do
        {:error, _} -> nil
        priv_path -> priv_path |> to_string() |> Path.dirname() |> Path.join("native/jam_builder")
      end
    ]

    Enum.find(candidates, fn
      nil -> false
      dir -> File.exists?(Path.join(dir, "Cargo.toml"))
    end) || Path.expand("../../native/jam_builder", __DIR__)
  end
end
