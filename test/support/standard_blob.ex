defmodule JamixirSDK.StandardBlob do
  @moduledoc false

  # GP v0.8.1 (A.42), with 300 octets of metadata: their size takes two octets
  def new(read_only, read_write, heap_pages, stack, code) do
    <<0x81, 0x2C, 0::300*8, byte_size(read_only)::little-24, byte_size(read_write)::little-24,
      heap_pages::little-16, stack::little-24, read_only::binary, read_write::binary,
      byte_size(code)::little-32, code::binary>>
  end
end
