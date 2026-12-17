defmodule JamixirSDK do
  @moduledoc """
  **JamixirSDK** — The Elixir framework for building Polkadot JAM Services & Authorizers (GP v0.8.1).

  Write services in a subset of Elixir with declarative Ecto-like `schema`, `enum`, and `storage`
  blocks, test them instantaneously on the BEAM with `JamixirSDK.Test`, and compile them into
  tiny, deterministic, production-ready `.jam` PVM blobs backed by Parity's official Rust SDK
  (`jam-pvm-common 0.2.0` + `cargo-jam-build 0.2.0`).

  ## Quick CLI Commands
  - `mix jam.new my_service` — scaffold a new standalone JAM service project
  - `mix test` — run pure-Elixir ExUnit tests against the built-in JAM host simulator
  - `mix jam.build` — compile your Elixir services/authorizers into `priv/jam/*.jam`
  - `mix jam.inspect priv/jam/my_service.jam` — inspect blob metadata, sizes, code hash, and jump table
  """

  alias JamixirSDK.{BlobInspector, Builder, Deployer}

  @doc "Compiles a JamixirSDK Service or Authorizer module into a `.jam` PVM blob."
  defdelegate build(module, opts \\ []), to: Builder

  @doc "Generates the Rust source code (`src/lib.rs`) for a JamixirSDK module without invoking Cargo."
  defdelegate emit_rust(module), to: Builder

  @doc "Discovers all JamixirSDK Service and Authorizer modules in the project."
  defdelegate discover_modules(), to: Builder

  @doc "Inspects a `.jam` program blob file on disk."
  defdelegate inspect_blob(path), to: BlobInspector, as: :inspect_file

  @doc "Deploys a `.jam` blob or JamixirSDK module to a live JAM node over pure-Elixir JIP-2 RPC."
  defdelegate deploy(rpc_client, target, opts \\ []), to: Deployer

  @doc "Submits a work-item payload to a deployed JAM service over pure-Elixir JIP-2 RPC."
  defdelegate submit_item(rpc_client, service_id, payload, opts \\ []), to: Deployer

  @doc "Transfers funds from the Bootstrap service to a destination service over JIP-2 RPC."
  defdelegate transfer(rpc_client, destination_service_id, amount, opts \\ []), to: Deployer
end
