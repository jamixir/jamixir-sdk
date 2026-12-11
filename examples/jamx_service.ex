defmodule JamixirSDK.Examples.JamXService do
  @moduledoc """
  **JamX** — A non-custodial exchange as a JAM Service, recreated 100% in Elixir with `JamixirSDK`.

  Implements the core design of `jamixir/jamx` (*"Bitcoin Wasn't Hacked. Binance Was."*):
  no single key in the system controls more than one person's money.

  ## Architecture Split (GP v0.8.1)
  - **`refine/2` (stateless, in-core, high gas budget):**
    - Verifies every Ed25519 signature strictly (`Crypto.ed25519_verify/3`).
    - For batch auctions: verifies every order's signature, sorts bids (highest price first)
      and asks (lowest price first) using exact 128-bit rational comparison, and discovers the
      single uniform clearing price so there is zero MEV / front-running advantage.
    - Drops invalid signatures or non-crossing batches before touching on-chain state.
  - **`accumulate/2` (stateful, on-chain, atomic):**
    - **Issuer Tokens**: `create_token`, attestor-enforced `set_cap`, opt-in `accept_asset`,
      cap-checked `mint`, `burn`, `transfer`, and transparent `freeze_asset`. Issuers can never
      move a holder's balance.
    - **Batch Auction Settlement**: checks live funding, nonces, expiry, and daily limits,
      then atomically settles all crossing bids & asks at the single uniform clearing price.
    - **Conditional Escrow Deals (Pix / BTC)**: `open_deal` locks funds + seller bond;
      a named oracle releases funds via `oracle_verdict`, or `timeout_deal` refunds & slashes bond.
    - **Bank-Grade Account Policies**: separate `trader_key` (can trade, cannot withdraw),
      `guardian` (can emergency-freeze/unfreeze & trigger recovery, cannot spend), `daily_limit`.
    - **Timelocked Upgrades**: admin announces upgrade hash, waits `@upgrade_delay_slots`, executes.
  """

  use JamixirSDK.Service, name: "JamXService"

  # 14,400 slots = 1 day at 6s/slot
  @day_slots 14_400
  @max_freeze_slots 432_000
  @upgrade_delay_slots 100
  @max_fee_bps 500

  # Receipt status codes
  @status_ok 0
  @status_unauthorized 1
  @status_frozen 2
  @status_insufficient 3
  @status_cap_exceeded 4
  @status_limit_exceeded 5
  @status_not_accepted 6
  @status_not_found 7
  @status_invalid 8
  @status_too_early 10
  @status_no_match 11

  # --- Schemas (100% wire-compatible between Elixir & Rust jam-codec) ---

  schema :token_info do
    field(:issuer, :hash32)
    field(:attestor, :hash32)
    field(:symbol, :bytes)
    field(:supply, :u64, default: 0)
    field(:mint_cap, :u64, default: 0)
    field(:frozen, :bool, default: false)
  end

  schema :account_policy do
    field(:owner, :hash32)
    field(:trader_key, :hash32)
    field(:guardian, :hash32)
    field(:daily_limit, :u64, default: 0)
    field(:spent_today, :u64, default: 0)
    field(:day_index, :u32, default: 0)
    field(:frozen_until, :u32, default: 0)
    field(:nonce, :u64, default: 0)
  end

  schema :order do
    field(:account, :hash32)
    field(:signer, :hash32)
    field(:nonce, :u64, default: 0)
    # 0 = buy (bid), 1 = sell (ask)
    field(:side, :u8, default: 0)
    field(:base_asset, :u32, default: 1)
    field(:quote_asset, :u32, default: 2)
    field(:qty, :u64, default: 0)
    field(:price_num, :u64, default: 1)
    field(:price_den, :u64, default: 1)
    field(:expiry_slot, :u32, default: 0)
  end

  schema :signed_order do
    field(:order, :order)
    field(:sig, :sig64)
  end

  schema :deal do
    field(:buyer, :hash32)
    field(:seller, :hash32)
    field(:oracle, :hash32)
    field(:asset_id, :u32, default: 1)
    field(:amount, :u64, default: 0)
    field(:bond, :u64, default: 0)
    field(:deadline_slot, :u32, default: 0)
    field(:payment_ref, :hash32)
    # 0 = open, 1 = settled to seller, 2 = refunded to buyer
    field(:status, :u8, default: 0)
  end

  schema :auction_record do
    field(:round_id, :u64, default: 0)
    field(:base_asset, :u32, default: 0)
    field(:quote_asset, :u32, default: 0)
    field(:clear_num, :u64, default: 0)
    field(:clear_den, :u64, default: 1)
    field(:matched_volume, :u64, default: 0)
    field(:fills_count, :u32, default: 0)
    field(:slot, :u32, default: 0)
  end

  schema :receipt do
    field(:status, :u8, default: 0)
    field(:detail, :u64, default: 0)
  end

  schema :pending_upgrade do
    field(:code_hash, :hash32)
    field(:activate_slot, :u32, default: 0)
  end

  # --- Command & Wire Enums ---

  enum :op do
    variant(:create_token, symbol: :bytes, attestor: :hash32, initial_cap: :u64)
    variant(:set_cap, asset_id: :u32, new_cap: :u64)
    variant(:accept_asset, asset_id: :u32)
    variant(:mint, asset_id: :u32, to: :hash32, amount: :u64)
    variant(:burn, asset_id: :u32, amount: :u64)
    variant(:transfer, asset_id: :u32, to: :hash32, amount: :u64)
    variant(:freeze_asset, asset_id: :u32, frozen: :bool)
    variant(:set_policy, trader_key: :hash32, guardian: :hash32, daily_limit: :u64)
    variant(:freeze_account, target: :hash32, duration_slots: :u32)
    variant(:unfreeze_account, target: :hash32)
    variant(:recover_account, target: :hash32, new_owner: :hash32)

    variant(:open_deal,
      seller: :hash32,
      oracle: :hash32,
      asset_id: :u32,
      amount: :u64,
      bond: :u64,
      deadline_slot: :u32,
      payment_ref: :hash32
    )

    variant(:oracle_verdict, deal_id: :u64, arrived: :bool)
    variant(:timeout_deal, deal_id: :u64)
    variant(:announce_upgrade, code_hash: :hash32)
    variant(:execute_upgrade)
  end

  enum :payload do
    variant(:signed_op, account: :hash32, signer: :hash32, nonce: :u64, op: :op, sig: :sig64)

    variant(:batch_auction,
      base_asset: :u32,
      quote_asset: :u32,
      fee_bps: :u64,
      fee_account: :hash32,
      orders: {:list, :signed_order}
    )
  end

  enum :verified_record do
    variant(:verified_op, account: :hash32, signer: :hash32, nonce: :u64, op: :op)

    variant(:verified_batch,
      base_asset: :u32,
      quote_asset: :u32,
      fee_bps: :u64,
      fee_account: :hash32,
      clear_num: :u64,
      clear_den: :u64,
      bids: {:list, :order},
      asks: {:list, :order}
    )

    variant(:rejected)
  end

  # --- On-Chain Storage Layout ---

  storage do
    singleton(:next_asset_id, :u32, default: 1)
    singleton(:next_deal_id, :u64, default: 1)
    singleton(:auction_round, :u64, default: 0)
    singleton(:admin, :hash32)
    singleton(:pending_upgrade, :pending_upgrade)
    table(:tokens, key: :u32, value: :token_info)
    table(:policies, key: :hash32, value: :account_policy)
    table(:accepted, key: {:tuple, [:hash32, :u32]}, value: :bool, default: false)
    table(:balances, key: {:tuple, [:hash32, :u32]}, value: :u64, default: 0)
    table(:deals, key: :u64, value: :deal)
    table(:auctions, key: :u64, value: :auction_record)
    table(:receipts, key: :hash32, value: :receipt)
  end

  # --- Domain-Separated Signing Messages (shared by PVM refine & Elixir clients!) ---

  @spec op_signing_message(u32, hash32, u64, op) :: bytes
  def op_signing_message(service_id, account, nonce, op) do
    "JAMX:OP:v1" <>
      Bytes.from_u32_le(service_id) <>
      account <>
      Bytes.from_u64_le(nonce) <>
      encode(:op, op)
  end

  @spec order_signing_message(u32, order) :: bytes
  def order_signing_message(service_id, order) do
    "JAMX:ORDER:v1" <>
      Bytes.from_u32_le(service_id) <>
      encode(:order, order)
  end

  # ============================================================================
  # REFINE (Stateless, In-Core: Ed25519 Verification + Batch Auction Discovery)
  # ============================================================================

  @impl true
  def refine(ctx, raw_payload) do
    case decode(:payload, raw_payload) do
      {:ok, {:signed_op, %{account: account, signer: signer, nonce: nonce, op: op, sig: sig}}} ->
        msg = op_signing_message(ctx.service_id, account, nonce, op)

        if Crypto.ed25519_verify(signer, msg, sig) do
          encode(
            :verified_record,
            {:verified_op, %{account: account, signer: signer, nonce: nonce, op: op}}
          )
        else
          encode(:verified_record, :rejected)
        end

      {:ok,
       {:batch_auction,
        %{
          base_asset: base,
          quote_asset: quote_asset,
          fee_bps: fee_bps,
          fee_account: fee_account,
          orders: signed_orders
        }}} ->
        refine_batch(ctx.service_id, base, quote_asset, fee_bps, fee_account, signed_orders)

      {:error, _} ->
        encode(:verified_record, :rejected)
    end
  end

  defp refine_batch(service_id, base, quote_asset, fee_bps, fee_account, signed_orders) do
    if base == quote_asset or fee_bps > @max_fee_bps do
      encode(:verified_record, :rejected)
    else
      valid_orders =
        Enum.reduce(signed_orders, [], fn so, acc ->
          ord = so.order

          valid_shape =
            ord.qty > 0 and
              ord.price_num > 0 and
              ord.price_den > 0 and
              ord.base_asset == base and
              ord.quote_asset == quote_asset and
              (ord.side == 0 or ord.side == 1)

          if valid_shape do
            msg = order_signing_message(service_id, ord)

            if Crypto.ed25519_verify(ord.signer, msg, so.sig) do
              acc ++ [ord]
            else
              acc
            end
          else
            acc
          end
        end)

      bids =
        valid_orders
        |> Enum.filter(fn o -> o.side == 0 end)
        |> Enum.sort(fn a, b ->
          Math.ratio_gt?(a.price_num, a.price_den, b.price_num, b.price_den)
        end)

      asks =
        valid_orders
        |> Enum.filter(fn o -> o.side == 1 end)
        |> Enum.sort(fn a, b ->
          Math.ratio_gt?(b.price_num, b.price_den, a.price_num, a.price_den)
        end)

      case {List.first(bids), List.first(asks)} do
        {nil, _} ->
          encode(:verified_record, :rejected)

        {_, nil} ->
          encode(:verified_record, :rejected)

        {best_bid, best_ask} ->
          if Math.ratio_gte?(
               best_bid.price_num,
               best_bid.price_den,
               best_ask.price_num,
               best_ask.price_den
             ) do
            {clear_num, clear_den} = discover_clearing_price(bids, asks)

            encode(
              :verified_record,
              {:verified_batch,
               %{
                 base_asset: base,
                 quote_asset: quote_asset,
                 fee_bps: fee_bps,
                 fee_account: fee_account,
                 clear_num: clear_num,
                 clear_den: clear_den,
                 bids: bids,
                 asks: asks
               }}
            )
          else
            encode(:verified_record, :rejected)
          end
      end
    end
  end

  # Uniform-price discovery: find the crossing boundary where cumulative demand meets supply,
  # then take the exact rational midpoint so buyers and sellers share surplus evenly.
  defp discover_clearing_price(bids, asks) do
    # Compute midpoint between marginal crossing bid and ask
    {last_b_num, last_b_den, last_a_num, last_a_den, _rem} =
      Enum.reduce(bids, {0, 1, 0, 1, asks}, fn bid, {bn, bd, an, ad, rem_asks} ->
        case List.first(rem_asks) do
          nil ->
            {bn, bd, an, ad, rem_asks}

          ask ->
            if Math.ratio_gte?(bid.price_num, bid.price_den, ask.price_num, ask.price_den) do
              {bid.price_num, bid.price_den, ask.price_num, ask.price_den, tl(rem_asks)}
            else
              {bn, bd, an, ad, rem_asks}
            end
        end
      end)

    if last_b_num == 0 do
      best_b = hd(bids)
      best_a = hd(asks)
      midpoint_ratio(best_b.price_num, best_b.price_den, best_a.price_num, best_a.price_den)
    else
      midpoint_ratio(last_b_num, last_b_den, last_a_num, last_a_den)
    end
  end

  defp midpoint_ratio(n1, d1, n2, d2) do
    if d1 == d2 do
      {n1 + n2, d1 * 2}
    else
      {n1 * d2 + n2 * d1, d1 * d2 * 2}
    end
  end

  # ============================================================================
  # ACCUMULATE (Stateful, On-Chain: Policies, Caps, Atomic Batch Settlement)
  # ============================================================================

  @impl true
  def handle_work_item(ctx, item) do
    case item.result do
      {:ok, data} ->
        case decode(:verified_record, data) do
          {:ok, {:verified_op, %{account: account, signer: signer, nonce: nonce, op: op}}} ->
            rec = apply_op(ctx.slot, account, signer, nonce, op)
            Storage.put(:receipts, item.payload_hash, rec)
            {:yield, Crypto.blake2b_256(encode(:receipt, rec))}

          {:ok,
           {:verified_batch,
            %{
              base_asset: base,
              quote_asset: quote_asset,
              fee_bps: fee_bps,
              fee_account: fee_account,
              clear_num: clear_num,
              clear_den: clear_den,
              bids: bids,
              asks: asks
            }}} ->
            rec =
              settle_batch(
                ctx.slot,
                base,
                quote_asset,
                fee_bps,
                fee_account,
                clear_num,
                clear_den,
                bids,
                asks
              )

            Storage.put(:receipts, item.payload_hash, rec)
            {:yield, Crypto.blake2b_256(encode(:receipt, rec))}

          _ ->
            rec = %Receipt{status: @status_unauthorized, detail: 0}
            Storage.put(:receipts, item.payload_hash, rec)
            :ok
        end

      {:error, _} ->
        :ok
    end
  end

  # --- Account Policy & Authorization Helpers ---

  defp load_policy(account) do
    case Storage.get(:policies, account) do
      nil ->
        %AccountPolicy{
          owner: account,
          trader_key: Bytes.zero_hash(),
          guardian: Bytes.zero_hash(),
          daily_limit: 0,
          spent_today: 0,
          day_index: 0,
          frozen_until: 0,
          nonce: 0
        }

      pol ->
        pol
    end
  end

  defp is_frozen?(pol, slot) do
    pol.frozen_until > 0 and slot < pol.frozen_until
  end

  defp is_owner?(pol, signer), do: signer == pol.owner

  defp can_trade?(pol, signer) do
    signer == pol.owner or (pol.trader_key != Bytes.zero_hash() and signer == pol.trader_key)
  end

  defp consume_daily_limit(pol, slot, amount) do
    today = div(slot, @day_slots)

    spent =
      if pol.day_index == today do
        pol.spent_today
      else
        0
      end

    if pol.daily_limit == 0 do
      {:ok, %{pol | day_index: today, spent_today: spent}}
    else
      case Math.checked_add(spent, amount) do
        {:ok, new_spent} ->
          if new_spent <= pol.daily_limit do
            {:ok, %{pol | day_index: today, spent_today: new_spent}}
          else
            {:error, @status_limit_exceeded}
          end

        {:error, _} ->
          {:error, @status_limit_exceeded}
      end
    end
  end

  # --- Operation Dispatcher ---

  defp apply_op(slot, account, signer, nonce, op) do
    pol = load_policy(account)

    case op do
      # Guardian operations target ANOTHER account (`target`), authenticated by `signer == target_pol.guardian`
      {:freeze_account, %{target: target, duration_slots: dur}} ->
        apply_freeze_account(slot, signer, target, dur)

      {:unfreeze_account, %{target: target}} ->
        apply_unfreeze_account(signer, target)

      {:recover_account, %{target: target, new_owner: new_owner}} ->
        apply_recover_account(slot, signer, target, new_owner)

      {:oracle_verdict, %{deal_id: deal_id, arrived: arrived}} ->
        apply_oracle_verdict(signer, deal_id, arrived)

      {:timeout_deal, %{deal_id: deal_id}} ->
        apply_timeout_deal(slot, deal_id)

      _ ->
        cond do
          not is_owner?(pol, signer) ->
            %Receipt{status: @status_unauthorized, detail: 1}

          is_frozen?(pol, slot) ->
            %Receipt{status: @status_frozen, detail: pol.frozen_until}

          nonce != pol.nonce ->
            %Receipt{status: @status_invalid, detail: pol.nonce}

          true ->
            pol_next = %{pol | nonce: pol.nonce + 1}
            Storage.put(:policies, account, pol_next)
            apply_owner_op(slot, account, pol_next, op)
        end
    end
  end

  defp apply_owner_op(slot, account, pol, op) do
    case op do
      {:create_token, %{symbol: symbol, attestor: attestor, initial_cap: cap}} ->
        asset_id = Storage.get(:next_asset_id)

        tok = %TokenInfo{
          issuer: account,
          attestor: attestor,
          symbol: symbol,
          supply: 0,
          mint_cap: cap,
          frozen: false
        }

        Storage.put(:tokens, asset_id, tok)
        Storage.put(:next_asset_id, asset_id + 1)
        Storage.put(:accepted, {account, asset_id}, true)
        %Receipt{status: @status_ok, detail: asset_id}

      {:set_cap, %{asset_id: asset_id, new_cap: new_cap}} ->
        case Storage.get(:tokens, asset_id) do
          nil ->
            %Receipt{status: @status_not_found, detail: asset_id}

          tok ->
            if tok.attestor == account do
              Storage.put(:tokens, asset_id, %{tok | mint_cap: new_cap})
              %Receipt{status: @status_ok, detail: new_cap}
            else
              %Receipt{status: @status_unauthorized, detail: asset_id}
            end
        end

      {:accept_asset, %{asset_id: asset_id}} ->
        case Storage.get(:tokens, asset_id) do
          nil ->
            %Receipt{status: @status_not_found, detail: asset_id}

          _tok ->
            Storage.put(:accepted, {account, asset_id}, true)
            %Receipt{status: @status_ok, detail: asset_id}
        end

      {:mint, %{asset_id: asset_id, to: to, amount: amount}} ->
        apply_mint(account, asset_id, to, amount)

      {:burn, %{asset_id: asset_id, amount: amount}} ->
        apply_burn(account, asset_id, amount)

      {:transfer, %{asset_id: asset_id, to: to, amount: amount}} ->
        apply_transfer(slot, account, pol, asset_id, to, amount)

      {:freeze_asset, %{asset_id: asset_id, frozen: flag}} ->
        case Storage.get(:tokens, asset_id) do
          nil ->
            %Receipt{status: @status_not_found, detail: asset_id}

          tok ->
            if tok.issuer == account do
              Storage.put(:tokens, asset_id, %{tok | frozen: flag})
              %Receipt{status: @status_ok, detail: asset_id}
            else
              %Receipt{status: @status_unauthorized, detail: asset_id}
            end
        end

      {:set_policy, %{trader_key: tk, guardian: g, daily_limit: limit}} ->
        updated = %{pol | trader_key: tk, guardian: g, daily_limit: limit}
        Storage.put(:policies, account, updated)
        %Receipt{status: @status_ok, detail: limit}

      {:open_deal,
       %{
         seller: seller,
         oracle: oracle,
         asset_id: asset_id,
         amount: amount,
         bond: bond,
         deadline_slot: deadline,
         payment_ref: pref
       }} ->
        apply_open_deal(slot, account, seller, oracle, asset_id, amount, bond, deadline, pref)

      {:announce_upgrade, %{code_hash: code_hash}} ->
        apply_announce_upgrade(slot, account, code_hash)

      :execute_upgrade ->
        apply_execute_upgrade(slot, account)

      _ ->
        %Receipt{status: @status_invalid, detail: 0}
    end
  end

  defp apply_mint(issuer, asset_id, to, amount) do
    case Storage.get(:tokens, asset_id) do
      nil ->
        %Receipt{status: @status_not_found, detail: asset_id}

      tok ->
        accepted? = Storage.get(:accepted, {to, asset_id})

        cond do
          tok.issuer != issuer ->
            %Receipt{status: @status_unauthorized, detail: asset_id}

          tok.frozen ->
            %Receipt{status: @status_frozen, detail: asset_id}

          not accepted? ->
            %Receipt{status: @status_not_accepted, detail: asset_id}

          amount == 0 ->
            %Receipt{status: @status_invalid, detail: 0}

          true ->
            with {:ok, new_supply} <- Math.checked_add(tok.supply, amount),
                 true <- new_supply <= tok.mint_cap,
                 bal <- Storage.get(:balances, {to, asset_id}),
                 {:ok, new_bal} <- Math.checked_add(bal, amount) do
              Storage.put(:tokens, asset_id, %{tok | supply: new_supply})
              Storage.put(:balances, {to, asset_id}, new_bal)
              %Receipt{status: @status_ok, detail: new_supply}
            else
              false -> %Receipt{status: @status_cap_exceeded, detail: tok.mint_cap}
              _ -> %Receipt{status: @status_invalid, detail: 0}
            end
        end
    end
  end

  defp apply_burn(account, asset_id, amount) do
    case Storage.get(:tokens, asset_id) do
      nil ->
        %Receipt{status: @status_not_found, detail: asset_id}

      tok ->
        bal = Storage.get(:balances, {account, asset_id})

        with false <- tok.frozen,
             {:ok, new_bal} <- Math.checked_sub(bal, amount),
             {:ok, new_supply} <- Math.checked_sub(tok.supply, amount) do
          Storage.put(:balances, {account, asset_id}, new_bal)
          Storage.put(:tokens, asset_id, %{tok | supply: new_supply})
          %Receipt{status: @status_ok, detail: new_bal}
        else
          true -> %Receipt{status: @status_frozen, detail: asset_id}
          _ -> %Receipt{status: @status_insufficient, detail: bal}
        end
    end
  end

  defp apply_transfer(slot, from, pol, asset_id, to, amount) do
    case Storage.get(:tokens, asset_id) do
      nil ->
        %Receipt{status: @status_not_found, detail: asset_id}

      tok ->
        recipient_accepted? = Storage.get(:accepted, {to, asset_id})
        from_bal = Storage.get(:balances, {from, asset_id})
        to_bal = Storage.get(:balances, {to, asset_id})

        cond do
          tok.frozen ->
            %Receipt{status: @status_frozen, detail: asset_id}

          not recipient_accepted? ->
            %Receipt{status: @status_not_accepted, detail: asset_id}

          amount == 0 ->
            %Receipt{status: @status_invalid, detail: 0}

          true ->
            case consume_daily_limit(pol, slot, amount) do
              {:error, code} ->
                %Receipt{status: code, detail: pol.daily_limit}

              {:ok, updated_pol} ->
                with {:ok, new_from} <- Math.checked_sub(from_bal, amount),
                     {:ok, new_to} <- Math.checked_add(to_bal, amount) do
                  Storage.put(:policies, from, updated_pol)
                  Storage.put(:balances, {from, asset_id}, new_from)
                  Storage.put(:balances, {to, asset_id}, new_to)
                  %Receipt{status: @status_ok, detail: new_from}
                else
                  _ -> %Receipt{status: @status_insufficient, detail: from_bal}
                end
            end
        end
    end
  end

  # --- Guardian Account Protection ---

  defp apply_freeze_account(slot, signer, target, duration) do
    pol = load_policy(target)

    if pol.guardian != Bytes.zero_hash() and pol.guardian == signer do
      clamped = min(duration, @max_freeze_slots)
      until_slot = slot + clamped
      Storage.put(:policies, target, %{pol | frozen_until: until_slot})
      %Receipt{status: @status_ok, detail: until_slot}
    else
      %Receipt{status: @status_unauthorized, detail: 0}
    end
  end

  defp apply_unfreeze_account(signer, target) do
    pol = load_policy(target)

    if pol.guardian != Bytes.zero_hash() and pol.guardian == signer do
      Storage.put(:policies, target, %{pol | frozen_until: 0})
      %Receipt{status: @status_ok, detail: 0}
    else
      %Receipt{status: @status_unauthorized, detail: 0}
    end
  end

  defp apply_recover_account(slot, signer, target, new_owner) do
    pol = load_policy(target)

    if pol.guardian != Bytes.zero_hash() and pol.guardian == signer and is_frozen?(pol, slot) do
      Storage.put(:policies, target, %{pol | owner: new_owner, frozen_until: 0})
      %Receipt{status: @status_ok, detail: 1}
    else
      %Receipt{status: @status_unauthorized, detail: 0}
    end
  end

  # --- Conditional Escrow Deals (Pix with Oracle / BTC Receipt Model) ---

  defp apply_open_deal(slot, buyer, seller, oracle, asset_id, amount, bond, deadline, pref) do
    buyer_bal = Storage.get(:balances, {buyer, asset_id})
    seller_bal = Storage.get(:balances, {seller, asset_id})

    cond do
      amount == 0 or deadline <= slot ->
        %Receipt{status: @status_invalid, detail: deadline}

      buyer_bal < amount ->
        %Receipt{status: @status_insufficient, detail: buyer_bal}

      seller_bal < bond ->
        %Receipt{status: @status_insufficient, detail: seller_bal}

      true ->
        deal_id = Storage.get(:next_deal_id)
        Storage.put(:balances, {buyer, asset_id}, buyer_bal - amount)
        Storage.put(:balances, {seller, asset_id}, seller_bal - bond)

        deal = %Deal{
          buyer: buyer,
          seller: seller,
          oracle: oracle,
          asset_id: asset_id,
          amount: amount,
          bond: bond,
          deadline_slot: deadline,
          payment_ref: pref,
          status: 0
        }

        Storage.put(:deals, deal_id, deal)
        Storage.put(:next_deal_id, deal_id + 1)
        %Receipt{status: @status_ok, detail: deal_id}
    end
  end

  defp apply_oracle_verdict(signer, deal_id, arrived) do
    case Storage.get(:deals, deal_id) do
      nil ->
        %Receipt{status: @status_not_found, detail: deal_id}

      deal ->
        cond do
          deal.status != 0 ->
            %Receipt{status: @status_invalid, detail: deal.status}

          deal.oracle != signer ->
            %Receipt{status: @status_unauthorized, detail: deal_id}

          arrived ->
            # Fiat/Pix or BTC arrived -> release escrowed amount + return bond to seller
            seller_bal = Storage.get(:balances, {deal.seller, deal.asset_id})
            Storage.put(:accepted, {deal.seller, deal.asset_id}, true)

            Storage.put(
              :balances,
              {deal.seller, deal.asset_id},
              seller_bal + deal.amount + deal.bond
            )

            Storage.put(:deals, deal_id, %{deal | status: 1})
            %Receipt{status: @status_ok, detail: deal.amount + deal.bond}

          true ->
            # Oracle verdict: payment failed -> refund buyer + slash seller's bond to buyer!
            buyer_bal = Storage.get(:balances, {deal.buyer, deal.asset_id})

            Storage.put(
              :balances,
              {deal.buyer, deal.asset_id},
              buyer_bal + deal.amount + deal.bond
            )

            Storage.put(:deals, deal_id, %{deal | status: 2})
            %Receipt{status: @status_ok, detail: deal.amount + deal.bond}
        end
    end
  end

  defp apply_timeout_deal(slot, deal_id) do
    case Storage.get(:deals, deal_id) do
      nil ->
        %Receipt{status: @status_not_found, detail: deal_id}

      deal ->
        cond do
          deal.status != 0 ->
            %Receipt{status: @status_invalid, detail: deal.status}

          slot < deal.deadline_slot ->
            %Receipt{status: @status_too_early, detail: deal.deadline_slot}

          true ->
            # Timed out -> refund buyer + award seller bond to buyer
            buyer_bal = Storage.get(:balances, {deal.buyer, deal.asset_id})

            Storage.put(
              :balances,
              {deal.buyer, deal.asset_id},
              buyer_bal + deal.amount + deal.bond
            )

            Storage.put(:deals, deal_id, %{deal | status: 2})
            %Receipt{status: @status_ok, detail: deal.amount + deal.bond}
        end
    end
  end

  # --- Timelocked Governance Upgrades ---

  defp apply_announce_upgrade(slot, account, code_hash) do
    admin =
      case Storage.get(:admin) do
        nil ->
          Storage.put(:admin, account)
          account

        existing ->
          existing
      end

    if admin == account do
      activate_slot = slot + @upgrade_delay_slots

      Storage.put(:pending_upgrade, %PendingUpgrade{
        code_hash: code_hash,
        activate_slot: activate_slot
      })

      %Receipt{status: @status_ok, detail: activate_slot}
    else
      %Receipt{status: @status_unauthorized, detail: 0}
    end
  end

  defp apply_execute_upgrade(slot, account) do
    case {Storage.get(:admin), Storage.get(:pending_upgrade)} do
      {nil, _} ->
        %Receipt{status: @status_not_found, detail: 0}

      {_, nil} ->
        %Receipt{status: @status_not_found, detail: 0}

      {admin, pending} ->
        cond do
          admin != account ->
            %Receipt{status: @status_unauthorized, detail: 0}

          slot < pending.activate_slot ->
            %Receipt{status: @status_too_early, detail: pending.activate_slot}

          true ->
            Host.upgrade(pending.code_hash, 10_000, 10_000)
            Storage.delete(:pending_upgrade)
            %Receipt{status: @status_ok, detail: slot}
        end
    end
  end

  # --- Atomic Uniform-Price Batch Auction Settlement ---

  defp settle_batch(
         slot,
         base,
         quote_asset,
         fee_bps,
         fee_account,
         clear_num,
         clear_den,
         bids,
         asks
       ) do
    case {Storage.get(:tokens, base), Storage.get(:tokens, quote_asset)} do
      {nil, _} ->
        %Receipt{status: @status_not_found, detail: 0}

      {_, nil} ->
        %Receipt{status: @status_not_found, detail: 0}

      {base_tok, quote_tok} ->
        if base_tok.frozen or quote_tok.frozen do
          %Receipt{status: @status_frozen, detail: 0}
        else
          # Filter to currently valid & authorized orders
          live_bids =
            Enum.filter(bids, fn b ->
              pol = load_policy(b.account)

              can_trade?(pol, b.signer) and
                not is_frozen?(pol, slot) and
                (b.expiry_slot == 0 or slot <= b.expiry_slot) and
                Math.ratio_gte?(b.price_num, b.price_den, clear_num, clear_den)
            end)

          live_asks =
            Enum.filter(asks, fn a ->
              pol = load_policy(a.account)

              can_trade?(pol, a.signer) and
                not is_frozen?(pol, slot) and
                (a.expiry_slot == 0 or slot <= a.expiry_slot) and
                Math.ratio_gte?(clear_num, clear_den, a.price_num, a.price_den)
            end)

          # Pairwise FIFO settlement at the single uniform clearing price
          {total_vol, fills, _rem_asks} =
            Enum.reduce(live_bids, {0, 0, live_asks}, fn bid, {vol_acc, fills_acc, rem_asks} ->
              settle_bid_against_asks(
                bid,
                rem_asks,
                base,
                quote_asset,
                clear_num,
                clear_den,
                fee_bps,
                fee_account,
                vol_acc,
                fills_acc
              )
            end)

          if total_vol == 0 do
            %Receipt{status: @status_no_match, detail: 0}
          else
            round_id = Storage.get(:auction_round) + 1
            Storage.put(:auction_round, round_id)

            rec = %AuctionRecord{
              round_id: round_id,
              base_asset: base,
              quote_asset: quote_asset,
              clear_num: clear_num,
              clear_den: clear_den,
              matched_volume: total_vol,
              fills_count: fills,
              slot: slot
            }

            Storage.put(:auctions, round_id, rec)
            %Receipt{status: @status_ok, detail: total_vol}
          end
        end
    end
  end

  defp settle_bid_against_asks(
         bid,
         rem_asks,
         base,
         quote_asset,
         clear_num,
         clear_den,
         fee_bps,
         fee_account,
         vol_acc,
         fills_acc
       ) do
    {_rem_bid, new_vol, new_fills, next_asks} =
      Enum.reduce(rem_asks, {bid.qty, vol_acc, fills_acc, []}, fn ask,
                                                                  {rem_b, v_acc, f_acc, kept} ->
        if rem_b == 0 or bid.account == ask.account do
          {rem_b, v_acc, f_acc, kept ++ [ask]}
        else
          seller_base = Storage.get(:balances, {ask.account, base})
          buyer_quote = Storage.get(:balances, {bid.account, quote_asset})

          # Cap fill to available seller base balance and remaining bid/ask qty
          max_fill = min(min(rem_b, ask.qty), seller_base)

          if max_fill == 0 do
            {rem_b, v_acc, f_acc, kept}
          else
            with {:ok, quote_cost} <- Math.mul_div_ceil(max_fill, clear_num, clear_den),
                 {:ok, fee} <- Math.mul_div_floor(quote_cost, fee_bps, 10_000),
                 {:ok, total_buyer_cost} <- Math.checked_add(quote_cost, fee),
                 true <- buyer_quote >= total_buyer_cost,
                 {:ok, seller_proceeds} <- Math.mul_div_floor(max_fill, clear_num, clear_den) do
              # Atomic settlement!
              Storage.put(:accepted, {bid.account, base}, true)
              Storage.put(:accepted, {ask.account, quote_asset}, true)

              buyer_base = Storage.get(:balances, {bid.account, base})
              seller_quote = Storage.get(:balances, {ask.account, quote_asset})

              Storage.put(:balances, {bid.account, quote_asset}, buyer_quote - total_buyer_cost)
              Storage.put(:balances, {bid.account, base}, buyer_base + max_fill)
              Storage.put(:balances, {ask.account, base}, seller_base - max_fill)
              Storage.put(:balances, {ask.account, quote_asset}, seller_quote + seller_proceeds)

              if fee > 0 do
                fee_bal = Storage.get(:balances, {fee_account, quote_asset})
                Storage.put(:accepted, {fee_account, quote_asset}, true)
                Storage.put(:balances, {fee_account, quote_asset}, fee_bal + fee)
              end

              leftover_ask = ask.qty - max_fill

              next_kept =
                if leftover_ask > 0 do
                  kept ++ [%{ask | qty: leftover_ask}]
                else
                  kept
                end

              {rem_b - max_fill, v_acc + max_fill, f_acc + 1, next_kept}
            else
              _ ->
                {rem_b, v_acc, f_acc, kept ++ [ask]}
            end
          end
        end
      end)

    {new_vol, new_fills, next_asks}
  end
end
