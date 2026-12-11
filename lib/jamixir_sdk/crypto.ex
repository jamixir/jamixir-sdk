defmodule JamixirSDK.Crypto do
  @moduledoc """
  Cryptographic primitives for JAM services (GP v0.8.1).

  In BEAM/ExUnit simulations, runs a spec-compliant RFC 7693 BLAKE2b-256
  implementation. When compiled to PVM via `mix jam.build`, lowers directly
  to `blake2b_simd` (zero-overhead native RISC-V / PVM code).
  """

  import Bitwise

  @mask64 0xFFFFFFFFFFFFFFFF

  @iv {
    0x6A09E667F3BCC908,
    0xBB67AE8584CAA73B,
    0x3C6EF372FE94F82B,
    0xA54FF53A5F1D36F1,
    0x510E527FADE682D1,
    0x9B05688C2B3E6C1F,
    0x1F83D9ABFB41BD6B,
    0x5BE0CD19137E2179
  }

  @sigma {
    {0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15},
    {14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3},
    {11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4},
    {7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8},
    {9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13},
    {2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9},
    {12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11},
    {13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10},
    {6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5},
    {10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0}
  }

  @doc """
  Computes the 32-byte BLAKE2b-256 digest of `data` (GP `H(x)`).
  """
  @spec blake2b_256(binary()) :: <<_::256>>
  def blake2b_256(data) when is_binary(data) do
    h = put_elem(@iv, 0, bxor(elem(@iv, 0), 0x01010020))
    len = byte_size(data)

    h =
      if len == 0 do
        compress(h, <<0::1024>>, 0, true)
      else
        process_blocks(h, data, 0, len)
      end

    <<
      elem(h, 0)::little-unsigned-64,
      elem(h, 1)::little-unsigned-64,
      elem(h, 2)::little-unsigned-64,
      elem(h, 3)::little-unsigned-64
    >>
  end

  @doc """
  Applies `blake2b_256/1` iteratively `rounds` times (`h_0 = data, h_{k+1} = H(h_k)`).
  If `rounds == 0`, returns `blake2b_256(data)` when `data` is not 32 bytes or `data` if 32 bytes.
  """
  @spec blake2b_256_rounds(binary(), pos_integer()) :: <<_::256>>
  def blake2b_256_rounds(data, rounds)
      when is_binary(data) and is_integer(rounds) and rounds >= 1 do
    Enum.reduce(1..rounds, data, fn _, acc -> blake2b_256(acc) end)
  end

  @doc """
  Computes the 32-byte SHA-256 digest of `data`.
  Uses OTP `:crypto` on BEAM and `sha2` (`#![no_std]`) on PVM.
  """
  @spec sha256(binary()) :: <<_::256>>
  def sha256(data) when is_binary(data), do: :crypto.hash(:sha256, data)

  @doc """
  Computes Bitcoin's double SHA-256 (`sha256(sha256(data))`).
  """
  @spec sha256d(binary()) :: <<_::256>>
  def sha256d(data) when is_binary(data), do: data |> sha256() |> sha256()

  @doc """
  Verifies an Ed25519 signature over `message` against 32-byte `pubkey` and 64-byte `sig`.
  Compiles to strict `ed25519_dalek::VerifyingKey::verify_strict` on PVM.
  """
  @spec ed25519_verify(<<_::256>>, binary(), <<_::512>>) :: boolean()
  def ed25519_verify(pubkey, message, sig)
      when is_binary(pubkey) and is_binary(message) and is_binary(sig) do
    if byte_size(pubkey) == 32 and byte_size(sig) == 64 and pubkey != <<0::256>> do
      try do
        :crypto.verify(:eddsa, :none, message, sig, [pubkey, :ed25519])
      rescue
        _ -> false
      end
    else
      false
    end
  end

  @doc """
  Derives an Ed25519 `{pubkey32, privkey32}` keypair from a 32-byte seed.
  Wallet/test helper (BEAM side — never invoked inside PVM).
  """
  @spec ed25519_keygen(<<_::256>>) :: {<<_::256>>, <<_::256>>}
  def ed25519_keygen(seed) when is_binary(seed) and byte_size(seed) == 32 do
    :crypto.generate_key(:eddsa, :ed25519, seed)
  end

  @doc """
  Deterministically derives a development Ed25519 `{pubkey32, seed32}` keypair from a name string
  (e.g. `"alice"`, `"bob"`, `"bank"` — matches JamX CLI demo wallet convention).
  """
  @spec dev_keypair(binary()) :: {<<_::256>>, <<_::256>>}
  def dev_keypair(name) when is_binary(name) do
    seed = blake2b_256("jamx-dev-key:" <> name)
    {pub, _priv} = ed25519_keygen(seed)
    {pub, seed}
  end

  @doc """
  Signs `message` with a 32-byte Ed25519 `seed`, returning a 64-byte signature.
  Wallet/test helper (BEAM side — never invoked inside PVM).
  """
  @spec ed25519_sign(<<_::256>>, binary()) :: <<_::512>>
  def ed25519_sign(seed, message)
      when is_binary(seed) and byte_size(seed) == 32 and is_binary(message) do
    {_pub, priv} = ed25519_keygen(seed)
    :crypto.sign(:eddsa, :none, message, [priv, :ed25519])
  end

  defp process_blocks(h, <<block::binary-size(128), rest::binary>>, offset, total)
       when byte_size(rest) > 0 do
    new_offset = offset + 128
    h = compress(h, block, new_offset, false)
    process_blocks(h, rest, new_offset, total)
  end

  defp process_blocks(h, last_block, _offset, total) do
    pad_bits = (128 - byte_size(last_block)) * 8
    padded = <<last_block::binary, 0::size(pad_bits)>>
    compress(h, padded, total, true)
  end

  defp compress(h, block, t, last?) do
    m = decode_words(block)

    {h0, h1, h2, h3, h4, h5, h6, h7} = h
    {iv0, iv1, iv2, iv3, iv4, iv5, iv6, iv7} = @iv

    v12 = bxor(iv4, band(t, @mask64))
    v13 = bxor(iv5, bsr(t, 64))
    v14 = if last?, do: bxor(iv6, @mask64), else: iv6

    v = {h0, h1, h2, h3, h4, h5, h6, h7, iv0, iv1, iv2, iv3, v12, v13, v14, iv7}

    v =
      Enum.reduce(0..11, v, fn round, acc ->
        s = elem(@sigma, rem(round, 10))

        acc
        |> g(0, 4, 8, 12, elem(m, elem(s, 0)), elem(m, elem(s, 1)))
        |> g(1, 5, 9, 13, elem(m, elem(s, 2)), elem(m, elem(s, 3)))
        |> g(2, 6, 10, 14, elem(m, elem(s, 4)), elem(m, elem(s, 5)))
        |> g(3, 7, 11, 15, elem(m, elem(s, 6)), elem(m, elem(s, 7)))
        |> g(0, 5, 10, 15, elem(m, elem(s, 8)), elem(m, elem(s, 9)))
        |> g(1, 6, 11, 12, elem(m, elem(s, 10)), elem(m, elem(s, 11)))
        |> g(2, 7, 8, 13, elem(m, elem(s, 12)), elem(m, elem(s, 13)))
        |> g(3, 4, 9, 14, elem(m, elem(s, 14)), elem(m, elem(s, 15)))
      end)

    {
      bxor(h0, bxor(elem(v, 0), elem(v, 8))),
      bxor(h1, bxor(elem(v, 1), elem(v, 9))),
      bxor(h2, bxor(elem(v, 2), elem(v, 10))),
      bxor(h3, bxor(elem(v, 3), elem(v, 11))),
      bxor(h4, bxor(elem(v, 4), elem(v, 12))),
      bxor(h5, bxor(elem(v, 5), elem(v, 13))),
      bxor(h6, bxor(elem(v, 6), elem(v, 14))),
      bxor(h7, bxor(elem(v, 7), elem(v, 15)))
    }
  end

  defp g(v, a, b, c, d, x, y) do
    va = elem(v, a)
    vb = elem(v, b)
    vc = elem(v, c)
    vd = elem(v, d)

    va = band(va + vb + x, @mask64)
    vd = rotr64(bxor(vd, va), 32)
    vc = band(vc + vd, @mask64)
    vb = rotr64(bxor(vb, vc), 24)
    va = band(va + vb + y, @mask64)
    vd = rotr64(bxor(vd, va), 16)
    vc = band(vc + vd, @mask64)
    vb = rotr64(bxor(vb, vc), 63)

    v
    |> put_elem(a, va)
    |> put_elem(b, vb)
    |> put_elem(c, vc)
    |> put_elem(d, vd)
  end

  defp rotr64(x, n) do
    bor(bsr(x, n), band(bsl(x, 64 - n), @mask64))
  end

  defp decode_words(<<
         w0::little-unsigned-64,
         w1::little-unsigned-64,
         w2::little-unsigned-64,
         w3::little-unsigned-64,
         w4::little-unsigned-64,
         w5::little-unsigned-64,
         w6::little-unsigned-64,
         w7::little-unsigned-64,
         w8::little-unsigned-64,
         w9::little-unsigned-64,
         w10::little-unsigned-64,
         w11::little-unsigned-64,
         w12::little-unsigned-64,
         w13::little-unsigned-64,
         w14::little-unsigned-64,
         w15::little-unsigned-64
       >>) do
    {w0, w1, w2, w3, w4, w5, w6, w7, w8, w9, w10, w11, w12, w13, w14, w15}
  end
end
