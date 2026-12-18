defmodule JamixirSDK.Compiler.Definition do
  @moduledoc false

  # Keep the original syntax for the Rust emitter, while evaluating checked
  # operations and ordered enumerations on the BEAM.
  defmacro def(head, body), do: define(:def, head, body, __CALLER__)
  defmacro defp(head, body), do: define(:defp, head, body, __CALLER__)

  defp define(kind, head, body, env) do
    {name, _, args} =
      case head do
        {:when, _, [call | _]} -> call
        call -> call
      end

    raw = body[:do]
    recursive = non_tail?(raw, name, length(args || []))

    if recursive do
      IO.warn(
        "Non-tail recursion in #{name}/#{length(args || [])} consumes the PVM stack. Consider Enum.reduce/3.",
        Macro.Env.stacktrace(env)
      )
    end

    checked =
      raw
      |> JamixirSDK.Compiler.RustCodegen.desugar_pipes()
      |> JamixirSDK.Compiler.Calls.mark(name, length(args || []))
      |> simulate(name)
      |> rewrite()

    quote do
      @jam_source {unquote(Macro.escape(raw))}
      Kernel.unquote(kind)(unquote(head), unquote(Keyword.put(body, :do, checked)))
      Module.delete_attribute(__MODULE__, :jam_source)
    end
  end

  # The BEAM keeps tail calls; every other call to a service or helper function counts a frame.
  @known ~w(Enum Map List String Integer Keyword MapSet Tuple Bitwise Base Kernel Access Atom JamixirSDK Host Bytes Crypto Storage Codec Math)a

  defp simulate(ast, name) do
    Macro.postwalk(ast, fn
      {:__jam_tail__, m, args} ->
        {name, m, args}

      {:__jam_call__, _, [call]} ->
        quote do: JamixirSDK.Runtime.frame(fn -> unquote(call) end)

      {{:., _, [{:__aliases__, _, [first | _]} = mod, _]}, _, args} = call
      when is_list(args) and first not in @known ->
        quote do: JamixirSDK.Runtime.remote(unquote(mod), fn -> unquote(call) end)

      node ->
        node
    end)
  end

  defp non_tail?({:__block__, _, exprs}, name, arity) do
    {init, [last]} = Enum.split(exprs, -1)
    contains?(init, name, arity) or non_tail?(last, name, arity)
  end

  defp non_tail?({name, _, args}, name, arity) when length(args) == arity,
    do: contains?(args, name, arity)

  defp non_tail?({op, _, [condition, blocks]}, name, arity) when op in [:if, :unless],
    do:
      contains?(condition, name, arity) or
        Enum.any?(blocks, fn {_, branch} -> non_tail?(branch, name, arity) end)

  defp non_tail?(ast, name, arity), do: contains?(ast, name, arity)

  defp contains?(ast, name, arity) do
    Enum.any?(Macro.prewalker(ast), fn
      {^name, _, args} when length(args) == arity -> true
      _ -> false
    end)
  end

  # Do not rewrite operators inside patterns, guards or segment modifiers.
  defp rewrite({op, m, [left, right]}) when op in [:=, :->, :<-],
    do: {op, m, [left, rewrite(right)]}

  defp rewrite({:"::", m, [expr, mods]}), do: {:"::", m, [rewrite(expr), mods]}
  defp rewrite({:when, _, _} = guard), do: guard

  defp rewrite({:for, m, args}) do
    {:for, m,
     Enum.map(args, fn
       {:<-, meta, [pat, expr]} -> {:<-, meta, [pat, ordered(expr)]}
       other -> rewrite(other)
     end)}
  end

  defp rewrite({{:., _, [{:__aliases__, _, [:Map]}, fun]}, _, [input]})
       when fun in [:keys, :values, :to_list] do
    quote do: JamixirSDK.Runtime.map_entries(unquote(fun), unquote(rewrite(input)))
  end

  defp rewrite({{:., _, [{:__aliases__, _, [:MapSet]}, :to_list]}, _, [input]}),
    do: ordered(input)

  defp rewrite({{:., _, [{:__aliases__, _, [:Enum]}, fun]} = call, m, [input | rest]}) do
    args = [ordered(input) | Enum.map(rest, &rewrite/1)]

    if fun == :sum do
      quote do: JamixirSDK.Runtime.sum(unquote_splicing(args))
    else
      {call, m, args}
    end
  end

  defp rewrite({{:., _, [{:__aliases__, _, [:String]}, :to_integer]}, _, [input]}) do
    quote do: JamixirSDK.Runtime.integer!(String.to_integer(unquote(rewrite(input))))
  end

  defp rewrite({:inspect, _, [value]}) do
    quote do
      Kernel.inspect(unquote(rewrite(value)),
        limit: :infinity,
        printable_limit: :infinity,
        custom_options: [sort_maps: true]
      )
    end
  end

  defp rewrite({{:., _, [{:__aliases__, _, [:Integer]}, :pow]}, m, args}),
    do: rewrite({:**, m, args})

  defp rewrite({{:., _, [{:__aliases__, _, [:Kernel]}, op]}, m, args})
       when op in [:+, :-, :*, :div, :rem, :**, :abs],
       do: rewrite({op, m, args})

  defp rewrite({op, _, [a, b]}) when op in [:<<<, :>>>, :**] do
    quote do: JamixirSDK.Runtime.operation(unquote(op), unquote(rewrite(a)), unquote(rewrite(b)))
  end

  defp rewrite({op, m, args}) when op in [:+, :-, :*, :div, :rem, :abs] and is_list(args) do
    expr = {op, m, Enum.map(args, &rewrite/1)}
    quote do: JamixirSDK.Runtime.integer!(unquote(expr))
  end

  defp rewrite({op, m, args}) when is_list(args), do: {rewrite(op), m, Enum.map(args, &rewrite/1)}
  defp rewrite({k, v}), do: {rewrite(k), rewrite(v)}
  defp rewrite(xs) when is_list(xs), do: Enum.map(xs, &rewrite/1)
  defp rewrite(x), do: x
  defp ordered(expr), do: quote(do: JamixirSDK.Runtime.ordered(unquote(rewrite(expr))))
end
