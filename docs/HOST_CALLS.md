# JAM Host Calls Reference (`JamixirSDK.Host` & `JamixirSDK.Storage`)

In Polkadot JAM (Gray Paper v0.8.1), PolkaVM programs execute inside a deterministic sandbox and interact with the outside blockchain environment exclusively through **host calls** (`ecalli` instructions).

`JamixirSDK` exposes every GP v0.8.1 host call as an idiomatic Elixir function under `JamixirSDK.Host` and `JamixirSDK.Storage`:
- During `mix test`, each call runs against the BEAM simulator (`JamixirSDK.Simulator`).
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
| `Host.gas/0` | `gas` (Ω_G) | `u64` | Returns remaining PVM gas. The BEAM simulator exposes its configured allowance. Use JamixirSDK.PVM.run/5 for measured consumption. Useful for bounded loops, graceful early-exit before running out of gas, or metering benchmarks. |
| `Host.protocol_parameters/0` | `fetch` 0 | `bytes` | The encoded protocol parameters. A service built with this SDK asks for them when it starts, so a service that runs another in an inner PVM has to pass them on. The simulator gives the tiny network's. |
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

### Inner PVMs during refinement

The following low-level API follows Gray Paper v0.8.1 Appendix B.5.2. Handles are
local to a single invocation. The simulator launches a JIP-9 process on first use
and frees the machines at the end of the invocation. Install Python 3 and run
`scripts/install-pvm.sh` on macOS arm64, or point `JAMIXIR_PVM_LIB` at a compatible
shared library. Ordinary BEAM-only simulations do not need that library.

| Index | API | Input and result |
|---|---|---|
| 9 | `Host.compile(code)` | Compiles a raw inner program and returns a module handle. |
| 9 | `Host.compile(service, hash, offset, length)` | Compiles a slice of a historical preimage. Use the maximum u64 for the current service. |
| 10 | `Host.machine(program, pc)` | Creates a machine with empty memory at the specified instruction counter and returns a handle. |
| 11 | `Host.peek(vm, address, length)` | Returns `{status, bytes}`. The bytes are empty on error. |
| 12 | `Host.poke(vm, address, data)` | Writes a binary to writable memory and returns the status. |
| 13 | `Host.pages(vm, page, count, mode)` | Sets permissions on 4096-byte pages starting at page 16 or higher. Modes 0, 1 and 2 zero the pages and give no access, read access and read/write access respectively. Modes 3 and 4 retain existing data with read and read/write access. |
| | `Host.load_program(blob, input, pc)` | Does calls 9, 10, 12 and 13 for the code of a service: a machine with the memory a program starts with. Returns `{vm, registers}`, the registers ready for `Host.invoke/3`. |
| 14 | `Host.invoke(vm, gas, registers)` | Accepts 13 little-endian u64 registers. Returns a 128-byte binary containing a reason, argument, remaining gas and the 13 updated registers, all little-endian u64. |
| 15 | `Host.expunge(mode, handle)` | Mode 0 destroys a machine and returns its PC. Mode 1 removes a module and returns status 0. |

`Codec.encode_natural(x)` gives the Gray Paper's variable-size encoding of a `u64`, which the
input of an entry point uses for its numbers and sizes.

Invocation reasons are 0 for halt, 1 for panic, 2 for a page fault, 3 for a host
call and 4 for out of gas. The argument contains the fault address or host index,
and is normalized to zero otherwise. The caller handles inner host calls and
may resume by passing the new gas balance and registers to `Host.invoke/3`.

### Privileged operations and preimage requests during accumulation

| Index | API | Input and result |
|---|---|---|
| 16 | `Host.bless(manager, assigners, delegator, registrar, always)` | Supplies one little-endian u32 service ID per core and a binary of u32 service ID / u64 gas pairs. All integers use little-endian order. The maximum u64 keeps a role and the maximum u32 keeps a core's assigner. |
| 17 | `Host.assign(core, queue, assigner)` | Supplies the full queue of consecutive 32-byte authorization hashes and the next assigner ID. |
| 18 | `Host.designate(keys)` | Stages concatenated 336-byte validator records. |
| 24 | `Host.query(hash, length)` or `Host.query(service, hash, length)` | Returns the pair of GP result words for a local or foreign preimage request. |

For a query, the low 32 bits of the first word give the slot count (0 to 3),
and the high 32 bits give the first slot. The second word holds the next two
slots, low half first. An absent request returns `{18446744073709551615, 0}`.
An outstanding request with no recorded slots returns `{0, 0}`.

The low-level calls return unsigned GP status words. Success is zero for writes.
Errors count down from 2⁶⁴, including NONE (−1), OOB (−3), WHO (−4), FULL (−5),
CORE (−6) and HUH (−9). Process these before reusing a handle. Invalid fixed-size
buffers abort the invocation. The simulator defaults to two cores and 80 entries
per queue. Configure `privileges`, `queue_size`, `solicited` and `foreign_solicited`
on `JamixirSDK.Simulator.new/2` to test other states. The differential host uses
tiny network parameters. Privilege changes, queues and staged keys roll back to
the last checkpoint after rejection.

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
