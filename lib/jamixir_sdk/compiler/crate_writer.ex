defmodule JamixirSDK.Compiler.CrateWriter do
  @moduledoc """
  Materializes a shared Cargo workspace at `_build/jam/` containing all generated
  `#![no_std]` Rust service & authorizer crates targeting `jam-pvm-common 0.2.0`
  and `cargo-jam-build 0.2.0`.

  Sharing a single Cargo workspace root keeps `--remap-path-prefix` identical across
  every service so Rust `core`, `alloc`, and `jam-pvm-common` are compiled only once!
  """

  alias JamixirSDK.Compiler.IR.ModuleIR
  alias JamixirSDK.Compiler.RustCodegen

  @native Path.expand("../../../native/jam_builder", __DIR__)
  @external_resource Path.join(@native, "rust-toolchain.toml")
  @toolchain File.read!(@external_resource)

  @doc """
  Generates the Rust crate for `ir` inside `<work_dir>/crates/<crate_name>` and
  maintains the shared workspace manifest `<work_dir>/Cargo.toml`.

  ## Options
  - `:gp` — Gray Paper target version: `"0.8.1"` (default, `jam-pvm-common 0.2.0`) or
    `"0.8.0"` (`jam-pvm-common 0.1.29`, e.g. Parity public JAM Toaster testnet).

  Returns `{:ok, %{workspace_manifest: path, crate_dir: path, manifest_path: path, lib_rs_path: path, rust_source: src}}`.
  """
  @spec write_crate(ModuleIR.t(), String.t(), keyword()) :: {:ok, map()}
  def write_crate(%ModuleIR{} = ir, work_dir, opts \\ []) do
    gp = Keyword.get(opts, :gp, "0.8.1")
    crates_root = Path.join(work_dir, "crates")
    crate_dir = Path.join(crates_root, ir.crate_name)
    src_dir = Path.join(crate_dir, "src")
    File.mkdir_p!(src_dir)

    cargo_toml = render_cargo_toml(ir, gp)
    rust_source = RustCodegen.generate(ir, gp: gp)

    manifest_path = Path.join(crate_dir, "Cargo.toml")
    lib_rs_path = Path.join(src_dir, "lib.rs")
    workspace_manifest = Path.join(work_dir, "Cargo.toml")

    write_if_changed!(Path.join(work_dir, "rust-toolchain.toml"), @toolchain)
    # Start with the pinned registry graph. Cargo adds the local workspace members.
    seed = Path.join(@native, "guest-#{gp}.lock")
    lock = Path.join(work_dir, "Cargo.lock")
    if File.exists?(seed) and not File.exists?(lock), do: File.cp!(seed, lock)
    write_if_changed!(manifest_path, cargo_toml)
    write_if_changed!(lib_rs_path, rust_source)
    link_guest_library(Path.join(crate_dir, "build.rs"), rust_source)
    write_if_changed!(workspace_manifest, render_workspace_toml())

    {:ok,
     %{
       workspace_manifest: workspace_manifest,
       crate_dir: crate_dir,
       manifest_path: manifest_path,
       lib_rs_path: lib_rs_path,
       rust_source: rust_source
     }}
  end

  # Only the services that call the library are linked with it
  defp link_guest_library(build_rs, rust_source) do
    if RustCodegen.guest_library?(rust_source) do
      dir = :jamixir_sdk |> :code.priv_dir() |> Path.join("native")

      write_if_changed!(build_rs, """
      fn main() {
          println!("cargo:rustc-link-search=native={}", #{inspect(dir)});
          println!("cargo:rerun-if-changed={}", #{inspect(Path.join(dir, "libjamixir_guest.a"))});
      }
      """)
    else
      File.rm(build_rs)
    end
  end

  defp render_workspace_toml do
    """
    [workspace]
    resolver = "2"
    members = ["crates/*"]

    [profile.production]
    inherits = "release"
    opt-level = "z"
    lto = true
    codegen-units = 1
    overflow-checks = true
    panic = "abort"
    """
  end

  defp render_cargo_toml(%ModuleIR{} = ir, gp) do
    jam_type = if ir.kind == :service, do: "service", else: "authorizer"
    pvm_feature = jam_type
    authors_toml = Enum.map_join(ir.authors || ["JamixirSDK"], ", ", &inspect/1)

    {pvm_ver, types_ver, derive_ver, codec_ver} =
      case gp do
        "0.8.0" ->
          {"0.1.29", "0.1.29", "0.37.0", "0.1.1"}

        "0.8.1" ->
          {"0.2.0", "0.2.0", "0.38.0", "0.1.2"}

        other ->
          raise ArgumentError,
                "Unsupported Gray Paper target #{inspect(other)}. Expected \"0.8.1\" or \"0.8.0\"."
      end

    extra_deps =
      [
        if(ir.uses_ed25519,
          do: ~s|ed25519-dalek = { version = "=2.2.0", default-features = false }|
        ),
        if(ir.uses_sha256,
          do: ~s|sha2 = { version = "=0.10.9", default-features = false }|
        )
      ]
      |> Enum.reject(&is_nil/1)
      |> Enum.join("\n")

    extra_block = if extra_deps == "", do: "", else: "\n" <> extra_deps

    """
    [package]
    name = #{inspect(ir.crate_name)}
    version = #{inspect(ir.version || "0.1.0")}
    edition = "2024"
    license = #{inspect(ir.license || "AGPL-3.0-or-later")}
    authors = [#{authors_toml}]

    [lib]
    name = #{inspect(ir.crate_name)}
    path = "src/lib.rs"

    [features]
    default = []
    logging = ["jam-pvm-common/logging"]

    [package.metadata.jam]
    type = #{inspect(jam_type)}
    name = #{inspect(ir.name)}

    [dependencies]
    jam-pvm-common = { version = #{inspect("=" <> pvm_ver)}, default-features = false, features = [#{inspect(pvm_feature)}] }
    jam-types = { version = #{inspect("=" <> types_ver)}, default-features = false }
    polkavm-derive = { version = #{inspect("=" <> derive_ver)}, default-features = false }
    codec = { package = "jam-codec", version = #{inspect("=" <> codec_ver)}, default-features = false, features = ["derive"] }
    unicode-segmentation = { version = "=1.12.0", default-features = false }
    blake2b_simd = { version = "=1.0.5", default-features = false }#{extra_block}
    """
  end

  # Only rewrite files when content actually changed so Cargo incremental caching stays hot!
  defp write_if_changed!(path, content) do
    case File.read(path) do
      {:ok, ^content} -> :ok
      _ -> File.write!(path, content)
    end
  end
end
