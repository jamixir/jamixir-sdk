defmodule JamixirSDK.Examples.AmmPoolService do
  @moduledoc """
  Constant-product Automated Market Maker (`x * y = k`, 0.30% swap fee) as a JAM Service.

  Demonstrates:
  - 128-bit overflow-safe `Math.mul_div_floor/3` and `Math.isqrt/1`
  - LP share minting & proportional burning
  - Slippage-protected swaps (`min_out`)
  - In-core validation in `refine/2` and atomic reserve updates in `accumulate/2`
  """

  use JamixirSDK.Service, name: "AmmPoolService"

  # 30 bps = 0.30% swap fee (Uniswap v2 style)
  @fee_bps 30
  @bps_denom 10_000

  schema :pool_state do
    field(:reserve_a, :u64, default: 0)
    field(:reserve_b, :u64, default: 0)
    field(:total_shares, :u64, default: 0)
    field(:swap_count, :u64, default: 0)
  end

  enum :action do
    variant(:add_liquidity, provider: :hash32, amount_a: :u64, amount_b: :u64)
    variant(:remove_liquidity, provider: :hash32, shares: :u64)
    variant(:swap_a_for_b, trader: :hash32, amount_in: :u64, min_out: :u64)
    variant(:swap_b_for_a, trader: :hash32, amount_in: :u64, min_out: :u64)
  end

  storage do
    singleton(:pool, :pool_state)
    table(:lp_shares, key: :hash32, value: :u64, default: 0)
    table(:last_output, key: :hash32, value: :u64, default: 0)
  end

  @impl true
  def refine(_ctx, payload) do
    case decode(:action, payload) do
      {:ok, {:add_liquidity, %{amount_a: a, amount_b: b}}} when a > 0 and b > 0 -> payload
      {:ok, {:remove_liquidity, %{shares: s}}} when s > 0 -> payload
      {:ok, {:swap_a_for_b, %{amount_in: amt}}} when amt > 0 -> payload
      {:ok, {:swap_b_for_a, %{amount_in: amt}}} when amt > 0 -> payload
      _ -> <<>>
    end
  end

  @impl true
  def handle_work_item(_ctx, item) do
    case item.result do
      {:ok, data} ->
        case decode(:action, data) do
          {:ok, {:add_liquidity, %{provider: provider, amount_a: a, amount_b: b}}} ->
            do_add_liquidity(provider, a, b)

          {:ok, {:remove_liquidity, %{provider: provider, shares: shares}}} ->
            do_remove_liquidity(provider, shares)

          {:ok, {:swap_a_for_b, %{trader: trader, amount_in: amt_in, min_out: min_out}}} ->
            do_swap_a_for_b(trader, amt_in, min_out)

          {:ok, {:swap_b_for_a, %{trader: trader, amount_in: amt_in, min_out: min_out}}} ->
            do_swap_b_for_a(trader, amt_in, min_out)

          {:error, _} ->
            :ok
        end

      {:error, _} ->
        :ok
    end
  end

  defp load_pool do
    case Storage.get(:pool) do
      nil -> %PoolState{reserve_a: 0, reserve_b: 0, total_shares: 0, swap_count: 0}
      p -> p
    end
  end

  defp do_add_liquidity(provider, amount_a, amount_b) do
    pool = load_pool()

    shares =
      if pool.total_shares == 0 do
        case Math.checked_mul(amount_a, amount_b) do
          {:ok, prod} -> Math.isqrt(prod)
          {:error, _} -> 0
        end
      else
        with {:ok, sa} <- Math.mul_div_floor(amount_a, pool.total_shares, pool.reserve_a),
             {:ok, sb} <- Math.mul_div_floor(amount_b, pool.total_shares, pool.reserve_b) do
          min(sa, sb)
        else
          _ -> 0
        end
      end

    if shares > 0 do
      updated = %{
        pool
        | reserve_a: pool.reserve_a + amount_a,
          reserve_b: pool.reserve_b + amount_b,
          total_shares: pool.total_shares + shares
      }

      prev_shares = Storage.get(:lp_shares, provider)
      Storage.put(:pool, updated)
      Storage.put(:lp_shares, provider, prev_shares + shares)
      Storage.put(:last_output, provider, shares)
      {:yield, Crypto.blake2b_256(encode(:pool_state, updated))}
    else
      :ok
    end
  end

  defp do_remove_liquidity(provider, shares) do
    pool = load_pool()
    owned = Storage.get(:lp_shares, provider)

    if shares > 0 and shares <= owned and pool.total_shares > 0 do
      with {:ok, out_a} <- Math.mul_div_floor(shares, pool.reserve_a, pool.total_shares),
           {:ok, out_b} <- Math.mul_div_floor(shares, pool.reserve_b, pool.total_shares) do
        updated = %{
          pool
          | reserve_a: pool.reserve_a - out_a,
            reserve_b: pool.reserve_b - out_b,
            total_shares: pool.total_shares - shares
        }

        Storage.put(:pool, updated)
        Storage.put(:lp_shares, provider, owned - shares)
        Storage.put(:last_output, provider, out_a)
        {:yield, Crypto.blake2b_256(encode(:pool_state, updated))}
      else
        _ -> :ok
      end
    else
      :ok
    end
  end

  defp do_swap_a_for_b(trader, amount_in, min_out) do
    pool = load_pool()

    if pool.reserve_a > 0 and pool.reserve_b > 0 do
      with {:ok, eff_in} <- Math.mul_div_floor(amount_in, @bps_denom - @fee_bps, @bps_denom),
           {:ok, denom} <- Math.checked_add(pool.reserve_a, eff_in),
           {:ok, amount_out} <- Math.mul_div_floor(eff_in, pool.reserve_b, denom),
           true <- amount_out >= min_out and amount_out < pool.reserve_b do
        updated = %{
          pool
          | reserve_a: pool.reserve_a + amount_in,
            reserve_b: pool.reserve_b - amount_out,
            swap_count: pool.swap_count + 1
        }

        Storage.put(:pool, updated)
        Storage.put(:last_output, trader, amount_out)
        {:yield, Crypto.blake2b_256(Bytes.from_u64_le(amount_out))}
      else
        _ -> :ok
      end
    else
      :ok
    end
  end

  defp do_swap_b_for_a(trader, amount_in, min_out) do
    pool = load_pool()

    if pool.reserve_a > 0 and pool.reserve_b > 0 do
      with {:ok, eff_in} <- Math.mul_div_floor(amount_in, @bps_denom - @fee_bps, @bps_denom),
           {:ok, denom} <- Math.checked_add(pool.reserve_b, eff_in),
           {:ok, amount_out} <- Math.mul_div_floor(eff_in, pool.reserve_a, denom),
           true <- amount_out >= min_out and amount_out < pool.reserve_a do
        updated = %{
          pool
          | reserve_b: pool.reserve_b + amount_in,
            reserve_a: pool.reserve_a - amount_out,
            swap_count: pool.swap_count + 1
        }

        Storage.put(:pool, updated)
        Storage.put(:last_output, trader, amount_out)
        {:yield, Crypto.blake2b_256(Bytes.from_u64_le(amount_out))}
      else
        _ -> :ok
      end
    else
      :ok
    end
  end
end
