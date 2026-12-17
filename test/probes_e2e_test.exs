defmodule JamixirSDK.ProbesE2ETest do
  use ExUnit.Case
  alias JamixirSDK.{Builder, Parity, Probes, Simulator}
  @moduletag :e2e
  @moduletag timeout: 1_800_000
  @opts [work_dir: "_build/jam_probes", out_dir: "_build/probe_artifacts"]

  test "each supported probe agrees byte for byte or fails on both machines" do
    probes =
      for {name, _, _, _, payloads} = probe <- Probes.all(),
          name in ~w(add_overflow_compare mul_overflow_compare sub_below_zero_compare sub_below_zero_value negative_division negative_literal_abs div_by_zero rem_by_zero bitwise shift_by_64 integer_pow pow_operator integer_digits integer_to_string recursion tail_recursion_deep body_recursion_deep stack_depth mutual_recursion string_interpolation string_length_unicode string_functions string_split string_predicates string_slice sigil_and_charlist inspect_to_string string_to_integer binary_copy_big erlang_module_call base16 tuple_functions atoms_as_values binary_size_from_field binary_too_short raise pipe_kernel) do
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
          assert build.inspection.stack_bytes == 131_072
          assert result["outcome"] == if(depth <= 128, do: "halt", else: "panic")
        end
      end
    end
  end
end
