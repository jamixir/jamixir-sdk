defmodule JamixirSDK.Examples.CounterService do
  @moduledoc """
  Stateful JAM counter service demonstrating Rails-style `handle_work_item/2` and
  `handle_transfer/2` callbacks, typed `enum` commands, and `singleton` storage.
  """

  use JamixirSDK.Service, name: "CounterService"

  enum :action do
    variant(:increment, :u64)
    variant(:decrement, :u64)
    variant(:set, :u64)
    variant(:reset)
  end

  storage do
    singleton(:count, :u64, default: 0)
    singleton(:last_slot, :slot, default: 0)
    singleton(:total_received, :balance, default: 0)
  end

  @impl true
  def refine(_ctx, payload) do
    case decode(:action, payload) do
      {:ok, _action} -> payload
      {:error, _} -> <<>>
    end
  end

  @impl true
  def handle_work_item(ctx, item) do
    case item.result do
      {:ok, data} ->
        case decode(:action, data) do
          {:ok, {:increment, amount}} ->
            next = Storage.update(:count, fn c -> Math.saturating_add(c, amount) end)
            Storage.put(:last_slot, ctx.slot)
            {:yield, Crypto.blake2b_256(Bytes.from_u64_le(next))}

          {:ok, {:decrement, amount}} ->
            next = Storage.update(:count, fn c -> Math.saturating_sub(c, amount) end)
            Storage.put(:last_slot, ctx.slot)
            {:yield, Crypto.blake2b_256(Bytes.from_u64_le(next))}

          {:ok, {:set, value}} ->
            Storage.put(:count, value)
            Storage.put(:last_slot, ctx.slot)
            {:yield, Crypto.blake2b_256(Bytes.from_u64_le(value))}

          {:ok, :reset} ->
            Storage.put(:count, 0)
            Storage.put(:last_slot, ctx.slot)
            {:yield, Bytes.zero_hash()}

          {:error, _} ->
            :ok
        end

      {:error, _} ->
        :ok
    end
  end

  @impl true
  def handle_transfer(ctx, tx) do
    Storage.update(:total_received, fn total -> Math.saturating_add(total, tx.amount) end)
    Storage.put(:last_slot, ctx.slot)
    :ok
  end
end
