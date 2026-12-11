defmodule JamixirSDK.RpcAndWorkPackageTest do
  use ExUnit.Case, async: true

  alias JamixirSDK.{Crypto, RPC, WorkPackage}
  alias JamixirSDK.Examples.CounterService

  describe "JamixirSDK.WorkPackage" do
    test "encodes GP v0.8.1 WorkPackage + Context + WorkItem canonically and builds CLI command" do
      wp = %WorkPackage{
        service: 0,
        authorization_code_hash: <<1::256>>,
        authorization_token: "auth-token",
        parameterization_blob: <<42, 43>>,
        context: %WorkPackage.Context{
          anchor: <<2::256>>,
          anchor_timeslot: 100,
          state_root: <<3::256>>,
          beefy_root: <<4::256>>,
          lookup_anchor: <<5::256>>,
          timeslot: 100,
          lookup_anchor_state_root: <<6::256>>,
          prerequisites: [<<9::256>>, <<7::256>>]
        },
        work_items: [
          %WorkPackage.Item{
            service: 7,
            code_hash: <<8::256>>,
            refine_gas_limit: 50_000_000,
            accumulate_gas_limit: 10_000_000,
            export_count: 0,
            payload: <<1, 2, 3, 4>>
          }
        ]
      }

      bin = WorkPackage.encode(wp)
      assert is_binary(bin)
      assert byte_size(bin) > 250
      assert byte_size(WorkPackage.hash(wp)) == 32

      cmd =
        WorkPackage.jamixir_builder_command(
          rpc: "http://127.0.0.1:19800/rpc",
          node: "127.0.0.1:40000",
          core: 0,
          service_id: 7,
          auth_code_hash: <<1::256>>,
          payload: <<1, 2, 3, 4>>
        )

      assert cmd =~ "jamixir builder submit"
      assert cmd =~ "--service 7"
      assert cmd =~ "--payload 01020304"
    end
  end

  describe "JamixirSDK.RPC (JIP-2 JSON-RPC 2.0)" do
    test "communicates with a JIP-2 JSON-RPC server for bestBlock, typed read_storage, and submitWorkPackage" do
      {:ok, listen} =
        :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, packet: :http_bin])

      {:ok, {_addr, port}} = :inet.sockname(listen)

      header_hash = Crypto.blake2b_256("block-42")
      state_root = Crypto.blake2b_256("state-42")
      beefy_root = Crypto.blake2b_256("beefy-42")
      encoded_count = <<777::little-unsigned-64>>

      server =
        spawn_link(fn ->
          serve_loop(listen, %{
            "bestBlock" => %{"header_hash" => Base.encode64(header_hash), "slot" => 42},
            "stateRoot" => Base.encode64(state_root),
            "beefyRoot" => Base.encode64(beefy_root),
            "listServices" => [0, 7],
            "serviceValue" => Base.encode64(encoded_count),
            "submitWorkPackage" => :null
          })
        end)

      on_exit(fn ->
        Process.exit(server, :kill)
        :gen_tcp.close(listen)
      end)

      client = RPC.new("http://127.0.0.1:#{port}/rpc")

      assert {:ok, %{slot: 42, header_hash: ^header_hash}} = RPC.best_block(client)
      assert {:ok, [0, 7]} = RPC.list_services(client, header_hash)

      assert {:ok, 777} =
               RPC.read_storage(client, CounterService, 7, :count, nil, header_hash: header_hash)

      assert {:ok, %{wp_hash: wp_hash, blob: wp_bin}} =
               WorkPackage.build_and_submit_rpc(client,
                 core: 0,
                 service_id: 7,
                 auth_code_hash: <<0::256>>,
                 code_hash: <<1::256>>,
                 payload: <<0, 5::little-64>>
               )

      assert byte_size(wp_hash) == 32
      assert is_binary(wp_bin)
    end
  end

  defp serve_loop(listen, responses) do
    case :gen_tcp.accept(listen) do
      {:ok, sock} ->
        handle_conn(sock, responses)
        serve_loop(listen, responses)

      _ ->
        :ok
    end
  end

  defp handle_conn(sock, responses) do
    headers = read_headers(sock, %{})
    len = headers |> Map.get("content-length", "0") |> String.to_integer()
    :inet.setopts(sock, packet: :raw)
    {:ok, body} = if len > 0, do: :gen_tcp.recv(sock, len), else: {:ok, ""}

    req = :json.decode(body)
    method = req["method"]
    result = Map.get(responses, method)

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
end
