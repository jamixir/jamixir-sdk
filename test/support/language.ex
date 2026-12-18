defmodule JamixirSDK.Language do
  @moduledoc false
  # Generates docs/LANGUAGE.md from the compiler's allowlist, Elixir's own module
  # information and the probes. `mix test` checks that the page is current.

  alias JamixirSDK.Compiler.Support
  alias JamixirSDK.Probes

  @modules [Kernel, Enum, List, Map, Keyword, MapSet, Tuple, String, Integer, Atom, Bitwise, Base]

  # Functions that cannot exist in a JAM service, and why
  @never %{
    Kernel => %{
      ~w(spawn spawn_link spawn_monitor send self node make_ref)a =>
        "no processes: an invocation is one call that runs to the end",
      ~w(apply apply_function function_exported? macro_exported?)a =>
        "the compiler must see every call; a module or function chosen at run time cannot be compiled",
      ~w(throw)a => "the PVM has no unwinding: nothing could catch it",
      ~w(binding dbg)a => "debugging helpers of the BEAM",
      ~w(is_pid is_port is_reference is_function)a => "the PVM has no such values",
      ~w(is_float is_number ceil floor round trunc /)a => "no floats (see Limits)",
      ~w(sigil_r sigil_D sigil_T sigil_N sigil_U)a =>
        "regular expressions and dates are not implemented",
      ~w(struct struct! is_struct is_exception defexception defprotocol defimpl defstruct)a =>
        "structs are `schema` declarations; protocols are not implemented"
    },
    Enum => %{
      ~w(random shuffle take_random)a =>
        "validators would get different results; use Host.entropy/0"
    },
    String => %{
      ~w(to_float to_atom to_existing_atom to_charlist)a =>
        "no floats, no atoms made at run time, no charlists",
      ~w(jaro_distance bag_distance)a => "they return floats"
    },
    Integer => %{~w(to_charlist)a => "charlists are lists of integers; build them with a list"}
  }

  # Kernel macros that are language constructs: the probes use them throughout
  @kernel_forms ~w(! && || and or not |> .. ..// @ if unless def defp defmodule use sigil_s sigil_c === !==)a

  # Elixir constructs: what works, the probes that show it, and what to do otherwise
  @constructs [
    {"Pattern matching with `=`: integers, atoms, binaries, tuples, lists, `[head | tail]`",
     "Works", "", ~w(tuple_return_pattern list_head_tail_match binary_rest_match)},
    {"Function heads with several clauses, literals and guards", "Works",
     "Guards: comparisons, `and`/`or`, `in` with a list or range, `rem/2`, `byte_size/1`, `is_integer/1` and other type tests",
     ~w(literal_clauses guards_ranges guard_in_list guard_is_types guard_rem guard_in_range)},
    {"Map patterns: `%{key: value}` in function heads and `case`", "Works",
     "Values in the pattern must be literals or variables",
     ~w(map_pattern_head map_pattern_guard case_map_pattern)},
    {"`case`, `cond`, `if`, `unless`, `with` and `else`", "Works", "",
     ~w(case_guard with_else_multi unless_else cond_no_match)},
    {"The pin operator `^`", "Works", "", ~w(pin_operator)},
    {"Default arguments `\\\\`", "Works", "", ~w(default_argument)},
    {"Recursion that calls itself last (tail calls)", "Works",
     "Runs as a loop: no limit on depth",
     ~w(tail_loop recursion_tail_case recursion_tail_cons recursion_tail_if_with)},
    {"Other recursion, including two functions that call each other", "Works",
     "At most one pending call per 4 KiB of stack: 1023 levels with the default 4 MiB (see Limits)",
     ~w(recursion_non_tail recursion_mutual recursion_build_list stack_depth)},
    {"Anonymous functions, closures, `&` captures, functions in variables and arguments", "Works",
     "",
     ~w(anonymous_function closure_returned closure_two_vars higher_order_capture recursion_fn_var_reduce fn_returning_fn)},
    {"Pipes `|>` and `then/2`", "Works", "", ~w(pipe_kernel recursion_then)},
    {"Lists: literals, `[x | rest]` to build, `++`, `--`", "Works",
     "Adding to the front copies the list: see Limits",
     ~w(build_list recursion_cons_many list_concat list_subtract)},
    {"Maps: literals, `m.key`, `m[key]`, `%{m | key: value}`, iteration", "Works",
     "Iteration is in sorted key order",
     ~w(map_literal_get map_put_access map_update_syntax map_iteration_order_binary)},
    {"Tuples and atoms", "Works", "",
     ~w(tuple_functions atoms_as_values atom_order atom_in_tuple)},
    {"Strings: interpolation, `<>`, comparison, `~s` and `~c` sigils", "Works",
     "Interpolation takes integers, binaries and atoms",
     ~w(string_interpolation atom_interpolation string_compare sigil_and_charlist)},
    {"Binaries: construction and patterns with sizes, `binary-size(n)`, endianness, `signed`",
     "Works", "",
     ~w(binary_size_from_field size_16 binary_size_var_in_case signed_fields build_big_endian)},
    {"Binary segments that are not whole bytes (`::4`)", "Not yet",
     "Match whole bytes and use `&&&` and `>>>`", ~w(bit_fields)},
    {"`for` comprehensions: filters, several generators, `into:`, `reduce:`, binary generators",
     "Works", "",
     ~w(for_filter for_two_generators for_into_map for_reduce for_over_binary map_comprehension_filter)},
    {"Module attributes `@name`", "Works", "", ~w(module_attribute_list module_attribute_map)},
    {"Code in other modules with `use JamixirSDK.Helpers`", "Works",
     "Helpers can call each other",
     ~w(other_module_call import_other_module helper_chain_ordered)},
    {"`raise/1,2` and `exit/1`", "Works", "The invocation ends with a panic",
     ~w(raise raise_message)},
    {"`try`, `rescue`, `catch`, `throw`", "Never",
     "The PVM has no unwinding. Return `{:ok, value}` or `{:error, reason}`",
     ~w(try_rescue throw_catch)},
    {"`defstruct` and project structs", "Never", "Declare a `schema`: it has a JAM wire layout",
     ~w(defstruct)},
    {"`Stream`", "Not yet", "Use `Enum` over a bounded range", ~w(stream)},
    {"Integers beyond 64 bits", "Not yet", "Values from −2⁶³ to 2⁶⁴−1 (see Limits)",
     ~w(integer_beyond_u64)},
    {"Floats", "Not yet", "The PVM has no floating point; use scaled integers", []},
    {"Processes, `send`, `receive`, `GenServer`, `Task`, `Agent`, `:ets`", "Never",
     "An invocation is one call with no scheduler; state lives in `Storage`", []},
    {"`IO`, `File`, `System`, clocks, random numbers", "Never",
     "Every validator must compute the same result; use `Host.log/2`, preimages, `ctx.slot`, `Host.entropy/0`",
     ~w(enum_random erlang_rand)},
    {"Protocols, `defimpl`, behaviours of your own, macros of your own", "Not yet", "", []},
    {"Regular expressions, dates and times, `Float`, `Range` functions, `Access` beyond `get`",
     "Not yet", "", []}
  ]

  def page do
    probes = MapSet.new(Probes.all(), &elem(&1, 0))

    for {_, _, _, names} <- @constructs, name <- names do
      unless MapSet.member?(probes, name), do: raise("unknown probe #{name}")
    end

    """
    # Elixir language support

    A service is written in a subset of Elixir. `mix test` runs your Elixir code on the BEAM;
    `mix jam.build` translates the same code to Rust and builds the `.jam` that the chain runs.
    Code that the translation does not support fails at `mix compile`, with the line and
    what to use instead. `mix test.e2e` runs every probe of this page on both and checks
    that they give the same result, or fail on both.

    This page is generated from the compiler and the probes, with Elixir #{System.version()}: it
    lists every public function of the standard modules of that version. Regenerate it with
    `MIX_ENV=test mix run -e 'File.write!("docs/LANGUAGE.md", JamixirSDK.Language.page())'`.

    ## Limits

    - **Integers** are 64-bit: from −2⁶³ to 2⁶⁴−1. A result outside that range raises
      `ArithmeticError` on the BEAM and ends the invocation on the PVM, as do a division by zero
      and a shift outside 0–63. Larger integers are possible in software but not implemented.
    - **Recursion**: a function that calls itself as its last step runs as a loop, with no limit.
      Other calls that are still pending count against the stack: one per 4 KiB. The default stack,
      4 MiB, allows 1023 nested calls; `use JamixirSDK.Service, stack: 16_773_120` allows 4094.
      A larger stack costs no gas. Both runtimes stop at the same depth.
    - **Lists** are arrays in the PVM. Adding to the front, `[x | list]`, copies the list, so
      building a long list that way costs gas in proportion to the square of its length
      (about 66 gas per element already in the list). `Enum.map/2`, `for` and `list ++ [x]`
      at the end of a loop are linear.
    - **Maps and sets** iterate in sorted key order on both runtimes. `inspect/1` prints all
      the elements, with maps sorted.
    - **Strings** are UTF-8 binaries. `String.length/1`, `slice/3`, `reverse/1` and padding count
      graphemes; `trim` and `split/1` use Elixir's whitespace. Letter case follows Rust's Unicode tables.
    - **Floats** do not exist in the PVM. Use integers scaled by a power of ten.

    ## Constructs

    | Construct | Status | Notes | Probes |
    |---|---|---|---|
    #{Enum.map_join(@constructs, "\n", fn {what, status, note, names} -> "| #{what} | #{status} | #{note} | #{Enum.map_join(names, " ", &"`#{&1}`")} |" end)}

    ## Standard library

    **Works** is in the compiler's allowlist and a probe uses it. **Never** cannot work in a JAM
    service, for the reason given. **Not yet** could work but is not implemented. Functions of the
    SDK (`Storage`, `Host`, `Crypto`, `Bytes`, `Math`, `Codec`) are in [HOST_CALLS.md](HOST_CALLS.md).

    #{Enum.map_join(@modules, "\n", &module_section/1)}
    ## Probe results

    | Probe | Status | Coverage or alternative |
    |---|---|---|
    #{probe_rows()}
    """
  end

  @doc "Supported functions that no probe calls"
  def untested do
    sources =
      Enum.map_join(Probes.all(), "\n", fn {_, pre, inside, body, _} -> pre <> inside <> body end)

    for mod <- @modules,
        name <- Map.get(Support.stdlib(), mod, []),
        name in public(mod),
        not used?(sources, mod, name),
        do: {mod, name}
  end

  defp used?(sources, Kernel, name) do
    text = Atom.to_string(name)

    if Regex.match?(~r/^[a-z_]/, text),
      do: Regex.match?(~r/(?<![\w.])#{Regex.escape(text)}[(\s]/, sources),
      else: String.contains?(sources, " #{text} ")
  end

  defp used?(sources, mod, name),
    do:
      String.contains?(sources, "#{inspect(mod)}.#{name}") or
        (mod == Bitwise and used?(sources, Kernel, name))

  defp module_section(mod) do
    forms = if mod == Kernel, do: @kernel_forms, else: []
    supported = MapSet.new(Map.get(Support.stdlib(), mod, []) ++ forms)
    never = Map.get(@never, mod, %{})
    {works, rest} = Enum.split_with(public(mod), &MapSet.member?(supported, &1))

    {nevers, not_yet} =
      Enum.split_with(rest, fn name -> Enum.any?(never, fn {names, _} -> name in names end) end)

    reasons =
      never
      |> Enum.map(fn {names, why} -> {Enum.filter(names, &(&1 in nevers)), why} end)
      |> Enum.reject(fn {names, _} -> names == [] end)

    """
    ### #{inspect(mod)}

    - **Works:** #{list(works)}
    #{Enum.map_join(reasons, "\n", fn {names, why} -> "- **Never:** #{list(names)}: #{why}" end)}
    - **Not yet:** #{list(not_yet)}
    """
    |> String.replace("\n\n-", "\n-")
  end

  defp list([]), do: "none"
  defp list(names), do: Enum.map_join(names, ", ", &"`#{&1}`")

  defp public(mod) do
    macros = if mod in [Kernel, Bitwise, Integer], do: mod.__info__(:macros), else: []

    (mod.__info__(:functions) ++ macros)
    |> Enum.reject(&deprecated?(mod, &1))
    |> Enum.map(&elem(&1, 0))
    |> Enum.reject(&String.starts_with?(Atom.to_string(&1), "_"))
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp deprecated?(mod, {name, arity}) do
    case Code.fetch_docs(mod) do
      {:docs_v1, _, _, _, _, _, docs} ->
        Enum.any?(docs, fn
          {{_, ^name, ^arity}, _, _, _, %{deprecated: _}} -> true
          _ -> false
        end)

      _ ->
        false
    end
  end

  defp probe_rows do
    Enum.map_join(Probes.all(), "\n", fn {name, _, _, _, payloads} ->
      {status, note} = Map.get(Probes.refusals(), name, {"Works", "#{length(payloads)} input(s)"})

      note =
        Regex.replace(
          ~r/#([0-9]+)/,
          note,
          "[#\\1](https://github.com/jamixir/jamixir-sdk/issues/\\1)"
        )

      "| `#{name}` | #{status} | #{note} |"
    end)
  end
end
