defmodule Mix.Tasks.Jam.Inspect do
  @shortdoc "Inspects a compiled GP v0.8.1 .jam program blob"

  @moduledoc """
  Decodes and prints metadata, memory layout, jump table, and BLAKE2b-256 code hash
  of a compiled `.jam` PVM blob.

  ## Usage

      mix jam.inspect priv/jam/hash_chain_service.jam
  """

  use Mix.Task

  alias JamixirSDK.BlobInspector

  @impl Mix.Task
  def run([path]) do
    case BlobInspector.inspect_file(path) do
      {:ok, info} ->
        Mix.shell().info("""
        JAM Program Blob (GP v0.8.1 Appendix A.42)
        ==========================================
        File:             #{info.path}
        Total size:       #{info.total_bytes} bytes (#{Float.round(info.total_bytes / 1024, 2)} KiB)
        Code hash:        0x#{info.code_hash_hex}
        Metadata:         #{format_meta(info.metadata)} (#{info.metadata_bytes} bytes)
        RO data:          #{info.ro_data_bytes} bytes
        RW data:          #{info.rw_data_bytes} bytes
        Zero pages:       #{info.zero_pages} (#{info.zero_pages * 4096} bytes)
        Stack size:       #{info.stack_bytes} bytes
        Code blob:        #{info.code_blob_bytes} bytes
        PVM instructions: #{info.pvm_instructions_bytes} bytes
        Jump bitmask:     #{info.bitmask_bytes} bytes
        Jump table:       #{length(info.jump_table)} entries (first 8: #{inspect(Enum.take(info.jump_table, 8))})
        """)

      {:error, reason} ->
        Mix.raise("Failed to inspect #{path}: #{inspect(reason)}")
    end
  end

  def run(_) do
    Mix.raise("Usage: mix jam.inspect <path/to/service.jam>")
  end

  defp format_meta(nil), do: "(empty)"

  defp format_meta(%{name: name, version: ver, license: lic, authors: authors}) do
    "#{name} v#{ver} (#{lic}) by #{Enum.join(authors, ", ")}"
  end

  defp format_meta(%{raw: raw}), do: "raw (#{byte_size(raw)} bytes)"
end
