defmodule ZcashExplorer.Crosslink do
  @moduledoc """
  Thin wrappers around zebra-crosslink TFL / staking RPCs.

  Feature-net constants (STAKING_PERIOD 10368, STAKING_DAY_WINDOW 3456,
  ACTIVE_ROSTER_MAX 12, 10% commission) have been stable since v14 and
  remain unchanged through v20.

  v20 RPC changes (important for key joining):
  - Roster RPCs (get_tfl_roster_*) now return finalizer keys and txids
    already byte-reversed (matching every other RPC).
  - getbondinfo / getfinalizerrewardbalance expect keys in that same form.
  - Hash-like values are hex strings.
  - Finalizer RPCs include the zfinv1 address beside the key.

  The helpers below treat the hex that comes back from roster / recency /
  fat-pointer RPCs as the canonical display form. The "raw" form is only
  kept for callers that still need the pre-v20 byte order.
  """

  @default_timeout 12_000

  # Feature-net parameters (stable since v14, unchanged in v20).
  # Block target on the feature net makes the window ~1 day and the
  # period ~3 days; the chain counts blocks, not wall time.
  @staking_period 10_368
  @staking_day_window 3_456
  @active_roster_max 12
  @commission_bps 1_000

  def staking_params do
    %{
      period: @staking_period,
      day_window: @staking_day_window,
      active_roster_max: @active_roster_max,
      commission_bps: @commission_bps
    }
  end

  def is_activated do
    case call("is_tfl_activated") do
      {:ok, true} -> true
      {:ok, false} -> false
      _ -> :unknown
    end
  end

  def finalized_tip do
    case call("get_tfl_final_block_height_and_hash") do
      {:ok, result} when is_map(result) ->
        {:ok,
         %{
           height: result["height"] || result["block_height"],
           hash: normalize_hash(result["hash"] || result["block_hash"])
         }}

      other ->
        other
    end
  end

  def recency_status do
    call("get_tfl_recency_status", [], 15_000)
  end

  def block_finality(hash) when is_binary(hash) do
    call("get_tfl_block_finality_from_hash", [hash])
  end

  def tx_finality(txid) when is_binary(txid) do
    call("get_tfl_tx_finality_from_hash", [txid])
  end

  def roster(unit \\ :zec) do
    method = if unit == :zats, do: "get_tfl_roster_zats", else: "get_tfl_roster_zec"
    call(method, [], 15_000)
  end

  # Prefer the method that includes zfinv1 addresses (v20+). Fall back to
  # the plain roster on older nodes.
  def roster_with_addresses do
    case call("get_tfl_roster_with_addresses", [], 15_000) do
      {:ok, list} when is_list(list) -> {:ok, list}
      _ -> roster(:zats)
    end
  end

  # Reward bank in zats. In v20 the key must be the same byte-reversed form
  # that the roster RPCs return (the display / PubKeyID form).
  def reward_balance(display_hex) when is_binary(display_hex) do
    case call("getfinalizerrewardbalance", [display_hex]) do
      {:ok, n} when is_integer(n) -> n
      {:ok, n} when is_float(n) -> trunc(n)
      _ -> 0
    end
  end

  def fat_pointer do
    call("get_tfl_fat_pointer_to_bft_chain_tip", [], 15_000)
  end

  def bond_info(bond_key) when is_binary(bond_key) do
    call("getbondinfo", [bond_key])
  end

  def block_subsidy(height \\ nil) do
    params = if is_integer(height), do: [height], else: []
    call("getblocksubsidy", params)
  end

  def staking_positions do
    call("wallet_staking_positions", [], 15_000)
  end

  def wallet_ufvk do
    call("wallet_ufvk", [], 15_000)
  end

  def spendable_funds do
    call("wallet_spendable_funds", [], 15_000)
  end

  def staking_totals do
    case call("get_tfl_staking_totals", [], 15_000) do
      {:ok, %{"bonded_zat" => b, "unbonded_zat" => u}} ->
        {:ok, %{bonded_zat: b, unbonded_zat: u}}

      {:ok, other} when is_map(other) ->
        {:ok,
         %{
           bonded_zat: other["bonded_zat"] || other["bonded"] || 0,
           unbonded_zat: other["unbonded_zat"] || other["unbonded"] || 0
         }}

      other ->
        other
    end
  end

  def bondinfo(bond_key) when is_binary(bond_key) do
    bond_info(bond_key)
  end

  def blockchain_info do
    call("getblockchaininfo")
  end

  def value_pools do
    call("getblockchaininfo")
    |> case do
      {:ok, %{"value_pools" => pools}} when is_list(pools) -> {:ok, pools}
      _ -> {:ok, []}
    end
  end

  def orchard_pool do
    case value_pools() do
      {:ok, pools} ->
        Enum.find(pools, fn p -> p["id"] == "orchard" end)

      _ ->
        nil
    end
  end

  def finalizer_count do
    case recency_status() do
      {:ok, %{"finalizer_statuses" => list}} when is_list(list) -> {:ok, length(list)}
      _ -> {:ok, 0}
    end
  end

  def pos_height do
    case recency_status() do
      {:ok, %{"my_height" => h}} when is_integer(h) -> {:ok, h}
      _ -> {:ok, nil}
    end
  end

  # v20: hash-like values arrive as hex strings. Older nodes may still send
  # a 32-byte list in internal order; reverse those so they match getblock.
  def normalize_hash(bytes) when is_list(bytes) and length(bytes) == 32 do
    bytes
    |> Enum.reverse()
    |> :binary.list_to_bin()
    |> Base.encode16(case: :lower)
  end

  def normalize_hash(hash) when is_binary(hash) do
    cleaned = String.replace(hash, ~r/^0x/i, "")

    cond do
      Regex.match?(~r/^[0-9a-fA-F]{64}$/, cleaned) ->
        String.downcase(cleaned)

      byte_size(hash) == 32 ->
        hash
        |> :binary.bin_to_list()
        |> Enum.reverse()
        |> :binary.list_to_bin()
        |> Base.encode16(case: :lower)

      true ->
        nil
    end
  end

  def normalize_hash(_), do: nil

  # v20: roster / recency / fat-pointer keys arrive already in the display
  # (byte-reversed / PubKeyID) form. We keep both forms so older call sites
  # that still expect a "raw" value continue to work.
  def pubkey_forms(hex) when is_binary(hex) do
    cleaned =
      hex
      |> String.replace(~r/^0x/i, "")
      |> String.downcase()

    if Regex.match?(~r/^[0-9a-f]{64}$/, cleaned) do
      raw = reverse_pk(cleaned)
      %{raw: raw, display: cleaned}
    else
      %{raw: cleaned, display: cleaned}
    end
  end

  def pubkey_forms(_), do: %{raw: nil, display: nil}

  @zfinv_prefix "zfinv1"

  # zfinv1 encodes the raw 32-byte pubkey then a 64-byte signature.
  # In v20 the roster display key is that pubkey already reversed, so we
  # return display = reverse(raw) to match the RPC.
  def decode_finalizer_address(@zfinv_prefix <> rest) when byte_size(rest) == 128 do
    case Base.url_decode64(rest, padding: false) do
      {:ok, <<pk::binary-size(32), _sig::binary-size(64)>>} ->
        raw = Base.encode16(pk, case: :lower)
        %{raw: raw, display: reverse_pk(raw)}

      _ ->
        nil
    end
  end

  def decode_finalizer_address(_), do: nil

  defp call(method, params \\ [], timeout \\ @default_timeout) do
    try do
      GenServer.call(Zcashex, {:call_endpoint, method, params}, timeout)
    catch
      :exit, {:timeout, _} -> {:error, :timeout}
      :exit, reason -> {:error, reason}
    end
  end

  defp reverse_pk(hex) when is_binary(hex) do
    hex
    |> String.replace(~r/^0x/i, "")
    |> Base.decode16!(case: :mixed)
    |> :binary.bin_to_list()
    |> Enum.reverse()
    |> :binary.list_to_bin()
    |> Base.encode16(case: :lower)
  end
end
