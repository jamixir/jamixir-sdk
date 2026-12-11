defmodule JamixirSDK.CodecAndCryptoTest do
  use ExUnit.Case, async: true

  alias JamixirSDK.{Codec, Crypto}

  describe "BLAKE2b-256 (GP H(x))" do
    test "matches known RFC 7693 / GP v0.8.1 vectors" do
      # Empty string BLAKE2b-256
      assert Base.encode16(Crypto.blake2b_256(<<>>), case: :lower) ==
               "0e5751c026e543b2e8ab2eb06099daa1d1e5df47778f7787faab45cdf12fe3a8"

      # "hello jam" vector from jam-sample-services-gp081
      assert Base.encode16(Crypto.blake2b_256("hello jam"), case: :lower) ==
               "d582eb39b397d24e5d14d935fbc08ffe533ed47fd559ee697c6669e6547ba461"

      # 1000 rounds of BLAKE2b-256 on "hello jam"
      assert Base.encode16(Crypto.blake2b_256_rounds("hello jam", 1000), case: :lower) ==
               "b6ba2c4f8af4c504711a66f5f39921c8222da18e55de018a9911233237e21ed4"
    end

    test "handles multi-block inputs (> 128 bytes)" do
      data = String.duplicate("jam", 100)
      digest = Crypto.blake2b_256(data)
      assert byte_size(digest) == 32
      assert digest != Crypto.blake2b_256(data <> "!")
    end
  end

  describe "GP Appendix C General Natural (jam-codec Compact)" do
    test "encodes and decodes boundary values identically to jam-codec 0.1.2" do
      vectors = [
        {0, <<0>>},
        {1, <<1>>},
        {127, <<127>>},
        {128, <<0x80, 0x80>>},
        {255, <<0x80, 0xFF>>},
        {256, <<0x81, 0x00>>},
        {16_383, <<0xBF, 0xFF>>},
        {16_384, <<0xC0, 0x00, 0x40>>},
        {0xFFFFFFFFFFFFFFFF, <<0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF>>}
      ]

      for {val, expected} <- vectors do
        encoded = Codec.encode_natural(val)
        assert encoded == expected, "encode_natural(#{val}) mismatch"
        assert {:ok, ^val, <<>>} = Codec.decode_natural(encoded)
      end
    end

    test "rejects non-canonical natural encodings" do
      # 0 encoded with 2 bytes (0x80, 0x00) must fail
      assert {:error, :non_canonical_natural} = Codec.decode_natural(<<0x80, 0x00>>)
    end
  end

  describe "Typed JAM Codec round-trips" do
    test "primitives, options, lists, and tuples round-trip cleanly" do
      cases = [
        {:u8, 255},
        {:u16, 65_535},
        {:u32, 0xDEADBEEF},
        {:u64, 0xCAFEBABE_12345678},
        {:i64, -999_999},
        {:bool, true},
        {:bool, false},
        {:bytes, "hello jam"},
        {:hash32, Crypto.blake2b_256("abc")},
        {{:option, :u64}, nil},
        {{:option, :u64}, 42},
        {{:list, :u32}, [1, 2, 3, 4000]},
        {{:tuple, [:u32, :bool, :bytes]}, {7, true, "ok"}}
      ]

      for {type, val} <- cases do
        bin = Codec.encode(type, val)
        assert {:ok, ^val} = Codec.decode(type, bin)
      end
    end

    test "schema struct and enum wire encoding matches jam-codec layout" do
      alias JamixirSDK.Examples.TokenService
      alias JamixirSDK.Examples.TokenService.Account

      alice = Crypto.blake2b_256("alice")
      bob = Crypto.blake2b_256("bob")

      # Account struct: balance(u64 LE) + nonce(u32 LE) + frozen(u8)
      acc = %Account{balance: 1000, nonce: 7, frozen: true}
      encoded_acc = TokenService.encode(:account, acc)
      assert encoded_acc == <<1000::little-64, 7::little-32, 1::8>>
      assert {:ok, ^acc} = TokenService.decode(:account, encoded_acc)

      # Action enum: variant 0 = mint(to, amount), variant 1 = transfer(from, to, amount)
      mint_bin = TokenService.encode(:action, {:mint, %{to: alice, amount: 500}})
      assert mint_bin == <<0::8, alice::binary-size(32), 500::little-64>>
      assert {:ok, {:mint, %{to: ^alice, amount: 500}}} = TokenService.decode(:action, mint_bin)

      tx_bin = TokenService.encode(:action, {:transfer, %{from: alice, to: bob, amount: 250}})
      assert tx_bin == <<1::8, alice::binary-size(32), bob::binary-size(32), 250::little-64>>

      assert {:ok, {:transfer, %{from: ^alice, to: ^bob, amount: 250}}} =
               TokenService.decode(:action, tx_bin)
    end
  end
end
