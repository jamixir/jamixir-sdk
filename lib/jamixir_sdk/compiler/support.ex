defmodule JamixirSDK.Compiler.Support do
  @moduledoc false

  # Only these namespaces and operations can cross the service boundary.
  # The lowering clauses check argument shapes and types for each operation.
  @stdlib %{
    Enum =>
      ~w(map filter reduce each empty? reverse sort sort_by with_index any? all? sum max min at zip find count member? uniq take drop chunk_every reduce_while flat_map map_reduce group_by frequencies join into split to_list slice map_join max_by min_by reject take_while drop_while find_index split_with uniq_by scan dedup)a,
    List => ~w(first last duplicate flatten keyfind delete insert_at replace_at delete_at)a,
    Map =>
      ~w(get put update fetch! delete keys values has_key? new to_list merge fetch update! put_new take drop)a,
    Keyword => ~w(get)a,
    MapSet => ~w(new size put delete member? to_list)a,
    Tuple => [:to_list],
    String =>
      ~w(length upcase downcase to_integer split trim trim_leading trim_trailing replace starts_with? ends_with? contains? slice reverse duplicate pad_leading pad_trailing graphemes)a,
    Integer => ~w(pow digits to_string parse floor_div mod)a,
    Atom => [:to_string],
    Base => [:encode16],
    Access => [:get],
    Bitwise => [:band, :bor, :bxor, :bsl, :bsr, :<<<, :>>>, :&&&, :|||, :"^^^"],
    :erlang => [:byte_size],
    :binary => [:copy],
    Kernel =>
      ~w(+ - * ** div rem == != < <= > >= abs min max byte_size binary_part tuple_size elem put_elem length hd tl is_nil is_binary is_integer is_list is_map is_tuple is_atom is_boolean in map_size inspect to_string raise exit then <> ++ --)a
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

  @doc false
  def stdlib, do: @stdlib

  def check!(mod, fun, arity, file, line) do
    unless mod in @sdk or fun in Map.get(@stdlib, mod, []) do
      hint =
        case {mod, fun} do
          {m, _} when m in [:binary, :erlang, Base] ->
            "Use Bytes.slice/3, Bytes.concat/2 or Bytes.length/1."

          {Stream, _} ->
            "Use an eager Enum operation over a bounded range."

          {m, _} when m in [:rand, :crypto, :os, System] ->
            "Results that differ between validators are not possible. Use deterministic input, ctx.slot or Host.entropy/0."

          {Enum, f} when f in [:random, :shuffle, :take_random] ->
            "Results that differ between validators are not possible. Use deterministic input, ctx.slot or Host.entropy/0."

          {m, _} when m in [Enum, List, Map, String, Integer, Keyword, MapSet, Tuple] ->
            "The SDK does not implement this function yet. See docs/LANGUAGE.md for the supported ones."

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
