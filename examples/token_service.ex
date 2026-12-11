defmodule JamixirSDK.Examples.TokenService do
  @moduledoc """
  A complete fungible token ledger JAM service written in pure Elixir.

  Demonstrates:
  - Ecto-style `schema :account` (compiled to both Elixir struct & Rust `Encode`/`Decode` struct)
  - Tagged union `enum :action` (`mint`, `transfer`, `burn`, `freeze`, `unfreeze`)
  - Typed `storage` (`singleton` + `table`)
  - `defp` helper functions with inferred types
  - Overflow-safe `Math.checked_add` / `Math.checked_sub` inside `with` chains
  - Struct construction & updates (`%Account{...}`, `%{acc | ...}`)
  """

  use JamixirSDK.Service, name: "TokenService"

  schema :account do
    field(:balance, :u64, default: 0)
    field(:nonce, :u32, default: 0)
    field(:frozen, :bool, default: false)
  end

  enum :action do
    variant(:mint, to: :hash32, amount: :u64)
    variant(:transfer, from: :hash32, to: :hash32, amount: :u64)
    variant(:burn, from: :hash32, amount: :u64)
    variant(:freeze, target: :hash32)
    variant(:unfreeze, target: :hash32)
  end

  storage do
    singleton(:total_supply, :u64, default: 0)
    table(:accounts, key: :hash32, value: :account)
  end

  @impl true
  def refine(_ctx, payload) do
    # In-core pre-validation: reject malformed or zero-amount actions cheaply in refine
    case decode(:action, payload) do
      {:ok, {:mint, %{amount: amt}}} when amt > 0 ->
        payload

      {:ok, {:transfer, %{from: from, to: to, amount: amt}}} when amt > 0 and from != to ->
        payload

      {:ok, {:burn, %{amount: amt}}} when amt > 0 ->
        payload

      {:ok, {:freeze, _}} ->
        payload

      {:ok, {:unfreeze, _}} ->
        payload

      _ ->
        <<>>
    end
  end

  @impl true
  def handle_work_item(_ctx, item) do
    case item.result do
      {:ok, data} ->
        case decode(:action, data) do
          {:ok, {:mint, %{to: to, amount: amount}}} ->
            do_mint(to, amount)

          {:ok, {:transfer, %{from: from, to: to, amount: amount}}} ->
            do_transfer(from, to, amount)

          {:ok, {:burn, %{from: from, amount: amount}}} ->
            do_burn(from, amount)

          {:ok, {:freeze, %{target: target}}} ->
            set_frozen(target, true)

          {:ok, {:unfreeze, %{target: target}}} ->
            set_frozen(target, false)

          {:error, _} ->
            :ok
        end

      {:error, _} ->
        :ok
    end
  end

  defp get_account(addr) do
    case Storage.get(:accounts, addr) do
      nil -> %Account{balance: 0, nonce: 0, frozen: false}
      acc -> acc
    end
  end

  defp do_mint(to, amount) do
    acc = get_account(to)
    supply = Storage.get(:total_supply)

    with false <- acc.frozen,
         {:ok, new_bal} <- Math.checked_add(acc.balance, amount),
         {:ok, new_supply} <- Math.checked_add(supply, amount) do
      updated = %{acc | balance: new_bal, nonce: acc.nonce + 1}
      Storage.put(:accounts, to, updated)
      Storage.put(:total_supply, new_supply)
      {:yield, Crypto.blake2b_256(Bytes.from_u64_le(new_supply))}
    else
      _ -> :ok
    end
  end

  defp do_transfer(from, to, amount) do
    sender = get_account(from)
    receiver = get_account(to)

    with false <- sender.frozen,
         false <- receiver.frozen,
         {:ok, new_sender_bal} <- Math.checked_sub(sender.balance, amount),
         {:ok, new_receiver_bal} <- Math.checked_add(receiver.balance, amount) do
      Storage.put(:accounts, from, %{sender | balance: new_sender_bal, nonce: sender.nonce + 1})
      Storage.put(:accounts, to, %{receiver | balance: new_receiver_bal})
      {:yield, Crypto.blake2b_256(from <> to)}
    else
      _ -> :ok
    end
  end

  defp do_burn(from, amount) do
    acc = get_account(from)
    supply = Storage.get(:total_supply)

    with false <- acc.frozen,
         {:ok, new_bal} <- Math.checked_sub(acc.balance, amount),
         {:ok, new_supply} <- Math.checked_sub(supply, amount) do
      Storage.put(:accounts, from, %{acc | balance: new_bal, nonce: acc.nonce + 1})
      Storage.put(:total_supply, new_supply)
      {:yield, Crypto.blake2b_256(Bytes.from_u64_le(new_supply))}
    else
      _ -> :ok
    end
  end

  defp set_frozen(target, flag) do
    acc = get_account(target)
    Storage.put(:accounts, target, %{acc | frozen: flag})
    :ok
  end
end
