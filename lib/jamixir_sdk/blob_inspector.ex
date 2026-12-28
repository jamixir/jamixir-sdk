defmodule JamixirSDK.BlobInspector do
  @moduledoc """
  Decodes and inspects GP v0.8.1 standard JAM program blobs (Appendix A.42),
  extracting crate metadata, memory layout, jump table, code size, and BLAKE2b-256 code hash.
  """

  alias JamixirSDK.{Codec, Crypto, Native}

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
    case Native.program(bytes) do
      {:ok, program} ->
        code_hash = Crypto.blake2b_256(bytes)

        {:ok,
         %{
           total_bytes: byte_size(bytes),
           code_hash: code_hash,
           code_hash_hex: Base.encode16(code_hash, case: :lower),
           metadata_bytes: byte_size(program.metadata),
           metadata: parse_conventional_metadata(program.metadata),
           ro_data_bytes: program.read_only,
           rw_data_bytes: program.read_write,
           zero_pages: program.heap_pages,
           heap: program.heap,
           stack_bytes: program.stack,
           code_blob_bytes: program.code,
           jump_table: program.jump_table,
           pvm_instructions_bytes: program.instructions,
           bitmask_bytes: program.bitmask
         }}

      {:error, _} ->
        {:error, :invalid_jam_blob}
    end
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
