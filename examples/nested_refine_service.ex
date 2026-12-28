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

  # GP v0.8.1 appendix A.7: Z_Z, Z_P, and where a program's return address, stack and input are
  @zone 65_536
  @page 4096
  @return_address 4_294_901_760
  @stack_top 4_278_059_008
  @input 4_278_124_544

  @what 18_446_744_073_709_551_614
  @full 18_446_744_073_709_551_611

  @impl true
  def refine(ctx, payload) do
    <<service_id::little-32, code_hash::binary-size(32), gas::little-64, inner::binary>> = payload

    input =
      natural(ctx.core_index) <>
        natural(ctx.item_index) <>
        natural(service_id) <> natural(byte_size(inner)) <> inner <> ctx.package_hash

    case Host.foreign_historical_lookup(service_id, code_hash) do
      nil ->
        Host.reject("the service has no such code")

      code ->
        machine = load(service_id, code_hash, code, input)

        registers =
          <<@return_address::little-64, @stack_top::little-64, 0::320, @input::little-64,
            byte_size(input)::little-64, 0::256>>

        run(machine, gas, registers)
    end
  end

  @impl true
  def accumulate(_ctx, _items), do: :ok

  # Standard Program Initialization: the memory a program starts with
  @spec load(u32, hash32, bytes, bytes) :: u64
  def load(service_id, code_hash, code, input) do
    sizes = after_metadata(code)
    read_only = number(code, sizes, 3)
    read_write = number(code, sizes + 3, 3)
    heap = number(code, sizes + 6, 2) * @page
    stack = pages(number(code, sizes + 8, 3)) * @page
    data = sizes + 11
    program = data + read_only + read_write

    module = Host.compile(service_id, code_hash, program + 4, number(code, program, 4))
    machine = Host.machine(module, 0)

    heap_start = 2 * @zone + div(read_only + @zone - 1, @zone) * @zone
    put(machine, @zone, Bytes.slice(code, data, read_only), read_only)
    put(machine, heap_start, Bytes.slice(code, data + read_only, read_write), read_write + heap)
    put(machine, @stack_top - stack, <<>>, stack)
    put(machine, @input, input, byte_size(input))
    keep_read_only(machine, @zone, read_only)
    keep_read_only(machine, @input, byte_size(input))
    machine
  end

  @spec put(u64, u64, bytes, u64) :: bool
  def put(machine, address, data, size) do
    0 = Host.pages(machine, div(address, @page), pages(size), 2)
    0 = Host.poke(machine, address, data)
    true
  end

  @spec keep_read_only(u64, u64, u64) :: bool
  def keep_read_only(machine, address, size) do
    0 = Host.pages(machine, div(address, @page), pages(size), 3)
    true
  end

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
    if size > @zone do
      <<>>
    else
      {_status, data} = Host.peek(machine, address, size)
      data
    end
  end

  @spec pages(u64) :: u64
  def pages(size), do: div(size + @page - 1, @page)

  # The metadata a blob starts with is under 16 KiB
  @spec after_metadata(bytes) :: u64
  def after_metadata(code) do
    first = number(code, 0, 1)

    if first < 128 do
      1 + first
    else
      2 + (first - 128) * 256 + number(code, 1, 1)
    end
  end

  @spec number(bytes, u64, u64) :: u64
  def number(data, offset, size) do
    <<value::little-64>> = Bytes.pad_right(Bytes.slice(data, offset, size), 8)
    value
  end

  # General natural encoding (C.5), for a number of at most 32 bits
  @spec natural(u64) :: bytes
  def natural(x) do
    cond do
      x < 128 -> <<x::8>>
      x < 16_384 -> <<128 + div(x, 256)::8, rem(x, 256)::8>>
      x < 2_097_152 -> <<192 + div(x, 65_536)::8, rem(x, 65_536)::little-16>>
      x < 268_435_456 -> <<224 + div(x, 16_777_216)::8>> <> low_octets(x, 3)
      true -> <<240, x::little-32>>
    end
  end

  @spec low_octets(u64, u64) :: bytes
  def low_octets(x, n), do: Bytes.slice(Bytes.from_u64_le(x), 0, n)
end
