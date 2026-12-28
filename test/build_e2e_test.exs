defmodule JamixirSDK.BuildE2ETest do
  use ExUnit.Case

  alias JamixirSDK.{BlobInspector, Builder, Crypto, Parity, PVM, Simulator}
  alias JamixirSDK.Types.{Transfer, WorkItem}

  alias JamixirSDK.Examples.{
    AllowListAuthorizer,
    AmmPoolService,
    CasesService,
    CounterService,
    DaoGovernanceService,
    EscrowService,
    HashChainService,
    JamXService,
    NestedRefineService,
    TokenService
  }

  @moduletag :e2e
  @moduletag timeout: 300_000

  @tmp_out Path.expand("../_build/jam_e2e_out", __DIR__)

  setup_all do
    File.rm_rf!(@tmp_out)
    File.mkdir_p!(@tmp_out)
    :ok
  end

  @tag :tmp_dir
  test "independent builds have identical bytes and code hashes", %{tmp_dir: dir} do
    [a, b] =
      for folder <- ["first", "second"] do
        root = Path.join(dir, folder)
        assert {:ok, result} = Builder.build(CounterService, work_dir: root, out_dir: root)
        result
      end

    assert a.code_hash == b.code_hash
    assert File.read!(a.jam_path) == File.read!(b.jam_path)
  end

  test "compiles all 10 Elixir example services & authorizers into valid GP v0.8.1 .jam PVM blobs" do
    modules = [
      {HashChainService, :service, 2},
      {CounterService, :service, 2},
      {TokenService, :service, 2},
      {AllowListAuthorizer, :authorizer, 1},
      {AmmPoolService, :service, 2},
      {DaoGovernanceService, :service, 2},
      {EscrowService, :service, 2},
      {JamXService, :service, 2},
      {CasesService, :service, 2},
      {NestedRefineService, :service, 2}
    ]

    Builder.prepare_workspace(Enum.map(modules, &elem(&1, 0)))

    for {mod, expected_kind, expected_exports} <- modules do
      assert {:ok, result} = Builder.build(mod, out_dir: @tmp_out)
      assert result.kind == expected_kind
      assert File.exists?(result.jam_path)
      assert File.exists?(result.polkavm_path)
      assert File.exists?(result.hash_path)
      assert result.size_bytes > 0

      # Verify GP v0.8.1 A.42 blob structure & hash integrity
      {:ok, inspected} = BlobInspector.inspect_file(result.jam_path)
      assert inspected.code_hash_hex == result.code_hash
      assert inspected.pvm_instructions_bytes > 0
      assert length(inspected.jump_table) >= expected_exports
      assert inspected.metadata.name == mod.__jam_ir__().name
      assert inspected.metadata.license == "AGPL-3.0-or-later"

      # Verify .hash file matches BLAKE2b-256 of .jam bytes
      jam_bytes = File.read!(result.jam_path)
      assert File.read!(result.hash_path) == Crypto.blake2b_256(jam_bytes)
      compare_example(result)
    end
  end

  defp compare_example(%{module: AllowListAuthorizer} = build) do
    key = Crypto.blake2b_256("key")

    for token <- [<<1, key::binary>>, <<1, 0::256>>, "invalid"] do
      sim =
        Simulator.new(AllowListAuthorizer,
          auth_token: token,
          auth_config: Crypto.blake2b_256(key)
        )

      Parity.compare!(build, sim, :authorize, nil)
    end
  end

  # The test host has no `export` and no `historical_lookup`: Jamixir's own tests run the other
  # cases and the nested Refine.
  defp compare_example(%{module: CasesService} = build),
    do: Parity.compare!(build, Simulator.new(CasesService), :refine, <<2, "data">>)

  defp compare_example(%{module: NestedRefineService}), do: :ok

  defp compare_example(%{module: mod} = build) do
    sim = Simulator.new(mod)

    payload =
      case mod do
        HashChainService ->
          "hello jam"

        CounterService ->
          mod.encode(:action, {:increment, 15})

        TokenService ->
          mod.encode(:action, {:mint, %{to: <<1::256>>, amount: 25}})

        AmmPoolService ->
          mod.encode(:action, {:add_liquidity, %{amount_a: 12, amount_b: 3}})

        DaoGovernanceService ->
          mod.encode(:action, {:grant_voting_power, %{member: <<1::256>>, weight: 50}})

        EscrowService ->
          mod.encode(
            :command,
            {:create,
             %{
               buyer_service: 5,
               seller_service: 6,
               arbiter_pubkey: <<1::256>>,
               amount: 25,
               deadline_slot: 100
             }}
          )

        JamXService ->
          {public, seed} = Crypto.dev_keypair("parity fixture")
          op = {:create_token, %{symbol: "BRL", attestor: <<2::256>>, initial_cap: 10_000}}
          message = mod.op_signing_message(sim.service_id, public, 0, op)
          signature = Crypto.ed25519_sign(seed, message)

          mod.encode(
            :payload,
            {:signed_op, %{account: public, signer: public, nonce: 0, op: op, sig: signature}}
          )
      end

    if mod in [DaoGovernanceService, EscrowService, JamXService] do
      compare_payload(build, sim, <<255>>)
    end

    next = compare_payload(build, sim, payload)

    case mod do
      DaoGovernanceService -> assert Simulator.read_storage(next, :weights, <<1::256>>) == 50
      EscrowService -> assert Simulator.read_storage(next, :escrows, 1).amount == 25
      JamXService -> assert Simulator.read_storage(next, :tokens, 1).symbol == "BRL"
      _ -> :ok
    end
  end

  defp compare_payload(%{module: mod} = build, sim, payload) do
    {result, _} = Parity.compare!(build, sim, :refine, payload)
    PVM.assert_gas_below(result, 1_000_000_000)
    :ok = PVM.assert_gas_below(result, result["gas"] + 1)
    assert_raise RuntimeError, ~r/budget/, fn -> PVM.assert_gas_below(result, result["gas"]) end

    item = %WorkItem{
      payload_hash: Crypto.blake2b_256(payload),
      gas_limit: 1_000_000,
      result: {:ok, Base.decode16!(result["output"], case: :mixed)}
    }

    {_, next} = Parity.compare!(build, sim, :accumulate, [{:work_item, item}])

    if mod == CounterService do
      assert %{"outcome" => "out_of_gas"} = PVM.run(build, sim, :refine, payload, 100)

      {_, next} =
        Parity.compare!(build, next, :accumulate, [
          {:work_item, item},
          {:transfer, %Transfer{amount: 77, source: 2, destination: 1}}
        ])

      assert Simulator.read_storage(next, :count) == 30
      assert Simulator.read_storage(next, :total_received) == 77
    end

    next
  end

  defmodule Rollback do
    use JamixirSDK.Service
    @impl true
    def accumulate(_ctx, _inputs) do
      Storage.put_raw("keep", "first")
      Host.transfer(7, 42, 1000, "paid")
      Host.checkpoint()
      Storage.put_raw("keep", "discard")
      Host.transfer(8, 24, 2000, "discard")
      Host.reject("rollback")
    end
  end

  test "a panic rolls writes and transfers back to the last checkpoint" do
    assert {:ok, build} = Builder.build(Rollback, out_dir: @tmp_out)
    {result, next} = Parity.compare!(build, Simulator.new(Rollback), :accumulate, [])
    assert result["outcome"] == "panic"
    assert next.storage == %{"keep" => "first"}
    assert [%Transfer{destination: 7, amount: 42}] = next.transfers
  end
end
