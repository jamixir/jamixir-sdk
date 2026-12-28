defmodule JamixirSDK.Host do
  @moduledoc """
  Ergonomic Elixir wrappers for every GP v0.8.1 JAM host call (`jam-pvm-common 0.2.0`).

  Services use the same API in two environments:

  1. **BEAM unit tests (`JamixirSDK.Simulator` / `mix test`)** — models storage, transfers and preimages.
     Inner machines need JIP-9. Use JamixirSDK.PVM for measured gas.
  2. **PolkaVM production builds (`mix jam.build`)** — lowers directly to the corresponding
     `jam_pvm_common::{is_authorized,refine,accumulate}` PVM `ecalli` host call.

  ## Compile-Time Phase Enforcement

  JAM strictly separates which host calls are legal in each execution phase (`is_authorized/1`,
  `refine/2`, and `accumulate/2`). `JamixirSDK.Compiler.Validator` enforces these rules at
  **Elixir compile time**, preventing invalid host calls from ever reaching PolkaVM.

  See the [Host Calls Reference Guide](HOST_CALLS.md) for the complete phase legality matrix,
  gas behavior, and architectural patterns.
  """

  alias JamixirSDK.Simulator
  alias JamixirSDK.Types.ServiceInfo

  # --- General (All Phases) ---

  @doc """
  Returns the remaining PVM gas budget (`gas` / Ω_G).

  **Allowed phases:** Authorize, Refine, Accumulate.

  Useful for metering loops or gracefully stopping batch work before running out of gas.
  """
  @doc group: "General (All Phases)"
  @spec gas() :: non_neg_integer()
  def gas, do: Simulator.gas()

  @doc """
  Emits a JIP-1 diagnostic log message (`log` host call when built with `mix jam.build --logging`).

  **Allowed phases:** Authorize, Refine, Accumulate.

  When compiled without `--logging`, this compiles to a zero-cost no-op.
  """
  @doc group: "General (All Phases)"
  @spec log(:error | :warn | :info | :debug | :trace, binary()) :: :ok
  def log(level, message)
      when level in [:error, :warn, :info, :debug, :trace] and is_binary(message) do
    Simulator.log(level, message)
  end

  @doc """
  Aborts execution immediately via a PVM trap/panic.

  **Allowed phases:** Authorize, Refine, Accumulate.

  - In `is_authorized/1`: rejects the WorkPackage before `refine/2` runs.
  - In `accumulate/2`: rolls back all storage mutations and transfers since the last `checkpoint/0`.
  """
  @doc group: "General (All Phases)"
  @spec reject() :: no_return()
  def reject, do: Simulator.reject("rejected")

  @doc """
  Aborts execution immediately with a diagnostic reason string (logged in BEAM tests and
  when compiled with `--logging`).
  """
  @doc group: "General (All Phases)"
  @spec reject(binary()) :: no_return()
  def reject(reason) when is_binary(reason), do: Simulator.reject(reason)

  # --- Authorize Phase ---

  @doc """
  Returns the caller-supplied authorization token (`p_j`) from the WorkPackage
  (`is_authorized::auth_token`).

  **Allowed phase:** Authorize (`is_authorized/1`) only.

  Commonly used to verify bearer tokens, signatures, or fee vouchers before granting core time.
  """
  @doc group: "Authorize Phase"
  @spec auth_token() :: binary()
  def auth_token, do: Simulator.auth_token()

  @doc """
  Returns the parameterization blob (`p_f`) configuring this authorizer invocation
  (`fetch` `AuthConfig`).

  **Allowed phase:** Authorize (`is_authorized/1`) only.

  Allows a single compiled authorizer `.jam` blob to be parameterized with different public
  keys, allow-lists, or quotas per core.
  """
  @doc group: "Authorize Phase"
  @spec auth_config() :: binary()
  def auth_config, do: Simulator.auth_config()

  @doc """
  Returns the raw payload bytes of work item `index` inside the WorkPackage, or `nil` if
  out of bounds (`work_item_payload`).

  **Allowed phase:** Authorize (`is_authorized/1`) only.

  Useful for pre-validating payload headers or rejecting oversized/malformed requests at the gate.
  """
  @doc group: "Authorize Phase"
  @spec work_item_payload(non_neg_integer()) :: binary() | nil
  def work_item_payload(index) when is_integer(index), do: Simulator.work_item_payload(index)

  @doc """
  Returns the encoded protocol parameters (`fetch` 0), in any phase.

  A service built with this SDK asks for them when it starts, so a service that runs another in an
  inner PVM has to pass them on.
  """
  @spec protocol_parameters() :: binary()
  defdelegate protocol_parameters, to: Simulator

  @doc """
  Loads a service's code in a new machine, with the memory and registers a program starts with (GP
  v0.8.1 appendix A.7), at the entry point `pc`: 0 for Refine, 5 for Accumulate.

  Returns the machine's handle and the registers for `invoke/3`. Panics if `blob` is not a program or
  if `input` is over 16 MiB.
  """
  @spec load_program(binary(), binary(), non_neg_integer()) :: {non_neg_integer(), binary()}
  defdelegate load_program(blob, input, pc), to: Simulator

  @doc "Compiles raw inner PVM code during refinement. Returns a module handle or GP error code."
  defdelegate compile(code), to: Simulator
  @doc "Compiles a slice of a historical preimage for the given service."
  defdelegate compile(service, hash, offset, length), to: Simulator
  @doc "Creates an inner PVM at the given PC. Returns its handle or a GP error code."
  defdelegate machine(program, pc), to: Simulator
  @doc "Reads inner memory. Returns {status, bytes}."
  defdelegate peek(machine, address, length), to: Simulator
  @doc "Writes to inner memory and returns the GP status."
  defdelegate poke(machine, address, data), to: Simulator
  @doc "Sets inner page permissions using GP modes 0 through 4."
  defdelegate pages(machine, page, count, mode), to: Simulator

  @doc "Runs an inner PVM with 13 little-endian u64 registers. Returns reason, argument, remaining gas and registers as 16 little-endian u64 words."
  defdelegate invoke(machine, gas, registers), to: Simulator
  @doc "Destroys a machine (mode 0, returns PC) or a compiled module (mode 1)."
  defdelegate expunge(mode, handle), to: Simulator

  @doc "Sets privileged services during accumulation. The assigner and gas tables are GP-encoded binaries."
  defdelegate bless(manager, assigners, delegator, registrar, always), to: Simulator
  @doc "Sets the core's authorization queue and next assigner during accumulation."
  defdelegate assign(core, queue, assigner), to: Simulator
  @doc "Stages the next validator set from concatenated 336-byte key records."
  defdelegate designate(keys), to: Simulator
  @doc "Returns the two GP status words for a local preimage request."
  defdelegate query(hash, length), to: Simulator
  @doc "Returns the two GP status words for a service's preimage request."
  defdelegate query(service, hash, length), to: Simulator

  # --- Refine Phase ---

  @doc """
  Returns the output byte trace emitted by the WorkPackage's authorizer (`refine::auth_trace`).

  **Allowed phase:** Refine (`refine/2`) only.

  Enables the authorizer to pass verified identity or quota metadata into `refine/2`
  without repeating cryptographic verification.
  """
  @doc group: "Refine Phase"
  @spec auth_trace() :: binary()
  def auth_trace, do: Simulator.auth_trace()

  @doc """
  Exports a byte slice into JAM's Erasure-Coded Data Availability (DA) layer
  (`export` / Ω_E), returning `{:ok, segment_offset}` or `{:error, reason}`.

  **Allowed phase:** Refine (`refine/2`) only.

  Use this to publish large rollup state diffs, order books, or proofs cheaply without
  storing them in permanent on-chain KV storage.
  """
  @doc group: "Refine Phase"
  @spec export(binary()) :: {:ok, non_neg_integer()} | {:error, atom()}
  def export(data) when is_binary(data), do: Simulator.export(data)

  @doc """
  Fetches the `index`-th extrinsic blob attached to the current WorkItem, or `nil` if absent
  (`refine::extrinsic`).

  **Allowed phase:** Refine (`refine/2`) only.

  Extrinsics carry large off-chain inputs (such as proofs or batch data) committed by hash
  inside the WorkItem.
  """
  @doc group: "Refine Phase"
  @spec extrinsic(non_neg_integer()) :: binary() | nil
  def extrinsic(index) when is_integer(index), do: Simulator.extrinsic(index)

  @doc """
  Fetches the `index`-th imported DA segment (4,104 bytes) referenced by the WorkItem,
  or `nil` if absent (`refine::import`).

  **Allowed phase:** Refine (`refine/2`) only.

  Pairs with `export/1` to chain multi-block computations and rollup pipelines.
  """
  @doc group: "Refine Phase"
  @spec import_segment(non_neg_integer()) :: binary() | nil
  def import_segment(index) when is_integer(index), do: Simulator.import_segment(index)

  @doc """
  Looks up a preimage stored under this service as of the WorkPackage's `lookup_anchor_slot`
  (`historical_lookup` / Ω_H).

  **Allowed phase:** Refine (`refine/2`) only.
  """
  @doc group: "Refine Phase"
  @spec historical_lookup(<<_::256>>) :: binary() | nil
  def historical_lookup(hash) when is_binary(hash), do: Simulator.historical_lookup(hash)

  @doc """
  Looks up a historical preimage stored under another `service_id` (`historical_lookup` / Ω_H).

  **Allowed phase:** Refine (`refine/2`) only.
  """
  @doc group: "Refine Phase"
  @spec foreign_historical_lookup(non_neg_integer(), <<_::256>>) :: binary() | nil
  def foreign_historical_lookup(service_id, hash)
      when is_integer(service_id) and is_binary(hash) do
    Simulator.foreign_historical_lookup(service_id, hash)
  end

  # --- Shared (Refine & Accumulate) ---

  @doc """
  Returns the current epoch's verifiable 32-byte randomness (`η_0` via `fetch` `Entropy`).

  **Allowed phases:** Refine, Accumulate.

  Useful for deterministic tie-breaking, sampling, or on-chain lotteries.
  """
  @doc group: "General (All Phases)"
  @spec entropy() :: <<_::256>>
  def entropy, do: Simulator.entropy()

  # --- Accumulate Phase: State & Transfers ---

  @doc """
  Returns on-chain `JamixirSDK.Types.ServiceInfo` (balance, code hash, storage items/octets,
  and gas thresholds) for the currently executing service (`info` / Ω_I).

  **Allowed phase:** Accumulate only.
  """
  @doc group: "Accumulate — State & Transfers"
  @spec my_info() :: ServiceInfo.t()
  def my_info, do: Simulator.my_info()

  @doc """
  Returns on-chain `JamixirSDK.Types.ServiceInfo` for another `service_id`, or `nil` if the
  service does not exist (`info` / Ω_I).

  **Allowed phase:** Accumulate only.
  """
  @doc group: "Accumulate — State & Transfers"
  @spec service_info(non_neg_integer()) :: ServiceInfo.t() | nil
  def service_info(service_id) when is_integer(service_id), do: Simulator.service_info(service_id)

  @doc """
  Schedules an asynchronous `DeferredTransfer` of `amount` + 128-byte `memo` to `destination`
  with `gas_limit` (`transfer` / Ω_T).

  **Allowed phase:** Accumulate only.

  `gas_limit` must be at least the destination service's `min_memo_gas` (inspectable via
  `service_info/1`). The recipient handles incoming transfers in `handle_transfer/2` or
  `accumulate/2`. Use `JamixirSDK.Bytes.to_memo/1` to pad shorter binaries to 128 bytes.
  """
  @doc group: "Accumulate — State & Transfers"
  @spec transfer(non_neg_integer(), non_neg_integer(), non_neg_integer(), binary()) ::
          :ok | {:error, atom()}
  def transfer(destination, amount, gas_limit, memo)
      when is_integer(destination) and is_integer(amount) and is_integer(gas_limit) and
             is_binary(memo) do
    Simulator.transfer(destination, amount, gas_limit, memo)
  end

  @doc """
  Sets the 32-byte accumulation yield commitment hash (`yield` / Ω_Y), which is committed
  into the block's BEEFY accumulation output root for light-client proofs.

  **Allowed phase:** Accumulate only.
  """
  @doc group: "Accumulate — State & Transfers"
  @spec yield_hash(<<_::256>>) :: :ok
  def yield_hash(hash) when is_binary(hash), do: Simulator.yield_hash(hash)

  @doc """
  Creates an atomic rollback checkpoint during accumulation (`checkpoint` / Ω_C) and returns
  the remaining gas.

  **Allowed phase:** Accumulate only.

  If execution subsequently traps (`reject/1`) or runs out of gas, JAM preserves all storage
  writes and transfers performed prior to the most recent `checkpoint/0`.
  """
  @doc group: "Accumulate — State & Transfers"
  @spec checkpoint() :: non_neg_integer()
  def checkpoint, do: Simulator.checkpoint()

  # --- Accumulate Phase: Preimages ---

  @doc """
  Looks up an available preimage stored under this service by its 32-byte BLAKE2b-256 `hash`
  (`lookup` / Ω_L).

  **Allowed phase:** Accumulate only.
  """
  @doc group: "Accumulate — Preimages"
  @spec lookup(<<_::256>>) :: binary() | nil
  def lookup(hash) when is_binary(hash), do: Simulator.lookup(hash)

  @doc """
  Looks up an available preimage stored under another `service_id` (`lookup` / Ω_L).

  **Allowed phase:** Accumulate only.
  """
  @doc group: "Accumulate — Preimages"
  @spec foreign_lookup(non_neg_integer(), <<_::256>>) :: binary() | nil
  def foreign_lookup(service_id, hash) when is_integer(service_id) and is_binary(hash) do
    Simulator.foreign_lookup(service_id, hash)
  end

  @doc """
  Solicits a preimage `{hash, len}` so off-chain actors can upload it via `submitPreimage`
  (`solicit` / Ω_S).

  **Allowed phase:** Accumulate only.
  """
  @doc group: "Accumulate — Preimages"
  @spec solicit(<<_::256>>, non_neg_integer()) :: :ok | {:error, atom()}
  def solicit(hash, len) when is_binary(hash) and is_integer(len),
    do: Simulator.solicit(hash, len)

  @doc """
  Cancels a solicitation or expunges an expired preimage to reclaim storage deposit
  (`forget` / Ω_F).

  **Allowed phase:** Accumulate only.
  """
  @doc group: "Accumulate — Preimages"
  @spec forget(<<_::256>>, non_neg_integer()) :: :ok | {:error, atom()}
  def forget(hash, len) when is_binary(hash) and is_integer(len), do: Simulator.forget(hash, len)

  @doc """
  Provides raw `preimage` bytes on-chain directly to `service_id` (`provide` / Ω_P).

  **Allowed phase:** Accumulate only.
  """
  @doc group: "Accumulate — Preimages"
  @spec provide(non_neg_integer(), binary()) :: :ok | {:error, atom()}
  def provide(service_id, preimage) when is_integer(service_id) and is_binary(preimage) do
    Simulator.provide(service_id, preimage)
  end

  # --- Accumulate Phase: Service Lifecycle ---

  @doc """
  Spawns a new child JAM service on-chain (`new` / Ω_N) and returns `{:ok, new_service_id}`
  or `{:error, reason}`.

  **Allowed phase:** Accumulate only.

  Enables on-chain service factories (for example, deploying isolated AMM pools or escrow
  vaults per user).
  """
  @doc group: "Accumulate — Service Lifecycle"
  @spec create_service(
          <<_::256>>,
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer() | nil
        ) :: {:ok, non_neg_integer()} | {:error, atom()}
  def create_service(
        code_hash,
        code_len,
        min_item_gas,
        min_memo_gas,
        deposit_offset,
        desired_id \\ nil
      ) do
    Simulator.create_service(
      code_hash,
      code_len,
      min_item_gas,
      min_memo_gas,
      deposit_offset,
      desired_id
    )
  end

  @doc """
  Upgrades this service's own `code_hash`, `min_item_gas`, and `min_memo_gas` (`upgrade` / Ω_U).

  **Allowed phase:** Accumulate only.

  The new `.jam` code blob matching `code_hash` should be solicited and available in this
  service's preimage store before calling `upgrade/3`.
  """
  @doc group: "Accumulate — Service Lifecycle"
  @spec upgrade(<<_::256>>, non_neg_integer(), non_neg_integer()) :: :ok
  def upgrade(code_hash, min_item_gas, min_memo_gas) do
    Simulator.upgrade(code_hash, min_item_gas, min_memo_gas)
  end

  @doc """
  Marks this service as a zombie awaiting ejection once its storage is emptied (`zombify`).

  **Allowed phase:** Accumulate only.
  """
  @doc group: "Accumulate — Service Lifecycle"
  @spec zombify() :: :ok
  def zombify, do: Simulator.zombify()

  @doc """
  Destroys an empty supervised zombie service `target_id` and reclaims its balance (`eject` / Ω_J).

  **Allowed phase:** Accumulate only.
  """
  @doc group: "Accumulate — Service Lifecycle"
  @spec eject(non_neg_integer()) :: :ok | {:error, atom()}
  def eject(target_id) when is_integer(target_id), do: Simulator.eject(target_id)

  @doc """
  Transfers supervisory authority for `service_id` to `new_supervisor` (`supervisor`).

  **Allowed phase:** Accumulate only.
  """
  @doc group: "Accumulate — Service Lifecycle"
  @spec set_supervisor(non_neg_integer(), non_neg_integer()) :: :ok | {:error, atom()}
  def set_supervisor(service_id, new_supervisor) do
    Simulator.set_supervisor(service_id, new_supervisor)
  end
end
