defmodule JamixirSDK.Simulator do
  @moduledoc """
  Fast, pure-Elixir in-memory JAM host simulator for `mix test`.

  Simulates GP v0.8.1 service & authorizer execution directly on the BEAM using the
  exact same wire encoding (`JamixirSDK.Codec`), storage prefixes, and BLAKE2b-256 hashes
  as the compiled Rust PVM binary.

  Supports:
  - `refine/3` (in-core stateless execution, exports, extrinsics, imports, historical preimages)
  - `accumulate/3` (stateful KV storage, balances, deferred transfers, yield hash, checkpoints, preimages)
  - `submit/3` (full end-to-end refine → accumulate pipeline for a work item!)
  - `authorize/2` (authorizer execution with auth_token, auth_config, and rejection/panic capture)
  """

  alias JamixirSDK.{Bytes, Codec, Crypto}
  alias JamixirSDK.Compiler.IR.StorageSpec

  alias JamixirSDK.Types.{
    AccumulateContext,
    AuthorizeContext,
    RefineContext,
    ServiceInfo,
    Transfer,
    WorkItem
  }

  defmodule RejectedError do
    defexception [:reason]

    @impl true
    def message(%__MODULE__{reason: r}), do: "PVM execution rejected/panicked: #{r}"
  end

  defstruct [
    :module,
    service_id: 1,
    slot: 1,
    core_index: 0,
    gas: 10_000_000,
    balance: 1_000_000_000,
    supervisor_balance: 0,
    supervisor: 0,
    entropy: <<0::256>>,
    storage: %{},
    foreign_storage: %{},
    preimages: %{},
    foreign_preimages: %{},
    solicited: %{},
    foreign_solicited: %{},
    privileges: %{manager: 0, assigners: [0, 0], delegator: 0, registrar: 0, always: %{}},
    queues: %{},
    queue_size: 80,
    next_validators: <<>>,
    transfers: [],
    exports: [],
    extrinsics: [],
    imports: [],
    logs: [],
    yielded_hash: nil,
    auth_token: <<>>,
    auth_config: <<>>,
    auth_trace: <<>>,
    work_item_payloads: [],
    services: %{},
    next_service_id: 100,
    code_hash: <<0::256>>,
    zombified: false,
    checkpoint_snapshot: nil
  ]

  @type t :: %__MODULE__{}

  @state_key :__jamixir_sdk_sim_state__

  @doc "Creates a new simulator instance for `module` (a `JamixirSDK.Service` or `JamixirSDK.Authorizer`)."
  @spec new(module(), keyword()) :: t()
  def new(module, opts \\ []) when is_atom(module) do
    struct!(%__MODULE__{module: module}, opts)
  end

  @doc """
  Runs `module.refine/2` in the simulator.
  Returns `{:ok, output_bytes, updated_sim}` or `{:error, {:rejected, reason}, sim}`.
  """
  @spec refine(t(), binary(), keyword()) ::
          {:ok, binary(), t()} | {:error, {:rejected, binary()}, t()}
  def refine(%__MODULE__{module: mod} = sim, payload, opts \\ []) when is_binary(payload) do
    core_index = Keyword.get(opts, :core_index, sim.core_index)
    item_index = Keyword.get(opts, :item_index, 0)
    package_hash = Keyword.get(opts, :package_hash, Crypto.blake2b_256(payload))

    sim =
      %{
        sim
        | exports: [],
          extrinsics: Keyword.get(opts, :extrinsics, sim.extrinsics),
          imports: Keyword.get(opts, :imports, sim.imports),
          auth_trace: Keyword.get(opts, :auth_trace, sim.auth_trace)
      }

    ctx = %RefineContext{
      core_index: core_index,
      item_index: item_index,
      service_id: sim.service_id,
      package_hash: package_hash
    }

    with_sim(sim, fn ->
      output = mod.refine(ctx, payload)

      unless is_binary(output),
        do: raise("refine/2 must return a binary, got: #{inspect(output)}")

      output
    end)
  end

  @doc """
  Runs `module.accumulate/2` in the simulator with `items` (list of `{:work_item, %WorkItem{}}`
  and/or `{:transfer, %Transfer{}}`).
  Returns `{:ok, yielded_hash_or_nil, updated_sim}` or `{:error, {:rejected, reason}, rolled_back_sim}`.
  """
  @spec accumulate(t(), list(), keyword()) ::
          {:ok, binary() | nil, t()} | {:error, {:rejected, binary()}, t()}
  def accumulate(%__MODULE__{module: mod} = sim, items, opts \\ []) when is_list(items) do
    slot = Keyword.get(opts, :slot, sim.slot)

    # Credit incoming transfer balances per GP v0.8.1 eq. B.9
    {added_bal, added_sup} =
      Enum.reduce(items, {0, 0}, fn
        {:transfer, %Transfer{to_supervisor: true, amount: a}}, {b, s} -> {b, s + a}
        {:transfer, %Transfer{to_supervisor: false, amount: a}}, {b, s} -> {b + a, s}
        _, acc -> acc
      end)

    sim_pre = %{
      sim
      | slot: slot,
        balance: sim.balance + added_bal,
        supervisor_balance: sim.supervisor_balance + added_sup,
        yielded_hash: nil,
        transfers: []
    }

    sim_pre = %{sim_pre | checkpoint_snapshot: snapshot(sim_pre)}

    ctx = %AccumulateContext{
      slot: slot,
      service_id: sim_pre.service_id,
      item_count: length(items)
    }

    case with_sim(sim_pre, fn -> mod.accumulate(ctx, items) end) do
      {:ok, ret, final_sim} ->
        yielded =
          case ret do
            {:yield, hash} when is_binary(hash) ->
              Bytes.to_hash32(hash)

            :ok ->
              final_sim.yielded_hash

            nil ->
              final_sim.yielded_hash

            hash when is_binary(hash) and byte_size(hash) == 32 ->
              hash

            other ->
              raise "accumulate/2 must return :ok, nil, or {:yield, hash32}, got: #{inspect(other)}"
          end

        {:ok, yielded, %{final_sim | yielded_hash: yielded, slot: slot + 1}}

      {:error, reason, failed_sim} ->
        rolled = restore_snapshot(failed_sim)
        {:error, reason, rolled}
    end
  end

  @doc """
  Convenience full-pipeline helper: runs `refine` on `payload`, wraps the output in a
  `WorkItem` with `payload_hash = blake2b_256(payload)`, and runs `accumulate`.
  Returns `{:ok, %{refine_output: bin, yielded: hash | nil, payload_hash: hash}, updated_sim}`.
  """
  @spec submit(t(), binary(), keyword()) ::
          {:ok, map(), t()} | {:error, term(), t()}
  def submit(%__MODULE__{} = sim, payload, opts \\ []) when is_binary(payload) do
    payload_hash = Crypto.blake2b_256(payload)
    package_hash = Keyword.get(opts, :package_hash, payload_hash)
    auth_output = Keyword.get(opts, :auth_output, sim.auth_trace)

    case refine(sim, payload, Keyword.put(opts, :package_hash, package_hash)) do
      {:ok, refine_out, sim_after_refine} ->
        item = %WorkItem{
          package: package_hash,
          exports_root: Bytes.zero_hash(),
          authorizer_hash: Bytes.zero_hash(),
          payload_hash: payload_hash,
          gas_limit: Keyword.get(opts, :gas_limit, 1_000_000),
          result: {:ok, refine_out},
          auth_output: auth_output
        }

        case accumulate(sim_after_refine, [{:work_item, item}], opts) do
          {:ok, yielded, sim_after_acc} ->
            {:ok,
             %{
               refine_output: refine_out,
               yielded: yielded,
               payload_hash: payload_hash,
               exports: sim_after_refine.exports,
               transfers: sim_after_acc.transfers
             }, sim_after_acc}

          {:error, reason, sim_err} ->
            {:error, reason, sim_err}
        end

      {:error, reason, sim_err} ->
        {:error, reason, sim_err}
    end
  end

  @doc """
  Convenience helper to deliver a single deferred transfer to `accumulate/2`.
  """
  @spec send_transfer(t(), non_neg_integer(), non_neg_integer(), binary(), keyword()) ::
          {:ok, binary() | nil, t()} | {:error, term(), t()}
  def send_transfer(%__MODULE__{} = sim, from_service, amount, memo \\ <<>>, opts \\ []) do
    tx = %Transfer{
      source: from_service,
      destination: sim.service_id,
      to_supervisor: Keyword.get(opts, :to_supervisor, false),
      amount: amount,
      memo: Bytes.to_memo(memo),
      gas_limit: Keyword.get(opts, :gas_limit, 100_000)
    }

    accumulate(sim, [{:transfer, tx}], opts)
  end

  @doc """
  Runs `module.is_authorized/1` on an authorizer module.
  Returns `{:ok, auth_trace, updated_sim}` or `{:error, {:rejected, reason}, sim}`.
  """
  @spec authorize(t(), keyword()) ::
          {:ok, binary(), t()} | {:error, {:rejected, binary()}, t()}
  def authorize(%__MODULE__{module: mod} = sim, opts \\ []) do
    core_index = Keyword.get(opts, :core_index, sim.core_index)

    sim = %{
      sim
      | auth_token: Keyword.get(opts, :auth_token, sim.auth_token),
        auth_config: Keyword.get(opts, :auth_config, sim.auth_config),
        work_item_payloads: Keyword.get(opts, :work_item_payloads, sim.work_item_payloads)
    }

    ctx = %AuthorizeContext{core_index: core_index}

    with_sim(sim, fn ->
      trace = mod.is_authorized(ctx)

      unless is_binary(trace),
        do: raise("is_authorized/1 must return a binary, got: #{inspect(trace)}")

      trace
    end)
  end

  # --- Storage Inspection Helpers (for Tests) ---

  @doc "Reads a declared singleton from simulator state."
  @spec read_storage(t(), atom()) :: term()
  def read_storage(%__MODULE__{module: mod} = sim, name) when is_atom(name) do
    spec = Map.fetch!(mod.__jam_storage__(), name)
    registry = mod.__jam_registry__()

    case Map.get(sim.storage, spec.prefix) do
      nil -> if spec.has_default, do: spec.default, else: nil
      raw -> elem(Codec.decode(spec.value_type, raw, registry), 1)
    end
  end

  @doc "Reads a declared table key from simulator state."
  @spec read_storage(t(), atom(), term()) :: term()
  def read_storage(%__MODULE__{module: mod} = sim, table_name, key) when is_atom(table_name) do
    %StorageSpec{} = spec = Map.fetch!(mod.__jam_storage__(), table_name)
    registry = mod.__jam_registry__()
    raw_key = JamixirSDK.Storage.table_key(spec, key, registry)

    case Map.get(sim.storage, raw_key) do
      nil -> if spec.has_default, do: spec.default, else: nil
      raw -> elem(Codec.decode(spec.value_type, raw, registry), 1)
    end
  end

  @doc "Reads a raw storage key directly from simulator state."
  @spec read_storage_raw(t(), binary()) :: binary() | nil
  def read_storage_raw(%__MODULE__{storage: s}, key) when is_binary(key), do: Map.get(s, key)

  # --- Host-Call Callbacks Invoked by JamixirSDK.Storage & JamixirSDK.Host ---

  @doc false
  def current_module! do
    get_state!().module
  end

  @doc false
  def storage_read_raw(key) do
    Map.get(get_state!().storage, key)
  end

  @doc false
  def storage_read_foreign_raw(service_id, key) do
    get_state!().foreign_storage |> Map.get(service_id, %{}) |> Map.get(key)
  end

  @doc false
  def storage_write_raw(key, value) do
    update_state!(fn s -> %{s | storage: Map.put(s.storage, key, value)} end)
    :ok
  end

  @doc false
  def storage_delete_raw(key) do
    update_state!(fn s -> %{s | storage: Map.delete(s.storage, key)} end)
    :ok
  end

  @doc false
  def gas, do: get_state!().gas

  @doc false
  def log(level, message) do
    update_state!(fn s -> %{s | logs: s.logs ++ [{level, message}]} end)
    :ok
  end

  @doc false
  def auth_token, do: get_state!().auth_token

  @doc false
  def auth_config, do: get_state!().auth_config

  @doc false
  def auth_trace, do: get_state!().auth_trace

  @doc false
  def work_item_payload(index), do: Enum.at(get_state!().work_item_payloads, index)

  @doc false
  def reject(reason), do: raise(RejectedError, reason: reason)

  @doc false
  def export(data) do
    idx =
      update_state_ret!(fn s ->
        i = length(s.exports)
        {i, %{s | exports: s.exports ++ [Bytes.pad_right(data, 4104)]}}
      end)

    {:ok, idx}
  end

  @doc false
  def extrinsic(index), do: Enum.at(get_state!().extrinsics, index)

  @doc false
  def import_segment(index), do: Enum.at(get_state!().imports, index)

  @doc false
  def historical_lookup(hash), do: Map.get(get_state!().preimages, hash)

  @doc false
  def foreign_historical_lookup(service_id, hash) do
    get_state!().foreign_preimages |> Map.get(service_id, %{}) |> Map.get(hash)
  end

  @doc false
  def entropy, do: get_state!().entropy

  @doc false
  def my_info do
    s = get_state!()

    %ServiceInfo{
      code_hash: s.code_hash,
      supervisor: s.supervisor,
      supervisor_creation_slot: 0,
      balance: s.balance,
      supervisor_balance: s.supervisor_balance,
      threshold: 100,
      min_item_gas: 10_000,
      min_memo_gas: 10_000,
      bytes:
        Enum.reduce(s.storage, 0, fn {k, v}, acc -> acc + byte_size(k) + byte_size(v) + 34 end),
      items: map_size(s.storage),
      deposit_offset: 0,
      creation_slot: 0,
      last_accumulation_slot: s.slot,
      parent_service: s.supervisor
    }
  end

  @doc false
  def service_info(service_id), do: Map.get(get_state!().services, service_id)

  @doc false
  def transfer(destination, amount, gas_limit, memo) do
    update_state_ret!(fn s ->
      if amount > s.balance do
        {{:error, :no_cash}, s}
      else
        tx = %Transfer{
          source: s.service_id,
          destination: destination,
          to_supervisor: false,
          amount: amount,
          memo: Bytes.to_memo(memo),
          gas_limit: gas_limit
        }

        {:ok, %{s | balance: s.balance - amount, transfers: s.transfers ++ [tx]}}
      end
    end)
  end

  @doc false
  def yield_hash(hash) do
    update_state!(fn s -> %{s | yielded_hash: Bytes.to_hash32(hash)} end)
    :ok
  end

  @doc false
  def checkpoint do
    update_state_ret!(fn s -> {s.gas, %{s | checkpoint_snapshot: snapshot(s)}} end)
  end

  @doc false
  def lookup(hash), do: Map.get(get_state!().preimages, hash)

  @doc false
  def foreign_lookup(service_id, hash) do
    get_state!().foreign_preimages |> Map.get(service_id, %{}) |> Map.get(hash)
  end

  @doc false
  def solicit(hash, len) do
    update_state!(fn s -> %{s | solicited: Map.put(s.solicited, {hash, len}, :unprovided)} end)
    :ok
  end

  @doc false
  def forget(hash, len) do
    update_state!(fn s -> %{s | solicited: Map.delete(s.solicited, {hash, len})} end)
    :ok
  end

  @doc false
  def provide(service_id, preimage) do
    hash = Crypto.blake2b_256(preimage)

    update_state!(fn s ->
      if service_id == s.service_id do
        %{s | preimages: Map.put(s.preimages, hash, preimage)}
      else
        existing = Map.get(s.foreign_preimages, service_id, %{})

        %{
          s
          | foreign_preimages:
              Map.put(s.foreign_preimages, service_id, Map.put(existing, hash, preimage))
        }
      end
    end)

    :ok
  end

  @doc false
  def create_service(code_hash, _code_len, min_item_gas, min_memo_gas, deposit_offset, desired_id) do
    update_state_ret!(fn s ->
      id = desired_id || s.next_service_id

      info = %ServiceInfo{
        code_hash: Bytes.to_hash32(code_hash),
        supervisor: s.service_id,
        balance: 0,
        min_item_gas: min_item_gas,
        min_memo_gas: min_memo_gas,
        deposit_offset: deposit_offset,
        creation_slot: s.slot,
        parent_service: s.service_id
      }

      {{:ok, id},
       %{
         s
         | services: Map.put(s.services, id, info),
           next_service_id: max(s.next_service_id + 1, id + 1)
       }}
    end)
  end

  @doc false
  def upgrade(code_hash, _min_item_gas, _min_memo_gas) do
    update_state!(fn s -> %{s | code_hash: Bytes.to_hash32(code_hash)} end)
    :ok
  end

  @doc false
  def zombify do
    update_state!(fn s -> %{s | code_hash: Bytes.zero_hash(), zombified: true} end)
    :ok
  end

  @doc false
  def eject(target_id) do
    update_state_ret!(fn s ->
      if Map.has_key?(s.services, target_id) do
        {:ok, %{s | services: Map.delete(s.services, target_id)}}
      else
        {{:error, :index_unknown}, s}
      end
    end)
  end

  @doc false
  def set_supervisor(service_id, new_supervisor) do
    update_state_ret!(fn s ->
      case Map.fetch(s.services, service_id) do
        {:ok, info} ->
          {:ok,
           %{s | services: Map.put(s.services, service_id, %{info | supervisor: new_supervisor})}}

        :error ->
          {{:error, :index_unknown}, s}
      end
    end)
  end

  # The tiny network's, GP v0.8.1: PARAMS in priv/pvm.py
  @protocol_parameters for {bits, values} <- [
                             {64, [10, 1, 100]},
                             {16, [2]},
                             {32, [32, 12]},
                             {64, [10_000_000, 50_000_000, 1_000_000_000, 20_000_000]},
                             {16, [8, 16, 8, 3]},
                             {32, [24]},
                             {16, [8, 6, 80, 4, 128, 5]},
                             {32, [196_608, 13_791_360, 4_000_000, 3072, 49_152, 128, 3072, 10]}
                           ],
                           value <- values,
                           into: <<>>,
                           do: <<value::little-size(bits)>>

  @doc false
  def protocol_parameters, do: @protocol_parameters

  @max 0xFFFF_FFFF_FFFF_FFFF
  @who @max - 3
  @huh @max - 8

  @doc false
  def compile(service, <<_::256>> = hash, offset, length) do
    data =
      if service in [@max, get_state!().service_id],
        do: historical_lookup(hash),
        else: foreign_historical_lookup(service, hash)

    code =
      if data do
        start = min(offset, byte_size(data))
        binary_part(data, start, min(length, byte_size(data) - start))
      end

    JamixirSDK.InnerPVM.call(:compile, [code])
  end

  for {function, arity} <- [
        compile: 1,
        machine: 2,
        peek: 3,
        poke: 3,
        pages: 4,
        invoke: 3,
        expunge: 2
      ] do
    args = Macro.generate_arguments(arity, __MODULE__)
    @doc false
    def unquote(function)(unquote_splicing(args)) do
      get_state!()
      JamixirSDK.InnerPVM.call(unquote(function), [unquote_splicing(args)])
    end
  end

  @doc false
  def load_program(blob, input, pc) do
    {:ok, {code, registers, regions}} = JamixirSDK.Native.start(blob, input)
    machine = machine(compile(code), pc)

    for {page, pages, data, writable?} <- regions do
      0 = pages(machine, page, pages, 2)
      0 = poke(machine, page * 4096, data)
      unless writable?, do: 0 = pages(machine, page, pages, 3)
    end

    {machine, for(register <- registers, into: <<>>, do: <<register::little-64>>)}
  end

  @doc false
  def query(hash, len), do: query(@max, hash, len)
  @doc false
  def query(service, <<_::256>> = hash, len) do
    s = get_state!()
    local = service in [@max, s.service_id]

    cond do
      len not in 0..0xFFFF_FFFD ->
        {@huh, 0}

      not local and not Map.has_key?(s.services, service) ->
        {@who, 0}

      true ->
        requests = if local, do: s.solicited, else: Map.get(s.foreign_solicited, service, %{})

        case requests[{hash, len}] do
          nil -> {@max, 0}
          x when x in [[], :unprovided] -> {0, 0}
          [a] -> {1 + 0x1_0000_0000 * a, 0}
          [a, b] -> {2 + 0x1_0000_0000 * a, b}
          [a, b, c] -> {3 + 0x1_0000_0000 * a, b + 0x1_0000_0000 * c}
        end
    end
  end

  @doc false
  def bless(manager, assigners, delegator, registrar, always) do
    update_state_ret!(fn s ->
      old = s.privileges

      if byte_size(assigners) != 4 * length(old.assigners) or rem(byte_size(always), 12) != 0,
        do: reject("invalid privilege table size")

      ids = for <<id::little-32 <- assigners>>, do: id

      ids =
        Enum.zip_with(ids, old.assigners, fn id, prior ->
          if id == 0xFFFF_FFFF, do: prior, else: id
        end)

      gas = for <<id::little-32, limit::little-64 <- always>>, into: %{}, do: {id, limit}

      new = %{
        manager: keep(manager, old.manager),
        assigners: ids,
        delegator: keep(delegator, old.delegator),
        registrar: keep(registrar, old.registrar),
        always: gas
      }

      allowed =
        s.service_id == old.manager or
          (new.manager == old.manager and gas == old.always and
             (new.delegator == old.delegator or s.service_id == old.delegator) and
             (new.registrar == old.registrar or s.service_id == old.registrar) and
             Enum.all?(Enum.zip(ids, old.assigners), fn {id, prior} ->
               id == prior or prior == s.service_id
             end))

      cond do
        not allowed or map_size(gas) * 12 != byte_size(always) ->
          {@huh, s}

        Enum.any?([new.manager, new.delegator, new.registrar], &(&1 not in 0..0xFFFF_FFFF)) ->
          {@who, s}

        true ->
          {0, %{s | privileges: new}}
      end
    end)
  end

  defp keep(@max, prior), do: prior
  defp keep(id, _prior), do: id

  @doc false
  def assign(core, queue, assigner) do
    update_state_ret!(fn s ->
      p = s.privileges

      cond do
        byte_size(queue) != 32 * s.queue_size ->
          reject("invalid authorization queue length")

        core < 0 or core >= length(p.assigners) ->
          {@max - 5, s}

        Enum.at(p.assigners, core) != s.service_id ->
          {@huh, s}

        assigner not in 0..0xFFFF_FFFF ->
          {@who, s}

        true ->
          p = %{p | assigners: List.replace_at(p.assigners, core, assigner)}
          {0, %{s | privileges: p, queues: Map.put(s.queues, core, queue)}}
      end
    end)
  end

  @doc false
  def designate(keys) do
    update_state_ret!(fn s ->
      count = div(byte_size(keys), 336)

      cond do
        rem(byte_size(keys), 336) != 0 ->
          reject("invalid validator key length")

        s.service_id != s.privileges.delegator or rem(count, 3) != 0 or count < 6 or
            count > 3 * length(s.privileges.assigners) ->
          {@huh, s}

        true ->
          {0, %{s | next_validators: keys}}
      end
    end)
  end

  # --- Internal Process-Dictionary Context ---

  defp with_sim(sim, fun) do
    prev = Process.get(@state_key)
    Process.put(@state_key, sim)

    try do
      stack = sim.module.__jam_ir__().min_stack_size || JamixirSDK.Runtime.default_stack()
      res = JamixirSDK.Runtime.with_stack(stack, fn -> JamixirSDK.InnerPVM.with_session(fun) end)
      final = Process.get(@state_key)
      {:ok, res, final}
    rescue
      e in RejectedError ->
        failed = Process.get(@state_key)
        {:error, {:rejected, e.reason}, failed}
    after
      if prev == nil do
        Process.delete(@state_key)
      else
        Process.put(@state_key, prev)
      end
    end
  end

  defp get_state! do
    case Process.get(@state_key) do
      nil ->
        raise RuntimeError,
              "JamixirSDK host/storage call invoked outside a JamixirSDK.Simulator context. " <>
                "Run your service inside JamixirSDK.Simulator or JamixirSDK.Test!"

      state ->
        state
    end
  end

  defp update_state!(fun) do
    s = get_state!()
    Process.put(@state_key, fun.(s))
    :ok
  end

  defp update_state_ret!(fun) do
    s = get_state!()
    {ret, new_s} = fun.(s)
    Process.put(@state_key, new_s)
    ret
  end

  defp snapshot(s) do
    %{
      storage: s.storage,
      balance: s.balance,
      transfers: s.transfers,
      yielded_hash: s.yielded_hash,
      solicited: s.solicited,
      preimages: s.preimages,
      foreign_preimages: s.foreign_preimages,
      privileges: s.privileges,
      queues: s.queues,
      next_validators: s.next_validators,
      services: s.services,
      code_hash: s.code_hash,
      zombified: s.zombified
    }
  end

  defp restore_snapshot(%__MODULE__{checkpoint_snapshot: nil} = s), do: s

  defp restore_snapshot(%__MODULE__{checkpoint_snapshot: snap} = s) do
    Map.merge(s, snap)
  end
end
