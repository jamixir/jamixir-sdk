defmodule JamixirSDK.Examples.NestedRefineService do
  @moduledoc """
  Runs the Refine of another service in an inner machine, with a gas limit of its own.

  - payload: `service_id::little-32, code_hash::32 bytes, gas::little-64, inner payload`
  - refine output: how the inner Refine stopped (0 halt, 1 panic, 2 page fault, 4 out of gas),
    then its output when it halted

  What the inner Refine exports is exported by this one, and it can ask for its gas and for the
  protocol parameters. Its other host calls get `WHAT`. A machine that halts is expunged; the
  others are left to the end of Refine.
  """

  use JamixirSDK.Service, name: "NestedRefineService"

  @what 18_446_744_073_709_551_614
  @full 18_446_744_073_709_551_611

  @impl true
  def refine(ctx, payload) do
    <<service_id::little-32, code_hash::binary-size(32), gas::little-64, inner::binary>> = payload

    input =
      Codec.encode_natural(ctx.core_index) <>
        Codec.encode_natural(ctx.item_index) <>
        Codec.encode_natural(service_id) <>
        Codec.encode_natural(byte_size(inner)) <> inner <> ctx.package_hash

    case Host.foreign_historical_lookup(service_id, code_hash) do
      nil ->
        Host.reject("the service has no such code")

      code ->
        {machine, registers} = Host.load_program(code, input, 0)
        run(machine, gas, registers)
    end
  end

  @impl true
  def accumulate(_ctx, _items), do: :ok

  @spec run(u64, u64, bytes) :: bytes
  def run(machine, gas, registers) do
    <<reason::little-64, call::little-64, gas_left::little-64, stopped::binary>> =
      Host.invoke(machine, gas, registers)

    <<before::binary-size(56), r7::little-64, rest::binary>> = stopped
    <<r8::little-64, r9::little-64, r10::little-64, _::binary>> = rest

    if reason == 3 do
      reply =
        case {call, r10} do
          {0, _} -> gas_left
          {2, 0} -> parameters(machine, r7, r8, r9)
          {8, _} -> export(read(machine, r7, min(r8, 4104)))
          _ -> @what
        end

      run(machine, gas_left, <<before::binary, reply::little-64, rest::binary>>)
    else
      if reason == 0 do
        output = read(machine, r7, r8)
        Host.expunge(0, machine)
        <<0>> <> output
      else
        <<reason::8>>
      end
    end
  end

  # fetch gives the size of what there is, and writes the part that is asked for
  @spec parameters(u64, u64, u64, u64) :: u64
  def parameters(machine, address, offset, size) do
    parameters = Host.protocol_parameters()

    case Host.poke(machine, address, Bytes.slice(parameters, offset, size)) do
      0 -> byte_size(parameters)
      _ -> @what
    end
  end

  @spec export(bytes) :: u64
  def export(segment) do
    case Host.export(segment) do
      {:ok, index} -> index
      {:error, _} -> @full
    end
  end

  # Nothing, when the inner program gives a range it cannot read or one over 64 KiB
  @spec read(u64, u64, u64) :: bytes
  def read(machine, address, size) do
    if size > 65_536 do
      <<>>
    else
      {_status, data} = Host.peek(machine, address, size)
      data
    end
  end
end
