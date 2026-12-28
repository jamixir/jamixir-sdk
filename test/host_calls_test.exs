defmodule JamixirSDK.HostCallsTest do
  use ExUnit.Case
  alias JamixirSDK.{Builder, Bytes, Crypto, Host, Parity, Simulator, StandardBlob}

  defmodule Inner do
    use JamixirSDK.Service
    @impl true
    def refine(_ctx, payload) do
      program = Host.compile(payload)
      vm = Host.machine(program, 0)
      alloc = Host.pages(vm, 16, 1, 2)
      write = Host.poke(vm, 65536, "jam")
      {read, bytes} = Host.peek(vm, 65536, 3)
      result = Host.invoke(vm, 1000, :binary.copy(<<0>>, 104))
      pc = Host.expunge(0, vm)
      release = Host.expunge(1, program)

      <<alloc::little-64, write::little-64, read::little-64, bytes::binary, result::binary,
        pc::little-64, release::little-64>>
    end
  end

  defmodule Historical do
    use JamixirSDK.Service
    @impl true
    def refine(ctx, hash) do
      Host.compile(ctx.service_id, hash, 1, 5) |> Bytes.from_u64_le()
    end

    @impl true
    def accumulate(_ctx, _items) do
      {status, word} = Host.query(7, :binary.copy(<<3>>, 32), 42)
      Storage.put_raw("foreign", <<status::little-64, word::little-64>>)
      :ok
    end
  end

  defmodule Loader do
    use JamixirSDK.Service
    @impl true
    def refine(_ctx, blob) do
      {vm, registers} = Host.load_program(blob, "input", 0)
      {a, read_only} = Host.peek(vm, 0x10000, 4096)
      {b, read_write} = Host.peek(vm, 0x30000, 3 * 4096)
      {c, stack} = Host.peek(vm, 0xFEFE0000 - 2 * 4096, 2 * 4096)
      {d, input} = Host.peek(vm, 0xFEFF0000, 4096)
      e = Host.poke(vm, 0x10000, "x")
      f = Host.poke(vm, 0xFEFF0000, "x")

      <<a::little-64, b::little-64, c::little-64, d::little-64, e::little-64, f::little-64>> <>
        Codec.encode_natural(16_384) <>
        registers <>
        Crypto.blake2b_256(read_only <> read_write <> stack <> input) <>
        Host.invoke(vm, 1000, registers)
    end

    @impl true
    def accumulate(_ctx, _items), do: :ok
  end

  defmodule Parameters do
    use JamixirSDK.Service
    @impl true
    def refine(_ctx, _payload), do: Host.protocol_parameters()
    @impl true
    def accumulate(_ctx, _items) do
      Storage.put_raw("parameters", Host.protocol_parameters())
      :ok
    end
  end

  defmodule Governance do
    use JamixirSDK.Service
    @impl true
    def accumulate(_ctx, _inputs) do
      a = Host.bless(1, <<1::little-32, 1::little-32>>, 1, 1, <<1::little-32, 50::little-64>>)
      b = Host.assign(0, :binary.copy(<<1>>, 2560), 2)
      c = Host.designate(:binary.copy(<<2>>, 2016))
      {status, slots} = Host.query(:binary.copy(<<3>>, 32), 42)

      Storage.put_raw(
        "results",
        <<a::little-64, b::little-64, c::little-64, status::little-64, slots::little-64>>
      )

      :ok
    end
  end

  defp privileged do
    Simulator.new(Governance,
      privileges: %{manager: 1, assigners: [0, 0], delegator: 0, registrar: 0, always: %{}},
      solicited: %{{:binary.copy(<<3>>, 32), 42} => [12, 14, 16]}
    )
  end

  test "privileges, authorization queues, validator records and query slots" do
    assert {:ok, nil, next} = Simulator.accumulate(privileged(), [])
    assert next.privileges.assigners == [2, 1]
    assert next.privileges.always == %{1 => 50}
    assert byte_size(next.next_validators) == 2016
    assert next.queues[0] == :binary.copy(<<1>>, 2560)

    assert next.storage["results"] ==
             <<0::192, 3::little-32, 12::little-32, 14::little-32, 16::little-32>>

    assert {:ok, nil, unauthorized} = Simulator.accumulate(Simulator.new(Governance), [])
    assert unauthorized.queues == %{}
    assert unauthorized.next_validators == <<>>
    huh = 0xFFFF_FFFF_FFFF_FFF7

    assert unauthorized.storage["results"] ==
             <<huh::little-64, huh::little-64, huh::little-64, 0xFFFF_FFFF_FFFF_FFFF::little-64,
               0::64>>
  end

  test "restricted calls cannot be hidden behind local helpers" do
    for {entry, call} <- [
          {"refine", "Host.query(payload, 2)"},
          {"accumulate", "Host.compile(payload)"}
        ] do
      assert_raise JamixirSDK.CompileError, ~r/only allowed/, fn ->
        Code.compile_string("""
        defmodule WrongPhase#{String.capitalize(entry)} do
          use JamixirSDK.Service
          def #{entry}(_ctx, payload), do: helper(payload)
          defp helper(payload), do: #{call}
        end
        """)
      end
    end
  end

  @oob 0xFFFF_FFFF_FFFF_FFFD

  @tag :e2e
  @tag timeout: 300_000
  test "all eleven GP calls cross the PVM boundary" do
    opts = [work_dir: "_build/jam_host", out_dir: "_build/host_artifacts"]
    Builder.prepare_workspace([Inner, Loader, Governance, Historical, Parameters], opts)
    assert {:ok, build} = Builder.build(Inner, opts)
    # A raw single-instruction trap. The child panics, the caller continues.
    payload = <<0, 0, 1, 0, 1>>

    assert {:ok, <<0::192, "jam", 1::little-64, _::binary>>, _} =
             Simulator.refine(Simulator.new(Inner), payload)

    for code <- [payload, "invalid"] do
      {result, _} = Parity.compare!(build, Simulator.new(Inner), :refine, code)
      assert result["outcome"] == "halt"
    end

    assert {:ok, build} = Builder.build(Loader, opts)
    blob = StandardBlob.new("read only", "read write", 2, 4097, payload)
    {result, _} = Parity.compare!(build, Simulator.new(Loader), :refine, blob)

    registers =
      for r <- [0xFFFF0000, 0xFEFE0000, 0, 0, 0, 0, 0, 0xFEFF0000, 5, 0, 0, 0, 0],
          into: <<>>,
          do: <<r::little-64>>

    memory =
      for {data, pages} <- [{"read only", 1}, {"read write", 3}, {"", 2}, {"input", 1}],
          into: <<>>,
          do: Bytes.pad_right(data, pages * 4096)

    # both pokes give OOB, and the program panics
    head =
      <<0::256, @oob::little-64, @oob::little-64, 0xC0, 0, 0x40>> <>
        registers <> Crypto.blake2b_256(memory) <> <<1::little-64>>

    assert String.starts_with?(result["output"], Base.encode16(head, case: :lower))

    {result, _} = Parity.compare!(build, Simulator.new(Loader), :refine, blob <> <<0>>)
    assert result["outcome"] == "panic"

    assert {:ok, build} = Builder.build(Parameters, opts)
    Parity.compare!(build, Simulator.new(Parameters), :refine, "")
    {_, next} = Parity.compare!(build, Simulator.new(Parameters), :accumulate, [])
    assert next.storage["parameters"] == Host.protocol_parameters()

    assert {:ok, build} = Builder.build(Historical, opts)
    data = <<10, payload::binary, 13>>
    hash = JamixirSDK.Crypto.blake2b_256(data)

    sim =
      Simulator.new(Historical,
        preimages: %{hash => data},
        services: %{7 => %{}},
        foreign_solicited: %{7 => %{{:binary.copy(<<3>>, 32), 42} => [12]}}
      )

    {result, _} = Parity.compare!(build, sim, :refine, hash)
    assert result["output"] == "0000000000000000"
    {result, _} = Parity.compare!(build, sim, :refine, <<0::256>>)
    assert result["output"] == "ffffffffffffffff"
    {_, next} = Parity.compare!(build, sim, :accumulate, [])
    assert next.storage["foreign"] == <<1::little-32, 12::little-32, 0::64>>

    assert {:ok, build} = Builder.build(Governance, opts)

    for sim <- [privileged(), Simulator.new(Governance)] do
      {result, _} = Parity.compare!(build, sim, :accumulate, [])
      assert result["outcome"] == "halt"
    end
  end
end
