defmodule ZcashExplorerWeb.TransactionLive do
  alias ZcashExplorerWeb.PqAddress
  use Phoenix.LiveView, layout: false
  import ZcashExplorerWeb.TransactionHelper

  @impl true
  def mount(%{"txid" => txid}, session, socket) do
    network = Application.get_env(:zcash_explorer, Zcashex, [])[:zcash_network] || "mainnet"
    socket = assign(socket, :network, network)
    standalone = Map.get(session, "standalone", true)

    case Zcashex.getrawtransaction(txid, 1) do
      {:ok, tx_map} ->
        tx = Zcashex.Transaction.from_map(tx_map)
        full_cache = fetch_prev_txs(tx)

        {:ok,
         assign(socket,
           tx: tx,
           tx_raw: tx_map,
           txid: txid,
           zcash_network: network,
           standalone: standalone,
           full_cache: full_cache
         )}

      _ ->
        {:ok,
         assign(socket,
           tx: nil,
           tx_raw: nil,
           txid: txid,
           zcash_network: network,
           standalone: standalone,
           full_cache: %{}
         )}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="UTF-8">
        <meta http-equiv="X-UA-Compatible" content="IE=edge">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <meta name="csrf-token" content={Plug.CSRFProtection.get_csrf_token()} />
        <title>Transaction <%= @txid %> - Zcash Explorer</title>
        <link rel="stylesheet" href="/assets/app.css">
        <script defer phx-track-static type="text/javascript" src="/js/app.js"></script>
      </head>
      <body class="bg-gray-50 dark:bg-gray-900">
        <%= if @standalone do %>
          <header class="bg-gradient-to-r from-blue-950 via-blue-900 to-blue-800 text-white sticky top-0 z-50 shadow-md">
            <div class="max-w-7xl mx-auto px-4 sm:px-6 lg:px-8">
              <div class="h-14 flex items-center justify-between">
                <div class="flex items-center gap-x-3 flex-shrink-0">
                  <a href="/" class="flex items-center">
                    <img src="/images/zcash-icon-white.svg" class="h-8 w-8" alt="Zcash">
                  </a>
                  <a href="/" class="text-xl font-semibold tracking-tight">Zcash Block Explorer</a>
                </div>
              </div>
            </div>
          </header>
        <% end %>
        <div class="mx-auto px-4 py-8">
          <h1 class="text-base sm:text-2xl font-semibold mb-6">
            <span class="text-gray-500 font-normal">Transaction</span>
            <br class="sm:hidden" />
            <span class="font-mono text-sm sm:text-xl break-all"><%= @txid %></span>
          </h1>
          <div class="grid grid-cols-1 md:grid-cols-3 gap-6">
            <!-- Stats -->
            <div class="bg-white dark:bg-gray-800 shadow rounded-lg p-6">
              <dl class="space-y-4">
                <div class="flex justify-between">
                  <dt class="text-gray-500">Confirmations</dt>
                  <dd class="font-semibold"><%= @tx && @tx.confirmations || 0 %></dd>
                </div>
                <div class="flex justify-between">
                  <dt class="text-gray-500">Block Height</dt>
                  <dd><%= @tx && @tx.height %></dd>
                </div>
                <div class="flex justify-between">
                  <dt class="text-gray-500">Size</dt>
                  <dd><%= @tx && @tx.size %> bytes</dd>
                </div>
                <div class="flex justify-between">
                  <dt class="text-gray-500">Fee</dt>
                  <dd class="font-medium">
                    <%= if f = explicit_fee_zec(@tx) do %>
                      <%= format_zec(f) %> ZEC
                      <span class="text-xs text-gray-400">(explicit)</span>
                    <% else %>
                      <%= format_zec(tx_fee(@tx, @full_cache)) %> ZEC
                    <% end %>
                  </dd>
                </div>
              </dl>
            </div>
            <!-- More stats -->
            <div class="bg-white dark:bg-gray-800 shadow rounded-lg p-6">
              <dl class="space-y-4">
                <div class="flex justify-between">
                  <dt class="text-gray-500">Public Inputs / Outputs</dt>
                  <dd><%= public_input_count(@tx) %> / <%= public_output_count(@tx) %></dd>
                </div>
                <div class="flex justify-between">
                  <dt class="text-gray-500">Shielded Inputs / Outputs</dt>
                  <dd>
                    <%= length(@tx && @tx.vShieldedSpend || []) %> /
                    <%= length(@tx && @tx.vShieldedOutput || []) %>
                  </dd>
                </div>
                <div class="flex justify-between">
                  <dt class="text-gray-500">Orchard Actions</dt>
                  <dd><%= orchard_action_count(@tx) %></dd>
                </div>
                <div class="flex justify-between">
                  <dt class="text-gray-500">Ironwood Actions</dt>
                  <dd><%= ironwood_action_count(@tx) %></dd>
                </div>
              </dl>
            </div>
            <!-- TX Type + Pools + Turnstile -->
            <div class="bg-white dark:bg-gray-800 shadow rounded-lg p-6">
              <div class="flex flex-col gap-3">
                <div class="flex items-center gap-3">
                  <span class="text-gray-500 text-sm">Type</span>
                  <%= tx_type(@tx) %>
                  <%= if vb = version_badge(@tx), do: vb %>
                  <%= if has_pq?(@tx), do: pq_badge() %>
                </div>
                <div class="flex flex-wrap items-center gap-2">
                  <span class="text-gray-500 text-sm">Pools</span>
                  <%= for badge <- pool_badges(@tx) do %>
                    <%= badge %>
                  <% end %>
                </div>
                <%= if @tx && turnstile?(@tx) do %>
                  <div class="pt-2 border-t border-gray-100 dark:border-gray-700">
                    <div class="flex justify-between items-center gap-2">
                      <span class="text-gray-500 text-sm">Turnstile</span>
                      <span class="font-mono font-medium text-violet-700 dark:text-violet-300">
                        <%= format_zec(turnstile_amount_zec(@tx)) %> ZEC
                      </span>
                    </div>
                  </div>
                <% end %>
              </div>
            </div>
          </div>
          <%= if @tx && is_coinbase_tx?(@tx) do %>
          <% cb = coinbase_tx_breakdown(@tx) %>
          <div class="bg-white dark:bg-gray-800 shadow rounded-lg p-4 sm:p-6 mt-6">
            <h2 class="text-lg font-semibold mb-4">Coinbase Value Creation</h2>
            <dl class="grid grid-cols-2 sm:grid-cols-4 gap-x-4 gap-y-3 text-sm">
              <div>
                <dt class="text-gray-500">Transparent outputs</dt>
                <dd class="mt-1 font-medium"><%= format_zec(cb.transparent) %> ZEC</dd>
              </div>
              <div>
                <dt class="text-gray-500">Ironwood (shielded)</dt>
                <dd class="mt-1 font-medium text-emerald-600 dark:text-emerald-400"><%= format_zec(cb.ironwood) %> ZEC</dd>
              </div>
              <div>
                <dt class="text-gray-500">Sapling (shielded)</dt>
                <dd class="mt-1 font-medium"><%= format_zec(cb.sapling) %> ZEC</dd>
              </div>
              <div>
                <dt class="text-gray-500">Total created</dt>
                <dd class="mt-1 font-semibold"><%= format_zec(cb.total) %> ZEC</dd>
              </div>
            </dl>
          </div>
          <% end %>
          <%= if @tx && v7?(@tx) do %>
          <div class="bg-white dark:bg-gray-800 shadow rounded-lg p-4 sm:p-6 mt-6">
            <h2 class="text-lg font-semibold mb-4">NU8 / V7 Details</h2>
            <dl class="grid grid-cols-1 sm:grid-cols-2 gap-x-4 gap-y-3 text-sm">
              <%= if has_value_pool_deltas?(@tx) do %>
                <div class="sm:col-span-2">
                  <dt class="text-gray-500 mb-1">Value Pool Deltas</dt>
                  <dd class="font-mono text-xs bg-gray-50 dark:bg-gray-700 p-2 rounded space-y-1">
                    <%= for d <- List.wrap(value_pool_deltas(@tx)) do %>
                      <% bt = Map.get(d, "bundleType") || Map.get(d, :bundleType) %>
                      <% zat = Map.get(d, "valueZat") || Map.get(d, :valueZat) || Map.get(d, "value") || Map.get(d, :value) %>
                      <div>
                        <%= bundle_type_label(bt) %> (type <%= bt %>):
                        <%= if is_integer(zat), do: zat / 100_000_000, else: zat %> ZEC
                      </div>
                    <% end %>
                  </dd>
                </div>
              <% end %>
              <%= if fee = Map.get(@tx, :fee) || Map.get(@tx, "fee") do %>
                <div>
                  <dt class="text-gray-500">Explicit Fee (zat)</dt>
                  <dd class="mt-1 font-medium"><%= fee %></dd>
                </div>
              <% end %>
              <%= if nsm = Map.get(@tx, :nsmValueBalance) || Map.get(@tx, "nsmValueBalance") do %>
                <div>
                  <dt class="text-gray-500">NSM Value Balance</dt>
                  <dd class="mt-1 font-medium"><%= nsm %></dd>
                </div>
              <% end %>
              <%= if cb = Map.get(@tx, :coinbase) || Map.get(@tx, "coinbase") do %>
                <div class="sm:col-span-2">
                  <dt class="text-gray-500 mb-1">Coinbase Object</dt>
                  <dd class="font-mono text-xs bg-gray-50 dark:bg-gray-700 p-2 rounded break-all">
                    <%= inspect(cb) %>
                  </dd>
                </div>
              <% end %>
            </dl>
          </div>
          <% end %>
          <%= public_transfers_section(assigns) %>
        </div>
      </body>
    </html>
    """
  end

  defp public_transfers_section(assigns) do
    ~H"""
    <div class="mt-8 bg-white dark:bg-gray-800 shadow rounded-lg p-4 sm:p-6">
      <h2 class="text-lg font-semibold mb-4">Public Transfers</h2>
      <div class="flex flex-col lg:flex-row lg:items-start gap-4 lg:gap-8">
        <div class="flex-1 min-w-0">
          <div class="text-sm text-gray-500 mb-3">
            Inputs (<%= public_input_count(@tx) %>)
          </div>
          <div class="space-y-2">
            <%= for vin <- public_inputs(@tx) do %>
              <% address = get_input_address(vin, @full_cache) %>
              <% amount = get_input_value(vin, @full_cache) %>
              <% label = address || input_fallback_label(vin) %>
              <div class="flex flex-col sm:flex-row sm:justify-between sm:items-center gap-1 py-3 px-3 bg-gray-50 dark:bg-gray-700 rounded border dark:border-gray-600">
                <div class="min-w-0">
                  <%= if address && is_binary(address) && String.starts_with?(address, "t") do %>
                    <a href={"/address/#{address}"} class="font-mono text-sm text-indigo-600 hover:underline break-all"><%= address %></a>
                  <% else %>
                    <span class="font-mono text-sm text-gray-500 break-all"><%= label %></span>
                  <% end %>
                  <%= if pq_input?(vin) do %>
                    <span class="ml-2 text-xs text-teal-600">PQ</span>
                  <% end %>
                </div>
                <span class="font-medium text-sm whitespace-nowrap">
                  <%= format_zec(amount) %> ZEC
                </span>
              </div>
            <% end %>
          </div>
        </div>
        <div class="hidden lg:flex items-center justify-center text-3xl text-gray-300 pt-8">
          →
        </div>
        <div class="flex lg:hidden items-center justify-center text-2xl text-gray-300 py-1">
          ↓
        </div>
        <div class="flex-1 min-w-0">
          <div class="text-sm text-gray-500 mb-3">
            Outputs (<%= public_output_count(@tx) %>)
          </div>
          <div class="space-y-2">
            <%= for vout <- public_outputs(@tx) do %>
              <% address = first_address(vout) %>
              <% pq = pq_output?(vout) %>
              <% value = Map.get(vout, :value) || Map.get(vout, "value") || 0 %>
              <% net = pq_network(@network, @tx) %>
              <% vout = if pq, do: Map.put(vout, :network, net), else: vout %>
              <div class="flex flex-col sm:flex-row sm:justify-between sm:items-center gap-1 py-3 px-3 bg-gray-50 dark:bg-gray-700 rounded border dark:border-gray-600">
                <div class="min-w-0">
                  <% shown = address || pq_output_label(vout) %>
                  <div class="min-w-0">
                    <div class="flex items-center gap-1.5 mb-1">
                      <%= if badge = address_badge(address_kind(shown)) do %>
                        <% {label, title} = badge %>
                        <span class="text-xs px-1.5 py-0.5 rounded bg-indigo-100 text-indigo-700" title={title}><%= label %></span>
                      <% end %>
                      <%= if pq do %>
                        <span class="text-xs px-1.5 py-0.5 rounded bg-teal-100 text-teal-700 dark:bg-teal-900 dark:text-teal-300" title="Post-quantum transparent output (Bonsai, 160-bit SPHINCS)">PQ</span>
                      <% end %>
                    </div>
                    <%= if shown && is_binary(shown) && (String.starts_with?(shown, "t") or String.starts_with?(shown, "u") or String.starts_with?(shown, "z")) do %>
                      <a href={"/address/#{shown}"} class="font-mono text-sm text-indigo-600 hover:underline break-all"><%= shown %></a>
                    <% else %>
                      <span class="font-mono text-sm text-gray-700 dark:text-gray-300 break-all"><%= shown %></span>
                    <% end %>
                  </div>
                </div>
                <span class="font-medium text-sm whitespace-nowrap">
                  <%= format_zec(value) %> ZEC
                </span>
              </div>
            <% end %>
          </div>
        </div>
      </div>
    </div>
    """
  end

  defp tx_fee(nil, _), do: 0.0

  defp tx_fee(tx, full_cache) do
    # Prefer ZIP 2002 explicit fee on V7
    case explicit_fee_zec(tx) do
      f when is_number(f) and f >= 0 ->
        f

      _ ->
        if is_coinbase_tx?(tx) do
          0.0
        else
          vin_sum = calculate_vin_sum(tx, full_cache)
          vout_sum = calculate_vout_sum(tx)
          vpub_old = calculate_vpub_old(tx)
          vpub_new = calculate_vpub_new(tx)
          sapling = Map.get(tx, :valueBalanceZat) || Map.get(tx, "valueBalanceZat") || 0

          orchard =
            case Map.get(tx, :orchard) || Map.get(tx, "orchard") do
              %{valueBalanceZat: z} when is_number(z) -> z
              %{"valueBalanceZat" => z} when is_number(z) -> z
              _ -> 0
            end

          ironwood =
            case Map.get(tx, :ironwood) || Map.get(tx, "ironwood") do
              %{valueBalanceZat: z} when is_number(z) -> z
              %{"valueBalanceZat" => z} when is_number(z) -> z
              _ -> 0
            end

          # Adjust with valuePoolDeltas when present (V7)
          deltas = value_pool_deltas(tx)
          delta_adj =
            if is_map(deltas) do
              Enum.reduce(deltas, 0, fn {_k, v}, acc ->
                if is_number(v), do: acc + round(v), else: acc
              end)
            else
              0
            end

          fee_zats = vin_sum - vout_sum - vpub_old + vpub_new + sapling + orchard + ironwood + delta_adj
          # Never show a negative calculated fee for non-coinbase
          max(fee_zats, 0) / 100_000_000.0
        end
    end
  end

  defp is_coinbase_tx?(tx) do
    vin = Map.get(tx, :vin) || Map.get(tx, "vin") || []
    v7_cb = Map.get(tx, :coinbase) || Map.get(tx, "coinbase")

    match?([%{coinbase: c} | _] when c != nil, vin) or
      match?([%{"coinbase" => c} | _] when c != nil, vin) or
      (is_map(v7_cb) and v7_cb != %{})
  end

  defp calculate_vin_sum(tx, full_cache) do
    Enum.reduce(Map.get(tx, :vin) || Map.get(tx, "vin") || [], 0, fn vin, acc ->
      acc + get_input_value(vin, full_cache)
    end)
  end

  defp get_input_value(vin, full_cache) do
    g = fn m, k -> Map.get(m, k) || Map.get(m, to_string(k)) end

    cond do
      g.(vin, :valueZat) != nil ->
        g.(vin, :valueZat)

      g.(vin, :valueSat) != nil ->
        g.(vin, :valueSat)

      g.(vin, :value) != nil ->
        round(g.(vin, :value) * 100_000_000)

      g.(vin, :txid) && g.(vin, :vout) != nil ->
        prev_tx = Map.get(full_cache, g.(vin, :txid))
        idx = g.(vin, :vout)
        out = resolve_prev_output(prev_tx, idx)

        if out do
          g.(out, :valueZat) || g.(out, :valueSat) ||
            round((g.(out, :value) || 0) * 100_000_000)
        else
          0
        end

      true ->
        0
    end
  end

  defp calculate_vout_sum(tx) do
    Enum.reduce(Map.get(tx, :vout) || Map.get(tx, "vout") || [], 0, fn vout, acc ->
      acc + safe_zats(vout)
    end)
  end

  defp calculate_vpub_old(tx) do
    Enum.reduce(Map.get(tx, :vjoinsplit) || Map.get(tx, "vjoinsplit") || [], 0, fn j, acc ->
      acc + (Map.get(j, :vpub_oldZat) || Map.get(j, "vpub_oldZat") || 0)
    end)
  end

  defp calculate_vpub_new(tx) do
    Enum.reduce(Map.get(tx, :vjoinsplit) || Map.get(tx, "vjoinsplit") || [], 0, fn j, acc ->
      acc + (Map.get(j, :vpub_newZat) || Map.get(j, "vpub_newZat") || 0)
    end)
  end

  defp safe_zats(item) do
    Map.get(item, :valueZat) || Map.get(item, :valueSat) ||
      round((Map.get(item, :value) || 0) * 100_000_000) || 0
  end


  defp short_addr(addr) when is_binary(addr) and byte_size(addr) > 24 do
    String.slice(addr, 0, 12) <> "…" <> String.slice(addr, -8, 8)
  end
  defp short_addr(addr), do: addr

  defp first_address(vout) do
    case vout && Map.get(vout, :scriptPubKey) && Map.get(vout.scriptPubKey, :addresses) do
      addresses when is_list(addresses) and length(addresses) > 0 -> hd(addresses)
      _ -> nil
    end
  end


  # NU8 is on testnet (height ~4.7M). Prefer config, but a mainnet
  # default on a high-height chain is testnet.
  defp pq_network(configured, tx) do
    height = Map.get(tx, :height) || Map.get(tx, "height") || 0
    case configured do
      n when n in ["testnet", :testnet, "test"] -> :testnet
      n when n in ["mainnet", :mainnet, "main"] and height > 4_000_000 -> :testnet
      n when n in ["mainnet", :mainnet, "main"] -> :mainnet
      _ -> :testnet
    end
  end

  # ZIP 316 Rev 2 HRPs
  # mainnet: u / zu / tu    testnet: utest / zutest / tutest
  defp address_kind(addr) when is_binary(addr) do
    cond do
      String.starts_with?(addr, "tutest") or String.starts_with?(addr, "tu") -> :tu
      String.starts_with?(addr, "zutest") or String.starts_with?(addr, "zu") -> :zu
      String.starts_with?(addr, "utest") or String.starts_with?(addr, "u1") -> :u
      String.starts_with?(addr, "t") -> :transparent
      String.starts_with?(addr, "z") -> :shielded
      true -> :other
    end
  end
  defp address_kind(_), do: :other

  defp address_badge(:tu), do: {"tu", "ZIP 316 Rev 2 transparent-enabled (may include PQ receiver)"}
  defp address_badge(:zu), do: {"zu", "ZIP 316 Rev 2 shielded-only"}
  defp address_badge(:u), do: {"u", "ZIP 316 Rev 0 unified"}
  defp address_badge(_), do: nil

  defp get_input_address(vin, full_cache) do
    g = fn m, k -> Map.get(m, k) || Map.get(m, to_string(k)) end

    cond do
      g.(vin, :address) != nil ->
        g.(vin, :address)

      g.(vin, :txid) && g.(vin, :vout) != nil ->
        prev_tx = Map.get(full_cache, g.(vin, :txid))
        idx = g.(vin, :vout)
        out = resolve_prev_output(prev_tx, idx)

        if out do
          spk = g.(out, :scriptPubKey) || g.(out, "scriptPubKey")
          List.first((spk && (Map.get(spk, :addresses) || Map.get(spk, "addresses"))) || []) ||
            pq_output_label(out)
        else
          nil
        end

      true ->
        nil
    end
  end

  defp fetch_prev_txs(tx) do
    txids =
      (public_inputs(tx))
      |> Enum.map(&(Map.get(&1, :txid) || Map.get(&1, "txid")))
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    txids
    |> Task.async_stream(&Zcashex.getrawtransaction(&1, 1), max_concurrency: 8, timeout: 10_000)
    |> Enum.reduce(%{}, fn
      {:ok, {:ok, raw}}, acc ->
        prev_tx = Zcashex.Transaction.from_map(raw)
        Map.put(acc, prev_tx.txid, prev_tx)

      _, acc ->
        acc
    end)
  end

  defp format_zec(nil), do: "0.00000000"

  defp format_zec(amount) when is_integer(amount) do
    (amount / 100_000_000)
    |> Decimal.from_float()
    |> Decimal.round(8)
    |> Decimal.to_string(:normal)
  end

  defp format_zec(amount) when is_float(amount) or is_number(amount) do
    amount
    |> Decimal.from_float()
    |> Decimal.round(8)
    |> Decimal.to_string(:normal)
  end

  defp format_zec(_), do: "0.00000000"

  defp coinbase_tx_breakdown(tx) when is_map(tx) do
    transparent =
      Enum.reduce(Map.get(tx, :vout) || Map.get(tx, "vout") || [], 0.0, fn vout, acc ->
        acc + (Map.get(vout, :value) || Map.get(vout, "value") || 0.0)
      end)

    ironwood_zats = abs(get_value_balance_zats(tx, :ironwood))
    sapling_zats = abs(get_value_balance_zats(tx, :sapling))

    %{
      transparent: transparent,
      ironwood: ironwood_zats / 100_000_000.0,
      sapling: sapling_zats / 100_000_000.0,
      total: transparent + ironwood_zats / 100_000_000.0 + sapling_zats / 100_000_000.0
    }
  end

  defp get_value_balance_zats(tx, :ironwood) do
    case Map.get(tx, :ironwood) || Map.get(tx, "ironwood") do
      %{valueBalanceZat: z} when is_number(z) -> z
      %{"valueBalanceZat" => z} when is_number(z) -> z
      _ -> 0
    end
  end

  defp get_value_balance_zats(tx, :sapling) do
    Map.get(tx, :valueBalanceZat) || Map.get(tx, "valueBalanceZat") || 0
  end

  defp public_inputs(nil), do: []
  defp public_inputs(tx) do
    vin = Map.get(tx, :vin) || Map.get(tx, "vin") || []
    pq = Map.get(tx, :pqvin) || Map.get(tx, "pqvin") || []
    vin ++ pq
  end

  defp public_outputs(nil), do: []
  defp public_outputs(tx) do
    vout = Map.get(tx, :vout) || Map.get(tx, "vout") || []
    pq = Map.get(tx, :pqvout) || Map.get(tx, "pqvout") || []
    vout ++ pq
  end

  defp public_input_count(tx), do: length(public_inputs(tx))
  defp public_output_count(tx), do: length(public_outputs(tx))


  # Absolute output index: legacy vout[0..k-1], then pqvout[0..] at index k+j
  defp resolve_prev_output(nil, _), do: nil
  defp resolve_prev_output(prev_tx, idx) when is_integer(idx) and idx >= 0 do
    vout = Map.get(prev_tx, :vout) || Map.get(prev_tx, "vout") || []
    pqvout = Map.get(prev_tx, :pqvout) || Map.get(prev_tx, "pqvout") || []
    k = length(vout)

    cond do
      idx < k ->
        Enum.at(vout, idx)

      idx - k < length(pqvout) ->
        Enum.at(pqvout, idx - k)

      true ->
        nil
    end
  end
  defp resolve_prev_output(_, _), do: nil

  defp input_fallback_label(vin) when is_map(vin) do
    txid = Map.get(vin, "txid") || Map.get(vin, :txid)
    vout = Map.get(vin, "vout") || Map.get(vin, :vout)
    cond do
      is_binary(txid) and vout != nil ->
        String.slice(txid, 0, 8) <> "…:" <> to_string(vout)
      is_binary(txid) ->
        "spend " <> String.slice(txid, 0, 8) <> "…"
      Map.get(vin, "hex") || Map.get(vin, :hex) ->
        "PQ/raw input"
      true ->
        "—"
    end
  end
  defp input_fallback_label(_), do: "—"

  defp pq_input?(vin) when is_map(vin) do
    Map.has_key?(vin, "parameterSet") or Map.has_key?(vin, :parameterSet) or
      Map.has_key?(vin, "commitment") or Map.has_key?(vin, :commitment) or
      Map.get(vin, "pq") == true
  end
  defp pq_input?(_), do: false

  defp pq?(vin) when is_map(vin) do
    Map.has_key?(vin, "parameterSet") or Map.has_key?(vin, :parameterSet) or
      Map.has_key?(vin, "scriptSig") and Map.has_key?(vin, "txid") and
        not Map.has_key?(vin, "scriptSig") or
      Map.get(vin, "pq") == true
  end
  defp pq?(_), do: false

  defp pq_label(vin) when is_map(vin) do
    cond do
      Map.get(vin, "txid") || Map.get(vin, :txid) ->
        txid = Map.get(vin, "txid") || Map.get(vin, :txid)
        "PQ spend #{String.slice(txid, 0, 8)}…"
      Map.get(vin, "hex") || Map.get(vin, :hex) ->
        "PQ/raw input"
      true ->
        "—"
    end
  end
  defp pq_label(_), do: "—"

  defp pq_output?(vout) when is_map(vout) do
    Map.has_key?(vout, "parameterSet") or Map.has_key?(vout, :parameterSet) or
      Map.has_key?(vout, "commitment") or Map.has_key?(vout, :commitment)
  end
  defp pq_output?(_), do: false

  defp pq_output_title(vout) when is_map(vout) do
    c = Map.get(vout, "commitment") || Map.get(vout, :commitment) || ""
    set = Map.get(vout, "parameterSet") || Map.get(vout, :parameterSet) || "pq"
    "Post-quantum transparent output. Parameter set: " <> to_string(set) <>
      ". Commitment: " <> to_string(c)
  end
  defp pq_output_title(_), do: "Post-quantum output"

  defp pq_output_label(vout) when is_map(vout) do
    c = Map.get(vout, "commitment") || Map.get(vout, :commitment)
    scheme = Map.get(vout, "scheme") || Map.get(vout, :scheme) || 1
    network =
      case Map.get(vout, :network) || Map.get(vout, "network") do
        n when n in [:mainnet, "mainnet", "main"] -> :mainnet
        n when n in [:testnet, "testnet", "test"] -> :testnet
        _ -> :testnet
      end

    case c && PqAddress.encode(c, scheme, network) do
      addr when is_binary(addr) ->
        addr

      _ ->
        set = Map.get(vout, "parameterSet") || Map.get(vout, :parameterSet) || "pq"
        short =
          if is_binary(c) and byte_size(c) >= 8 do
            String.slice(c, 0, 8) <> "…"
          else
            ""
          end
        String.capitalize(to_string(set)) <> " " <> short
    end
  end
  defp pq_output_label(_), do: "PQ output"


end
