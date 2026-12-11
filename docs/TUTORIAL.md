# End-to-End Tutorial: From Pure Elixir to a Full-Stack JAM App (JamixirSDK + Jamixir + Phoenix LiveView)

This tutorial walks through the complete workflow to **author, test, compile, deploy, build Work Packages, and run a live Phoenix LiveView frontend connected to a JAM network** — 100% in Elixir, transparently compiled to deterministic PolkaVM GP v0.8.1 `.jam` blobs via Parity's Rust SDK.

---

## Prerequisites

| Tool | Version | Purpose |
|---|---|---|
| Elixir + Erlang/OTP | Elixir `1.20.5-otp-27` (via `mise`) or `1.17+` | JamixirSDK services, Jamixir node, and Phoenix LiveView app |
| Rust toolchain + `rust-src` | `stable` (`rustup component add rust-src`) | `#![no_std]` → RISC-V64EMAC PolkaVM `.jam` compilation |
| JamixirSDK | `https://github.com/jamixir/jamixir-sdk` | Elixir JAM framework, `.jam` compiler, pure-Elixir JIP-2 deployer & WorkPackage builder |
| [Jamixir](https://github.com/jamixir/jamixir) | `https://github.com/jamixir/jamixir` | GP v0.8.1 JAM validator node, JIP-2 RPC/WS server, and Work Package builder |
| [jamboree](https://github.com/jamixir/jamboree) | `https://github.com/jamixir/jamboree` | Single-command local JAM testnet launcher with live TUI log grid & JIP-3 telemetry |

---

## Part 1 — Create a New JAM Service in Pure Elixir

`JamixirSDK` brings a **Ruby on Rails / Phoenix + Ecto** developer experience to Polkadot JAM:

```bash
git clone https://github.com/jamixir/jamixir-sdk
cd jamixir-sdk
mix jam.new my_exchange
cd my_exchange
mix deps.get
```

The generator scaffolds:
- `lib/my_exchange.ex` — your JAM service using `use JamixirSDK.Service`
- `test/my_exchange_test.exs` — fast pure-Elixir `ExUnit` tests
- `priv/jam/` — output directory for compiled `.jam` PVM blobs

### Anatomy of a `JamixirSDK.Service`

Under Gray Paper v0.8.1, every JAM service splits execution into two complementary phases:

1. **`refine/2` (In-Core, Stateless, high gas budget):**
   - Executes on the **Guarantors** assigned to the Work Package's core.
   - Ideal for CPU-intensive stateless verification: **Ed25519** signature checks, order book sorting, uniform clearing price discovery, or proof verification.
   - Cannot mutate global on-chain storage; returns a compact `WorkOutput`.
2. **`accumulate/2` (On-Chain, Stateful, atomic):**
   - Executes across all **Validators** once Data Availability (DA) is assured.
   - Receives refined `WorkItem`s and incoming `DeferredTransfer`s, applies deterministic mutations via `Storage`, and may invoke `Host.transfer/4`, `Host.upgrade/1`, and `Host.yield_hash/1`.

Complete example (modeled after `JamXService` in `examples/jamx_service.ex`):

```elixir
defmodule MyExchange do
  use JamixirSDK.Service, name: "MyExchange"

  # 1. Typed schemas (100% wire-compatible with Rust jam-codec 0.1.2)
  schema :token_info do
    field :issuer, :hash32
    field :attestor, :hash32
    field :symbol, :bytes
    field :supply, :u64, default: 0
    field :mint_cap, :u64, default: 0
    field :frozen, :bool, default: false
  end

  # 2. Tagged union enums for payloads and verified refine outputs
  enum :op do
    variant :create_token, symbol: :bytes, attestor: :hash32, initial_cap: :u64
    variant :mint, asset_id: :u32, to: :hash32, amount: :u64
    variant :transfer, asset_id: :u32, to: :hash32, amount: :u64
  end

  enum :payload do
    variant :signed_op, account: :hash32, signer: :hash32, nonce: :u64, op: :op, sig: :sig64
  end

  # 3. Declarative tables & singletons in the JAM State Trie
  storage do
    singleton :next_asset_id, :u32, default: 1
    table :tokens, key: :u32, value: :token_info
    table :balances, key: {:tuple, [:hash32, :u32]}, value: :u64, default: 0
  end

  # 4. Stateless in-core phase (Guarantors): strictly verify Ed25519 signature
  @impl true
  def refine(ctx, raw_payload) do
    case decode(:payload, raw_payload) do
      {:ok, {:signed_op, %{account: acct, signer: signer, nonce: nonce, op: op, sig: sig}}} ->
        msg = "EX:v1" <> Bytes.from_u32_le(ctx.service_id) <> acct <> Bytes.from_u64_le(nonce) <> encode(:op, op)
        if Crypto.ed25519_verify(signer, msg, sig), do: raw_payload, else: <<>>

      _ ->
        <<>>
    end
  end

  # 5. Stateful on-chain phase (Validators): atomic settlement in the State Trie
  @impl true
  def handle_work_item(_ctx, item) do
    with {:ok, data} <- item.result,
         {:ok, {:signed_op, %{account: acct, op: {:mint, %{asset_id: id, to: to, amount: amt}}}}} <-
           decode(:payload, data) do
      bal = Storage.get(:balances, {to, id})
      Storage.put(:balances, {to, id}, Math.saturating_add(bal, amt))
      {:yield, Crypto.blake2b_256(acct <> Bytes.from_u64_le(amt))}
    else
      _ -> :ok
    end
  end
end
```

---

## Part 2 — Instant Testing on the BEAM with `JamixirSDK.Test`

Before compiling a single byte of Rust or PolkaVM, you can test your entire service — including real Ed25519 signing/verification, `refine/2`, `accumulate/2`, `Host.transfer/4`, storage keys, and replay protection — in milliseconds with `ExUnit`:

```elixir
defmodule MyExchangeTest do
  use ExUnit.Case, async: true
  use JamixirSDK.Test

  test "end-to-end Ed25519 signed operation" do
    {alice_pub, alice_sk} = Crypto.dev_keypair("alice")
    sim = start_service(MyExchange, service_id: 7, slot: 100)

    op = {:mint, %{asset_id: 1, to: alice_pub, amount: 50_000}}
    msg = "EX:v1" <> Bytes.from_u32_le(7) <> alice_pub <> Bytes.from_u64_le(0) <> MyExchange.encode(:op, op)
    sig = Crypto.ed25519_sign(alice_sk, msg)
    payload = MyExchange.encode(:payload, {:signed_op, %{account: alice_pub, signer: alice_pub, nonce: 0, op: op, sig: sig}})

    {:ok, _res, sim} = submit(sim, payload)
    assert storage_get(sim, :balances, {alice_pub, 1}) == 50_000
  end
end
```

Run the full unit & complex-service test suite (`JamXService`, `AmmPoolService`, `DaoGovernanceService`, `EscrowService`, and more):

```bash
mix test --exclude e2e
```

---

## Part 3 — Compile to `.jam` (PolkaVM GP v0.8.1) & Inspect the Blob

`mix jam.build` handles the full compilation pipeline automatically:
1. Extracts the compile-time IR from your Elixir module AST.
2. Runs type inference and emits clean `#![no_std]` Rust into `_build/jam/crates/<service>/src/lib.rs` inside a shared Cargo workspace (so `core`, `alloc`, and `jam-pvm-common 0.2.0` compile only once).
3. Automatically emits `polkavm_derive::min_stack_size!(65536)` for services using Ed25519 or many handlers (preventing stack overflow against PolkaVM's default 8 KiB stack).
4. Invokes `jam-builder` (`cargo-jam-build 0.2.0` + `polkavm-linker 0.38.0`) to produce the GP v0.8.1 Appendix A.42 `.jam` blob in `priv/jam/<service>.jam`.

```bash
mix jam.build
```

Inspect the compiled **JamX** blob:

```bash
mix jam.inspect priv/jam/jam_x_service.jam
```

Actual output:

```text
JAM Program Blob (GP v0.8.1 Appendix A.42)
==========================================
File:             priv/jam/jam_x_service.jam
Total size:       96976 bytes (94.7 KiB)
Code hash:        0x5159e89491e7debf500bf72805ed23dfafe3a91b2ca08703dde428b57c26bd1e
Metadata:         JamXService v0.1.0 (AGPL-3.0-or-later) by JamixirSDK (49 bytes)
RO data:          1168 bytes
RW data:          12 bytes
Zero pages:       2 (8192 bytes)
Stack size:       65536 bytes
Code blob:        95739 bytes
PVM instructions: 80850 bytes
Jump bitmask:     10107 bytes
Jump table:       1592 entries
```

---

## Part 4 — Launch a 6-Validator Jamixir Testnet with `jamboree`

Instead of juggling six terminals by hand, launch the entire 6-validator **Jamixir** cluster in one command with **[jamboree](https://github.com/jamixir/jamboree)**.

Jamixir ships with 6 validator keys (`priv/keys/0.json`..`5.json`), a GP v0.8.1 chainspec (`priv/polkajam_chainspec.json`), and `./node.sh` which starts each validator on QUIC/JAMNP-S ports `40000..40005` — with **Node 0** automatically enabling JIP-2 JSON-RPC on `http://127.0.0.1:19800/rpc` and WebSocket on `ws://127.0.0.1:19800/ws`.

```bash
# Install jamboree once
cargo install --git https://github.com/jamixir/jamboree

# Launch all 6 Jamixir validators side-by-side in one terminal grid!
jamboree --nodes 6 \
  --cmd 'cd ~/jamixir && ./node.sh {i}'
```

To also stream **[JIP-3 telemetry](https://github.com/polkadot-fellows/JIPs/blob/main/JIP-3.md)** (best blocks, finalization, and sync events) highlighted across every pane:

```bash
jamboree --nodes 6 --search 'best block' \
  --cmd 'cd ~/jamixir && ./node.sh {i} --telemetry {telemetry}'
```

Helpful `jamboree` shortcuts while the testnet runs:
- `/` — search/highlight a WorkPackage or block hash across all 6 panes simultaneously
- `Ctrl+G` — filter panes to matching lines only
- `Enter` / `Esc` — zoom into or out of a single validator pane
- `1`–`6` — toggle individual nodes on/off

Verify block production over JIP-2 JSON-RPC (exposed automatically by Node 0):

```bash
curl -s -X POST http://127.0.0.1:19800/rpc \
  -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":1,"method":"bestBlock","params":[]}' | jq
```

---

## Part 5 — Deploy the `.jam` Service onto Jamixir (100% Pure Elixir)

`mix jam.deploy` talks directly to the node's JIP-2 JSON-RPC endpoint and the Bootstrap service (`service 0`) in pure Elixir — **no external CLI tools required**:

### Option A — Deploy via `mix jam.deploy`

```bash
mix jam.deploy priv/jam/jam_x_service.jam \
  --rpc http://127.0.0.1:19800/rpc \
  --core 0 \
  --amount 1000000000 \
  --min-item-gas 1000000 \
  --min-memo-gas 100000
```

Under the hood, `JamixirSDK.Deployer` automatically:
1. Encodes a GP v0.8.1 `Bootstrap.Instruction::CreateService` payload with the blob's BLAKE2b-256 `code_hash` and byte length.
2. Wraps it into a canonical `WorkPackage` authorized by the standard NULL Authorizer (`0xf8d86b97...2e86`) and submits it via JIP-2 `submitWorkPackage`.
3. Polls Bootstrap storage (`InstructionResults`) until accumulation completes and extracts the newly assigned on-chain **`Service ID`**.
4. Uploads the `.jam` code blob via JIP-2 `submitPreimage` and waits for `serviceRequest` confirmation.

### Option B — Deploy Programmatically from Elixir

```elixir
client = JamixirSDK.RPC.new("http://127.0.0.1:19800/rpc")

# Full automated deployment (CreateService WorkPackage -> await ID -> submitPreimage)
{:ok, %{service_id: service_id, code_hash_hex: hash_hex}} =
  JamixirSDK.deploy(client, "priv/jam/jam_x_service.jam",
    core: 0,
    amount: 1_000_000_000,
    min_item_gas: 1_000_000
  )

IO.puts("Deployed JamXService as Service ##{service_id} (code_hash: 0x#{hash_hex})")

# Fund or send work items directly in pure Elixir:
{:ok, _} = JamixirSDK.transfer(client, service_id, 500_000)
```

---

## Part 6 — Work Package Building & Submission (Using Jamixir)

To run a payload on JAM, wrap it inside a canonical GP v0.8.1 **`WorkPackage`** (`C.27 RefinementContext`, `C.34 WorkItem`, `C.35 WorkPackage`) anchored to a recent block (`anchor`, `state_root`, `beefy_root`, `lookup_anchor`) and submit it to a core's **Guarantors**.

### 6.1 — Build & Sign a `JamXService` Payload in Elixir

```elixir
alias JamixirSDK.Crypto
alias JamixirSDK.Examples.JamXService

service_id = 7
{bank_pub, bank_sk} = Crypto.dev_keypair("bank")
{att_pub, _} = Crypto.dev_keypair("attestor")

op = {:create_token, %{symbol: "BRL", attestor: att_pub, initial_cap: 1_000_000}}
msg = JamXService.op_signing_message(service_id, bank_pub, 0, op)
sig = Crypto.ed25519_sign(bank_sk, msg)

payload =
  JamXService.encode(
    :payload,
    {:signed_op, %{account: bank_pub, signer: bank_pub, nonce: 0, op: op, sig: sig}}
  )

payload_hex = Base.encode16(payload, case: :lower)
```

### 6.2 — Submit Using Jamixir's Built-In Work Package Builder (JAMNP-S CE 129 + CE 133)

Jamixir includes a native Work Package Builder in `lib/commands/builder.ex`. It:
1. Reads `bestBlock` from JIP-2 (`--rpc`).
2. Connects over **QUIC / JAMNP-S** to `--node` and executes **CE 129** to fetch the full state verified against `state_root`.
3. Resolves the **Guarantors** assigned to `--core` for the current timeslot.
4. Builds the GP v0.8.1 `WorkPackage` and submits it directly to the first accepting Guarantor over **CE 133**.

```bash
cd ~/jamixir/_build/tiny/rel/jamixir

./jamixir builder submit \
  --rpc http://127.0.0.1:19800/rpc \
  --node ::1:40000 \
  --core 0 \
  --service 7 \
  --auth-code-host 0 \
  --auth-code-hash f8d86b97d65319a078e5840f1614c296a5254217794dcc910e72ca174e3c2e86 \
  --payload "$payload_hex" \
  --refine-gas 50000000
```

> **Tip:** In tab **5. Work Packages & JAM Storage** of the Phoenix LiveView app (`jamx_web`), every operation automatically renders this exact CLI command with a one-click **"Copy jamixir builder CLI"** button.

### 6.3 — Submit Programmatically via `JamixirSDK.WorkPackage` (JIP-2 `submitWorkPackage`)

Ideal for Phoenix backends, bundlers, or Elixir bots:

```elixir
client = JamixirSDK.RPC.new("http://127.0.0.1:19800/rpc")

{:ok, %{wp_hash: wp_hash, slot: slot}} =
  JamixirSDK.submit_item(client, 7, payload,
    core: 0,
    refine_gas: 50_000_000,
    accumulate_gas: 10_000_000
  )

IO.puts("Submitted WorkPackage 0x#{Base.encode16(wp_hash, case: :lower)} at slot #{slot}!")
```

---

## Part 7 — Query On-Chain State & Run the Full-Stack Phoenix LiveView App (`JamX`)

### 7.1 — Typed On-Chain Storage Reads from Jamixir

`JamixirSDK.RPC.read_storage/6` automatically derives storage prefixes and decodes `jam-codec` values using your service's declared `storage` and `schema` definitions:

```elixir
client = JamixirSDK.RPC.new("http://127.0.0.1:19800/rpc")
{alice_pub, _} = JamixirSDK.Crypto.dev_keypair("alice")

{:ok, brl_token} = JamixirSDK.RPC.read_storage(client, JamX.Service, 7, :tokens, 1)
{:ok, alice_brl} = JamixirSDK.RPC.read_storage(client, JamX.Service, 7, :balances, {alice_pub, 1})
{:ok, auction_1} = JamixirSDK.RPC.read_storage(client, JamX.Service, 7, :auctions, 1)
```

### 7.2 — Launch the Full-Stack Phoenix LiveView Showcase (`jamx_web`)

The full-stack app at `showcase/jamx_web` brings everything together in one Elixir monorepo:
- On-chain JAM service (`showcase/jamx_web/lib/jamx/service.ex`) + compiled GP v0.8.1 blob `priv/jam/jam_x_service.jam` (`94.7 KiB`).
- Hybrid `GenServer` engine (`showcase/jamx_web/lib/jamx/jam_engine.ex`) that auto-detects a live Jamixir JIP-2 node at `http://127.0.0.1:19800/rpc` (**Live Network Mode**) or boots seamlessly in **Sandbox Mode** pre-seeded with a BRL/BTC market, executed batch auction, crossing mempool orders, and an open Pix escrow.
- Consumer-friendly **Phoenix LiveView + PubSub** interface (`showcase/jamx_web/lib/jamx_web/live/exchange_live.ex`) with a dedicated **Backend & Setup** modal plus JSON REST endpoints (`/api/health`, `/api/state`, `/api/work_packages`).

```bash
cd showcase/jamx_web
mix deps.get
mix test
mix phx.server
```

Open **http://localhost:4000** in your browser.

To attach to a live Jamixir node, click **Sandbox Mode · Setup** in the top-right corner, enter your RPC URL (`http://127.0.0.1:19800/rpc`) and deployed `Service ID`, and click **Connect Live RPC** — or pass environment variables on startup:

```bash
JAM_RPC_URL="http://127.0.0.1:19800/rpc" JAMX_SERVICE_ID=7 mix phx.server
```

---

## Part 8 — Real PVM Gas Benchmarks Measured on Jamixir GP v0.8.1

All 8 example modules in `examples/` were compiled to `.jam` blobs and executed on **Jamixir's native GP v0.8.1 PolkaVM**, passing **100% bit-for-bit storage & DeferredTransfer cross-verification** against `JamixirSDK.Simulator`:

| Service / Authorizer | `.jam` Size | PVM Stack | Real `refine` / `auth` Gas | Real `accumulate` Gas | Highlights |
|---|---:|---:|---:|---:|---|
| `AllowListAuthorizer` | 11.49 KiB | 8 KiB | 35,981 | — | Token check in `is_authorized/1` |
| `HashChainService` | 31.58 KiB | 8 KiB | 15,104,725 | 78,107 | 1,000× BLAKE2b-256 + `Host.yield_hash` |
| `CounterService` | 31.95 KiB | 8 KiB | 22,453 | 96,541 | `handle_work_item` + `handle_transfer` |
| `TokenService` | 33.55 KiB | 64 KiB | ~24,000 | 118,477 – 146,494 | Mint, transfer, burn with overflow checks |
| `AmmPoolService` | 35.24 KiB | 64 KiB | 23,409 – 23,436 | 116,000 – 139,503 | `x*y=k` AMM, 0.30% fee, 128-bit `isqrt` |
| `DaoGovernanceService` | 36.95 KiB | 8 KiB | 22,662 – 29,513 | 84,252 – 240,462 | Weighted voting + real `Host.transfer` |
| `EscrowService` | 59.95 KiB | 64 KiB | 4,245,455 (Ed25519) | 184,382 | Ed25519 arbiter verify + payout `DeferredTransfer` |
| **`JamXService`** | **94.70 KiB** | **64 KiB** | **4.35M (1× Ed25519) / 8.83M (Batch)** | **139k – 541k** | **Full non-custodial exchange (29/29 KV bit-identical)** |
