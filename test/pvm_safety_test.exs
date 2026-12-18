defmodule JamixirSDK.PVMSafetyTest do
  use ExUnit.Case
  alias JamixirSDK.{Builder, Parity, Simulator}

  test "rejects nondeterministic calls and unsupported syntax before simulation" do
    for {call, index} <-
          Enum.with_index([
            "Enum.random([1])",
            ":rand.uniform(2)",
            ":ets.all()",
            ":os.timestamp()",
            ":crypto.strong_rand_bytes(8)",
            "System.monotonic_time()",
            ":erlang.unique_integer()",
            "Enum.shuffle([1])",
            "List.zip([])",
            "throw(:stop)",
            "<<_a::4,_b::4>> = payload"
          ]) do
      e =
        assert_raise JamixirSDK.CompileError, fn ->
          Code.compile_string(
            """
            defmodule Unsafe#{index} do
              use JamixirSDK.Service
              def refine(_ctx, payload) do
                #{call}
                payload
              end
            end
            """,
            "unsafe.ex"
          )
        end

      assert e.file == "unsafe.ex"
      assert e.line == 4
      assert is_binary(e.hint)
    end
  end

  test "imported Erlang calls use the same allowlist and diagnostic as qualified calls" do
    error =
      assert_raise JamixirSDK.CompileError, fn ->
        Code.compile_string(
          """
          defmodule ImportedRandom do
            use JamixirSDK.Service
            import :rand, only: [uniform: 1]
            def refine(_, payload) do
              uniform(3)
              payload
            end
          end
          """,
          "unsafe.ex"
        )
      end

    assert error.file == "unsafe.ex"
    assert error.line == 5
    assert error.message =~ ":rand.uniform/1"
    assert error.hint =~ "Host.entropy"
  end

  defmodule LargeMap do
    use JamixirSDK.Service
    @impl true
    def refine(_ctx, _payload) do
      entries = for k <- 1..64, into: %{}, do: {k, k + 1}
      first = entries |> Map.keys() |> List.first()
      last = entries |> Map.values() |> List.last()
      sum = Enum.reduce(entries, 0, fn {key, _}, acc -> rem(acc * 17 + key, 1_000_003) end)
      <<first::little-64, last::little-64, sum::little-64>>
    end
  end

  test "map iteration stays sorted above the BEAM small-map threshold" do
    expected = Enum.reduce(1..64, 0, fn key, acc -> rem(acc * 17 + key, 1_000_003) end)
    assert LargeMap.refine(nil, "") == <<1::little-64, 65::little-64, expected::little-64>>
  end

  defmodule BinaryFields do
    use JamixirSDK.Service
    @impl true
    def refine(_ctx, payload) do
      case payload do
        <<n, x::size(n), len, data::binary-size(len), tag>> ->
          <<x::64, data::binary, tag>>

        _ ->
          "short"
      end
    end
  end

  defmodule Exit do
    use JamixirSDK.Service
    @impl true
    def refine(_ctx, payload) do
      if payload == "stop", do: exit(:stop)
      payload
    end
  end

  @tag :e2e
  @tag timeout: 300_000
  test "binary case, dynamic widths, trailing fields and exits on a real PVM" do
    for {mod, inputs} <- [
          {BinaryFields, [<<16, 1, 2, 2, 4, 5, 6>>, <<8, 1, 3, 2>>, <<0, 0, 9>>, <<255>>]},
          {LargeMap, [""]},
          {Exit, ["stop", "go"]}
        ] do
      assert {:ok, build} = Builder.build(mod, out_dir: "_build/safety")
      for payload <- inputs, do: Parity.compare!(build, Simulator.new(mod), :refine, payload)
    end
  end
end
