defmodule JamixirSDK.Probes do
  @moduledoc false
  @path Path.expand("../fixtures/probes.exs", __DIR__)
  @external_resource @path
  @probes Code.eval_file(@path) |> elem(0)
  def all, do: @probes

  @refusals %{
    "integer_beyond_u64" => {"Not yet", "Use checked 64-bit values (#2)."},
    "try_rescue" => {"Never", "A trap ends the call. Return a result tuple."},
    "throw_catch" => {"Never", "The PVM has no exception unwinding."},
    "stream" => {"Not yet", "Use a bounded range and eager Enum operations (#10)."},
    "defstruct" => {"Not yet", "Use a declared schema (#7)."},
    "mixed_list" => {"Never", "A list holds one type in the PVM. Use a tuple."},
    "mixed_map" =>
      {"Never", "A map holds one value type in the PVM. Declare a schema for records."},
    "bit_fields" => {"Not yet", "Match bytes and mask individual bits (#4)."},
    "enum_random" => {"Never", "Use deterministic host entropy for selection (#8)."},
    "erlang_rand" => {"Never", "BEAM process randomness cannot be reproduced by validators (#8)."}
  }

  def refusals, do: @refusals

  def compile!({name, pre, inside, body, _}) do
    mod = Module.concat([JamixirSDK.Probes, "Probe" <> Macro.camelize(name)])

    source = """
    #{pre}
    defmodule #{inspect(mod)} do
      use JamixirSDK.Service
      #{inside}
      @impl true
      def refine(_ctx, payload) do
        #{body}
      end
    end
    """

    Code.compile_string(source, name <> ".ex")
    mod
  end
end
