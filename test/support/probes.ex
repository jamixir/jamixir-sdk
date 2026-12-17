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
    "bit_fields" => {"Not yet", "Match bytes and mask individual bits (#4)."},
    "enum_random" => {"Never", "Use deterministic host entropy for selection (#8)."},
    "erlang_rand" => {"Never", "BEAM process randomness cannot be reproduced by validators (#8)."}
  }

  def refusals, do: @refusals

  def language do
    rows =
      Enum.map_join(@probes, "\n", fn {name, _, _, _, payloads} ->
        {status, note} = Map.get(@refusals, name, {"Works", "#{length(payloads)} input(s)"})

        note =
          Regex.replace(
            ~r/#([0-9]+)/,
            note,
            "[#\\1](https://github.com/jamixir/jamixir-sdk/issues/\\1)"
          )

        "| `#{name}` | #{status} | #{note} |"
      end)

    """
    # Elixir language support

    Generated from the [service probes](https://github.com/jamixir/jamixir-sdk/blob/main/test/fixtures/probes.exs).
    Each row covers the specific expressions, types and inputs in that fixture.
    **Works** means `mix test.e2e` compares the simulator and JIP-9 PVM for every input,
    including matching failures. **Not yet** identifies an unimplemented feature.
    **Never** covers behavior incompatible with the execution model. Both kinds of
    refusal must produce a source location and guidance during Elixir compilation.
    The two cross-module probes opt in with `use JamixirSDK.Helpers`.

    ## Execution limits

    - A PVM invocation runs to completion with no BEAM scheduler or persistent process memory.
      Processes, messages, `GenServer`, `Task`, `Agent`, `:ets` and `Registry` are unavailable.
      Use `Storage` for state and `Host.transfer/4` to reach other services.
    - Validators must agree given the same input. Avoid `IO`, `File`, `System`, wall clocks and
      local random numbers. Use `Host.log/2`, preimages, the accumulation slot (`ctx.slot`)
      and protocol entropy (`Host.entropy/0`) where available.
    - A panic terminates execution. Replace `try`, `rescue` and `catch` with explicit
      `{:ok, value}` and `{:error, reason}` branches for recoverable failures.
    - Checked arithmetic accepts −2⁶³ through 2⁶⁴−1. Overflow traps. Arbitrary precision
      is possible in software but expensive. The PVM has no floating-point instructions.
      The SDK currently omits software floats for cost reasons. Use scaled integers.
    - Direct non-tail recursion has a conservative limit of one nested call per KiB of
      configured stack (128 KiB by default). Large frames and mutual recursion can run
      out sooner. Prefer bounded reductions. See [#5](https://github.com/jamixir/jamixir-sdk/issues/5).
    - Maps and sets iterate in sorted order. The probes cover homogeneous collections.
      Check each needed operation and argument form against the fixtures.

    ## Probe results

    | Construct | Status | Coverage or alternative |
    |---|---|---|
    #{rows}

    Regenerate with `MIX_ENV=test mix run -e 'File.write!("docs/LANGUAGE.md", JamixirSDK.Probes.language())'`.
    Run `mix test` to verify the generated page and diagnostics, then `mix test.e2e` to check the results.
    """
  end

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
