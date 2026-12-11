defmodule JamixirSDK.Bytes do
  @moduledoc """
  Deterministic byte-slice and fixed-array helpers for JAM services.
  Works identically in BEAM tests and compiled PVM Rust binaries.
  """

  @zero_hash <<0::256>>
  @zero_sig64 <<0::512>>
  @zero_memo <<0::1024>>

  @doc "Returns the 32-byte all-zero hash."
  @spec zero_hash() :: <<_::256>>
  def zero_hash, do: @zero_hash

  @doc "Returns the 64-byte all-zero signature."
  @spec zero_sig64() :: <<_::512>>
  def zero_sig64, do: @zero_sig64

  @doc "Returns the 128-byte all-zero transfer memo."
  @spec zero_memo() :: <<_::1024>>
  def zero_memo, do: @zero_memo

  @doc "Concatenates two binaries."
  @spec concat(binary(), binary()) :: binary()
  def concat(a, b) when is_binary(a) and is_binary(b), do: a <> b

  @doc "Returns the byte length of `data`."
  @spec length(binary()) :: non_neg_integer()
  def length(data) when is_binary(data), do: byte_size(data)

  @doc "Safely extracts a slice starting at `offset` of up to `len` bytes."
  @spec slice(binary(), non_neg_integer(), non_neg_integer()) :: binary()
  def slice(data, offset, len) when is_binary(data) and offset >= 0 and len >= 0 do
    size = byte_size(data)

    cond do
      offset >= size -> <<>>
      offset + len > size -> binary_part(data, offset, size - offset)
      true -> binary_part(data, offset, len)
    end
  end

  @doc "Returns true if two binaries are byte-for-byte equal."
  @spec equal?(binary(), binary()) :: boolean()
  def equal?(a, b) when is_binary(a) and is_binary(b), do: a == b

  @doc "Pads or truncates `data` on the right with zeros to exactly `size` bytes."
  @spec pad_right(binary(), non_neg_integer()) :: binary()
  def pad_right(data, size) when is_binary(data) and is_integer(size) and size >= 0 do
    cur = byte_size(data)

    cond do
      cur == size -> data
      cur > size -> binary_part(data, 0, size)
      true -> <<data::binary, 0::size((size - cur) * 8)>>
    end
  end

  @doc "Converts a binary into a 32-byte hash (zero-padded or truncated to 32 bytes)."
  @spec to_hash32(binary()) :: <<_::256>>
  def to_hash32(data) when is_binary(data), do: pad_right(data, 32)

  @doc "Converts a binary into a 64-byte signature array (zero-padded or truncated to 64 bytes)."
  @spec to_sig64(binary()) :: <<_::512>>
  def to_sig64(data) when is_binary(data), do: pad_right(data, 64)

  @doc "Converts a binary into a 128-byte JAM transfer memo (zero-padded or truncated)."
  @spec to_memo(binary()) :: <<_::1024>>
  def to_memo(data) when is_binary(data), do: pad_right(data, 128)

  @doc "Encodes a u64 as 8 little-endian bytes."
  @spec from_u64_le(non_neg_integer()) :: <<_::64>>
  def from_u64_le(v) when is_integer(v), do: <<v::little-unsigned-64>>

  @doc "Decodes the first 8 bytes as a little-endian u64, or `nil` if too short."
  @spec to_u64_le(binary()) :: non_neg_integer() | nil
  def to_u64_le(<<v::little-unsigned-64, _::binary>>), do: v
  def to_u64_le(_), do: nil

  @doc "Encodes a u32 as 4 little-endian bytes."
  @spec from_u32_le(non_neg_integer()) :: <<_::32>>
  def from_u32_le(v) when is_integer(v), do: <<v::little-unsigned-32>>

  @doc "Decodes the first 4 bytes as a little-endian u32, or `nil` if too short."
  @spec to_u32_le(binary()) :: non_neg_integer() | nil
  def to_u32_le(<<v::little-unsigned-32, _::binary>>), do: v
  def to_u32_le(_), do: nil
end
