defmodule JamixirSDK.BlobInspector do
  @moduledoc """
  Decodes and inspects GP v0.8.1 standard JAM program blobs (Appendix A.42),
  extracting crate metadata, memory layout, jump table, code size, and BLAKE2b-256 code hash.
  """

  alias JamixirSDK.{Codec, Crypto}

  @doc "Reads and inspects a `.jam` blob file from disk."
  @spec inspect_file(String.t()) :: {:ok, map()} | {:error, term()}
  def inspect_file(path) when is_binary(path) do
    case File.read(path) do
      {:ok, bytes} ->
        case inspect_bytes(bytes) do
          {:ok, info} -> {:ok, Map.put(info, :path, path)}
          err -> err
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc "Decodes a GP v0.8.1 `.jam` blob binary."
  @spec inspect_bytes(binary()) :: {:ok, map()} | {:error, term()}
  def inspect_bytes(bytes) when is_binary(bytes) do
    code_hash = Crypto.blake2b_256(bytes)

    with {:ok, meta_len, rest} <- Codec.decode_natural(bytes),
         true <- byte_size(rest) >= meta_len,
         <<meta_bytes::binary-size(^meta_len), program::binary>> <- rest,
         <<
           ro_len::little-unsigned-24,
           rw_len::little-unsigned-24,
           zero_pages::little-unsigned-16,
           stack_size::little-unsigned-24,
           rest2::binary
         >> <- program,
         true <- byte_size(rest2) >= ro_len + rw_len + 4,
         <<_ro::binary-size(^ro_len), _rw::binary-size(^rw_len), code_len::little-unsigned-32,
           code_blob::binary>> <- rest2,
         true <- byte_size(code_blob) == code_len,
         {:ok, deblob} <- decode_pvm_code(code_blob) do
      {:ok,
       %{
         total_bytes: byte_size(bytes),
         code_hash: code_hash,
         code_hash_hex: Base.encode16(code_hash, case: :lower),
         metadata_bytes: meta_len,
         metadata: parse_conventional_metadata(meta_bytes),
         ro_data_bytes: ro_len,
         rw_data_bytes: rw_len,
         zero_pages: zero_pages,
         stack_bytes: stack_size,
         code_blob_bytes: code_len,
         jump_table: deblob.jump_table,
         pvm_instructions_bytes: deblob.instructions_bytes,
         bitmask_bytes: deblob.bitmask_bytes
       }}
    else
      _ -> {:error, :invalid_jam_blob}
    end
  end

  defp decode_pvm_code(code_blob) do
    with {:ok, jt_len, r1} <- Codec.decode_natural(code_blob),
         <<z::unsigned-8, r2::binary>> <- r1,
         true <- z in 1..4,
         {:ok, instr_len, r3} <- Codec.decode_natural(r2),
         jt_bytes_len = jt_len * z,
         true <- byte_size(r3) >= jt_bytes_len + instr_len,
         <<jt_raw::binary-size(^jt_bytes_len), _instrs::binary-size(^instr_len), bitmask::binary>> <-
           r3 do
      jt = decode_jump_table(jt_raw, z, [])
      {:ok, %{jump_table: jt, instructions_bytes: instr_len, bitmask_bytes: byte_size(bitmask)}}
    else
      _ -> {:error, :invalid_pvm_code}
    end
  end

  defp decode_jump_table(<<>>, _z, acc), do: Enum.reverse(acc)

  defp decode_jump_table(bin, z, acc) do
    bits = z * 8
    <<entry::little-unsigned-size(^bits), rest::binary>> = bin
    decode_jump_table(rest, z, [entry | acc])
  end

  # ConventionalMetadata::Info(CrateInfo { name, version, license, authors }) from jam-program-blob-common 0.2.0
  defp parse_conventional_metadata(<<>>), do: nil

  defp parse_conventional_metadata(<<0, rest::binary>>) do
    with {:ok, name, r1} <- Codec.decode_prefix(:bytes, rest),
         {:ok, version, r2} <- Codec.decode_prefix(:bytes, r1),
         {:ok, license, r3} <- Codec.decode_prefix(:bytes, r2),
         {:ok, authors, <<>>} <- Codec.decode_prefix({:list, :bytes}, r3) do
      %{name: name, version: version, license: license, authors: authors}
    else
      _ -> %{raw: rest}
    end
  end

  defp parse_conventional_metadata(raw), do: %{raw: raw}
end
