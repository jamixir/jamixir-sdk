defmodule JamixirSDK.Probes do
  @moduledoc false
  @path Path.expand("../fixtures/probes.exs", __DIR__)
  @external_resource @path
  @probes Code.eval_file(@path) |> elem(0)
  def all, do: @probes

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
