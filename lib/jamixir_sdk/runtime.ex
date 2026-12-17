defmodule JamixirSDK.Runtime do
  @moduledoc false
  @min -0x8000_0000_0000_0000
  @max 0xFFFF_FFFF_FFFF_FFFF

  def integer!(n) when is_integer(n) and n >= @min and n <= @max, do: n
  def integer!(_), do: raise(ArithmeticError, "JAM integer overflow")

  def operation(:**, x, n) when n in 0..0xFFFF_FFFF do
    if n > 64 and abs(x) > 1, do: raise(ArithmeticError, "JAM integer overflow")
    integer!(Integer.pow(x, n))
  end

  def operation(:<<<, x, n) when n in 0..63, do: integer!(Bitwise.bsl(x, n))
  def operation(:>>>, x, n) when n in 0..63, do: integer!(Bitwise.bsr(x, n))
  def operation(_, _, _), do: raise(ArithmeticError, "Invalid JAM exponent or shift")

  def sum(values), do: Enum.reduce(values, 0, fn value, acc -> integer!(acc + value) end)
  def ordered(%MapSet{} = set), do: Enum.sort(set)
  def ordered(map) when is_map(map) and not is_struct(map), do: Enum.sort(map)
  def ordered(other), do: other

  def map_entries(:to_list, map), do: ordered(map)
  def map_entries(:keys, map), do: Enum.map(ordered(map), &elem(&1, 0))
  def map_entries(:values, map), do: Enum.map(ordered(map), &elem(&1, 1))

  def stack(opts) do
    size = Keyword.get(opts, :stack, Keyword.get(opts, :min_stack_size, 131_072))

    unless is_integer(size) and size in 4096..0xFF_F000 and rem(size, 4096) == 0 do
      raise JamixirSDK.CompileError,
        message: "Invalid stack size #{inspect(size)}.",
        hint: "Use a positive multiple of 4096 bytes below 16 MiB."
    end

    size
  end

  def frame(stack, fun) do
    depth = Process.get(__MODULE__, 0)
    if depth >= div(stack, 1024), do: raise(RuntimeError, "JAM recursion limit exceeded")
    Process.put(__MODULE__, depth + 1)

    try do
      fun.()
    after
      if depth == 0, do: Process.delete(__MODULE__), else: Process.put(__MODULE__, depth)
    end
  end
end
