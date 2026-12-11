defmodule JamixirSDK.Test do
  @moduledoc """
  ExUnit helpers for fast, expressive testing of `JamixirSDK.Service` and `JamixirSDK.Authorizer`
  modules right on the BEAM.

  ## Example

      defmodule MyServiceTest do
        use ExUnit.Case
        use JamixirSDK.Test

        test "increments counter" do
          sim = start_service(CounterService)
          payload = CounterService.encode(:action, {:increment, 5})
          {:ok, _res, sim} = submit(sim, payload)
          assert storage_get(sim, :count) == 5
        end
      end
  """

  alias JamixirSDK.Simulator

  defmacro __using__(_opts) do
    quote do
      import JamixirSDK.Test
      alias JamixirSDK.{Bytes, Codec, Crypto, Simulator}

      alias JamixirSDK.Types.{
        AccumulateContext,
        AuthorizeContext,
        RefineContext,
        Transfer,
        WorkItem
      }
    end
  end

  @doc "Starts a simulated JAM service."
  def start_service(module, opts \\ []), do: Simulator.new(module, opts)

  @doc "Starts a simulated JAM authorizer."
  def start_authorizer(module, opts \\ []), do: Simulator.new(module, opts)

  @doc "Runs `refine/2` on `sim`."
  def refine(sim, payload, opts \\ []), do: Simulator.refine(sim, payload, opts)

  @doc "Runs `accumulate/2` on `sim`."
  def accumulate(sim, items, opts \\ []), do: Simulator.accumulate(sim, items, opts)

  @doc "Runs full `refine` -> `accumulate` pipeline on `sim`."
  def submit(sim, payload, opts \\ []), do: Simulator.submit(sim, payload, opts)

  @doc "Delivers an incoming deferred transfer to `sim`."
  def send_transfer(sim, from_service, amount, memo \\ <<>>, opts \\ []) do
    Simulator.send_transfer(sim, from_service, amount, memo, opts)
  end

  @doc "Runs `is_authorized/1` on an authorizer `sim`."
  def authorize(sim, opts \\ []), do: Simulator.authorize(sim, opts)

  @doc "Reads a declared singleton from simulator state."
  def storage_get(sim, name), do: Simulator.read_storage(sim, name)

  @doc "Reads a declared table entry from simulator state."
  def storage_get(sim, table_name, key), do: Simulator.read_storage(sim, table_name, key)

  @doc "Reads raw bytes from simulator storage."
  def storage_raw(sim, key), do: Simulator.read_storage_raw(sim, key)
end
