defmodule ZcashExplorerWeb.PqAddress do
  @moduledoc """
  Encode a ZIP 273 PQ receiver as a ZIP 316 Rev 2 tu/tutest address.

  Item: typecode 0x04 | length 0x21 | scheme (1) | commitment (32)
  Then: append HRP padded to 16 bytes, F4Jumble, Bech32m.
  """

  import Bitwise

  @typecode 0x04
  @item_len 0x21
  @outbytes 64

  def encode(commitment_hex, scheme, network \\ :testnet)
      when is_binary(commitment_hex) and is_integer(scheme) do
    with {:ok, commitment} <- decode_hex(commitment_hex),
         true <- byte_size(commitment) == 32 do
      hrp = hrp(network)
      raw = <<@typecode, @item_len, scheme>> <> commitment
      padding = String.pad_trailing(hrp, 16, <<0>>)
      jumbled = f4jumble(raw <> padding)
      bech32m_encode(hrp, jumbled)
    else
      _ -> nil
    end
  end

  defp hrp(:mainnet), do: "tu"
  defp hrp(_), do: "tutest"

  defp decode_hex(hex) do
    hex = String.trim(hex)
    if rem(byte_size(hex), 2) == 0 do
      {:ok, Base.decode16!(hex, case: :mixed)}
    else
      :error
    end
  rescue
    _ -> :error
  end

  # --- F4Jumble (ZIP 316) ---
  defp f4jumble(msg) when byte_size(msg) >= 48 do
    left_len = min(@outbytes, div(byte_size(msg), 2))
    do_f4(msg, left_len)
  end

  defp do_f4(msg, left_len) do
    msg
    |> g_round(0, left_len)
    |> h_round(0, left_len)
    |> g_round(1, left_len)
    |> h_round(1, left_len)
  end

  defp g_round(msg, i, left_len) do
    <<left::binary-size(left_len), right::binary>> = msg
    xored = xor_chunks(right, left, i)
    left <> xored
  end

  defp h_round(msg, i, left_len) do
    <<left::binary-size(left_len), right::binary>> = msg
    h = blake2b(right, left_len, h_pers(i))
    :crypto.exor(left, h) <> right
  end

  defp xor_chunks(right, left, i) do
    right
    |> chunk(@outbytes)
    |> Enum.with_index()
    |> Enum.map(fn {chunk, j} ->
      g = blake2b(left, @outbytes, g_pers(i, j))
      :crypto.exor(chunk, binary_part(g, 0, byte_size(chunk)))
    end)
    |> IO.iodata_to_binary()
  end

  defp chunk(bin, n), do: chunk(bin, n, [])
  defp chunk(<<>>, _n, acc), do: Enum.reverse(acc)
  defp chunk(bin, n, acc) when byte_size(bin) <= n, do: Enum.reverse([bin | acc])
  defp chunk(bin, n, acc) do
    <<c::binary-size(n), rest::binary>> = bin
    chunk(rest, n, [c | acc])
  end

  # "UA_F4Jumble_H" + i + 0 + 0
  defp h_pers(i), do: "UA_F4Jumble_H" <> <<i, 0, 0>>
  # "UA_F4Jumble_G" + i + j_le16
  defp g_pers(i, j), do: "UA_F4Jumble_G" <> <<i, band(j, 0xFF), bsr(j, 8)>>

  # Pure BLAKE2b so we don't depend on :crypto.hash_init/2 (OTP 24+ only).
  # Supports the personalization string F4Jumble requires.
  defp blake2b(data, outlen, pers) do
    ZcashExplorerWeb.PqAddress.Blake2b.hash(data, outlen, pers)
  end

  # --- Bech32m (BIP 350), no 90-char limit ---
  @charset "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
  @bech32m_const 0x2BC830A3

  defp bech32m_encode(hrp, data) do
    five = convert_bits(data, 8, 5, true)
    values = hrp_expand(hrp) ++ five ++ [0, 0, 0, 0, 0, 0]
    chk = bxor(polymod(values), @bech32m_const)
    checksum = for i <- 0..5, do: band(bsr(chk, 5 * (5 - i)), 31)
    hrp <> "1" <> to_charset(five ++ checksum)
  end

  defp hrp_expand(hrp) do
    upper = for <<c <- hrp>>, do: bsr(c, 5)
    lower = for <<c <- hrp>>, do: band(c, 31)
    upper ++ [0] ++ lower
  end

  defp polymod(values) do
    Enum.reduce(values, 1, fn v, chk ->
      b = bsr(chk, 25)
      chk = bxor(bsl(band(chk, 0x1FFFFFF), 5), v)
      chk = if (band(b, 1)) != 0, do: bxor(chk, 0x3B6A57B2), else: chk
      chk = if (band(b, 2)) != 0, do: bxor(chk, 0x26508E6D), else: chk
      chk = if (band(b, 4)) != 0, do: bxor(chk, 0x1EA119FA), else: chk
      chk = if (band(b, 8)) != 0, do: bxor(chk, 0x3D4233DD), else: chk
      if (band(b, 16)) != 0, do: bxor(chk, 0x2A1462B3), else: chk
    end)
  end

  defp convert_bits(data, from, to, pad) do
    acc = {0, 0, []}
    {acc_val, bits, out} =
      Enum.reduce(:binary.bin_to_list(data), acc, fn value, {a, b, o} ->
        a = bor(bsl(a, from), value)
        b = b + from
        drain(a, b, o, to)
      end)

    out =
      if pad and bits > 0 do
        o = [band(bsl(acc_val, to - bits), (1 <<< to) - 1) | out]
        o
      else
        out
      end

    Enum.reverse(out)
  end

  defp drain(a, b, o, to) when b >= to do
    b = b - to
    o = [band(bsr(a, b), (1 <<< to) - 1) | o]
    drain(a, b, o, to)
  end
  defp drain(a, b, o, _to), do: {a, b, o}

  defp to_charset(values) do
    chars = for v <- values, do: String.at(@charset, v)
    Enum.join(chars)
  end
end

defmodule ZcashExplorerWeb.PqAddress.Blake2b do
  @moduledoc false
  import Bitwise

  @iv [
    0x6A09E667F3BCC908, 0xBB67AE8584CAA73B, 0x3C6EF372FE94F82B, 0xA54FF53A5F1D36F1,
    0x510E527FADE682D1, 0x9B05688C2B3E6C1F, 0x1F83D9ABFB41BD6B, 0x5BE0CD19137E2179
  ]
  @sigma [
    [0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15],
    [14,10,4,8,9,15,13,6,1,12,0,2,11,7,5,3],
    [11,8,12,0,5,2,15,13,10,14,3,6,7,1,9,4],
    [7,9,3,1,13,12,11,14,2,6,5,10,4,0,15,8],
    [9,0,5,7,2,4,10,15,14,1,11,12,6,8,3,13],
    [2,12,6,10,0,11,8,3,4,13,7,5,15,14,1,9],
    [12,5,1,15,14,13,4,10,0,7,6,3,9,2,8,11],
    [13,11,7,14,12,1,3,9,5,0,15,4,8,6,2,10],
    [6,15,14,9,11,3,0,8,12,2,13,7,1,4,10,5],
    [10,2,8,4,7,6,1,5,15,11,9,14,3,12,13,0],
    [0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15],
    [14,10,4,8,9,15,13,6,1,12,0,2,11,7,5,3]
  ]

  def hash(data, outlen, pers) when outlen in 1..64 do
    h = init(outlen, pers)
    h = compress_blocks(h, data, 0)
    <<result::binary-size(outlen), _::binary>> = pack8(h)
    result
  end

  defp compress_blocks(h, data, t) do
    case data do
      <<block::binary-size(128), rest::binary>> when byte_size(rest) > 0 ->
        compress_blocks(compress(h, block, t + 128, false), rest, t + 128)
      <<block::binary-size(128)>> ->
        compress(h, block, t + 128, true)
      partial ->
        padded = String.pad_trailing(partial, 128, <<0>>)
        compress(h, padded, t + byte_size(partial), true)
    end
  end

  defp init(outlen, pers) do
    pers = String.pad_trailing(pers, 16, <<0>>)
    # BLAKE2b parameter block is exactly 64 bytes (RFC 7693)
    # 0: digest len, 1: key len, 2: fanout, 3: depth,
    # 4-7: leaf length, 8-15: node offset, 16: node depth,
    # 17: inner length, 18-31: reserved, 32-47: salt, 48-63: personal
    param = <<
      outlen, 0, 1, 1,
      0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0,
      0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      pers::binary-size(16)
    >>
    xor_iv(param)
  end

  defp xor_iv(param) do
    <<p0::64-little, p1::64-little, p2::64-little, p3::64-little,
      p4::64-little, p5::64-little, p6::64-little, p7::64-little>> = param
    Enum.zip(@iv, [p0, p1, p2, p3, p4, p5, p6, p7])
    |> Enum.map(fn {a, b} -> bxor(a, b) end)
  end

  defp compress(h, block, t, last?) do
    v = h ++ @iv
    v = List.replace_at(v, 12, bxor(Enum.at(v, 12), t &&& 0xFFFFFFFFFFFFFFFF))
    v = List.replace_at(v, 13, bxor(Enum.at(v, 13), bsr(t, 64)))
    v = if last?, do: List.replace_at(v, 14, bnot(Enum.at(v, 14)) &&& 0xFFFFFFFFFFFFFFFF), else: v
    m = for <<x::64-little <- block>>, do: x
    v = Enum.reduce(0..11, v, fn r, v -> round(v, m, r) end)
    Enum.with_index(h) |> Enum.map(fn {hi, i} -> bxor(bxor(hi, Enum.at(v, i)), Enum.at(v, i + 8)) end)
  end

  defp round(v, m, r) do
    s = Enum.at(@sigma, r)
    v = mix(v, m, 0, 4, 8, 12, Enum.at(s, 0), Enum.at(s, 1))
    v = mix(v, m, 1, 5, 9, 13, Enum.at(s, 2), Enum.at(s, 3))
    v = mix(v, m, 2, 6, 10, 14, Enum.at(s, 4), Enum.at(s, 5))
    v = mix(v, m, 3, 7, 11, 15, Enum.at(s, 6), Enum.at(s, 7))
    v = mix(v, m, 0, 5, 10, 15, Enum.at(s, 8), Enum.at(s, 9))
    v = mix(v, m, 1, 6, 11, 12, Enum.at(s, 10), Enum.at(s, 11))
    v = mix(v, m, 2, 7, 8, 13, Enum.at(s, 12), Enum.at(s, 13))
    mix(v, m, 3, 4, 9, 14, Enum.at(s, 14), Enum.at(s, 15))
  end

  defp mix(v, m, a, b, c, d, xi, yi) do
    va = Enum.at(v, a); vb = Enum.at(v, b); vc = Enum.at(v, c); vd = Enum.at(v, d)
    va = band(va + vb + Enum.at(m, xi), 0xFFFFFFFFFFFFFFFF)
    vd = rotr64(bxor(vd, va), 32)
    vc = band(vc + vd, 0xFFFFFFFFFFFFFFFF)
    vb = rotr64(bxor(vb, vc), 24)
    va = band(va + vb + Enum.at(m, yi), 0xFFFFFFFFFFFFFFFF)
    vd = rotr64(bxor(vd, va), 16)
    vc = band(vc + vd, 0xFFFFFFFFFFFFFFFF)
    vb = rotr64(bxor(vb, vc), 63)
    v |> List.replace_at(a, va) |> List.replace_at(b, vb) |> List.replace_at(c, vc) |> List.replace_at(d, vd)
  end

  defp rotr64(x, n), do: band(bor(bsr(x, n), bsl(x, 64 - n)), 0xFFFFFFFFFFFFFFFF)
  defp pack8(h), do: for x <- h, into: <<>>, do: <<x::64-little>>
end
