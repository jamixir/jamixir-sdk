defmodule JamixirSDK.Compiler.Validator do
  @moduledoc """
  Compile-time AST validator for JamixirSDK services and authorizers.

  Ensures user code adheres to deterministic JAM PVM constraints (GP v0.8.1) and
  catches phase violations (e.g., calling `Storage.put` inside `refine`) with
  clear Elixir compile errors before Rust code generation ever runs.
  """

  alias JamixirSDK.CompileError, as: JamCompileError
  alias JamixirSDK.Compiler.IR.{ClauseSpec, FunctionSpec, ModuleIR, StorageSpec}

  @forbidden_kernel_calls %{
    spawn: "Process spawning is not supported in JAM PVM (single-threaded deterministic VM).",
    spawn_link: "Process spawning is not supported in JAM PVM.",
    spawn_monitor: "Process spawning is not supported in JAM PVM.",
    send:
      "BEAM message passing is not supported in JAM PVM. Use `Host.transfer/4` for cross-service messaging.",
    apply: "Dynamic `apply/3` is not supported in compiled JAM PVM binaries.",
    make_ref: "Non-deterministic references (`make_ref/0`) are not supported in JAM PVM.",
    self:
      "BEAM process identifiers (`self/0`) do not exist in JAM PVM. Use `ctx.service_id` instead.",
    node: "Distributed Erlang (`node/0`) is not available in JAM PVM."
  }

  @forbidden_modules %{
    IO => "Use `Host.log(:info, ...)` instead of `IO`.",
    File =>
      "Filesystem access is not available in JAM PVM. Use `Storage` or preimages (`Host.lookup/1`).",
    System => "OS/system access is not available in JAM PVM.",
    Process => "BEAM process dictionary / processes are not available in JAM PVM.",
    Agent => "OTP `Agent` is not available in JAM PVM. Use `Storage` for persistent state.",
    GenServer => "OTP `GenServer` is not available in JAM PVM.",
    Task => "OTP `Task` is not available in JAM PVM.",
    Registry => "OTP `Registry` is not available in JAM PVM.",
    :ets => "ETS tables are not available in JAM PVM. Use `Storage`.",
    DateTime => "Wall-clock time is non-deterministic in JAM PVM. Use `ctx.slot` instead.",
    NaiveDateTime => "Wall-clock time is non-deterministic in JAM PVM. Use `ctx.slot` instead."
  }

  @accumulate_only_host_calls MapSet.new([
                                :query,
                                :bless,
                                :assign,
                                :designate,
                                :my_info,
                                :service_info,
                                :transfer,
                                :yield_hash,
                                :checkpoint,
                                :lookup,
                                :foreign_lookup,
                                :solicit,
                                :forget,
                                :provide,
                                :create_service,
                                :upgrade,
                                :zombify,
                                :eject,
                                :set_supervisor
                              ])

  @refine_only_host_calls MapSet.new([
                            :load_program,
                            :compile,
                            :machine,
                            :peek,
                            :poke,
                            :pages,
                            :invoke,
                            :expunge,
                            :auth_trace,
                            :export,
                            :extrinsic,
                            :import_segment,
                            :historical_lookup,
                            :foreign_historical_lookup
                          ])

  @authorize_only_host_calls MapSet.new([:auth_token, :auth_config])

  @doc """
  Validates a `ModuleIR`. Raises `JamixirSDK.CompileError` on any violation.
  """
  @spec validate!(ModuleIR.t()) :: :ok
  def validate!(%ModuleIR{} = ir) do
    validate_storage_declarations!(ir)

    functions = Map.new(ir.functions, &{{&1.name, &1.arity}, &1})

    Enum.reduce(ir.functions, MapSet.new(), fn func, seen ->
      validate_function(func, function_phase(ir.kind, func.name), ir, functions, seen)
    end)

    :ok
  end

  # A helper reachable in multiple phases must obey the rules of each one.
  defp validate_function(%FunctionSpec{} = func, phase, ir, functions, seen) do
    key = {func.name, func.arity, phase}

    if MapSet.member?(seen, key) do
      seen
    else
      Enum.reduce(func.clauses, MapSet.put(seen, key), fn %ClauseSpec{} = clause, acc ->
        ast = clause.args ++ clause.guards ++ [clause.body]
        validate_ast!(ast, ir, phase, func.file, clause.line)

        ast
        |> JamixirSDK.Compiler.RustCodegen.desugar_pipes()
        |> Macro.prewalker()
        |> Enum.reduce(acc, fn node, checked ->
          call =
            case node do
              {:&, _, [{:/, _, [{name, _, _}, arity]}]} -> {name, arity}
              {name, _, args} when is_atom(name) and is_list(args) -> {name, length(args)}
              _ -> nil
            end

          case functions[call] do
            nil -> checked
            helper -> validate_function(helper, phase, ir, functions, checked)
          end
        end)
      end)
    end
  end

  defp validate_storage_declarations!(%ModuleIR{
         storage: storage,
         schemas: schemas,
         enums: enums,
         file: file
       }) do
    Enum.each(storage, fn {_name, %StorageSpec{} = spec} ->
      if spec.kind == :table do
        validate_known_type!(
          spec.key_type,
          schemas,
          enums,
          file,
          "storage table #{inspect(spec.name)} key"
        )
      end

      validate_known_type!(
        spec.value_type,
        schemas,
        enums,
        file,
        "storage #{inspect(spec.name)} value"
      )
    end)
  end

  defp validate_known_type!(type, schemas, enums, file, context) do
    case type do
      t
      when t in [
             :u8,
             :u16,
             :u32,
             :u64,
             :i64,
             :usize,
             :bool,
             :bytes,
             :hash32,
             :sig64,
             :memo,
             :unit
           ] ->
        :ok

      {:fixed_bytes, n} when is_integer(n) and n > 0 ->
        :ok

      {:option, inner} ->
        validate_known_type!(inner, schemas, enums, file, context)

      {:list, inner} ->
        validate_known_type!(inner, schemas, enums, file, context)

      {:tuple, list} when is_list(list) ->
        Enum.each(list, &validate_known_type!(&1, schemas, enums, file, context))

      {:result, ok_t, err_t} ->
        validate_known_type!(ok_t, schemas, enums, file, context)
        validate_known_type!(err_t, schemas, enums, file, context)

      name when is_atom(name) ->
        unless Map.has_key?(schemas, name) or Map.has_key?(enums, name) do
          raise JamCompileError,
            file: file,
            message: "Unknown type #{inspect(name)} referenced in #{context}.",
            hint:
              "Declare it with `schema #{inspect(name)} do ... end` or `enum #{inspect(name)} do ... end`."
        end

      other ->
        raise JamCompileError,
          file: file,
          message: "Unsupported type #{inspect(other)} in #{context}."
    end
  end

  defp function_phase(:service, :refine), do: :refine
  defp function_phase(:service, :accumulate), do: :accumulate
  defp function_phase(:service, :handle_work_item), do: :accumulate
  defp function_phase(:service, :handle_transfer), do: :accumulate
  defp function_phase(:authorizer, :is_authorized), do: :authorize
  defp function_phase(:authorizer, _), do: :authorize
  defp function_phase(:service, _), do: :helper

  defp validate_ast!(ast, ir, phase, file, line) do
    Macro.prewalk(JamixirSDK.Compiler.RustCodegen.desugar_pipes(ast), fn
      n when is_integer(n) and (n > 0xFFFF_FFFF_FFFF_FFFF or n < -0x8000_0000_0000_0000) ->
        raise JamCompileError,
          file: file,
          line: line,
          message: "Integer literal #{n} exceeds the 64-bit JAM range.",
          hint: "Use a 64-bit integer or encode a wider value as bytes."

      # Floats are forbidden in deterministic PVM
      num when is_float(num) ->
        raise JamCompileError,
          file: file,
          line: line,
          message:
            "Floating-point literal `#{num}` is not supported in deterministic JAM services.",
          hint: "Use fixed-point scaled integers (`:u64`) instead."

      # receive / try blocks
      {:receive, meta, _} ->
        raise JamCompileError,
          file: file,
          line: meta[:line],
          message: "`receive` blocks are not supported in JAM PVM services.",
          hint: "Incoming messages arrive as work items or deferred transfers in `accumulate/2`."

      {:try, meta, _} ->
        raise JamCompileError,
          file: file,
          line: meta[:line],
          message: "`try/rescue/catch` is not supported in JAM PVM services.",
          hint: "Use `{:ok, val} | {:error, reason}` tuples with `case` or `with`."

      # Forbidden Kernel calls
      {call, meta, args} = node when is_atom(call) and is_list(args) ->
        if msg = Map.get(@forbidden_kernel_calls, call) do
          raise JamCompileError,
            file: file,
            line: meta[:line],
            message: "Unsupported call `#{call}/#{length(args)}`.",
            hint: msg
        end

        validate_local_call!(call, args, meta, ir, file)
        node

      # Remote module calls
      {{:., meta, [mod_ast, fun]}, _, args} = node when is_atom(fun) and is_list(args) ->
        validate_remote_call!(mod_ast, fun, args, meta, ir, phase, file)
        node

      other ->
        other
    end)

    :ok
  end

  defp validate_local_call!(call, [type_name | _], meta, ir, file)
       when call in [:encode, :decode] and is_atom(type_name) do
    validate_known_type!(
      JamixirSDK.Schema.canonical_type(type_name),
      ir.schemas,
      ir.enums,
      file,
      "`#{call}/2` at line #{meta[:line]}"
    )
  end

  defp validate_local_call!(_call, _args, _meta, _ir, _file), do: :ok

  defp validate_remote_call!(mod_ast, fun, args, meta, ir, phase, file) do
    case resolve_module_name(mod_ast) do
      nil ->
        :ok

      mod ->
        # Check forbidden BEAM/OS modules
        if hint = Map.get(@forbidden_modules, mod) do
          raise JamCompileError,
            file: file,
            line: meta[:line],
            message:
              "Module `#{inspect(mod)}` (`#{inspect(mod)}.#{fun}/#{length(args)}`) is not available in JAM PVM.",
            hint: hint
        end

        JamixirSDK.Compiler.Support.check!(mod, fun, length(args), file, meta[:line])

        # Check Storage phase & declared entry existence
        if mod in [Storage, JamixirSDK.Storage] do
          if phase in [:refine, :authorize] do
            raise JamCompileError,
              file: file,
              line: meta[:line],
              message:
                "`Storage.#{fun}/#{length(args)}` is only allowed during `accumulate`, not `#{phase}` (GP v0.8.1).",
              hint: "Compute results in `refine/2` and persist them in `accumulate/2`."
          end

          validate_storage_call!(fun, args, meta, ir, file)
        end

        # Check Host phase rules
        if mod in [Host, JamixirSDK.Host] do
          validate_host_call_phase!(fun, length(args), meta, phase, file)
        end
    end
  end

  defp validate_storage_call!(fun, [entry_name | rest], meta, ir, file)
       when fun in [:get, :put, :delete, :exists?, :update] and is_atom(entry_name) do
    case Map.fetch(ir.storage, entry_name) do
      :error ->
        raise JamCompileError,
          file: file,
          line: meta[:line],
          message: "Undeclared storage entry `#{inspect(entry_name)}` in `Storage.#{fun}`.",
          hint: "Declare it inside `storage do ... end`."

      {:ok, %StorageSpec{kind: :singleton}} ->
        expected_rest =
          case fun do
            :get -> 0
            :delete -> 0
            :exists? -> 0
            :put -> 1
            :update -> 1
          end

        if length(rest) != expected_rest do
          raise JamCompileError,
            file: file,
            line: meta[:line],
            message:
              "Singleton storage `#{inspect(entry_name)}` called with wrong arity in `Storage.#{fun}/#{1 + length(rest)}`."
        end

      {:ok, %StorageSpec{kind: :table}} ->
        expected_rest =
          case fun do
            :get -> 1
            :delete -> 1
            :exists? -> 1
            :put -> 2
            :update -> 2
          end

        if length(rest) != expected_rest do
          raise JamCompileError,
            file: file,
            line: meta[:line],
            message:
              "Table storage `#{inspect(entry_name)}` called with wrong arity in `Storage.#{fun}/#{1 + length(rest)}`.",
            hint:
              "Pass the key: `Storage.#{fun}(#{inspect(entry_name)}, key#{if expected_rest == 2, do: ", value", else: ""})`."
        end
    end
  end

  defp validate_storage_call!(_fun, _args, _meta, _ir, _file), do: :ok

  defp validate_host_call_phase!(fun, arity, meta, phase, file) do
    cond do
      phase in [:refine, :authorize] and MapSet.member?(@accumulate_only_host_calls, fun) ->
        raise JamCompileError,
          file: file,
          line: meta[:line],
          message:
            "`Host.#{fun}/#{arity}` is only allowed in `accumulate`, not `#{phase}` (GP v0.8.1)."

      phase in [:accumulate, :authorize] and MapSet.member?(@refine_only_host_calls, fun) ->
        raise JamCompileError,
          file: file,
          line: meta[:line],
          message:
            "`Host.#{fun}/#{arity}` is only allowed in `refine`, not `#{phase}` (GP v0.8.1)."

      phase == :accumulate and MapSet.member?(@authorize_only_host_calls, fun) ->
        raise JamCompileError,
          file: file,
          line: meta[:line],
          message: "`Host.#{fun}/#{arity}` is not available in `accumulate` (GP v0.8.1)."

      true ->
        :ok
    end
  end

  defp resolve_module_name({:__aliases__, _, parts}) when is_list(parts), do: Module.concat(parts)
  defp resolve_module_name(atom) when is_atom(atom), do: atom
  defp resolve_module_name(_), do: nil
end
