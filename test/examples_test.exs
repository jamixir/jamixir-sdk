defmodule JamixirSDK.ExamplesTest do
  use ExUnit.Case, async: true
  use JamixirSDK.Test

  alias JamixirSDK.Examples.{
    AllowListAuthorizer,
    CounterService,
    HashChainService,
    TokenService
  }

  alias JamixirSDK.Examples.TokenService.Account

  describe "HashChainService (GP v0.8.1 reference vector)" do
    test "hashes 'hello jam' 1000 rounds, stores under raw payload_hash, and yields digest" do
      sim = start_service(HashChainService)

      {:ok, res, sim} = submit(sim, "hello jam")

      expected_output =
        Base.decode16!("b6ba2c4f8af4c504711a66f5f39921c8222da18e55de018a9911233237e21ed4",
          case: :lower
        )

      expected_key =
        Base.decode16!("d582eb39b397d24e5d14d935fbc08ffe533ed47fd559ee697c6669e6547ba461",
          case: :lower
        )

      assert res.refine_output == expected_output
      assert res.payload_hash == expected_key
      assert res.yielded == expected_output

      # Verified both via typed table API AND raw KV store (prefix: :none)!
      assert storage_get(sim, :hashes, expected_key) == expected_output
      assert storage_raw(sim, expected_key) == expected_output
    end
  end

  describe "CounterService" do
    test "handles increment, decrement, set, reset, and incoming transfers" do
      sim = start_service(CounterService, slot: 10)
      assert storage_get(sim, :count) == 0

      {:ok, res1, sim} = submit(sim, CounterService.encode(:action, {:increment, 15}))
      assert storage_get(sim, :count) == 15
      assert storage_get(sim, :last_slot) == 10
      assert res1.yielded == Crypto.blake2b_256(Bytes.from_u64_le(15))

      {:ok, _res2, sim} = submit(sim, CounterService.encode(:action, {:decrement, 4}))
      assert storage_get(sim, :count) == 11

      # Saturating subtraction never underflows
      {:ok, _res3, sim} = submit(sim, CounterService.encode(:action, {:decrement, 1000}))
      assert storage_get(sim, :count) == 0

      {:ok, _res4, sim} = submit(sim, CounterService.encode(:action, {:set, 777}))
      assert storage_get(sim, :count) == 777

      {:ok, _yielded, sim} = send_transfer(sim, 99, 50_000, "funding")
      assert storage_get(sim, :total_received) == 50_000

      {:ok, res5, sim} = submit(sim, CounterService.encode(:action, :reset))
      assert storage_get(sim, :count) == 0
      assert res5.yielded == Bytes.zero_hash()
    end
  end

  describe "TokenService" do
    test "mints, transfers, freezes/unfreezes, burns, and rejects invalid operations" do
      alice = Crypto.blake2b_256("alice")
      bob = Crypto.blake2b_256("bob")

      sim = start_service(TokenService)
      assert storage_get(sim, :total_supply) == 0

      # Mint 1000 to Alice
      {:ok, _res, sim} =
        submit(sim, TokenService.encode(:action, {:mint, %{to: alice, amount: 1_000}}))

      assert storage_get(sim, :total_supply) == 1_000

      assert storage_get(sim, :accounts, alice) == %Account{
               balance: 1_000,
               nonce: 1,
               frozen: false
             }

      # Transfer 350 from Alice to Bob
      {:ok, _res, sim} =
        submit(
          sim,
          TokenService.encode(:action, {:transfer, %{from: alice, to: bob, amount: 350}})
        )

      assert storage_get(sim, :accounts, alice) == %Account{balance: 650, nonce: 2, frozen: false}
      assert storage_get(sim, :accounts, bob) == %Account{balance: 350, nonce: 0, frozen: false}
      assert storage_get(sim, :total_supply) == 1_000

      # Overdraft transfer fails cleanly without modifying state
      {:ok, _res, sim} =
        submit(
          sim,
          TokenService.encode(:action, {:transfer, %{from: bob, to: alice, amount: 9_999}})
        )

      assert storage_get(sim, :accounts, bob).balance == 350

      # Freeze Alice -> subsequent transfers from Alice are ignored
      {:ok, _res, sim} = submit(sim, TokenService.encode(:action, {:freeze, %{target: alice}}))
      assert storage_get(sim, :accounts, alice).frozen == true

      {:ok, _res, sim} =
        submit(
          sim,
          TokenService.encode(:action, {:transfer, %{from: alice, to: bob, amount: 100}})
        )

      assert storage_get(sim, :accounts, alice).balance == 650

      # Unfreeze Alice and burn 150
      {:ok, _res, sim} = submit(sim, TokenService.encode(:action, {:unfreeze, %{target: alice}}))

      {:ok, _res, sim} =
        submit(sim, TokenService.encode(:action, {:burn, %{from: alice, amount: 150}}))

      assert storage_get(sim, :accounts, alice).balance == 500
      assert storage_get(sim, :total_supply) == 850

      # Refine pre-validates zero-amount and self-transfers
      {:ok, bad_out, _sim} =
        refine(
          sim,
          TokenService.encode(:action, {:transfer, %{from: alice, to: alice, amount: 10}})
        )

      assert bad_out == <<>>
    end
  end

  describe "AllowListAuthorizer" do
    test "authorizes valid versioned token matching config hash and rejects bad tokens" do
      secret = Crypto.blake2b_256("super-secret-seed")
      expected_hash = Crypto.blake2b_256(secret)
      good_token = <<0x01, secret::binary-size(32)>>

      sim = start_authorizer(AllowListAuthorizer)

      # Matching hash -> returns digest trace
      assert {:ok, ^expected_hash, _} =
               authorize(sim, auth_token: good_token, auth_config: expected_hash)

      # Open mode (empty auth_config) -> succeeds for valid format
      assert {:ok, ^expected_hash, _} = authorize(sim, auth_token: good_token, auth_config: <<>>)

      # Wrong hash -> rejected
      assert {:error, {:rejected, "unauthorized key"}, _} =
               authorize(sim, auth_token: good_token, auth_config: Crypto.blake2b_256("other"))

      # Wrong prefix byte -> rejected
      assert {:error, {:rejected, "invalid auth token format"}, _} =
               authorize(sim, auth_token: <<0x02, secret::binary-size(32)>>, auth_config: <<>>)
    end
  end
end
