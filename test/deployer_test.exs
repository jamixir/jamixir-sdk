defmodule JamixirSDK.DeployerTest do
  use ExUnit.Case, async: true

  alias JamixirSDK.{Bootstrap, Crypto, Deployer, RPC}

  describe "JamixirSDK.Bootstrap" do
    test "encodes CreateService, Transfer, Upgrade and decodes InstructionResults cleanly" do
      code_hash = Crypto.blake2b_256("sample-blob")
      salt = <<7::256>>

      payload =
        Bootstrap.encode_create_service(
          code_hash: code_hash,
          code_len: 12_345,
          min_item_gas: 50_000,
          min_memo_gas: 25_000,
          endowment: 1_000_000,
          memo: "hello",
          registration: "jamx",
          deposit_offset: 0,
          service_id: 42,
          salt: salt
        )

      # Starts with count = 1, Instruction::CreateService tag = 0, code_hash, code_len...
      <<1::8, 0::8, ^code_hash::binary-size(32), 12_345::little-64, _rest::binary>> = payload
      assert binary_part(payload, byte_size(payload) - 32, 32) == salt

      xfer =
        Bootstrap.encode_transfer(destination: 42, amount: 500, gas_limit: 10_000, salt: salt)

      <<1::8, 2::8, 42::little-32, 500::little-64, 10_000::little-64, _::binary>> = xfer

      upg =
        Bootstrap.encode_upgrade(
          code_hash: code_hash,
          min_item_gas: 100,
          min_memo_gas: 100,
          salt: salt
        )

      <<1::8, 1::8, ^code_hash::binary-size(32), 100::little-64, 100::little-64, ^salt::binary>> =
        upg

      # Decode real Bootstrap InstructionResults bytes: [Ok(ServiceId(1526197802))]
      assert {:ok, [{:ok, {:service_id, 1_526_197_802}}]} =
               Bootstrap.decode_instruction_results(<<1, 0, 1, 42, 238, 247, 90>>)

      # Decode error result: [Err(:create_service_failed)]
      assert {:ok, [{:error, :create_service_failed}]} =
               Bootstrap.decode_instruction_results(<<1, 1, 0>>)

      assert byte_size(Bootstrap.null_authorizer_code_hash()) == 32
    end
  end

  describe "JamixirSDK.Deployer (pure-Elixir JIP-2 deployment)" do
    test "deploys a .jam blob end-to-end over JIP-2 JSON-RPC without any external CLI" do
      # Minimal valid GP v0.8.1 Appendix A.42 .jam program blob (self-contained for fresh clones/CI):
      # meta_len=0, ro_len=0, rw_len=0, zero_pages=0, stack=8192, code_len=6,
      # code_blob = [jt_len=0, z=1, instr_len=2, instrs=<<0,0>>, bitmask=<<0b11>>]
      code_blob = <<0, 1, 2, 0, 0, 3>>

      blob =
        <<0, 0::little-24, 0::little-24, 0::little-16, 8192::little-24,
          byte_size(code_blob)::little-32, code_blob::binary>>

      expected_hash = Crypto.blake2b_256(blob)

      {:ok, listen} =
        :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, packet: :http_bin])

      {:ok, {_addr, port}} = :inet.sockname(listen)

      header_hash = Crypto.blake2b_256("block-100")
      state_root = Crypto.blake2b_256("state-100")
      beefy_root = Crypto.blake2b_256("beefy-100")
      boot_code_hash = Crypto.blake2b_256("bootstrap-0.2.0")
      # GP v0.8.1 Formula D.2: version byte 0x00 followed by 32-byte code_hash + account fields
      boot_service_data = <<0::8, boot_code_hash::binary-size(32), 0::576>>

      new_service_id = 1_526_197_802
      result_bytes = <<1::8, 0::8, 1::8, new_service_id::little-32>>

      {:ok, state_agent} =
        Agent.start_link(fn -> %{submitted_wps: [], preimages: [], polls: 0} end)

      server =
        spawn_link(fn ->
          serve_loop(listen, state_agent, %{
            header_hash: header_hash,
            state_root: state_root,
            beefy_root: beefy_root,
            boot_service_data: boot_service_data,
            result_bytes: result_bytes
          })
        end)

      on_exit(fn ->
        Process.exit(server, :kill)
        :gen_tcp.close(listen)
      end)

      client = RPC.new("http://127.0.0.1:#{port}/rpc")

      {:ok, res} =
        Deployer.deploy(client, blob,
          core: 0,
          amount: 1_000_000,
          min_item_gas: 50_000,
          poll_interval_ms: 10,
          timeout_ms: 5_000
        )

      assert res.service_id == new_service_id
      assert res.code_hash == expected_hash
      assert res.code_len == byte_size(blob)
      assert res.preimage_submitted == true
      assert res.preimage_slot == 101

      recorded = Agent.get(state_agent, & &1)
      assert length(recorded.submitted_wps) == 1
      assert [{^new_service_id, ^blob}] = recorded.preimages

      # Also verify pure-Elixir transfer & submit_item helpers
      assert {:ok, %{wp_hash: xfer_wp}} = Deployer.transfer(client, new_service_id, 500_000)
      assert byte_size(xfer_wp) == 32

      assert {:ok, %{wp_hash: item_wp}} =
               Deployer.submit_item(client, new_service_id, <<1, 2, 3>>, code_hash: expected_hash)

      assert byte_size(item_wp) == 32
    end
  end

  defp serve_loop(listen, agent, cfg) do
    case :gen_tcp.accept(listen) do
      {:ok, sock} ->
        handle_conn(sock, agent, cfg)
        serve_loop(listen, agent, cfg)

      _ ->
        :ok
    end
  end

  defp handle_conn(sock, agent, cfg) do
    headers = read_headers(sock, %{})
    len = headers |> Map.get("content-length", "0") |> String.to_integer()
    :inet.setopts(sock, packet: :raw)
    {:ok, body} = if len > 0, do: :gen_tcp.recv(sock, len), else: {:ok, ""}

    req = :json.decode(body)

    result =
      case req["method"] do
        "bestBlock" ->
          %{"header_hash" => Base.encode64(cfg.header_hash), "slot" => 100}

        "finalizedBlock" ->
          %{"header_hash" => Base.encode64(cfg.header_hash), "slot" => 99}

        "stateRoot" ->
          Base.encode64(cfg.state_root)

        "beefyRoot" ->
          Base.encode64(cfg.beefy_root)

        "serviceData" ->
          Base.encode64(cfg.boot_service_data)

        "submitWorkPackage" ->
          [core, wp_b64, _exts] = req["params"]

          Agent.update(agent, fn s ->
            %{s | submitted_wps: [{core, Base.decode64!(wp_b64)} | s.submitted_wps]}
          end)

          :null

        "serviceValue" ->
          # Simulate 1 poll waiting for accumulation (JSON null), then return InstructionResults!
          polls = Agent.get_and_update(agent, fn s -> {s.polls, %{s | polls: s.polls + 1}} end)
          if polls == 0, do: :null, else: Base.encode64(cfg.result_bytes)

        "submitPreimage" ->
          [sid, blob_b64] = req["params"]

          Agent.update(agent, fn s ->
            %{s | preimages: [{sid, Base.decode64!(blob_b64)} | s.preimages]}
          end)

          :null

        "serviceRequest" ->
          [101]
      end

    resp_json =
      :json.encode(%{"jsonrpc" => "2.0", "id" => req["id"], "result" => result})
      |> IO.iodata_to_binary()

    http_resp =
      "HTTP/1.1 200 OK\r\n" <>
        "Content-Type: application/json\r\n" <>
        "Content-Length: #{byte_size(resp_json)}\r\n" <>
        "Connection: close\r\n\r\n" <>
        resp_json

    :gen_tcp.send(sock, http_resp)
    :gen_tcp.close(sock)
  end

  defp read_headers(sock, acc) do
    case :gen_tcp.recv(sock, 0) do
      {:ok, {:http_request, _, _, _}} ->
        read_headers(sock, acc)

      {:ok, {:http_header, _, name, _, val}} ->
        key = name |> to_string() |> String.downcase()
        read_headers(sock, Map.put(acc, key, to_string(val)))

      {:ok, :http_eoh} ->
        acc

      _ ->
        acc
    end
  end

  describe "Gray Paper v0.8.0 target codegen (--gp 0.8.0)" do
    test "emits jam-pvm-common 0.1.29 dependencies and GP 0.8.0 transfer/zombify/eject shims" do
      ir = JamixirSDK.Examples.CounterService.__jam_ir__()

      tmp_dir =
        Path.join(System.tmp_dir!(), "jam_gp080_test_#{System.unique_integer([:positive])}")

      try do
        {:ok, written} = JamixirSDK.Compiler.CrateWriter.write_crate(ir, tmp_dir, gp: "0.8.0")
        cargo = File.read!(written.manifest_path)

        assert cargo =~ ~s|jam-pvm-common = { version = "=0.1.29"|
        assert cargo =~ ~s|jam-types = { version = "=0.1.29"|
        assert cargo =~ ~s|polkavm-derive = { version = "=0.37.0"|
        assert cargo =~ ~s|package = "jam-codec", version = "=0.1.1"|
        assert written.rust_source =~ "GP v0.8.0"
        assert written.rust_source =~ "to_supervisor: false"
      after
        File.rm_rf!(tmp_dir)
      end
    end
  end
end
