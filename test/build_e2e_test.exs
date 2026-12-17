defmodule JamixirSDK.BuildE2ETest do
  use ExUnit.Case

  alias JamixirSDK.{BlobInspector, Builder, Crypto}

  alias JamixirSDK.Examples.{
    AllowListAuthorizer,
    AmmPoolService,
    CounterService,
    DaoGovernanceService,
    EscrowService,
    HashChainService,
    JamXService,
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

  test "compiles all 8 Elixir example services & authorizers into valid GP v0.8.1 .jam PVM blobs" do
    modules = [
      {HashChainService, :service, 2},
      {CounterService, :service, 2},
      {TokenService, :service, 2},
      {AllowListAuthorizer, :authorizer, 1},
      {AmmPoolService, :service, 2},
      {DaoGovernanceService, :service, 2},
      {EscrowService, :service, 2},
      {JamXService, :service, 2}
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
    end
  end
end
