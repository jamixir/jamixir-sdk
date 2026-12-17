defmodule JamixirSDK.Compiler.Support do
  @moduledoc false

  # Only these namespaces and operations can cross the service boundary.
  # The lowering clauses check argument shapes and types for each operation.
  @stdlib %{
    Enum =>
      ~w(map filter reduce each empty? reverse sort sort_by with_index any? all? sum max min at zip find count member? uniq take drop chunk_every reduce_while flat_map map_reduce group_by frequencies join into split to_list slice)a,
    List => ~w(first last duplicate flatten keyfind)a,
    Map => ~w(get put update fetch! delete keys values has_key? new to_list)a,
    Keyword => ~w(get)a,
    MapSet => ~w(new size put delete member? to_list)a,
    Tuple => [:to_list],
    String => ~w(length upcase to_integer split trim replace starts_with? contains? slice)a,
    Integer => ~w(pow digits to_string)a,
    Base => [:encode16],
    Access => [:get],
    Bitwise => [:band, :bor, :bxor, :bsl, :bsr, :<<<, :>>>, :&&&, :|||],
    :erlang => [:byte_size],
    :binary => [:copy],
    Kernel =>
      ~w(+ - * ** div rem == != < <= > >= abs min max byte_size binary_part tuple_size elem put_elem length hd tl is_nil is_binary is_integer is_list is_map is_tuple is_atom is_boolean in map_size inspect to_string raise exit <> ++ --)a
  }
  @sdk [
    Host,
    Bytes,
    Crypto,
    Storage,
    Codec,
    Math,
    JamixirSDK.Host,
    JamixirSDK.Bytes,
    JamixirSDK.Crypto,
    JamixirSDK.Storage,
    JamixirSDK.Codec,
    JamixirSDK.Math
  ]

  def check!(mod, fun, arity, file, line) do
    unless mod in @sdk or fun in Map.get(@stdlib, mod, []) do
      hint =
        case {mod, fun} do
          {String, f} when f in [:length, :upcase] ->
            "Unicode tables are unavailable. Use byte_size/1 for bytes or normalize the input before submission."

          {m, _} when m in [:binary, :erlang, Base] ->
            "Use Bytes.slice/3, Bytes.concat/2 or Bytes.length/1."

          {Stream, _} ->
            "Use an eager Enum operation over a bounded range."

          {m, _} when m in [:rand, Enum, :crypto, :os, System] ->
            "Use deterministic input, ctx.slot or Host.entropy/0."

          _ ->
            "Use a supported SDK helper or a module with use JamixirSDK.Helpers."
        end

      raise JamixirSDK.CompileError,
        file: file,
        line: line,
        message: "Unsupported remote call #{inspect(mod)}.#{fun}/#{arity} in JAM PVM code.",
        hint: hint
    end
  end
end
