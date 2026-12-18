defmodule JamixirSDK.Parity do
  @moduledoc false
  alias JamixirSDK.Simulator
  import ExUnit.Assertions
  import JamixirSDK.PVM, only: [run: 4]

  def compare!(build, sim, phase, input) do
    result = run(build, sim, phase, input)
    label = "#{build.name} #{phase} #{inspect(input, limit: 20)}"
    {expected, next} = simulate(sim, phase, input)

    actual =
      case result["outcome"] do
        "halt" when phase == :accumulate and :erlang.map_get("output", result) == "" ->
          {:ok, result["yielded"]}

        "halt" ->
          {:ok, result["output"]}

        "panic" ->
          :panic

        other ->
          flunk("#{label}: unexpected PVM exit #{other}")
      end

    if phase == :accumulate do
      assert result["storage"] == storage(next), label

      assert result["privileges"] ==
               :json.decode(IO.iodata_to_binary(:json.encode(next.privileges))),
             label

      assert result["queues"] == Map.new(next.queues, fn {k, v} -> {to_string(k), hex(v)} end),
             label

      assert result["validators"] == hex(next.next_validators), label
      assert result["balance"] == next.balance, label

      assert result["transfers"] ==
               Enum.map(next.transfers, fn t ->
                 [t.destination, t.amount, t.gas_limit, hex(t.memo)]
               end),
             label

      assert result["yielded"] == hex(next.yielded_hash || <<>>) or
               (actual == {:ok, hex(next.yielded_hash || <<>>)} and result["yielded"] == ""),
             label
    end

    assert actual == expected, "#{label}: simulator #{inspect(expected)}, PVM #{inspect(actual)}"
    {result, next}
  end

  defp simulate(sim, phase, input) do
    result =
      case phase do
        :authorize -> Simulator.authorize(sim)
        :refine -> Simulator.refine(sim, input)
        :accumulate -> Simulator.accumulate(sim, input)
      end

    case result do
      {:ok, output, next} ->
        # A yield host call sets the state without returning bytes from the entry point.
        {{:ok, hex(output || <<>>)}, next}

      {:error, {:rejected, _}, next} ->
        {:panic, next}
    end
  rescue
    _ in [
      ArithmeticError,
      MatchError,
      CaseClauseError,
      CondClauseError,
      FunctionClauseError,
      RuntimeError,
      ArgumentError,
      KeyError,
      Enum.EmptyError
    ] ->
      {:panic, sim}
  catch
    :exit, _ -> {:panic, sim}
  end

  defp hex(data), do: Base.encode16(IO.iodata_to_binary(data), case: :lower)
  defp storage(sim), do: Map.new(sim.storage, fn {k, v} -> {hex(k), hex(v)} end)
end
