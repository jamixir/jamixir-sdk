use anyhow::{Context, Result};
use cargo_jam_build::{BlobType, Options, Workspace};
use clap::Parser;
use std::path::PathBuf;

#[derive(Parser, Debug)]
#[command(name = "jam-builder", about = "JamixirSDK Rust/PVM blob compiler wrapper")]
struct Args {
    /// Path to Cargo.toml of the generated service/authorizer crate or workspace
    #[arg(long)]
    manifest_path: PathBuf,

    /// Package name to build
    #[arg(short = 'p', long)]
    package: String,

    /// Shared target directory to cache Rust core/alloc/jam-pvm-common builds
    #[arg(long)]
    target_dir: Option<PathBuf>,

    /// Output directory to copy the final .jam, .polkavm, and .hash files
    #[arg(long)]
    out_dir: Option<PathBuf>,

    /// Optional blob type override ("service" or "authorizer")
    #[arg(long = "type")]
    blob_type: Option<BlobType>,

    /// Optional metadata name override
    #[arg(long)]
    name: Option<String>,

    /// Cargo profile (defaults to "production")
    #[arg(long)]
    profile: Option<String>,

    /// Enable jam-pvm-common logging feature
    #[arg(long, default_value_t = false)]
    logging: bool,

    /// Emit machine-readable JSON result line prefixed with JAM_BUILD_RESULT:
    #[arg(long, default_value_t = false)]
    json: bool,
}

fn main() {
    if let Err(err) = run(Args::parse()) {
        eprintln!("jam-builder error: {err:#}");
        std::process::exit(1);
    }
}

fn run(args: Args) -> Result<()> {
    let workspace = Workspace::open(Some(&args.manifest_path))
        .with_context(|| format!("failed to open cargo workspace at {}", args.manifest_path.display()))?;

    let mut cargo_args = Vec::new();
    if args.logging {
        cargo_args.push("--features".to_string());
        cargo_args.push("logging".to_string());
    }

    let options = Options {
        profile: args.profile,
        inner_name: args.name,
        keep_debug_info: Some(false),
        immediate_abort: Some(true),
        target_dir: args.target_dir,
        cargo_args,
        rustflags: Vec::new(),
    };

    let artifacts = workspace
        .build(&args.package, args.blob_type, &options)
        .with_context(|| format!("failed to build JAM blob for `{}`", args.package))?;

    let blob = artifacts.blob;
    let raw = artifacts.raw_polkavm_blob;

    let (final_jam_path, final_pvm_path, final_hash_path) = if let Some(out_dir) = &args.out_dir {
        std::fs::create_dir_all(out_dir)?;
        let jam_name = blob.path.file_name().context("missing jam file name")?;
        let pvm_name = raw.path.file_name().context("missing polkavm file name")?;
        let stem = blob.path.file_stem().context("missing stem")?.to_string_lossy();

        let jam_dest = out_dir.join(jam_name);
        let pvm_dest = out_dir.join(pvm_name);
        let hash_dest = out_dir.join(format!("{stem}.hash"));

        std::fs::write(&jam_dest, &blob.bytes)?;
        std::fs::write(&pvm_dest, &raw.bytes)?;
        std::fs::write(&hash_dest, &blob.hash)?;

        (jam_dest, pvm_dest, hash_dest)
    } else {
        let stem = blob.path.file_stem().context("missing stem")?.to_string_lossy();
        let hash_path = blob.path.parent().unwrap().join(format!("{stem}.hash"));
        (blob.path.clone(), raw.path.clone(), hash_path)
    };

    let hash_hex: String = blob.hash.iter().map(|b| format!("{b:02x}")).collect();

    if args.json {
        let payload = serde_json::json!({
            "package": args.package,
            "jam_path": final_jam_path.display().to_string(),
            "polkavm_path": final_pvm_path.display().to_string(),
            "hash_path": final_hash_path.display().to_string(),
            "size_bytes": blob.bytes.len(),
            "polkavm_size_bytes": raw.bytes.len(),
            "code_hash": hash_hex,
        });
        println!("JAM_BUILD_RESULT:{payload}");
    } else {
        println!("Built {} ({} bytes) -> {}", args.package, blob.bytes.len(), final_jam_path.display());
        println!("Code hash: 0x{hash_hex}");
    }

    Ok(())
}
