defmodule JamixirSDK.Helpers do
  @moduledoc """
  Share deterministic functions between services. Add `use JamixirSDK.Helpers`
  to the helper module, then call or import its public functions normally.
  The compiler embeds the helper definitions into each consuming crate.
  """
  defmacro __using__(_opts) do
    quote do
      import Kernel, except: [def: 2, defp: 2]
      import JamixirSDK.Compiler.Definition, only: [def: 2, defp: 2]
      alias JamixirSDK.{Bytes, Crypto, Math}
      @jam_opts []
      Module.register_attribute(__MODULE__, :jam_clauses, accumulate: true)
      @on_definition {JamixirSDK.Service, :__on_definition__}
      @before_compile JamixirSDK.Helpers
    end
  end

  defmacro __before_compile__(env) do
    functions =
      Module.get_attribute(env.module, :jam_clauses)
      |> Enum.reverse()
      |> JamixirSDK.Service.group_clauses(Module.get_attribute(env.module, :spec) || [])
      |> namespace(env.module)

    functions = functions ++ linked(env.module)

    quote do
      @doc false
      def __jam_helpers__, do: unquote(Macro.escape(functions))
    end
  end

  defp namespace(functions, mod) do
    names = Map.new(functions, fn f -> {{f.name, f.arity}, qualified(mod, f.name)} end)

    for f <- functions do
      clauses =
        for c <- f.clauses do
          body =
            Macro.prewalk(c.body, fn
              {name, m, args} when is_atom(name) and is_list(args) ->
                {Map.get(names, {name, length(args)}, name), m, args}

              node ->
                node
            end)

          %{c | body: body}
        end

      %{f | name: qualified(mod, f.name), clauses: clauses}
    end
  end

  defp qualified(mod, name), do: :"__helper_#{Base.encode16(Atom.to_string(mod))}_#{name}"

  @doc false
  def resolve(ast, env) do
    ast
    |> JamixirSDK.Compiler.RustCodegen.desugar_pipes()
    |> Macro.prewalk(fn
      {:&, m, [{:/, _, [{name, _, _}, n]}]} when is_atom(name) and is_integer(n) ->
        params = for i <- 1..n//1, do: {:"__capture#{i}", m, nil}
        {:fn, m, [{:->, m, [params, {name, m, params}]}]}

      {:&, m, [{:/, _, [{{:., _, [_, _]} = callee, _, _}, n]}]} when is_integer(n) ->
        params = for i <- 1..n//1, do: {:"__capture#{i}", m, nil}
        {:fn, m, [{:->, m, [params, {callee, m, params}]}]}

      {:&, m, [expr]} when not is_integer(expr) ->
        {body, count} =
          Macro.prewalk(expr, 0, fn
            {:&, _, [i]}, count when is_integer(i) -> {{:"__capture#{i}", m, nil}, max(i, count)}
            node, count -> {node, count}
          end)

        params = for i <- 1..count//1, do: {:"__capture#{i}", m, nil}
        {:fn, m, [{:->, m, [params, body]}]}

      {{:., dot, [{:__aliases__, _, _} = alias_ast, fun]}, m, args} ->
        mod = Macro.expand(alias_ast, env)
        remote(mod, fun, args, m, dot, env)

      {fun, m, args} = node when is_atom(fun) and is_list(args) ->
        case Macro.Env.lookup_import(env, {fun, length(args)}) do
          [{_, mod}] when mod not in [Kernel, Bitwise] -> remote(mod, fun, args, m, m, env)
          _ -> node
        end

      node ->
        node
    end)
  end

  defp remote(mod, fun, args, m, dot, env) do
    if mod != env.module and match?({:module, _}, Code.ensure_compiled(mod)) and
         function_exported?(mod, :__jam_helpers__, 0) do
      unless function_exported?(mod, fun, length(args)),
        do:
          raise(JamixirSDK.CompileError,
            file: env.file,
            line: m[:line],
            message: "Helper #{inspect(mod)}.#{fun}/#{length(args)} is private or unavailable.",
            hint: "Export the function with def."
          )

      Module.put_attribute(
        env.module,
        :jam_helpers,
        Enum.uniq([mod | Module.get_attribute(env.module, :jam_helpers, [])])
      )

      {qualified(mod, fun), m, args}
    else
      target =
        case Atom.to_string(mod) do
          "Elixir." <> _ ->
            parts = mod |> Module.split() |> Enum.map(&String.to_atom/1)
            {:__aliases__, m, parts}

          _ ->
            mod
        end

      {{:., dot, [target, fun]}, m, args}
    end
  end

  @doc false
  def linked(mod) do
    Module.get_attribute(mod, :jam_helpers, [])
    |> Enum.sort()
    |> Enum.flat_map(& &1.__jam_helpers__())
  end
end
