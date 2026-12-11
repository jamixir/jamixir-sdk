# JAM Host Calls Reference (`JamixirSDK.Host` & `JamixirSDK.Storage`)

In Polkadot JAM (Gray Paper v0.8.1), PolkaVM programs execute inside a deterministic sandbox and interact with the outside blockchain environment exclusively through **host calls** (`ecalli` instructions).

`JamixirSDK` exposes every GP v0.8.1 host call as an idiomatic Elixir function under `JamixirSDK.Host` and `JamixirSDK.Storage`:
- During `mix test`, each call runs against the wire-exact BEAM simulator (`JamixirSDK.Simulator`).
- During `mix jam.build`, each call compiles directly to the corresponding `jam-pvm-common 0.2.0` host call with zero overhead.
- **Compile-time phase safety:** `JamixirSDK.Compiler.Validator` checks every host call at Elixir compile time. Calling an accumulate-only function (like `Host.transfer/4` or `Storage.put/3`) inside `refine/2`, or calling `Host.export/1` inside `accumulate/2`, immediately fails compilation with a clear `JamixirSDK.CompileError`.

---

## Phase Legality Matrix

| Phase | Where It Runs | State Access | Gas Budget | Primary Use Cases |
|---|---|---|---|---|
| **Authorize** (`is_authorized/1`) | Core Guarantors | Read-only (package metadata) | Small (~50M) | Spam filtering, allow-lists, fee/token gating before paying for refine |
| **Refine** (`refine/2`) | Core Guarantors | Stateless (reads DA, extrinsics, historical preimages) | Very High (multi-billion) | Ed25519 / ZK / proof verification, batch order matching, heavy compute, DA exports |
| **Accumulate** (`accumulate/2`, `handle_work_item/2`, `handle_transfer/2`) | All Validators (On-Chain) | Full Read/Write KV storage, balances, service lifecycle | Moderate | Atomic state commits, balance accounting, cross-service transfers, upgrades |

---

## Complete Host Calls Catalog

### 1. General Host Calls (All Phases: Authorize, Refine, Accumulate)

| Elixir API | GP v0.8.1 Host Call | Returns | What It Does & Why It Is Useful |
|---|---|---|---|
| `Host.gas/0` | `gas` (Ω_G) | `u64` | Returns remaining PVM gas. Useful for bounded loops, graceful early-exit before running out of gas, or metering benchmarks. |
| `Host.log/2` | `log` (JIP-1) | `:ok` | Emits structured debug logs (`:error`, `:warn`, `:info`, `:debug`, `:trace`) when compiled with `mix jam.build --logging`. Zero cost / stripped in production builds. |
| `Host.reject/0`, `Host.reject/1` | PVM trap / panic | `no_return()` | Aborts execution immediately. In `is_authorized/1`, rejects the entire WorkPackage before refine runs. In `accumulate/2`, rolls back all state changes since the last `Host.checkpoint/0`. |

---

### 2. Authorize Phase (`JamixirSDK.Authorizer` — `is_authorized/1`)

| Elixir API | GP v0.8.1 Host Call | Returns | What It Does & Why It Is Useful |
|---|---|---|---|
| `Host.auth_token/0` | `fetch` (`AuthToken`) | `bytes` | Reads the caller-supplied authorization token (`p_j`). Used for signature checks, bearer secrets, or payment receipts authorizing core time. |
| `Host.auth_config/0` | `fetch` (`AuthConfig`) | `bytes` | Reads the authorizer's parameterization blob (`p_f`), allowing one reusable authorizer binary to serve different policies/keys per core. |
| `Host.work_item_payload/1` | `fetch` (`WorkItemPayload`) | `bytes \| nil` | Inspects the payload of work item `index` before authorizing, enabling payload size/format/target filtering at the gate. |
| `Host.reject/0`, `Host.reject/1` | Panic | `no_return()` | Denies core access so Guarantors discard the package immediately without running `refine/2`. |

**Practical example — Parameterized Allow-List Authorizer:**

```elixir
def is_authorized(_ctx) do
  token = Host.auth_token()
  expected = Host.auth_config()

  if token == expected do
    <<"ok">>
  else
    Host.reject("unauthorized token")
  end
end
```

---

### 3. Refine Phase (`JamixirSDK.Service` — `refine/2`)

| Elixir API | GP v0.8.1 Host Call | Returns | What It Does & Why It Is Useful |
|---|---|---|---|
| `Host.auth_trace/0` | `fetch` (`AuthTrace`) | `bytes` | Reads the byte trace returned by `is_authorized/1`. Lets an authorizer pass verified identity/quota metadata directly into `refine/2` without re-verifying it. |
| `Host.extrinsic/1` | `fetch` (`Extrinsic`) | `bytes \| nil` | Fetches the `index`-th extrinsic blob attached to the WorkItem (large off-chain inputs whose hash/length is committed in the WorkItem without bloating the inline payload). |
| `Host.import_segment/1` | `fetch` (`ImportSegment`) | `bytes \| nil` | Reads a 4,104-byte Data Availability (DA) segment exported by an earlier WorkPackage. Enables multi-block pipelines, rollup state proofs, and huge datasets. |
| `Host.export/1` | `export` (Ω_E) | `{:ok, offset} \| {:error, reason}` | Exports a byte slice into JAM's Erasure-Coded Data Availability layer, returning its segment offset. Ideal for publishing large trade logs, rollup blobs, or verifiable snapshots cheaply. |
| `Host.historical_lookup/1` | `historical_lookup` (Ω_H) | `bytes \| nil` | Looks up a preimage stored under this service as of the WorkPackage's `lookup_anchor_slot`. Useful for reading static tables, Merkle roots, or WASM/data blobs in stateless refine. |
| `Host.foreign_historical_lookup/2` | `historical_lookup` (Ω_H) | `bytes \| nil` | Same as above, but reads a preimage from another `service_id` (cross-service shared data/registry access during refine). |
| `Host.entropy/0` | `fetch` (`Entropy`) | `hash32` | Returns the current epoch's verifiable 32-byte randomness (`η_0`). Useful for fair tie-breaking, sampling, or commit-reveal lotteries. |

---

### 4. Accumulate Phase — Persistent Storage (`JamixirSDK.Storage`)

In `accumulate/2` (or `handle_work_item/2` / `handle_transfer/2`), `JamixirSDK.Storage` wraps the GP v0.8.1 `read` (Ω_R) and `write` (Ω_W) host calls with automatic key prefixing and `jam-codec` binary serialization:

| Elixir API | GP v0.8.1 Host Call | Returns | What It Does & Why It Is Useful |
|---|---|---|---|
| `Storage.get/1`, `Storage.get/2` | `read` (Ω_R) | `value \| default \| nil` | Reads & decodes a declared `singleton` or `table` entry from the JAM State Trie. |
| `Storage.put/2`, `Storage.put/3` | `write` (Ω_W) | `:ok \| {:error, :storage_full}` | Encodes & persists a `singleton` or `table` entry. Automatically checks service storage balance threshold. |
| `Storage.update/2`, `Storage.update/3` | `read` + `write` | `new_value` | Atomic read-modify-write helper for counters, balances, or structs. |
| `Storage.delete/1`, `Storage.delete/2` | `write` (empty) | `:ok` | Removes a key and reclaims storage deposit footprint immediately. |
| `Storage.exists?/1`, `Storage.exists?/2` | `read` (Ω_R) | `bool` | Checks key presence without manual decoding. |
| `Storage.get_raw/1`, `put_raw/2`, `delete_raw/1` | `read` / `write` | `bytes \| nil` / `:ok` | Direct raw-byte KV access when interoperating with non-JamixirSDK services or custom GP key layouts. |
| `Storage.get_foreign_raw/2` | `read` (Ω_R foreign) | `bytes \| nil` | **Cross-service read!** Reads raw storage bytes from *another* `service_id` synchronously inside `accumulate/2` — enables trustless composable protocols (e.g., reading an oracle or identity registry service). |

---

### 5. Accumulate Phase — Transfers, Checkpoints & Chain State (`JamixirSDK.Host`)

| Elixir API | GP v0.8.1 Host Call | Returns | What It Does & Why It Is Useful |
|---|---|---|---|
| `Host.transfer/4` | `transfer` (Ω_T) | `:ok \| {:error, reason}` | Schedules an asynchronous `DeferredTransfer(destination, amount, gas_limit, memo)` with up to 128 bytes of structured memo. The destination service receives it in `handle_transfer/2`. Powers DAO treasury payouts, escrow releases, and cross-service messaging! |
| `Host.yield_hash/1` | `yield` (Ω_Y) | `:ok` | Publishes a 32-byte commitment hash into the block's accumulation output root (BEEFY MMR). Allows external light clients and bridges to prove service outcomes compactly. |
| `Host.checkpoint/0` | `checkpoint` (Ω_C) | `u64` (gas left) | Commits an internal rollback point during `accumulate/2`. If a later item panics or runs out of gas, all mutations and transfers *before* `checkpoint/0` are preserved! Essential when processing multiple independent user items in one accumulation call. |
| `Host.my_info/0` | `info` (Ω_I) | `ServiceInfo.t()` | Inspects this service's own on-chain balance, code hash, storage items/octets footprint, and gas thresholds (`min_item_gas`, `min_memo_gas`). Useful for checking solvency before payouts. |
| `Host.service_info/1` | `info` (Ω_I) | `ServiceInfo.t() \| nil` | Inspects another service's metadata and minimum transfer gas threshold before sending a `Host.transfer/4`. |
| `Host.entropy/0` | `fetch` (`Entropy`) | `hash32` | Epoch randomness (`η_0`) available in accumulate as well as refine. |

**Practical example — Isolated Multi-Item Accumulation with `Host.checkpoint/0`:**

```elixir
def accumulate(ctx, items) do
  for {:work_item, item} <- items do
    process_order(ctx, item)
    # Persist this item's state even if a later item traps or runs out of gas
    Host.checkpoint()
  end

  :ok
end
```

---

### 6. Accumulate Phase — Preimage Store (`JamixirSDK.Host`)

JAM separates large immutable blobs (service code, metadata, datasets) into a dedicated **Preimage Store** paid for only when solicited:

| Elixir API | GP v0.8.1 Host Call | Returns | What It Does & Why It Is Useful |
|---|---|---|---|
| `Host.lookup/1` | `lookup` (Ω_L) | `bytes \| nil` | Fetches an available preimage stored under this service by its 32-byte BLAKE2b-256 hash. |
| `Host.foreign_lookup/2` | `lookup` (Ω_L) | `bytes \| nil` | Fetches an available preimage stored under another `service_id`. |
| `Host.solicit/2` | `solicit` (Ω_S) | `:ok \| {:error, reason}` | Announces that this service wants a preimage `{hash, byte_len}` uploaded. Required before calling `Host.upgrade/3` to a new code blob or before accepting external blobs via `submitPreimage`. |
| `Host.forget/2` | `forget` (Ω_F) | `:ok \| {:error, reason}` | Cancels a solicitation or expunges an expired preimage to reclaim storage deposit balance. |
| `Host.provide/2` | `provide` (Ω_P) | `:ok \| {:error, reason}` | Supplies raw preimage bytes on-chain directly to a target `service_id` that solicited them (e.g., factory service deploying & provisioning child services atomically). |

---

### 7. Accumulate Phase — Service Lifecycle & Governance (`JamixirSDK.Host`)

| Elixir API | GP v0.8.1 Host Call | Returns | What It Does & Why It Is Useful |
|---|---|---|---|
| `Host.create_service/6` | `new` (Ω_N) | `{:ok, new_service_id} \| {:error, reason}` | Spawns a brand-new child JAM service on-chain with `(code_hash, code_len, min_item_gas, min_memo_gas, deposit_offset, desired_id)`. Enables on-chain service factories (e.g., deploying isolated AMM pools or escrow vaults per customer!). |
| `Host.upgrade/3` | `upgrade` (Ω_U) | `:ok` | Replaces this service's own `code_hash`, `min_item_gas`, and `min_memo_gas` starting on the next block. Pair with a slot timelock (as in `JamXService`) so users get transparent notice before any code upgrade activates. |
| `Host.zombify/0` | `zombify` | `:ok` | Marks this service as a zombie awaiting cleanup/ejection once its storage is emptied. |
| `Host.eject/1` | `eject` (Ω_J) | `:ok \| {:error, reason}` | Destroys an empty supervised zombie `target_id` and reclaims its remaining balance. |
| `Host.set_supervisor/2` | `supervisor` | `:ok \| {:error, reason}` | Transfers supervisory authority of `service_id` to `new_supervisor`. |

---

## Generating & Browsing Full HexDocs Locally

`JamixirSDK` ships with full ExDoc configuration covering every module, type, Mix task, example service, and Mermaid architecture diagram:

```bash
mix deps.get
mix docs
```

Open `doc/index.html` in your browser to search every host call, macro, RPC method, and guide interactively!
