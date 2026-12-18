defmodule JamixirSDK.ProbesE2ETest do
  use ExUnit.Case
  alias JamixirSDK.{Builder, Parity, Probes, Simulator}
  @moduletag :e2e
  @moduletag timeout: 1_800_000
  @opts [work_dir: "_build/jam_probes", out_dir: "_build/probe_artifacts"]

  test "each supported probe agrees byte for byte or fails on both machines" do
    for {name, _, _, _, _} = probe <- Probes.all(), Map.has_key?(Probes.refusals(), name) do
      assert_raise JamixirSDK.CompileError, fn -> Probes.compile!(probe) end
    end

    probes =
      for {name, _, _, _, payloads} = probe <- Probes.all(),
          not Map.has_key?(Probes.refusals(), name) do
        {name, Probes.compile!(probe), payloads}
      end

    Builder.prepare_workspace(Enum.map(probes, &elem(&1, 1)), @opts)

    for {name, mod, payloads} <- probes do
      assert {:ok, build} = Builder.build(mod, @opts)

      for hex <- payloads do
        payload = Base.decode16!(hex, case: :mixed)
        {result, _} = Parity.compare!(build, Simulator.new(mod), :refine, payload)

        if name == "stack_depth" do
          <<depth::little-64>> = payload
          # 4 MiB of stack allow 1024 pending calls: refine's call and 1023 nested ones
          assert build.inspection.stack_bytes == 4_194_304
          assert result["outcome"] == if(depth <= 1023, do: "halt", else: "panic")
        end
      end
    end
  end
end
