defmodule JamixirSDK.Examples.CasesService do
  @moduledoc """
  Gives each outcome a work item can have, as the first octet of the payload asks. `data` is the
  rest of the payload.

  - `0`: exports `data` and its BLAKE2b-256, and outputs the index of the first segment
    (little-endian, 8 octets) and the hash
  - `1`: exports `data`, then panics
  - `2`: outputs the hash repeated to 64 KiB, more than a work report takes
  """

  use JamixirSDK.Service, name: "CasesService"

  @impl true
  def refine(_ctx, payload) do
    <<kind::8, data::binary>> = payload
    digest = Crypto.blake2b_256(data)

    case kind do
      0 ->
        {:ok, index} = Host.export(data)
        Host.export(digest)
        <<index::little-64, digest::binary>>

      1 ->
        Host.export(data)
        Host.reject("asked to panic")

      _ ->
        1..11 |> Enum.reduce(digest, fn _round, acc -> acc <> acc end)
    end
  end

  @impl true
  def accumulate(_ctx, _items), do: :ok
end
