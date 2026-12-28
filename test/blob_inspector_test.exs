defmodule JamixirSDK.BlobInspectorTest do
  use ExUnit.Case, async: true
  alias JamixirSDK.{BlobInspector, StandardBlob}

  # two jump entries of two octets, three octets of code
  @code <<2, 2, 3, 1, 0, 0, 1, 0, 0, 0, 0b111>>

  test "reads each part of a blob" do
    assert {:ok, info} =
             BlobInspector.inspect_bytes(StandardBlob.new("ro", "rw!", 7, 65_537, @code))

    assert %{metadata_bytes: 300, ro_data_bytes: 2, rw_data_bytes: 3, zero_pages: 7} = info
    assert %{stack_bytes: 65_537, code_blob_bytes: 11, jump_table: [1, 256]} = info
    assert %{pvm_instructions_bytes: 3, bitmask_bytes: 1, heap: {48, 1_044_400}} = info
  end

  test "refuses what the node refuses" do
    blob = StandardBlob.new("", "", 0, 0, @code)
    <<_::16, after_size::binary>> = blob
    <<_::300*8, no_metadata::binary>> = after_size

    for bad <- [
          "",
          blob <> <<0>>,
          binary_part(blob, 0, byte_size(blob) - 1),
          # no metadata, its size in two octets
          <<0x80, 0>> <> no_metadata,
          StandardBlob.new("", "", 0, 0, <<0, 5, 0>>)
        ],
        do: assert(BlobInspector.inspect_bytes(bad) == {:error, :invalid_jam_blob})

    assert {:ok, _} = BlobInspector.inspect_bytes(<<0>> <> no_metadata)
  end
end
