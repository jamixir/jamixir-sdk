defmodule JamixirSDK.InnerPVM do
  @moduledoc false

  # Lazily start one JIP-9 process per simulation. Handles and memory never
  # survive the invocation, even after a trap or an exception.
  def with_session(fun) do
    previous = Process.delete(__MODULE__)

    try do
      fun.()
    after
      port = Process.delete(__MODULE__)
      if port && Port.info(port), do: Port.close(port)
      if previous, do: Process.put(__MODULE__, previous)
    end
  end

  def call(operation, args) do
    port = Process.get(__MODULE__) || start()

    args =
      Enum.map(args, fn
        x when is_binary(x) -> Base.encode16(x, case: :lower)
        x when is_integer(x) and x >= 0 and x <= 0xFFFF_FFFF_FFFF_FFFF -> x
        nil -> :null
        _ -> raise ArgumentError, "expected a JAM u64 or binary"
      end)

    Port.command(port, [:json.encode([Atom.to_string(operation), args]), "\n"])

    case read(port, []) do
      [status, bytes] -> {status, Base.decode16!(bytes, case: :lower)}
      bytes when is_binary(bytes) -> Base.decode16!(bytes, case: :lower)
      status when is_integer(status) -> status
    end
  end

  defp start do
    script = Application.app_dir(:jamixir_sdk, "priv/pvm.py")

    port =
      Port.open(
        {:spawn_executable, System.find_executable("python3")},
        [:binary, :exit_status, {:args, [script, "--inner"]}, {:line, 65536}]
      )

    Process.put(__MODULE__, port)
    port
  end

  defp read(port, chunks) do
    receive do
      {^port, {:data, {:noeol, chunk}}} ->
        read(port, [chunk | chunks])

      {^port, {:data, {:eol, last}}} ->
        [last | chunks] |> Enum.reverse() |> IO.iodata_to_binary() |> :json.decode()

      {^port, {:exit_status, code}} ->
        raise "JIP-9 inner PVM exited with status #{code}. Run scripts/install-pvm.sh."
    after
      60_000 -> raise "JIP-9 inner PVM timed out"
    end
  end
end
