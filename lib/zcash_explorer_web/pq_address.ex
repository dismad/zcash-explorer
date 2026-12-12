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

  defp blake2b(data, outlen, pers) do
    # OTP 24+: blake2b with personalization
    state = :crypto.hash_init(:blake2b, %{size: outlen, personal: pers})
    state = :crypto.hash_update(state, data)
    :crypto.hash_final(state)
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
