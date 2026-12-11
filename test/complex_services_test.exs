defmodule JamixirSDK.ComplexServicesTest do
  use ExUnit.Case, async: true
  use JamixirSDK.Test

  alias JamixirSDK.Examples.{
    AmmPoolService,
    DaoGovernanceService,
    EscrowService,
    JamXService
  }

  alias JamixirSDK.Examples.JamXService.{Order, SignedOrder}

  defp sign_op(sim, account, {signer_pub, signer_seed}, nonce, op) do
    msg = JamXService.op_signing_message(sim.service_id, account, nonce, op)
    sig = Crypto.ed25519_sign(signer_seed, msg)

    JamXService.encode(
      :payload,
      {:signed_op, %{account: account, signer: signer_pub, nonce: nonce, op: op, sig: sig}}
    )
  end

  defp sign_order(sim, {signer_pub, signer_seed}, %Order{} = order) do
    order = %{order | signer: signer_pub}
    msg = JamXService.order_signing_message(sim.service_id, order)
    sig = Crypto.ed25519_sign(signer_seed, msg)
    %SignedOrder{order: order, sig: sig}
  end

  describe "JamXService — Full Non-Custodial Exchange" do
    test "issuer tokens with attestor cap, opt-in acceptance, batch auction, Pix escrow, and guardian freeze" do
      bank = {bank_pub, _} = Crypto.dev_keypair("bank")
      attestor = {att_pub, _} = Crypto.dev_keypair("attestor")
      alice = {alice_pub, _} = Crypto.dev_keypair("alice")
      bob = {bob_pub, _} = Crypto.dev_keypair("bob")
      guardian = {guard_pub, _} = Crypto.dev_keypair("guardian")
      oracle = {oracle_pub, _} = Crypto.dev_keypair("oracle")
      {fee_pub, _} = Crypto.dev_keypair("fees")

      sim = start_service(JamXService, service_id: 7, slot: 100)

      # 1. Bank creates BRL (asset 1) and BTC (asset 2) with attestor mint cap
      {:ok, r1, sim} =
        submit(
          sim,
          sign_op(
            sim,
            bank_pub,
            bank,
            0,
            {:create_token, %{symbol: "BRL", attestor: att_pub, initial_cap: 100_000}}
          )
        )

      assert storage_get(sim, :receipts, r1.payload_hash).status == 0
      assert storage_get(sim, :tokens, 1).symbol == "BRL"

      {:ok, _, sim} =
        submit(
          sim,
          sign_op(
            sim,
            bank_pub,
            bank,
            1,
            {:create_token, %{symbol: "BTC", attestor: att_pub, initial_cap: 1_000}}
          )
        )

      assert storage_get(sim, :tokens, 2).symbol == "BTC"

      # 2. Mint to Alice BEFORE she opts in -> refused (status 6 = not_accepted)!
      {:ok, r_unacc, sim} =
        submit(
          sim,
          sign_op(sim, bank_pub, bank, 2, {:mint, %{asset_id: 1, to: alice_pub, amount: 50_000}})
        )

      assert storage_get(sim, :receipts, r_unacc.payload_hash).status == 6

      # 3. Alice accepts BRL, Bob accepts BTC
      {:ok, _, sim} =
        submit(sim, sign_op(sim, alice_pub, alice, 0, {:accept_asset, %{asset_id: 1}}))

      {:ok, _, sim} = submit(sim, sign_op(sim, bob_pub, bob, 0, {:accept_asset, %{asset_id: 2}}))

      # 4. Mint over cap (200_000 > 100_000) -> refused (status 4 = cap_exceeded)!
      {:ok, r_cap, sim} =
        submit(
          sim,
          sign_op(sim, bank_pub, bank, 3, {:mint, %{asset_id: 1, to: alice_pub, amount: 200_000}})
        )

      assert storage_get(sim, :receipts, r_cap.payload_hash).status == 4

      # 5. Valid mints: 50_000 BRL to Alice, 100 BTC to Bob
      {:ok, _, sim} =
        submit(
          sim,
          sign_op(sim, bank_pub, bank, 4, {:mint, %{asset_id: 1, to: alice_pub, amount: 50_000}})
        )

      {:ok, _, sim} =
        submit(
          sim,
          sign_op(sim, bank_pub, bank, 5, {:mint, %{asset_id: 2, to: bob_pub, amount: 100}})
        )

      assert storage_get(sim, :balances, {alice_pub, 1}) == 50_000
      assert storage_get(sim, :balances, {bob_pub, 2}) == 100

      # 6. Uniform-Price Batch Auction (base = BTC #2, quote = BRL #1)
      # Alice bids 10 BTC @ 520 BRL/BTC; Bob asks 10 BTC @ 480 BRL/BTC
      # Uniform clearing price midpoint = (520 + 480) / 2 = 500 BRL/BTC!
      bid =
        sign_order(sim, alice, %Order{
          account: alice_pub,
          nonce: 1,
          side: 0,
          base_asset: 2,
          quote_asset: 1,
          qty: 10,
          price_num: 520,
          price_den: 1,
          expiry_slot: 1000
        })

      ask =
        sign_order(sim, bob, %Order{
          account: bob_pub,
          nonce: 1,
          side: 1,
          base_asset: 2,
          quote_asset: 1,
          qty: 10,
          price_num: 480,
          price_den: 1,
          expiry_slot: 1000
        })

      batch_payload =
        JamXService.encode(
          :payload,
          {:batch_auction,
           %{
             base_asset: 2,
             quote_asset: 1,
             fee_bps: 20,
             fee_account: fee_pub,
             orders: [bid, ask]
           }}
        )

      {:ok, r_batch, sim} = submit(sim, batch_payload)
      assert storage_get(sim, :receipts, r_batch.payload_hash).status == 0
      assert storage_get(sim, :auction_round) == 1

      auction = storage_get(sim, :auctions, 1)
      # Midpoint 1000/2 = 500 BRL/BTC
      assert auction.clear_num * 1 == 500 * auction.clear_den
      assert auction.matched_volume == 10
      assert auction.fills_count == 1

      # Alice paid 10 * 500 = 5000 BRL + 0.20% fee (10 BRL) = 5010 BRL, received 10 BTC!
      assert storage_get(sim, :balances, {alice_pub, 1}) == 50_000 - 5_010
      assert storage_get(sim, :balances, {alice_pub, 2}) == 10
      # Bob sold 10 BTC, received 5000 BRL!
      assert storage_get(sim, :balances, {bob_pub, 2}) == 90
      assert storage_get(sim, :balances, {bob_pub, 1}) == 5_000
      # Fee account received 10 BRL!
      assert storage_get(sim, :balances, {fee_pub, 1}) == 10

      # 7. Conditional Pix Escrow Deal with Oracle verdict
      # Alice opens deal for 2000 BRL with Bob (seller bond 500 BRL)
      {:ok, r_deal, sim} =
        submit(
          sim,
          sign_op(
            sim,
            alice_pub,
            alice,
            1,
            {:open_deal,
             %{
               seller: bob_pub,
               oracle: oracle_pub,
               asset_id: 1,
               amount: 2_000,
               bond: 500,
               deadline_slot: 500,
               payment_ref: Crypto.blake2b_256("pix-e2e-123")
             }}
          )
        )

      assert storage_get(sim, :receipts, r_deal.payload_hash).status == 0
      assert storage_get(sim, :deals, 1).status == 0

      # Oracle attests Pix arrived -> Bob receives 2000 + 500 bond!
      {:ok, r_verdict, sim} =
        submit(
          sim,
          sign_op(sim, oracle_pub, oracle, 0, {:oracle_verdict, %{deal_id: 1, arrived: true}})
        )

      assert storage_get(sim, :receipts, r_verdict.payload_hash).status == 0
      assert storage_get(sim, :deals, 1).status == 1
      assert storage_get(sim, :balances, {bob_pub, 1}) == 5_000 - 500 + 2_500

      # 8. Bank-Grade Account Security: daily limit + guardian emergency freeze!
      {:ok, _, sim} =
        submit(
          sim,
          sign_op(
            sim,
            alice_pub,
            alice,
            2,
            {:set_policy,
             %{trader_key: Bytes.zero_hash(), guardian: guard_pub, daily_limit: 1_000}}
          )
        )

      # Transfer 5000 exceeds daily limit 1000 -> refused (status 5 = limit_exceeded)!
      {:ok, r_lim, sim} =
        submit(
          sim,
          sign_op(
            sim,
            alice_pub,
            alice,
            3,
            {:transfer, %{asset_id: 1, to: bob_pub, amount: 5_000}}
          )
        )

      assert storage_get(sim, :receipts, r_lim.payload_hash).status == 5

      # Guardian freezes Alice -> even 100 BRL transfer is blocked (status 2 = frozen)!
      {:ok, _, sim} =
        submit(
          sim,
          sign_op(
            sim,
            guard_pub,
            guardian,
            0,
            {:freeze_account, %{target: alice_pub, duration_slots: 1000}}
          )
        )

      {:ok, r_frz, sim} =
        submit(
          sim,
          sign_op(sim, alice_pub, alice, 4, {:transfer, %{asset_id: 1, to: bob_pub, amount: 100}})
        )

      assert storage_get(sim, :receipts, r_frz.payload_hash).status == 2

      # Attestor raises cap cleanly
      {:ok, r_att, sim} =
        submit(
          sim,
          sign_op(sim, att_pub, attestor, 0, {:set_cap, %{asset_id: 1, new_cap: 500_000}})
        )

      assert storage_get(sim, :receipts, r_att.payload_hash).status == 0
      assert storage_get(sim, :tokens, 1).mint_cap == 500_000
    end

    test "rejects forged Ed25519 signatures right in refine" do
      {alice_pub, _} = Crypto.dev_keypair("alice")
      {_bob_pub, bob_seed} = Crypto.dev_keypair("bob")
      sim = start_service(JamXService, service_id: 7)

      op = {:accept_asset, %{asset_id: 1}}
      msg = JamXService.op_signing_message(7, alice_pub, 0, op)
      forged_sig = Crypto.ed25519_sign(bob_seed, msg)

      bad_payload =
        JamXService.encode(
          :payload,
          {:signed_op,
           %{account: alice_pub, signer: alice_pub, nonce: 0, op: op, sig: forged_sig}}
        )

      {:ok, out, _} = refine(sim, bad_payload)
      assert {:ok, :rejected} = JamXService.decode(:verified_record, out)
    end
  end

  describe "AmmPoolService" do
    test "adds liquidity, swaps with 0.30% fee & slippage guard, and removes liquidity" do
      lp = Crypto.blake2b_256("lp")
      trader = Crypto.blake2b_256("trader")
      sim = start_service(AmmPoolService)

      # Initial LP: 10_000 A and 40_000 B -> isqrt(400_000_000) = 20_000 shares
      {:ok, _, sim} =
        submit(
          sim,
          AmmPoolService.encode(
            :action,
            {:add_liquidity, %{provider: lp, amount_a: 10_000, amount_b: 40_000}}
          )
        )

      pool = storage_get(sim, :pool)
      assert pool.reserve_a == 10_000
      assert pool.reserve_b == 40_000
      assert pool.total_shares == 20_000
      assert storage_get(sim, :lp_shares, lp) == 20_000

      # Swap 1_000 A -> B (0.3% fee -> eff_in = 997 -> out = floor(997 * 40000 / 10997) = 3626)
      {:ok, _, sim} =
        submit(
          sim,
          AmmPoolService.encode(
            :action,
            {:swap_a_for_b, %{trader: trader, amount_in: 1_000, min_out: 3_600}}
          )
        )

      assert storage_get(sim, :last_output, trader) == 3_626
      assert storage_get(sim, :pool).swap_count == 1

      # Remove half the shares (10_000)
      {:ok, _, sim} =
        submit(
          sim,
          AmmPoolService.encode(:action, {:remove_liquidity, %{provider: lp, shares: 10_000}})
        )

      assert storage_get(sim, :lp_shares, lp) == 10_000
      assert storage_get(sim, :pool).total_shares == 10_000
    end
  end

  describe "DaoGovernanceService" do
    test "creates proposal, votes with quorum, and executes Host.transfer payout" do
      alice = Crypto.blake2b_256("alice")
      bob = Crypto.blake2b_256("bob")
      sim = start_service(DaoGovernanceService, slot: 10, balance: 1_000_000)

      {:ok, _, sim} =
        submit(
          sim,
          DaoGovernanceService.encode(
            :action,
            {:grant_voting_power, %{member: alice, weight: 80}}
          )
        )

      {:ok, _, sim} =
        submit(
          sim,
          DaoGovernanceService.encode(:action, {:grant_voting_power, %{member: bob, weight: 50}})
        )

      {:ok, _, sim} =
        submit(
          sim,
          DaoGovernanceService.encode(
            :action,
            {:propose, %{proposer: alice, recipient_service: 42, amount: 25_000, memo: "grant-1"}}
          )
        )

      {:ok, _, sim} =
        submit(
          sim,
          DaoGovernanceService.encode(
            :action,
            {:vote, %{proposal_id: 1, voter: alice, support: true}}
          )
        )

      {:ok, _, sim} =
        submit(
          sim,
          DaoGovernanceService.encode(
            :action,
            {:vote, %{proposal_id: 1, voter: bob, support: true}}
          )
        )

      # Execute after voting deadline (slot 10 + 100 = 110 -> run at slot 120)
      {:ok, res, sim} =
        submit(sim, DaoGovernanceService.encode(:action, {:execute, %{proposal_id: 1}}),
          slot: 120
        )

      assert storage_get(sim, :proposals, 1).executed == true
      assert length(res.transfers) == 1
      [tx] = res.transfers
      assert tx.destination == 42
      assert tx.amount == 25_000
    end
  end

  describe "EscrowService" do
    test "verifies arbiter Ed25519 signature in refine and pays out seller in accumulate" do
      {arbiter_pub, arbiter_seed} = Crypto.dev_keypair("arbiter")
      sim = start_service(EscrowService, service_id: 5, slot: 50, balance: 500_000)

      {:ok, _, sim} =
        submit(
          sim,
          EscrowService.encode(
            :command,
            {:create,
             %{
               buyer_service: 10,
               seller_service: 20,
               arbiter_pubkey: arbiter_pub,
               amount: 100_000,
               deadline_slot: 200
             }}
          )
        )

      assert storage_get(sim, :escrows, 1).status == 0

      msg = EscrowService.resolve_message(5, 1, true)
      sig = Crypto.ed25519_sign(arbiter_seed, msg)

      {:ok, res, sim} =
        submit(
          sim,
          EscrowService.encode(
            :command,
            {:resolve,
             %{escrow_id: 1, release_to_seller: true, arbiter_pubkey: arbiter_pub, sig: sig}}
          )
        )

      assert storage_get(sim, :escrows, 1).status == 1
      assert [%{destination: 20, amount: 100_000}] = res.transfers
    end
  end
end
