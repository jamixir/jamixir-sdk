defmodule JamixirSDK.Compiler.Calls do
  @moduledoc false

  # Both runtimes count the pending calls to service and helper functions against the
  # same limit. A self call in tail position reuses its frame on both: the BEAM makes a
  # tail call and the generated Rust loops, so it does not count.

  @not_user [:encode, :decode, :__block__, :__aliases__, :__jam_tail__, :__jam_call__]

  @doc "Marks self calls in tail position as `__jam_tail__` and wraps the other user calls in `__jam_call__`."
  def mark(body, name, arity) do
    body |> tail(name, arity) |> count()
  end

  defp tail({:__block__, m, exprs}, name, arity) when exprs != [] do
    {init, [last]} = Enum.split(exprs, -1)
    {:__block__, m, init ++ [tail(last, name, arity)]}
  end

  defp tail({op, m, [condition, blocks]}, name, arity)
       when op in [:if, :unless] and is_list(blocks),
       do: {op, m, [condition, Enum.map(blocks, fn {k, v} -> {k, tail(v, name, arity)} end)]}

  defp tail({:case, m, [expr, [do: clauses]]}, name, arity),
    do: {:case, m, [expr, [do: arms(clauses, name, arity)]]}

  defp tail({:cond, m, [[do: clauses]]}, name, arity),
    do: {:cond, m, [[do: arms(clauses, name, arity)]]}

  defp tail({:with, m, args}, name, arity) do
    {steps, [opts]} = Enum.split(args, -1)

    opts =
      Enum.map(opts, fn
        {:do, body} -> {:do, tail(body, name, arity)}
        {:else, clauses} -> {:else, arms(clauses, name, arity)}
      end)

    {:with, m, steps ++ [opts]}
  end

  defp tail({name, m, args}, name, arity) when is_list(args) and length(args) == arity,
    do: {:__jam_tail__, m, args}

  defp tail(ast, _name, _arity), do: ast

  defp arms(clauses, name, arity),
    do:
      Enum.map(clauses, fn {:->, m, [pats, body]} -> {:->, m, [pats, tail(body, name, arity)]} end)

  # Patterns and guards hold no calls to count.
  defp count({:->, m, [pats, body]}), do: {:->, m, [pats, count(body)]}
  defp count({op, m, [pat, expr]}) when op in [:=, :<-], do: {op, m, [pat, count(expr)]}
  defp count({:when, _, _} = guard), do: guard
  defp count({:__jam_tail__, m, args}), do: {:__jam_tail__, m, Enum.map(args, &count/1)}

  defp count({:., m, args}), do: {:., m, Enum.map(args, &count/1)}

  defp count({name, m, args}) when is_atom(name) and is_list(args) do
    counted = {name, m, Enum.map(args, &count/1)}
    if user?(name, length(args)), do: {:__jam_call__, m, [counted]}, else: counted
  end

  defp count({callee, m, args}) when is_list(args),
    do: {count(callee), m, Enum.map(args, &count/1)}

  defp count({a, b}), do: {count(a), count(b)}
  defp count(list) when is_list(list), do: Enum.map(list, &count/1)
  defp count(other), do: other

  @doc "True for a local call that is neither a special form nor a Kernel or SDK function."
  def user?(name, arity) do
    name not in @not_user and not String.starts_with?(Atom.to_string(name), "__jam") and
      not Macro.special_form?(name, arity) and not Macro.operator?(name, arity) and
      not kernel?(name, arity)
  end

  defp kernel?(name, arity) do
    {name, arity} in Kernel.__info__(:functions) or {name, arity} in Kernel.__info__(:macros) or
      {name, arity} in Kernel.SpecialForms.__info__(:macros) or
      {name, arity} in Bitwise.__info__(:functions) or
      name in [:sigil_c, :sigil_s, :sigil_w, :schema, :enum, :storage]
  end
end
