defmodule JamixirSDK.Examples.HashChainService do
  @moduledoc """
  GP v0.8.1 `hash_chain` JAM service written in pure Elixir.

  - `refine`: hashes the input payload 1000 times with BLAKE2b-256.
  - `accumulate`: stores the 32-byte digest in service storage under the raw
    32-byte `payload_hash` key and yields the digest.

  For payload `"hello jam"`:
  - refine output: `b6ba2c4f8af4c504711a66f5f39921c8222da18e55de018a9911233237e21ed4`
  - storage key:   `d582eb39b397d24e5d14d935fbc08ffe533ed47fd559ee697c6669e6547ba461`
  """

  use JamixirSDK.Service, name: "HashChainService"

  @rounds 1000

  storage do
    table(:hashes, key: :hash32, value: :hash32, prefix: :none)
  end

  @impl true
  def refine(_ctx, payload) do
    1..@rounds
    |> Enum.reduce(payload, fn _round, acc ->
      Crypto.blake2b_256(acc)
    end)
  end

  @impl true
  def accumulate(_ctx, items) do
    for {:work_item, item} <- items, {:ok, digest} <- [item.result] do
      if byte_size(digest) == 32 do
        Storage.put(:hashes, item.payload_hash, digest)
        Host.yield_hash(digest)
      end
    end

    :ok
  end
end
