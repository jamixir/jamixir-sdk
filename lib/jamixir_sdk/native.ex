defmodule JamixirSDK.Native do
  @moduledoc false
  # Compiled Gray Paper rules, the ones the Jamixir node runs: priv/native/README.md

  @on_load :load

  def load do
    [cpu | _] = :erlang.system_info(:system_architecture) |> to_string() |> String.split("-")
    {_, system} = :os.type()

    :code.priv_dir(:jamixir_sdk)
    |> Path.join("native/jamixir_sdk_nif-#{cpu}-#{system}")
    |> String.to_charlist()
    |> :erlang.load_nif(0)
  end

  # Formula (C.6) v0.8.1
  @spec encode_natural(non_neg_integer()) :: binary()
  def encode_natural(_x), do: :erlang.nif_error(:not_loaded)

  # the number and the octets it took
  @spec decode_natural(binary()) ::
          {:ok, {non_neg_integer(), pos_integer()}}
          | {:error, :unexpected_eof | :non_canonical_natural}
  def decode_natural(_binary), do: :erlang.nif_error(:not_loaded)

  # Formula (A.42) v0.8.1
  @spec program(binary()) :: {:ok, map()} | {:error, :invalid_program}
  def program(_blob), do: :erlang.nif_error(:not_loaded)

  # Formula (A.41) v0.8.1: the code, the registers, and {page, pages, data, writable?} of each region
  @spec start(binary(), binary()) ::
          {:ok,
           {binary(), [non_neg_integer()],
            [{non_neg_integer(), non_neg_integer(), binary(), boolean()}]}}
          | {:error, :invalid_program}
  def start(_blob, _input), do: :erlang.nif_error(:not_loaded)
end
