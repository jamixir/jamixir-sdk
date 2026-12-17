defmodule JamixirSDK.PVM do
  @moduledoc """
  JIP-9 differential test host. Run scripts/install-pvm.sh or set JAMIXIR_PVM_LIB.
  The gas result includes guest instructions and GP 0.8.1 host charges.
  """
  alias JamixirSDK.{Codec, Crypto}

  def run(build, sim, phase, input, budget \\ 1_000_000_000) do
    {pc, args, fetch} =
      case phase do
        :refine ->
          {0,
           [
             nat(sim.core_index),
             nat(0),
             nat(sim.service_id),
             bytes(input),
             Crypto.blake2b_256(input)
           ], %{}}

        :authorize ->
          {0, <<sim.core_index::little-16>>, %{}}

        :accumulate ->
          {5, [nat(sim.slot), nat(sim.service_id), nat(length(input))],
           %{14 => [nat(length(input)), Enum.map(input, &item/1)]}}
      end

    request = %{
      path: build.jam_path,
      args: hex(args),
      pc: pc,
      gas: budget,
      ro: build.inspection.ro_data_bytes,
      stack: build.inspection.stack_bytes,
      fetch:
        Map.new(
          Map.merge(
            %{1 => sim.entropy, 2 => sim.auth_trace, 8 => sim.auth_config, 9 => sim.auth_token},
            fetch
          ),
          fn {k, v} -> {to_string(k), hex(v)} end
        ),
      caller: sim.service_id,
      services: Map.keys(sim.services),
      preimages:
        Map.new(Map.put(sim.foreign_preimages, sim.service_id, sim.preimages), fn {id, entries} ->
          {to_string(id), Map.new(entries, fn {hash, data} -> {hex(hash), hex(data)} end)}
        end),
      requests:
        Map.new(Map.put(sim.foreign_solicited, sim.service_id, sim.solicited), fn {id, entries} ->
          {to_string(id),
           Map.new(entries, fn {{hash, len}, slots} ->
             {"#{hex(hash)}:#{len}", if(slots == :unprovided, do: [], else: slots)}
           end)}
        end),
      privileges: sim.privileges,
      queues: Map.new(sim.queues, fn {k, v} -> {to_string(k), hex(v)} end),
      validators: hex(sim.next_validators),
      storage: storage(sim),
      balance: sim.balance + incoming(phase, input)
    }

    script = Application.app_dir(:jamixir_sdk, "priv/pvm.py")

    case System.cmd("python3", [script, IO.iodata_to_binary(:json.encode(request))],
           stderr_to_stdout: true
         ) do
      {out, 0} ->
        result = :json.decode(out)
        IO.puts("#{build.name} #{phase} #{result["outcome"]} gas=#{result["gas"]}")
        result

      {error, _} ->
        raise("JIP-9 host failed (run scripts/install-pvm.sh):\n#{error}")
    end
  end

  def assert_gas_below(%{"gas" => used, "outcome" => outcome}, limit) do
    unless outcome == "halt" and used < limit do
      raise "PVM #{outcome} used #{used} gas (budget #{limit})"
    end

    :ok
  end

  defp incoming(:accumulate, items) do
    Enum.sum(for {:transfer, %{to_supervisor: false, amount: a}} <- items, do: a)
  end

  defp incoming(_, _), do: 0

  defp item({:work_item, w}) do
    result =
      case w.result do
        {:ok, output} ->
          [0, bytes(output)]

        {:error, reason} ->
          Map.fetch!(
            %{
              out_of_gas: 1,
              panic: 2,
              bad_exports: 3,
              output_oversize: 4,
              bad_code: 5,
              code_oversize: 6
            },
            reason
          )
      end

    [
      0,
      w.package,
      w.exports_root,
      w.authorizer_hash,
      w.payload_hash,
      nat(w.gas_limit),
      result,
      bytes(w.auth_output)
    ]
  end

  defp item({:transfer, t}) do
    <<1, t.source::little-32, t.destination::little-32, if(t.to_supervisor, do: 1, else: 0),
      t.amount::little-64, t.memo::binary-size(128), t.gas_limit::little-64>>
  end

  defp hex(data), do: Base.encode16(IO.iodata_to_binary(data), case: :lower)
  defp storage(sim), do: Map.new(sim.storage, fn {k, v} -> {hex(k), hex(v)} end)
  defp nat(n), do: Codec.encode_natural(n)
  defp bytes(data), do: Codec.encode(:bytes, data)
end
