# jamixir-sdk (`JamixirSDK`)

**The Elixir framework for building Polkadot JAM Services & Authorizers (GP v0.8.1).**

Write JAM services in [a subset of Elixir](docs/LANGUAGE.md). Define schemas, enums and storage, test on the BEAM with ExUnit, and compile to GP v0.8.1 `.jam` blobs using the Rust SDK.

---

## Quick Example

```elixir
defmodule HashChainService do
  use JamixirSDK.Service

  @rounds 1000

  storage do
    table :hashes, key: :hash32, value: :hash32, prefix: :none
  end

  @impl true
  def refine(_ctx, payload) do
    1..@rounds
    |> Enum.reduce(payload, fn _round, acc ->
      Crypto.blake2b_256(acc)
    end)
  end

  @impl true
  def accumulate(_ctx, items) do
    for {:work_item, item} <- items, {:ok, digest} <- [item.result] do
      if byte_size(digest) == 32 do
        Storage.put(:hashes, item.payload_hash, digest)
        Host.yield_hash(digest)
      end
    end

    :ok
  end
end
```

```bash
mix jam.new my_service              # Scaffold a new JAM service project
mix test                            # Instant pure-Elixir ExUnit tests (BEAM simulator)
mix jam.build                       # Compile Elixir -> Rust SDK -> GP v0.8.1 .jam PVM blob
mix jam.inspect priv/jam/my_service.jam
```

---

## Features

- **[Supported Elixir features](docs/LANGUAGE.md)**
  - `use JamixirSDK.Service` & `use JamixirSDK.Authorizer`
  - Ecto-inspired `schema :account do ... end` (generates both Elixir structs & Rust `#[derive(Encode, Decode)]` structs)
  - Tagged unions `enum :action do ... end` (unit, tuple, and struct variants with identical JAM wire layout)
  - Typed `storage do singleton ...; table ... end` with automatic namespace prefixes (or `prefix: :none` for raw GP keys)
  - Rails-style optional `handle_work_item/2` and `handle_transfer/2` handlers (or full low-level `accumulate/2`)
  - Automatic module attribute inlining (`@rounds 1000`), pipe `|>`, pattern matching, `case`, `cond`, `if`/`unless`, `with`, `for` comprehensions, `Enum.reduce`/`each`/`map`/`filter`/`any?`/`all?`, binary construction & binary pattern matching (`<<0x01, key::binary-size(32)>>`), `defp` helper type inference, and `@spec` support.
- **Compile-Time GP v0.8.1 Safety Checks**
  - Rejects non-deterministic/BEAM-only constructs (`spawn`, `IO`, `File`, floats, `receive`, `try`) with clear `JamixirSDK.CompileError` diagnostics and hints.
  - Enforces JAM execution phase rules (e.g., calling `Storage.put` or `Host.transfer` inside `refine/2`, or `Host.export` inside `accumulate/2`, fails at Elixir compile time!).
- **Wire-Exact BEAM Simulator (`JamixirSDK.Simulator` + `JamixirSDK.Test`)**
  - GP Appendix C codec (`JamixirSDK.Codec`, 100% wire-compatible with `jam-codec 0.1.2`).
  - Pure-Elixir RFC 7693 BLAKE2b-256 (`JamixirSDK.Crypto`, matching `blake2b_simd`).
  - Full `refine`, `accumulate`, `submit` (end-to-end refine→accumulate), `send_transfer`, and `authorize` simulation in ExUnit.
- **Official Parity Rust SDK Backend (`GP v0.8.1`)**
  - Transpiles to clean, `#![no_std]` Rust using `jam-pvm-common 0.2.0`, `jam-types 0.2.0`, `jam-codec 0.1.2`, and `polkavm-derive 0.38.0`.
  - Compiles & links into standard GP v0.8.1 Appendix A.42 `.jam` blobs via `cargo-jam-build 0.2.0` + `polkavm-linker 0.38.0` (`TargetInstructionSet::JamV1`) in a shared Cargo workspace (`_build/jam/`) so rebuilds take ~1–3 seconds!

---

## Included Examples

The end-to-end suite builds all eight examples and compares their outputs and outcomes with Jamixir’s JIP-9 PVM.

- [`examples/jamx_service.ex`](examples/jamx_service.ex) — Full non-custodial exchange (`JamX`) in pure Elixir: Ed25519 verification in `refine`, uniform-price batch auctions, issuer tokens with attestor caps & opt-in, Pix/BTC conditional escrow deals, guardian freeze & daily limits, timelocked upgrades
- [`examples/amm_pool_service.ex`](examples/amm_pool_service.ex) — Constant-product AMM (`x * y = k`, 0.30% fee, 128-bit `Math.isqrt/1` LP shares)
- [`examples/dao_governance_service.ex`](examples/dao_governance_service.ex) — Weighted voting DAO with quorum, deadlines, and real cross-service treasury `Host.transfer/4`
- [`examples/escrow_service.ex`](examples/escrow_service.ex) — Signed-arbiter Ed25519 milestone escrow with timeout refunds and `DeferredTransfer` payouts
- [`examples/hash_chain_service.ex`](examples/hash_chain_service.ex) — GP v0.8.1 `hash_chain` (1000× BLAKE2b-256 + raw storage + yield)
- [`examples/cases_service.ex`](examples/cases_service.ex) — each outcome of a work item: exports, a panic and an oversize output
- [`examples/nested_refine_service.ex`](examples/nested_refine_service.ex) — the Refine of another service in an inner PVM
- [`examples/counter_service.ex`](examples/counter_service.ex) — Stateful counter with `enum` actions, `handle_work_item/2`, and `handle_transfer/2`
- [`examples/token_service.ex`](examples/token_service.ex) — Fungible token ledger with `schema :account`, `enum :action`, `defp` helpers, `with` chains, and overflow-checked math
- [`examples/allow_list_authorizer.ex`](examples/allow_list_authorizer.ex) — JAM authorizer using binary pattern matching, `Host.auth_token/0`, `Host.auth_config/0`, and `Host.reject/1`

## Documentation & Full-Stack Showcase

- [End-to-End Tutorial (`docs/TUTORIAL.md`)](docs/TUTORIAL.md) — Create a service, test on the BEAM, compile `.jam`, launch a 6-node Jamixir testnet with `jamboree`, deploy via `mix jam.deploy`, build & submit Work Packages, and connect Phoenix LiveView
- [Host Calls Reference (`docs/HOST_CALLS.md`)](docs/HOST_CALLS.md) — Complete GP v0.8.1 catalog of every `JamixirSDK.Host` and `JamixirSDK.Storage` call, phase legality matrix, and practical patterns
- [Decentralized System Architecture (`docs/ARCHITECTURE.md`)](docs/ARCHITECTURE.md) — Mermaid diagrams of all components, execution lifecycle, security model, and main actors
- **HexDocs:** Run `mix docs` and open `doc/index.html` for searchable API documentation of every module, host call, Mix task, and guide
- **Full-Stack Phoenix LiveView Apps:**
  - `showcase/jam_showcase` ([README](https://github.com/jamixir/jamixir-sdk/tree/main/showcase/jam_showcase)) — Multi-service live dashboard showcasing all 7 Elixir services on-chain + real-time Parity 10-core Public JAM Toaster telemetry
  - `showcase/jamx_web` ([README](https://github.com/jamixir/jamixir-sdk/tree/main/showcase/jamx_web)) — Consumer-friendly live web UI for `JamX` supporting both live JAM JIP-2 RPC and an embedded sandbox mode

---

## Requirements

- Linux x86-64 or macOS arm64: the Gray Paper rules in [`priv/native`](priv/native/README.md) are compiled for these
- Elixir `~> 1.17` and Erlang/OTP 27 or later (required for `:json`)
- Rust 1.97.1 with `rust-src` (`rustup toolchain install 1.97.1 --profile minimal --component rust-src`)

## Testing the compiled program

Run `mix test` for BEAM tests. The simulator exposes the configured gas balance and
does not estimate instruction costs. For measured gas, run `scripts/install-pvm.sh`
on macOS arm64, then `mix test.e2e` with Python 3 and Rust installed. On other hosts
set `JAMIXIR_PVM_LIB` to an equivalent JIP-9 shared library. Every invocation prints
its outcome and gas consumption, including host charges.

```elixir
{:ok, build} = JamixirSDK.Builder.build(CounterService)
sim = JamixirSDK.Simulator.new(CounterService)
payload = CounterService.encode(:action, {:increment, 1})
result = JamixirSDK.PVM.run(build, sim, :refine, payload)
JamixirSDK.PVM.assert_gas_below(result, 100_000)
```

The test host supports gas, heap growth, protocol parameters, entropy, authorization,
accumulation inputs, local storage, checkpoints, funded deferred transfers, yield,
inner machines, privileged service changes and preimage request queries.
Unhandled calls fail the test. It uses isolated service state and the tiny network parameters.

## CLI Tasks

| Command | Description |
|---|---|
| `mix jam.new my_service` | Scaffold a standalone Elixir JAM service project (`--authorizer` for authorizers) |
| `mix jam.build [Module]` | Compile Elixir services/authorizers to `priv/jam/*.jam` (`--gp 0.8.1\|0.8.0`, `--emit-rust`, `--logging`, `--out-dir`) |
| `mix jam.inspect path.jam` | Decode GP v0.8.1 metadata, memory layout, jump table, and BLAKE2b-256 code hash |
| `mix jam.deploy Module` | Build (if needed) and deploy a service directly over JIP-2 JSON-RPC (100% pure Elixir) |
| `mix test` | Run ExUnit tests (use `mix test.unit` for fast BEAM-only tests, `mix test.e2e` for full Rust/PVM builds) |

## Deploying a Compiled Blob (Pure Elixir — Zero External CLI)

```bash
# Deploy directly to a running Jamixir / PolkaJam node via JIP-2 JSON-RPC:
mix jam.deploy HashChainService --rpc http://127.0.0.1:19800/rpc --amount 1000000000
mix jam.deploy priv/jam/jam_x_service.jam --rpc http://127.0.0.1:19800/rpc --core 0
```

Or programmatically from Elixir:

```elixir
client = JamixirSDK.RPC.new("http://127.0.0.1:19800/rpc")
{:ok, %{service_id: id}} = JamixirSDK.deploy(client, "priv/jam/jam_x_service.jam", amount: 1_000_000)
{:ok, _} = JamixirSDK.transfer(client, id, 500_000)
{:ok, _} = JamixirSDK.submit_item(client, id, payload)
```

---

## License

Licensed under the **GNU Affero General Public License v3.0** (`AGPL-3.0-or-later`). See [LICENSE](LICENSE) for full terms.

## Failures inside services

`raise/1` and `exit/1` abort the invocation. The simulator preserves the reason.
The generated Rust uses a panic with the supplied message. Production builds can
strip that message during optimization. The PVM has no stack unwinding, so
`try`, `rescue`, `throw` and `catch` are rejected at compile time. Use
`{:ok, value}` and `{:error, reason}` with `with` or `case` for recoverable errors.

## Integer and stack limits

An arithmetic result must fit the union of signed and unsigned 64-bit values
(−2⁶³ through 2⁶⁴−1). The compiler uses a wider temporary to check each operation
before conversion to a wire type. Overflow, division by zero and shift counts
outside 0–63 raise `ArithmeticError` on the BEAM and panic on the PVM.
`Bytes.from_u64_le/1` writes the low 64 bits, including for negative results.

A function that calls itself as its last step compiles to a loop: its depth has
no limit. Every other call to a service or helper function that is still pending
counts against the stack, one per 4 KiB, and both runtimes stop at the same depth.
The default stack, 4 MiB, allows 1023 nested calls (the BLAKE2b chain probe succeeds
at depth 1023 and fails at 1024). `use JamixirSDK.Service, stack: 16_773_120`, the
largest, allows 4094. A larger stack costs no gas. The measured frames go up to
about 1 KiB per level, so 4 KiB leaves room for the calls at the deepest level.

## Sharing service code

Declare helper modules with `use JamixirSDK.Helpers`. A service can import
their public functions or call them by module name. Their code is compiled
and validated with the service. Use `schema` for serialized records.
An arbitrary project `defstruct` has no JAM wire layout.

```elixir
defmodule Pricing do
  use JamixirSDK.Helpers
  def double(n), do: n * 2
end

defmodule Receipt do
  use JamixirSDK.Service

  @impl true
  def refine(_ctx, payload) do
    <<n::little-64>> = payload
    Pricing.double(n) |> Bytes.from_u64_le()
  end
end
```
