defmodule JamixirSDK.Math do
  @moduledoc """
  Overflow-safe integer arithmetic helpers for JAM services.
  Compiles to Rust `checked_*` and `saturating_*` operations on `u64`.
  """

  @u64_max 0xFFFFFFFFFFFFFFFF

  @doc "Checked u64 addition returning `{:ok, sum}` or `{:error, :overflow}`."
  @spec checked_add(non_neg_integer(), non_neg_integer()) ::
          {:ok, non_neg_integer()} | {:error, :overflow}
  def checked_add(a, b) when is_integer(a) and is_integer(b) do
    res = a + b
    if res > @u64_max, do: {:error, :overflow}, else: {:ok, res}
  end

  @doc "Checked u64 subtraction returning `{:ok, diff}` or `{:error, :underflow}`."
  @spec checked_sub(non_neg_integer(), non_neg_integer()) ::
          {:ok, non_neg_integer()} | {:error, :underflow}
  def checked_sub(a, b) when is_integer(a) and is_integer(b) do
    if a < b, do: {:error, :underflow}, else: {:ok, a - b}
  end

  @doc "Checked u64 multiplication returning `{:ok, prod}` or `{:error, :overflow}`."
  @spec checked_mul(non_neg_integer(), non_neg_integer()) ::
          {:ok, non_neg_integer()} | {:error, :overflow}
  def checked_mul(a, b) when is_integer(a) and is_integer(b) do
    res = a * b
    if res > @u64_max, do: {:error, :overflow}, else: {:ok, res}
  end

  @doc "Saturating u64 addition (clamped at 2^64 - 1)."
  @spec saturating_add(non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def saturating_add(a, b) when is_integer(a) and is_integer(b), do: min(a + b, @u64_max)

  @doc "Saturating u64 subtraction (clamped at 0)."
  @spec saturating_sub(non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def saturating_sub(a, b) when is_integer(a) and is_integer(b), do: max(a - b, 0)

  @doc """
  Overflow-safe 128-bit `floor(a * b / c)` returning `{:ok, u64}` or `{:error, :overflow}`.
  Essential for AMMs, batch auctions, and fee calculations without 64-bit intermediate overflow.
  """
  @spec mul_div_floor(non_neg_integer(), non_neg_integer(), non_neg_integer()) ::
          {:ok, non_neg_integer()} | {:error, :overflow}
  def mul_div_floor(_a, _b, 0), do: {:error, :overflow}

  def mul_div_floor(a, b, c) when is_integer(a) and is_integer(b) and is_integer(c) and c > 0 do
    res = div(a * b, c)
    if res > @u64_max, do: {:error, :overflow}, else: {:ok, res}
  end

  @doc """
  Overflow-safe 128-bit `ceil(a * b / c)` returning `{:ok, u64}` or `{:error, :overflow}`.
  """
  @spec mul_div_ceil(non_neg_integer(), non_neg_integer(), non_neg_integer()) ::
          {:ok, non_neg_integer()} | {:error, :overflow}
  def mul_div_ceil(_a, _b, 0), do: {:error, :overflow}

  def mul_div_ceil(a, b, c) when is_integer(a) and is_integer(b) and is_integer(c) and c > 0 do
    prod = a * b
    res = div(prod + c - 1, c)
    if res > @u64_max, do: {:error, :overflow}, else: {:ok, res}
  end

  @doc """
  Exact 128-bit rational comparison: returns true if `n1 / d1 >= n2 / d2` (requires `d1 > 0, d2 > 0`).
  """
  @spec ratio_gte?(non_neg_integer(), non_neg_integer(), non_neg_integer(), non_neg_integer()) ::
          boolean()
  def ratio_gte?(n1, d1, n2, d2) when d1 > 0 and d2 > 0, do: n1 * d2 >= n2 * d1
  def ratio_gte?(_, _, _, _), do: false

  @doc """
  Exact 128-bit rational comparison: returns true if `n1 / d1 > n2 / d2` (requires `d1 > 0, d2 > 0`).
  """
  @spec ratio_gt?(non_neg_integer(), non_neg_integer(), non_neg_integer(), non_neg_integer()) ::
          boolean()
  def ratio_gt?(n1, d1, n2, d2) when d1 > 0 and d2 > 0, do: n1 * d2 > n2 * d1
  def ratio_gt?(_, _, _, _), do: false

  @doc """
  Deterministic integer square root `floor(sqrt(n))` for `u64` (Newton's method).
  Used by constant-product AMM pools for initial LP share minting.
  """
  @spec isqrt(non_neg_integer()) :: non_neg_integer()
  def isqrt(0), do: 0

  def isqrt(n) when is_integer(n) and n > 0 do
    do_isqrt(n, n)
  end

  defp do_isqrt(n, x) do
    y = div(x + div(n, x), 2)
    if y < x, do: do_isqrt(n, y), else: x
  end
end
