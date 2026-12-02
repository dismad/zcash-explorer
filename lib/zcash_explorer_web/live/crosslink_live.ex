defmodule ZcashExplorerWeb.CrosslinkLive do
  use Phoenix.LiveView, layout: false

  @refresh_ms 12_000
  # crosslink_monolith feature-net (v14–v20): STAKING_PERIOD / STAKING_DAY_WINDOW / ACTIVE_ROSTER_MAX_N
  @staking_day_length 10_368
  @staking_window 3_456
  @active_roster_max 12
  @commission_bps 1_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Process.send_after(self(), :refresh, @refresh_ms)

    network = Application.get_env(:zcash_explorer, Zcashex, [])[:zcash_network] || "testnet"

    {:ok,
     assign(socket,
       page_title: "Crosslink",
       zcash_network: network,
       show_raw: false,
       show_positions: false,
       show_roster: true,
       roster_view: :table,
       selected_finalizer: nil,
       staking_window: @staking_window,
       staking_period: @staking_day_length,
       active_roster_max: @active_roster_max,
       data: load_data()
     )}
  end

  @impl true
  def handle_info(:refresh, socket) do
    Process.send_after(self(), :refresh, @refresh_ms)
    {:noreply, assign(socket, data: load_data())}
  end

  @impl true
  def handle_event("toggle_raw", _, socket) do
    {:noreply, assign(socket, show_raw: !socket.assigns.show_raw)}
  end

  def handle_event("toggle_roster", _, socket) do
    {:noreply, assign(socket, show_roster: !socket.assigns.show_roster)}
  end

  def handle_event("toggle_positions", _, socket) do
    {:noreply, assign(socket, show_positions: !socket.assigns.show_positions)}
  end

  def handle_event("roster_view", %{"view" => view}, socket) do
    view = if view == "chart", do: :chart, else: :table
    {:noreply, assign(socket, roster_view: view)}
  end

  def handle_event("select_finalizer", %{"key" => key}, socket) do
    selected =
      if socket.assigns.selected_finalizer == key do
        nil
      else
        key
      end

    {:noreply, assign(socket, selected_finalizer: selected)}
  end

  def handle_event("clear_finalizer", _, socket) do
    {:noreply, assign(socket, selected_finalizer: nil)}
  end

  defp load_data do
    height =
      case Zcashex.getblockcount() do
        {:ok, h} when is_integer(h) -> h
        _ -> nil
      end

    tip =
      case ZcashExplorer.Crosslink.finalized_tip() do
        {:ok, t} -> t
        _ -> nil
      end

    roster =
      case ZcashExplorer.Crosslink.roster_with_addresses() do
        {:ok, list} when is_list(list) ->
          list
          |> Enum.map(&normalize_roster_entry/1)
          |> Enum.sort_by(& &1.stake, :desc)
          |> annotate_roster()

        _ ->
          []
      end

    orchard =
      case ZcashExplorer.Crosslink.orchard_pool() do
        {:ok, pool} when is_map(pool) -> pool
        _ -> nil
      end

    finalizer_count =
      case ZcashExplorer.Crosslink.finalizer_count() do
        {:ok, n} -> n
        _ -> 0
      end

    pos_height =
      case ZcashExplorer.Crosslink.pos_height() do
        {:ok, h} -> h
        _ -> nil
      end

    staking =
      case ZcashExplorer.Crosslink.staking_totals() do
        {:ok, totals} -> totals
        _ -> %{bonded_zat: 0, unbonded_zat: 0}
      end

    positions =
      case ZcashExplorer.Crosslink.staking_positions() do
        {:ok, pos} when is_map(pos) -> normalize_positions(pos)
        _ -> %{active: [], withdrawable: []}
      end

    recency =
      case ZcashExplorer.Crosslink.recency_status() do
        {:ok, s} -> s
        _ -> nil
      end

    signers =
      case ZcashExplorer.Crosslink.fat_pointer() do
        {:ok, %{"signatures" => sigs}} when is_list(sigs) ->
          Enum.map(sigs, fn
            %{"pub_key" => k} -> ZcashExplorer.Crosslink.pubkey_forms(k).display
            _ -> nil
          end)
          |> Enum.reject(&is_nil/1)

        _ ->
          []
      end

    subsidy =
      case ZcashExplorer.Crosslink.block_subsidy() do
        {:ok, s} when is_map(s) -> s
        _ -> nil
      end

    difficulty =
      case ZcashExplorer.Crosslink.blockchain_info() do
        {:ok, %{"difficulty" => d}} when is_number(d) ->
          d

        _ ->
          case Cachex.get(:app_cache, "metrics") do
            {:ok, %{"difficulty" => d}} when is_number(d) -> d
            _ -> nil
          end
      end

    network_solps =
      case Cachex.get(:app_cache, "networksolps") do
        {:ok, n} when is_number(n) ->
          n

        _ ->
          try do
            case GenServer.call(Zcashex, {:call_endpoint, "getnetworksolps", [120, -1]}, 12_000) do
              {:ok, n} when is_number(n) -> n
              _ -> nil
            end
          catch
            :exit, _ -> nil
          end
      end

    finalizer_status_map = build_finalizer_status_map(recency)
    roster = align_roster_keys(roster, finalizer_status_map)
    inactive = inactive_finalizers(roster, recency, finalizer_status_map)
    sunburst = build_sunburst(roster, finalizer_status_map)
    spendable =
      case ZcashExplorer.Crosslink.spendable_funds() do
        {:ok, funds} when is_map(funds) -> funds
        _ -> nil
      end

    ufvk =
      case ZcashExplorer.Crosslink.wallet_ufvk() do
        {:ok, ufvk} when is_binary(ufvk) -> ufvk
        _ -> nil
      end

    %{
      activated: ZcashExplorer.Crosslink.is_activated(),
      height: height,
      tip: tip,
      lag: if(height && tip && tip.height, do: height - tip.height, else: nil),
      pos_height: pos_height,
      finalizer_count: finalizer_count,
      difficulty: difficulty,
      network_solps: network_solps,
      staking_day: staking_day_info(height),
      roster: roster,
      inactive: inactive,
      active_roster_max: @active_roster_max,
      commission_bps: @commission_bps,
      spendable: spendable,
      ufvk: ufvk,
      total_stake: Enum.reduce(roster, 0.0, fn e, acc -> acc + e.stake end),
      orchard: orchard,
      staking: staking,
      positions: positions,
      recency: recency,
      signers: signers,
      subsidy: subsidy,
      finalizer_status_map: finalizer_status_map,
      sunburst: sunburst
    }
  end

  # --- online = voted at latest height ----------------------------------------

  defp online?(nil), do: false

  # no_yes_votes_in_my_height is a 2x2 matrix [[nil, yes]_prevote, [nil, yes]_precommit].
  # It is always present, so a non-empty list is not a vote. Sum the four counts.
  defp online?(status) when is_map(status) do
    case status["no_yes_votes_in_my_height"] do
      [[a, b], [c, d]] -> vote_count(a) + vote_count(b) + vote_count(c) + vote_count(d) > 0
      rows when is_list(rows) ->
        Enum.any?(rows, fn
          [x, y] -> vote_count(x) + vote_count(y) > 0
          n -> vote_count(n) > 0
        end)
      _ -> false
    end
  end

  defp vote_count(n) when is_integer(n), do: n
  defp vote_count(n) when is_float(n), do: trunc(n)
  defp vote_count(_), do: 0

  defp build_sunburst([], _), do: nil

  defp build_sunburst(roster, status_map) do
    total = Enum.reduce(roster, 0.0, fn e, acc -> acc + e.stake end)

    if total <= 0 do
      nil
    else
      {online_list, offline_list} =
        Enum.split_with(roster, fn e -> online?(Map.get(status_map, e.key)) end)

      online_stake = Enum.reduce(online_list, 0.0, fn e, a -> a + e.stake end)
      offline_stake = total - online_stake

      inner = [
        %{
          id: "online",
          label: "Online",
          stake: online_stake,
          frac: online_stake / total,
          color: "#10b981"
        },
        %{
          id: "offline",
          label: "Offline",
          stake: offline_stake,
          frac: offline_stake / total,
          color: "#f43f5e"
        }
      ]

      palette_online = ~w(#34d399 #6ee7b7 #a7f3d0 #059669 #047857 #14b8a6 #2dd4bf #99f6e4)
      palette_offline = ~w(#fb7185 #fda4af #fecdd3 #e11d48 #be123c #f97316 #fdba74 #fecaca)

      outer_online =
        online_list
        |> Enum.with_index()
        |> Enum.map(fn {e, i} ->
          %{
            key: e.key,
            short: short_key(e.key),
            stake: e.stake,
            frac: e.stake / total,
            group: :online,
            color: Enum.at(palette_online, rem(i, length(palette_online)))
          }
        end)

      outer_offline =
        offline_list
        |> Enum.with_index()
        |> Enum.map(fn {e, i} ->
          %{
            key: e.key,
            short: short_key(e.key),
            stake: e.stake,
            frac: e.stake / total,
            group: :offline,
            color: Enum.at(palette_offline, rem(i, length(palette_offline)))
          }
        end)

      online_pct = online_stake / total * 100
      %{
        total: total,
        online_stake: online_stake,
        offline_stake: offline_stake,
        online_pct: online_pct,
        stalled: online_pct < 66.7,
        inner: inner,
        outer: outer_online ++ outer_offline
      }
    end
  end

  defp donut_slice(cx, cy, r_in, r_out, a0, a1) do
    a1 =
      if a1 - a0 >= 2 * :math.pi() - 0.0001 do
        a0 + 2 * :math.pi() - 0.0001
      else
        a1
      end

    x0o = cx + r_out * :math.sin(a0)
    y0o = cy - r_out * :math.cos(a0)
    x1o = cx + r_out * :math.sin(a1)
    y1o = cy - r_out * :math.cos(a1)
    x0i = cx + r_in * :math.sin(a1)
    y0i = cy - r_in * :math.cos(a1)
    x1i = cx + r_in * :math.sin(a0)
    y1i = cy - r_in * :math.cos(a0)

    large = if a1 - a0 > :math.pi(), do: 1, else: 0

    "M #{x0o} #{y0o} A #{r_out} #{r_out} 0 #{large} 1 #{x1o} #{y1o} " <>
      "L #{x0i} #{y0i} A #{r_in} #{r_in} 0 #{large} 0 #{x1i} #{y1i} Z"
  end

  defp slices_with_angles(segments) do
    segments
    |> Enum.reduce({0.0, []}, fn seg, {angle, acc} ->
      sweep = Map.fetch!(seg, :frac) * 2 * :math.pi()
      a0 = angle
      a1 = angle + sweep
      {a1, acc ++ [Map.merge(seg, %{a0: a0, a1: a1})]}
    end)
    |> elem(1)
  end

  # --- normalize / format -----------------------------------------------------

  defp normalize_positions(%{"active" => active, "withdrawable" => withdrawable}) do
    active_list =
      (active || %{})
      |> Enum.flat_map(fn {finalizer, bonds} ->
        Enum.map(bonds || [], fn bond ->
          %{
            finalizer: finalizer,
            pk: bond["pk"] || bond["bond_key"],
            create_height: bond["create_height"],
            initial_zat: bond["initial_val"] || 0,
            latest_zat: bond["latest_val"] || 0
          }
        end)
      end)
      |> Enum.sort_by(& &1.latest_zat, :desc)

    withdrawable_list =
      (withdrawable || [])
      |> Enum.map(fn bond ->
        %{
          pk: bond["pk"] || bond["bond_key"],
          latest_zat: bond["latest_val"] || bond["value"] || 0
        }
      end)
      |> Enum.sort_by(& &1.latest_zat, :desc)

    %{active: active_list, withdrawable: withdrawable_list}
  end

  defp normalize_positions(_), do: %{active: [], withdrawable: []}

  defp build_finalizer_status_map(%{"finalizer_statuses" => list}) when is_list(list) do
    Enum.reduce(list, %{}, fn
      [key, status], acc when is_binary(key) and is_map(status) ->
        put_status(acc, key, status)

      {key, status}, acc when is_binary(key) and is_map(status) ->
        put_status(acc, key, status)

      %{"pub_key" => key, "status" => status}, acc when is_binary(key) and is_map(status) ->
        put_status(acc, key, status)

      _, acc ->
        acc
    end)
  end

  defp build_finalizer_status_map(_), do: %{}

  defp put_status(acc, key, status) do
    forms = ZcashExplorer.Crosslink.pubkey_forms(key)
    acc
    |> Map.put(forms.raw, status)
    |> Map.put(forms.display, status)
    |> Map.put(String.downcase(key), status)
  end

  defp normalize_roster_entry(%{"pub_key" => k, "voting_power" => v} = entry) do
    forms = ZcashExplorer.Crosslink.pubkey_forms(k)
    voting_zat = to_zat(v)
    reward_zat = if(forms.raw, do: ZcashExplorer.Crosslink.reward_balance(forms.raw), else: 0)
    bonds_zat = max(voting_zat - reward_zat, 0)

    %{
      key: forms.display,
      raw_key: forms.raw,
      zfinv: zfinv_of(entry["finalizer_address"]),
      bonds: bond_txids(entry["txids"]),
      stake: voting_zat / 1.0e8,
      voting_zat: voting_zat,
      reward_zat: reward_zat,
      bonds_zat: bonds_zat,
      active: true
    }
  end

  defp normalize_roster_entry([k, v]) do
    forms = ZcashExplorer.Crosslink.pubkey_forms(to_string(k))
    %{key: forms.display, raw_key: forms.raw, zfinv: nil, bonds: [], stake: to_float(v), voting_zat: 0, reward_zat: 0, bonds_zat: 0, active: true}
  end

  defp normalize_roster_entry(other), do: %{key: inspect(other), raw_key: nil, zfinv: nil, bonds: [], stake: 0.0, voting_zat: 0, reward_zat: 0, bonds_zat: 0, active: false}

  defp bond_txids(list) when is_list(list) do
    Enum.map(list, fn
      %{"txid" => txid, "zats" => z} -> %{txid: to_string(txid), zats: to_zat(z)}
      _ -> nil
    end)
    |> Enum.reject(&is_nil/1)
  end
  defp bond_txids(_), do: []

  defp zfinv_of("zfinv1" <> _ = s) when byte_size(s) == 134, do: s
  defp zfinv_of(_), do: nil

  defp short_zfinv("zfinv1" <> rest) when byte_size(rest) >= 20 do
    "zfinv1" <> String.slice(rest, 0, 10) <> ".." <> String.slice(rest, -10, 10)
  end
  defp short_zfinv(_), do: nil

  defp to_zat(v) when is_integer(v), do: v
  defp to_zat(v) when is_float(v), do: trunc(v)
  defp to_zat(v) when is_binary(v) do
    case Integer.parse(v) do
      {n, _} -> n
      _ -> 0
    end
  end
  defp to_zat(_), do: 0

  defp annotate_roster(roster) do
    active_stake =
      roster
      |> Enum.take(@active_roster_max)
      |> Enum.reduce(0.0, fn e, acc -> acc + e.stake end)

    roster
    |> Enum.with_index(1)
    |> Enum.map(fn {entry, rank} ->
      active = rank <= @active_roster_max and entry.stake > 0
      commission_share =
        if active and active_stake > 0 do
          entry.stake / active_stake * (@commission_bps / 10_000)
        else
          0.0
        end

      Map.merge(entry, %{
        rank: rank,
        active: active,
        commission_share: commission_share
      })
    end)
  end

  defp align_roster_keys(roster, status_map) do
    Enum.map(roster, fn entry ->
      key =
        cond do
          Map.has_key?(status_map, entry.key) -> entry.key
          is_binary(entry.raw_key) and Map.has_key?(status_map, entry.raw_key) -> entry.raw_key
          true -> entry.key
        end

      %{entry | key: key}
    end)
  end

  defp inactive_finalizers(roster, %{"finalizer_statuses" => list}, status_map) when is_list(list) do
    roster_keys =
      roster
      |> Enum.flat_map(fn e -> [e.key, e.raw_key] end)
      |> Enum.reject(&is_nil/1)
      |> MapSet.new()

    list
    |> Enum.flat_map(fn
      [key, status] when is_binary(key) and is_map(status) -> [{key, status}]
      {key, status} when is_binary(key) and is_map(status) -> [{key, status}]
      _ -> []
    end)
    |> Enum.reject(fn {key, _} ->
      forms = ZcashExplorer.Crosslink.pubkey_forms(key)
      MapSet.member?(roster_keys, forms.display) or MapSet.member?(roster_keys, forms.raw)
    end)
    |> Enum.map(fn {key, status} ->
      forms = ZcashExplorer.Crosslink.pubkey_forms(key)
      display = if Map.has_key?(status_map, forms.display), do: forms.display, else: forms.raw
      %{key: display, status: status, active: false}
    end)
  end

  defp inactive_finalizers(_, _, _), do: []

  defp to_float(v) when is_number(v), do: v * 1.0

  defp to_float(v) when is_binary(v) do
    case Float.parse(v) do
      {f, _} -> f
      _ -> 0.0
    end
  end

  defp to_float(_), do: 0.0

  defp staking_day_info(nil), do: nil

  defp staking_day_info(height) do
    offset = rem(height, @staking_day_length)
    cycle = div(height, @staking_day_length)

    base = %{
      offset: offset,
      cycle: cycle,
      period: @staking_day_length,
      window: @staking_window
    }

    if offset < @staking_window do
      Map.merge(base, %{status: :open, remaining: @staking_window - offset, next_in: nil})
    else
      Map.merge(base, %{
        status: :closed,
        remaining: nil,
        next_in: @staking_day_length - offset
      })
    end
  end

  defp staking_day_pct(%{status: :open, remaining: rem}) do
    max(0, min(100, rem / @staking_window * 100))
  end

  defp staking_day_pct(%{status: :closed, next_in: n}) do
    closed_len = @staking_day_length - @staking_window
    elapsed = closed_len - n
    max(0, min(100, elapsed / closed_len * 100))
  end

  defp staking_day_pct(_), do: 0

  defp fmt_utc(n) when is_integer(n) and n > 0 do
    case DateTime.from_unix(n) do
      {:ok, dt} -> Calendar.strftime(dt, "%Y-%m-%d %H:%M:%S UTC")
      _ -> Integer.to_string(n)
    end
  end
  defp fmt_utc(_), do: "—"

  defp vote_summary([[pn, py], [cn, cy]]) do
    "prevote nil #{vote_count(pn)}, yes #{vote_count(py)} · precommit nil #{vote_count(cn)}, yes #{vote_count(cy)}"
  end
  defp vote_summary(_), do: "—"

  defp subsidy_zec(n) when is_number(n), do: :erlang.float_to_binary(n / 1.0e8, decimals: 3)
  defp subsidy_zec(%{"zat" => z}) when is_number(z), do: subsidy_zec(z)
  defp subsidy_zec(%{"value" => v}) when is_number(v), do: :erlang.float_to_binary(v * 1.0, decimals: 3)
  defp subsidy_zec(_), do: "—"

  defp my_bonds_zat(%{active: active}, entry) when is_list(active) do
    keys = MapSet.new([entry.key, entry.raw_key] |> Enum.reject(&is_nil/1) |> Enum.map(&String.downcase/1))
    active
    |> Enum.filter(fn b -> String.downcase(to_string(b.finalizer)) in keys end)
    |> Enum.reduce(0, fn b, acc -> acc + (b.latest_zat || 0) end)
  end
  defp my_bonds_zat(_, _), do: 0

  defp format_stake(n) when is_number(n) do
    :erlang.float_to_binary(n * 1.0, decimals: 3)
  end

  defp format_stake(_), do: "—"

  defp format_pool(%{"chainValue" => v}) when is_number(v) do
    :erlang.float_to_binary(v * 1.0, decimals: 3) <> " cTAZ"
  end

  defp format_pool(%{"chainValueZat" => z}) when is_number(z) do
    :erlang.float_to_binary(z / 1.0e8, decimals: 3) <> " cTAZ"
  end

  defp format_pool(_), do: "—"

  defp format_zat(n) when is_number(n) and n >= 0 do
    :erlang.float_to_binary(n / 1.0e8, decimals: 3)
  end

  defp format_zat(_), do: "—"

  defp format_solps(n) when is_number(n) do
    cond do
      n >= 1_000_000 -> :erlang.float_to_binary(n / 1_000_000.0, decimals: 2) <> " MSol/s"
      n >= 1_000 -> :erlang.float_to_binary(n / 1_000.0, decimals: 2) <> " kSol/s"
      true -> :erlang.float_to_binary(n * 1.0, decimals: 1) <> " Sol/s"
    end
  end

  defp format_solps(_), do: "—"

  defp short_key(key) when is_binary(key) and byte_size(key) > 16 do
    String.slice(key, 0, 8) <> "…" <> String.slice(key, -6, 6)
  end

  defp short_key(key), do: key

  defp hex_fingerprint(key) when is_binary(key) do
    freq =
      key
      |> String.downcase()
      |> String.graphemes()
      |> Enum.frequencies()

    chars = Enum.map(?0..?9, &<<&1>>) ++ Enum.map(?a..?f, &<<&1>>)

    max_count =
      freq
      |> Map.values()
      |> Enum.max(fn -> 1 end)

    Enum.map(chars, fn c ->
      count = Map.get(freq, c, 0)
      pct = if max_count > 0, do: count / max_count * 100, else: 0
      hue = if max_count > 1, do: (count - 1) / (max_count - 1) * 300, else: 180

      %{
        char: c,
        count: count,
        pct: pct,
        color: "hsl(#{Float.round(hue * 1.0, 1)}, 85%, 55%)"
      }
    end)
    |> Enum.filter(&(&1.count > 0))
  end

  defp hex_fingerprint(_), do: []

  defp liveness_dot(nil), do: "bg-gray-400"

  defp liveness_dot(status) when is_map(status) do
    if online?(status), do: "bg-emerald-500", else: "bg-rose-500"
  end

  defp selected_status(data, key) do
    Map.get(data.finalizer_status_map || %{}, key)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="UTF-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <meta name="csrf-token" content={Plug.CSRFProtection.get_csrf_token()} />
        <title>Crosslink · Zcash Explorer</title>
        <link rel="stylesheet" href="/assets/app.css">
        <script defer phx-track-static type="text/javascript" src="/js/app.js"></script>
      </head>
      <body class="bg-gray-50 dark:bg-gray-900 min-h-screen text-gray-900 dark:text-gray-100">
        <header class="bg-gradient-to-r from-blue-950 via-blue-900 to-blue-800 text-white sticky top-0 z-50 shadow-md">
          <div class="max-w-7xl mx-auto px-4 sm:px-6 lg:px-8">
            <div class="h-14 flex items-center justify-between">
              <div class="flex items-center gap-x-3">
                <a href="/" class="flex items-center">
                  <img src="/images/zcash-icon-white.svg" class="h-8 w-8" alt="Zcash">
                </a>
                <span class="font-semibold tracking-wide">Crosslink</span>
                <span class="text-xs bg-blue-700/60 px-2 py-0.5 rounded"><%= @zcash_network %></span>
              </div>
              <a href="/" class="text-sm hover:underline opacity-90">← Explorer</a>
            </div>
          </div>
        </header>

        <main class="max-w-6xl mx-auto px-4 py-8 space-y-6">
          <h1 class="text-2xl font-bold">Crosslink Status</h1>

          <div class="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-4">
            <div class="rounded-xl shadow-sm border border-gray-200 dark:border-gray-700 bg-white dark:bg-gray-800 p-4">
              <div class="text-xs uppercase tracking-wider text-gray-500 dark:text-gray-400">TFL Activated</div>
              <div class="mt-2 text-2xl font-bold">
                <%= case @data.activated do %>
                  <% true -> %><span class="text-emerald-500">Crosslink</span>
                  <% false -> %><span class="text-amber-500">PoW bootstrap</span>
                  <% _ -> %><span class="text-gray-400">—</span>
                <% end %>
              </div>
              <p class="mt-1 text-xs text-gray-500">
                <%= case @data.activated do %>
                  <% true -> %>Active roster earns commission
                  <% false -> %>Finality starts after activation
                  <% _ -> %>Node did not answer is_tfl_activated
                <% end %>
              </p>
            </div>
            <div class="rounded-xl shadow-sm border border-gray-200 dark:border-gray-700 bg-white dark:bg-gray-800 p-4">
              <div class="text-xs uppercase tracking-wider text-gray-500 dark:text-gray-400">Chain Height</div>
              <div class="mt-2 text-2xl font-bold tabular-nums"><%= @data.height || "—" %></div>
            </div>
            <div class="rounded-xl shadow-sm border border-gray-200 dark:border-gray-700 bg-white dark:bg-gray-800 p-4">
              <div class="text-xs uppercase tracking-wider text-gray-500 dark:text-gray-400">Finalized Tip</div>
              <div class="mt-2 text-2xl font-bold tabular-nums">
                <%= if @data.tip && @data.tip.hash do %>
                  <a href={"/blocks/#{@data.tip.hash}"} class="text-blue-600 dark:text-blue-400 hover:underline">
                    <%= @data.tip.height %>
                  </a>
                <% else %>
                  <%= if @data.tip, do: @data.tip.height, else: "—" %>
                <% end %>
              </div>
              <%= if @data.lag do %>
                <div class={"mt-1 text-sm font-medium " <> if(@data.lag <= 5, do: "text-emerald-500", else: if(@data.lag <= 20, do: "text-amber-500", else: "text-rose-500"))}>
                  lag <%= @data.lag %> block<%= if @data.lag != 1, do: "s" %>
                </div>
              <% end %>
            </div>
            <div class="rounded-xl shadow-sm border border-gray-200 dark:border-gray-700 bg-white dark:bg-gray-800 p-4">
              <div class="text-xs uppercase tracking-wider text-gray-500 dark:text-gray-400">Staking Day</div>
              <%= if @data.staking_day do %>
                <div class="mt-2 text-2xl font-bold">
                  <%= if @data.staking_day.status == :open do %>
                    <span class="text-emerald-500">Open</span>
                  <% else %>
                    <span class="text-amber-500">Closed</span>
                  <% end %>
                </div>
                <div class="mt-2">
                  <div class="h-2 w-full bg-gray-200 dark:bg-gray-700 rounded-full overflow-hidden">
                    <div
                      class={"h-full rounded-full transition-all " <> if(@data.staking_day.status == :open, do: "bg-emerald-500", else: "bg-amber-500")}
                      style={"width: #{staking_day_pct(@data.staking_day)}%"}
                    ></div>
                  </div>
                  <div class="mt-1 text-sm text-gray-500 dark:text-gray-400">
                    <%= if @data.staking_day.status == :open do %>
                      <%= @data.staking_day.remaining %> / <%= @staking_window %> blocks left in window
                    <% else %>
                      opens in <%= @data.staking_day.next_in %> blocks
                    <% end %>
                    <span class="block text-gray-400">cycle <%= @data.staking_day.cycle %> · <%= @staking_period %> blocks (~3d)</span>
                  </div>
                </div>
              <% else %>
                <div class="mt-2 text-2xl font-bold text-gray-400">—</div>
              <% end %>
            </div>
          </div>

                    <div class="grid grid-cols-1 md:grid-cols-3 gap-4">
            <!-- PoW -->
            <div class="rounded-xl shadow-sm border border-gray-200 dark:border-gray-700 bg-white dark:bg-gray-800 p-5">
              <h2 class="text-sm font-semibold uppercase tracking-wider text-gray-500 dark:text-gray-400 mb-4">
                Proof of Work
              </h2>
              <dl class="space-y-3 text-sm">
                <div class="flex justify-between">
                  <dt class="text-gray-500 dark:text-gray-400">Height</dt>
                  <dd class="font-medium tabular-nums"><%= @data.height || "—" %></dd>
                </div>
                <div class="flex justify-between">
                  <dt class="text-gray-500 dark:text-gray-400">Finalized</dt>
                  <dd class="font-medium tabular-nums text-right">
                    <%= if @data.tip && @data.tip.hash do %>
                      <a href={"/blocks/#{@data.tip.hash}"} class="text-blue-600 dark:text-blue-400 hover:underline">
                        <%= @data.tip.height %>
                      </a>
                      <%= if @data.lag do %>
                        <span class={"ml-2 text-xs " <> if(@data.lag <= 5, do: "text-emerald-500", else: "text-amber-500")}>
                          (lag <%= @data.lag %>)
                        </span>
                      <% end %>
                    <% else %>
                      <%= if @data.tip, do: @data.tip.height, else: "—" %>
                    <% end %>
                  </dd>
                </div>
                <div class="flex justify-between">
                  <dt class="text-gray-500 dark:text-gray-400">Difficulty</dt>
                  <dd class="font-medium tabular-nums">
                    <%= if @data.difficulty do %>
                      <%= :erlang.float_to_binary(@data.difficulty * 1.0, decimals: 4) %>
                    <% else %>
                      —
                    <% end %>
                  </dd>
                </div>
                <div class="flex justify-between">
                  <dt class="text-gray-500 dark:text-gray-400">Network Sol/s</dt>
                  <dd class="font-medium tabular-nums"><%= format_solps(@data.network_solps) %></dd>
                </div>
              </dl>
              <a href="/miners" class="mt-4 inline-flex items-center text-sm font-medium text-blue-600 dark:text-blue-400 hover:underline">
                Top miners
              </a>
            </div>

            <!-- PoS / TFL -->
            <div class="rounded-xl shadow-sm border border-gray-200 dark:border-gray-700 bg-white dark:bg-gray-800 p-5">
              <h2 class="text-sm font-semibold uppercase tracking-wider text-gray-500 dark:text-gray-400 mb-4">
                Proof of Stake · TFL
              </h2>
              <dl class="space-y-3 text-sm">
                <div class="flex justify-between">
                  <dt class="text-gray-500 dark:text-gray-400">TFL Activated</dt>
                  <dd class="font-medium">
                    <%= case @data.activated do %>
                      <% true -> %><span class="text-emerald-500">Yes</span>
                      <% false -> %><span class="text-rose-500">No</span>
                      <% _ -> %><span class="text-gray-400">—</span>
                    <% end %>
                  </dd>
                </div>
                <div class="flex justify-between">
                  <dt class="text-gray-500 dark:text-gray-400">PoS Height</dt>
                  <dd class="font-medium tabular-nums"><%= @data.pos_height || "—" %></dd>
                </div>
                <div class="flex justify-between">
                  <dt class="text-gray-500 dark:text-gray-400">Active roster</dt>
                  <dd class="font-medium tabular-nums"><%= Enum.count(@data.roster, & &1.active) %> / <%= @active_roster_max %></dd>
                </div>
                <div class="flex justify-between">
                  <dt class="text-gray-500 dark:text-gray-400">Heard from</dt>
                  <dd class="font-medium tabular-nums"><%= @data.finalizer_count %></dd>
                </div>
                <div class="flex justify-between">
                  <dt class="text-gray-500 dark:text-gray-400">Fat pointer</dt>
                  <dd class="font-medium tabular-nums"><%= length(@data.signers) %> sigs</dd>
                </div>
                <div class="flex justify-between">
                  <dt class="text-gray-500 dark:text-gray-400">Subsidy</dt>
                  <dd class="font-medium tabular-nums text-xs">
                    <%= if @data.subsidy do %>
                      miner <%= subsidy_zec(@data.subsidy["miner"]) %> · total <%= subsidy_zec(@data.subsidy["total_block_subsidy"] || @data.subsidy["totalblocksubsidy"]) %>
                    <% else %>
                      —
                    <% end %>
                  </dd>
                </div>
                <div class="flex justify-between">
                  <dt class="text-gray-500 dark:text-gray-400">Commission</dt>
                  <dd class="font-medium tabular-nums">10% active · 90% bonds</dd>
                </div>
                <div class="flex justify-between">
                  <dt class="text-gray-500 dark:text-gray-400">Online stake</dt>
                  <dd class="font-medium tabular-nums">
                    <%= if @data.sunburst do %>
                      <span class={if(@data.sunburst.stalled or (@data.lag && @data.lag > 20), do: "text-rose-500", else: "text-emerald-500")}>
                        <%= :erlang.float_to_binary(@data.sunburst.online_pct, decimals: 1) %>%
                        <%= if @data.sunburst.stalled or (@data.lag && @data.lag > 20), do: " stalled" %>
                      </span>
                    <% else %>
                      —
                    <% end %>
                  </dd>
                </div>
              </dl>
            </div>

            <!-- Pools -->
            <div class="rounded-xl shadow-sm border border-gray-200 dark:border-gray-700 bg-white dark:bg-gray-800 p-5">
              <h2 class="text-sm font-semibold uppercase tracking-wider text-gray-500 dark:text-gray-400 mb-4">
                Pools
              </h2>
              <dl class="space-y-3 text-sm">
                <div class="flex justify-between">
                  <dt class="text-gray-500 dark:text-gray-400">Orchard</dt>
                  <dd class="font-medium tabular-nums">
                    <%= if @data.orchard, do: format_pool(@data.orchard), else: "—" %>
                  </dd>
                </div>
                <div class="flex justify-between">
                  <dt class="text-gray-500 dark:text-gray-400">Staking Bonded</dt>
                  <dd class="font-medium tabular-nums"><%= format_zat(@data.staking.bonded_zat) %></dd>
                </div>
                <div class="flex justify-between">
                  <dt class="text-gray-500 dark:text-gray-400">Staking Unbonded</dt>
                  <dd class="font-medium tabular-nums"><%= format_zat(@data.staking.unbonded_zat) %></dd>
                </div>
                <div class="flex justify-between">
                  <dt class="text-gray-500 dark:text-gray-400">Roster Stake</dt>
                  <dd class="font-medium tabular-nums"><%= format_stake(@data.total_stake) %> cTAZ</dd>
                </div>
              </dl>
            </div>
          </div>

          <%= if @selected_finalizer do %>
            <% status = selected_status(@data, @selected_finalizer) %>
            <div class="rounded-xl shadow-sm border border-emerald-300 dark:border-emerald-700 bg-white dark:bg-gray-800">
              <button
                type="button"
                phx-click="clear_finalizer"
                class="w-full px-5 py-4 flex items-center justify-between text-left hover:bg-gray-50 dark:hover:bg-gray-700/40 transition"
              >
                <div class="min-w-0 flex items-center gap-3">
                  <div class="flex items-end gap-px shrink-0" style="height: 28px;">
                    <%= for bar <- hex_fingerprint(@selected_finalizer) do %>
                      <div style={"width: 5px; height: #{max(round(bar.pct / 100 * 28), 3)}px; background-color: #{bar.color}; border-radius: 2px 2px 0 0;"}></div>
                    <% end %>
                  </div>
                  <div class="min-w-0">
                    <span class="font-semibold">Finalizer Detail</span>
                    <span class="ml-2 font-mono text-xs text-gray-500"><%= short_key(@selected_finalizer) %></span>
                  </div>
                </div>
                <span class="text-gray-400 text-sm shrink-0">Close ✕</span>
              </button>
              <div class="px-5 pb-5 space-y-4">
                <% entry = Enum.find(@data.roster, &(&1.key == @selected_finalizer)) %>
                <div>
                  <div class="text-xs text-gray-500 mb-1">zfinv1</div>
                  <div class="font-mono text-xs break-all text-gray-800 dark:text-gray-200">
                    <%= (entry && entry.zfinv) || "Not in roster response. The node did not return a signed finalizer address." %>
                  </div>
                  <div class="mt-1 font-mono text-[10px] text-gray-400 break-all" title="reversed pubkey"><%= @selected_finalizer %></div>
                </div>
                <%= if entry do %>
                  <dl class="grid grid-cols-2 sm:grid-cols-4 gap-3 text-sm">
                    <div>
                      <dt class="text-gray-500">Total active bonds</dt>
                      <dd class="font-medium tabular-nums"><%= format_zat(entry.bonds_zat) %></dd>
                    </div>
                    <div>
                      <dt class="text-gray-500">My bonds</dt>
                      <dd class="font-medium tabular-nums">
                        <%= format_zat(my_bonds_zat(@data.positions, entry)) %>
                        <span class="text-xs text-gray-400">this node</span>
                      </dd>
                    </div>
                    <div>
                      <dt class="text-gray-500">Reward bank</dt>
                      <dd class="font-medium tabular-nums text-amber-600"><%= format_zat(entry.reward_zat) %></dd>
                    </div>
                    <div>
                      <dt class="text-gray-500">Voting power</dt>
                      <dd class="font-medium tabular-nums"><%= format_stake(entry.stake) %></dd>
                    </div>
                    <div>
                      <dt class="text-gray-500">Commission share</dt>
                      <dd class="font-medium tabular-nums text-emerald-600">
                        <%= if entry.active, do: :erlang.float_to_binary(entry.commission_share * 100, decimals: 2) <> "%", else: "inactive" %>
                      </dd>
                    </div>
                  </dl>
                <% end %>
                <dl class="grid grid-cols-1 sm:grid-cols-2 gap-3 text-sm">
                  <div>
                    <dt class="text-gray-500">Voted at latest height</dt>
                    <dd class="font-medium">
                      <%= if online?(status) do %>
                        <span class="text-emerald-500">Yes</span>
                      <% else %>
                        <span class="text-rose-500">No</span>
                      <% end %>
                    </dd>
                  </div>
                  <div>
                    <dt class="text-gray-500">Highest round vote</dt>
                    <dd class="font-medium"><%= status && status["highest_round_vote"] || "—" %></dd>
                  </div>
                  <div>
                    <dt class="text-gray-500">Last direct connection</dt>
                    <dd class="font-medium tabular-nums"><%= fmt_utc(status && status["last_direct_connection_utc"]) %></dd>
                  </div>
                  <div>
                    <dt class="text-gray-500">Last seen new info</dt>
                    <dd class="font-medium tabular-nums"><%= fmt_utc(status && status["last_seen_new_info_utc"]) %></dd>
                  </div>
                  <%= if entry && entry.bonds != [] do %>
                    <div class="sm:col-span-2">
                      <dt class="text-gray-500 mb-1">Bonds</dt>
                      <dd class="space-y-1">
                        <%= for bond <- entry.bonds do %>
                          <div class="font-mono text-[11px] flex justify-between gap-3">
                            <span class="truncate" title={bond.txid}><%= short_key(bond.txid) %></span>
                            <span class="tabular-nums"><%= format_zat(bond.zats) %></span>
                          </div>
                        <% end %>
                      </dd>
                    </div>
                  <% end %>
                  <div class="sm:col-span-2">
                    <dt class="text-gray-500 mb-1">Votes at this height</dt>
                    <dd class="text-xs text-gray-600 dark:text-gray-300"><%= vote_summary(status && status["no_yes_votes_in_my_height"]) %></dd>
                  </div>
                </dl>
              </div>
            </div>
          <% end %>

          <div class="rounded-xl shadow-sm border border-gray-200 dark:border-gray-700 bg-white dark:bg-gray-800 overflow-hidden">
            <div class="px-5 py-4 border-b border-gray-200 dark:border-gray-700 flex flex-wrap items-center justify-between gap-3">
              <button type="button" phx-click="toggle_roster" class="text-left">
                <span class="font-semibold">
                  Finalizer Roster
                  <span class="ml-2 text-sm font-normal text-gray-500">
                    (<%= Enum.count(@data.roster, & &1.active) %>/<%= @active_roster_max %> active · <%= format_stake(@data.total_stake) %> cTAZ voting power)
                  </span>
                </span>
              </button>
              <p class="w-full text-xs text-gray-500">
                Voting power is active bonds plus the reward bank. A finalizer has no transparent address:
                the identity is the ed25519 key, and this value is in the shielded staking pool.
              </p>
              <div class="flex items-center gap-2">
                <div class="inline-flex rounded-lg border border-gray-200 dark:border-gray-600 overflow-hidden text-xs">
                  <button
                    type="button"
                    phx-click="roster_view"
                    phx-value-view="table"
                    class={"px-3 py-1.5 " <> if(@roster_view == :table, do: "bg-blue-600 text-white", else: "text-gray-600 dark:text-gray-300")}
                  >Table</button>
                  <button
                    type="button"
                    phx-click="roster_view"
                    phx-value-view="chart"
                    class={"px-3 py-1.5 " <> if(@roster_view == :chart, do: "bg-blue-600 text-white", else: "text-gray-600 dark:text-gray-300")}
                  >Chart</button>
                </div>
                <button type="button" phx-click="toggle_roster" class="text-gray-400 text-sm">
                  <%= if @show_roster, do: "Hide ▲", else: "Show ▼" %>
                </button>
              </div>
            </div>

            <%= if @show_roster do %>
              <%= if @roster_view == :chart do %>
                <%= if @data.sunburst do %>
                  <% sb = @data.sunburst %>
                  <% cx = 200 %>
                  <% cy = 200 %>
                  <% r0 = 58 %>
                  <% r1 = 100 %>
                  <% r2 = 165 %>
                  <% inner_sliced = slices_with_angles(sb.inner) %>
                  <% outer_sliced = slices_with_angles(sb.outer) %>
                  <div class="p-4 sm:p-6 flex flex-col lg:flex-row items-center gap-6">
                    <div class="relative shrink-0">
                      <svg viewBox="0 0 400 400" class="w-72 h-72 sm:w-96 sm:h-96">
                        <%= for seg <- outer_sliced do %>
                          <path
                            d={donut_slice(cx, cy, r1, r2, seg.a0, seg.a1)}
                            fill={seg.color}
                            stroke="#111827"
                            stroke-width="0.5"
                            class="cursor-pointer hover:opacity-90"
                            phx-click="select_finalizer"
                            phx-value-key={seg.key}
                          >
                            <title><%= seg.short %> · <%= format_stake(seg.stake) %> cTAZ · <%= :erlang.float_to_binary(seg.frac * 100, decimals: 1) %>%</title>
                          </path>
                        <% end %>
                        <%= for seg <- inner_sliced do %>
                          <path
                            d={donut_slice(cx, cy, r0, r1, seg.a0, seg.a1)}
                            fill={seg.color}
                            stroke="#111827"
                            stroke-width="1"
                          >
                            <title><%= seg.label %> · <%= format_stake(seg.stake) %> cTAZ · <%= :erlang.float_to_binary(seg.frac * 100, decimals: 1) %>%</title>
                          </path>
                        <% end %>
                        <% a33 = 0.33 * 2 * :math.pi() %>
                        <% a67 = 0.67 * 2 * :math.pi() %>
                        <line
                          x1={cx + r0 * :math.sin(a33)} y1={cy - r0 * :math.cos(a33)}
                          x2={cx + r2 * :math.sin(a33)} y2={cy - r2 * :math.cos(a33)}
                          stroke="#fbbf24" stroke-width="1.5" stroke-dasharray="4 3" opacity="0.8"
                        />
                        <line
                          x1={cx + r0 * :math.sin(a67)} y1={cy - r0 * :math.cos(a67)}
                          x2={cx + r2 * :math.sin(a67)} y2={cy - r2 * :math.cos(a67)}
                          stroke="#fbbf24" stroke-width="1.5" stroke-dasharray="4 3" opacity="0.8"
                        />
                        <circle cx={cx} cy={cy} r={r0 - 2} fill="#111827" />
                        <text x={cx} y={cy - 8} text-anchor="middle" fill="#f9fafb" font-size="13" font-weight="600">
                          <%= format_stake(sb.total) %>
                        </text>
                        <text x={cx} y={cy + 10} text-anchor="middle" fill="#9ca3af" font-size="10">
                          cTAZ total
                        </text>
                        <text x={cx} y={cy + 26} text-anchor="middle" fill={if(sb.stalled or (@data.lag && @data.lag > 20), do: "#f43f5e", else: "#34d399")} font-size="11" font-weight="600">
                          <%= if sb.stalled or (@data.lag && @data.lag > 20) do %>
                            STALLED
                          <% else %>
                            <%= :erlang.float_to_binary(sb.online_pct, decimals: 1) %>% online
                          <% end %>
                        </text>
                      </svg>
                    </div>
                    <div class="text-sm space-y-3 max-w-sm">
                      <div>
                        <div class="text-xs uppercase text-gray-500 mb-1">BFT liveness</div>
                        <p class="text-gray-600 dark:text-gray-300">
                          Inner ring:
                          <span class="text-emerald-500 font-medium">online</span> vs
                          <span class="text-rose-500 font-medium">offline</span>
                          (voted at latest height via <code class="text-xs">no_yes_votes_in_my_height</code>).
                        </p>
                        <p class="text-gray-600 dark:text-gray-300 mt-1">
                          Outer ring: each finalizer’s share of roster stake.
                          Gold dashed lines mark <strong>⅓</strong> and <strong>⅔</strong>
                          (stall / supermajority).
                          <%= if sb.stalled or (@data.lag && @data.lag > 20) do %>
                            <span class="block mt-1 text-rose-500 font-medium">
                              BFT stalled<%= if @data.lag do %>: finalized tip lags <%= @data.lag %> blocks<% end %>.
                              Online stake of the roster is <%= :erlang.float_to_binary(sb.online_pct, decimals: 1) %>%.
                            </span>
                          <% end %>
                        </p>
                      </div>
                      <dl class="space-y-1">
                        <div class="flex justify-between gap-4">
                          <dt class="text-gray-500">Online stake</dt>
                          <dd class="font-medium tabular-nums text-emerald-500">
                            <%= format_stake(sb.online_stake) %>
                            (<%= :erlang.float_to_binary(sb.online_pct, decimals: 1) %>%)
                          </dd>
                        </div>
                        <div class="flex justify-between gap-4">
                          <dt class="text-gray-500">Offline stake</dt>
                          <dd class="font-medium tabular-nums text-rose-500">
                            <%= format_stake(sb.offline_stake) %>
                            (<%= :erlang.float_to_binary(100 - sb.online_pct, decimals: 1) %>%)
                          </dd>
                        </div>
                      </dl>
                      <p class="text-xs text-gray-500">Click an outer slice to open finalizer detail.</p>
                    </div>
                  </div>
                <% else %>
                  <div class="p-8 text-center text-gray-500">No stake data for chart.</div>
                <% end %>
              <% else %>
                <%= if @data.roster == [] do %>
                  <div class="p-8 text-center text-gray-500">No roster data</div>
                <% else %>
                  <div class="overflow-x-auto">
                    <table class="w-full text-sm">
                      <thead class="bg-gray-50 dark:bg-gray-900/50 text-xs uppercase text-gray-500">
                        <tr>
                          <th class="text-left px-3 sm:px-5 py-3 font-medium w-14">#</th>
                          <th class="text-left px-3 sm:px-5 py-3 font-medium">Finalizer</th>
                          <th class="text-right px-3 sm:px-5 py-3 font-medium whitespace-nowrap">Active bonds</th>
                          <th class="text-right px-3 sm:px-5 py-3 font-medium whitespace-nowrap">Reward bank</th>
                          <th class="text-right px-3 sm:px-5 py-3 font-medium whitespace-nowrap">Voting power</th>
                          <th class="text-right px-3 sm:px-5 py-3 font-medium w-28 sm:w-36">Share</th>
                          <th class="text-right px-3 sm:px-5 py-3 font-medium whitespace-nowrap">Commission</th>
                        </tr>
                      </thead>
                      <tbody class="divide-y divide-gray-100 dark:divide-gray-700">
                        <%= for {entry, idx} <- Enum.with_index(@data.roster, 1) do %>
                          <% status = Map.get(@data.finalizer_status_map, entry.key) %>
                          <tr
                            phx-click="select_finalizer"
                            phx-value-key={entry.key}
                            class={"cursor-pointer hover:bg-gray-50 dark:hover:bg-gray-700/40 " <> if(@selected_finalizer == entry.key, do: "bg-emerald-50 dark:bg-emerald-900/20", else: "")}
                          >
                            <td class="px-3 sm:px-5 py-3 text-gray-400 tabular-nums align-middle whitespace-nowrap">
                              <span class={"inline-block w-2 h-2 rounded-full mr-1.5 " <> liveness_dot(status)}></span>
                              <%= idx %>
                              <%= if entry.key in @data.signers do %>
                                <span class="ml-1 text-[10px] text-blue-500" title="signed the fat pointer">sig</span>
                              <% end %>
                            </td>
                            <td class="px-3 sm:px-5 py-3 align-middle">
                              <div class="flex items-center gap-3 min-w-0">
                                <div class="flex items-end gap-px shrink-0" style="height: 28px;" title={"fingerprint of #{entry.key}"}>
                                  <%= for bar <- hex_fingerprint(entry.key) do %>
                                    <div
                                      style={"width: 5px; height: #{max(round(bar.pct / 100 * 28), 3)}px; background-color: #{bar.color}; border-radius: 2px 2px 0 0;"}
                                      title={"#{bar.char}: #{bar.count}"}
                                    ></div>
                                  <% end %>
                                </div>
                                <div class="min-w-0">
                                  <div class="font-mono text-xs text-gray-800 dark:text-gray-200" title={entry.zfinv || entry.key}>
                                    <%= short_zfinv(entry.zfinv) || short_key(entry.key) %>
                                  </div>
                                  <div class="font-mono text-[10px] text-gray-400" title={entry.key}><%= short_key(entry.key) %></div>
                                </div>
                              </div>
                            </td>
                            <td class="px-3 sm:px-5 py-3 text-right tabular-nums align-middle whitespace-nowrap">
                              <%= format_zat(Map.get(entry, :bonds_zat, 0)) %>
                            </td>
                            <td class="px-3 sm:px-5 py-3 text-right tabular-nums text-amber-600 dark:text-amber-400 align-middle whitespace-nowrap">
                              <%= format_zat(Map.get(entry, :reward_zat, 0)) %>
                            </td>
                            <td class="px-3 sm:px-5 py-3 text-right tabular-nums font-medium align-middle whitespace-nowrap">
                              <%= format_stake(entry.stake) %>
                            </td>
                            <td class="px-3 sm:px-5 py-3 align-middle">
                              <div class="flex items-center justify-end gap-2">
                                <div class="w-14 sm:w-20 h-1.5 bg-gray-200 dark:bg-gray-700 rounded-full overflow-hidden">
                                  <div
                                    class="h-full bg-blue-500 rounded-full"
                                    style={"width: #{if @data.total_stake > 0, do: entry.stake / @data.total_stake * 100, else: 0}%"}
                                  ></div>
                                </div>
                                <span class="tabular-nums text-xs text-gray-500"><%= :erlang.float_to_binary(if(@data.total_stake > 0, do: entry.stake / @data.total_stake * 100, else: 0.0), decimals: 1) %>%</span>
                              </div>
                            </td>
                            <td class="px-3 sm:px-5 py-3 text-right tabular-nums align-middle whitespace-nowrap">
                              <%= if entry.active do %>
                                <span class="text-emerald-600 dark:text-emerald-400" title="Share of the 10% active-finalizer commission pool">
                                  <%= :erlang.float_to_binary(entry.commission_share * 100, decimals: 2) %>%
                                </span>
                              <% else %>
                                <span class="text-gray-400">inactive</span>
                              <% end %>
                            </td>
                          </tr>
                        <% end %>
                      </tbody>
                    </table>
                  </div>
                <% end %>
              <% end %>
            <% end %>
          </div>

          <%= if @data.inactive != [] do %>
            <div class="rounded-xl shadow-sm border border-amber-200 dark:border-amber-900/50 bg-white dark:bg-gray-800 p-5">
              <h2 class="font-semibold">Non-active finalizers <span class="ml-2 text-sm font-normal text-gray-500">(<%= length(@data.inactive) %>)</span></h2>
              <p class="mt-1 text-xs text-gray-500">Heard by this node but outside the top <%= @active_roster_max %> by stake. v14 credits commission only inside the active roster, and a bond pointed outside it does not open a reward bank.</p>
              <ul class="mt-3 space-y-1 text-sm font-mono">
                <%= for entry <- @data.inactive do %>
                  <li class="flex items-center gap-2">
                    <span class={"inline-block w-2 h-2 rounded-full " <> liveness_dot(entry.status)}></span>
                    <span title={entry.key}><%= short_key(entry.key) %></span>
                  </li>
                <% end %>
              </ul>
            </div>
          <% end %>

          <div class="rounded-xl shadow-sm border border-gray-200 dark:border-gray-700 bg-white dark:bg-gray-800">
            <button
              type="button"
              phx-click="toggle_positions"
              class="w-full px-5 py-4 flex items-center justify-between text-left hover:bg-gray-50 dark:hover:bg-gray-700/40 transition"
            >
              <span class="font-semibold">
                My Positions
                <span class="ml-2 text-sm font-normal text-gray-500">
                  (<%= length(@data.positions.active) %> active ·
                  <%= length(@data.positions.withdrawable) %> withdrawable)
                </span>
              </span>
              <span class="text-gray-400 text-sm">
                <%= if @show_positions, do: "Hide ▲", else: "Show ▼" %>
              </span>
            </button>
            <%= if @show_positions do %>
              <div class="px-5 pb-5 space-y-4">
                <p class="text-xs text-gray-500">Local node wallet only. Withdrawing is two steps: begin unbonding, then withdraw once the bond appears here as withdrawable. Bond key is the <code>pk</code> field. Commission (10%) accrues to active finalizers; 90% of PoS rewards accrue on bonds.</p>
                <%= if @data.spendable do %>
                  <dl class="grid grid-cols-2 sm:grid-cols-4 gap-3 text-sm">
                    <div>
                      <dt class="text-xs text-gray-500">Spendable</dt>
                      <dd class="tabular-nums font-medium"><%= format_zat(@data.spendable["spendable_zats"]) %></dd>
                    </div>
                    <div>
                      <dt class="text-xs text-gray-500">Pending</dt>
                      <dd class="tabular-nums font-medium"><%= format_zat(@data.spendable["pending_zats"]) %></dd>
                    </div>
                    <div>
                      <dt class="text-xs text-gray-500">Committed</dt>
                      <dd class="tabular-nums font-medium"><%= format_zat(@data.spendable["committed_zats"]) %></dd>
                    </div>
                    <div>
                      <dt class="text-xs text-gray-500">Wallet tip</dt>
                      <dd class="tabular-nums font-medium"><%= @data.spendable["tip_height"] || "—" %></dd>
                    </div>
                  </dl>
                <% end %>
                <%= if @data.ufvk do %>
                  <p class="text-xs text-gray-500 break-all">UFVK <span class="font-mono"><%= @data.ufvk %></span></p>
                <% end %>
                <div>
                  <h3 class="text-sm font-medium text-gray-500 dark:text-gray-400 mb-2">Active</h3>
                  <%= if @data.positions.active == [] do %>
                    <p class="text-sm text-gray-400">No active bonds</p>
                  <% else %>
                    <div class="overflow-x-auto">
                      <table class="w-full text-sm">
                        <thead class="text-xs uppercase text-gray-500">
                          <tr>
                            <th class="text-left py-2 pr-3">Finalizer</th>
                            <th class="text-left py-2 pr-3">Bond pk</th>
                            <th class="text-right py-2 pr-3">Created</th>
                            <th class="text-right py-2 pr-3">Initial</th>
                            <th class="text-right py-2">Latest</th>
                          </tr>
                        </thead>
                        <tbody class="divide-y divide-gray-100 dark:divide-gray-700">
                          <%= for pos <- @data.positions.active do %>
                            <tr>
                              <td class="py-2 pr-3 font-mono text-xs" title={pos.finalizer}><%= short_key(pos.finalizer) %></td>
                              <td class="py-2 pr-3 font-mono text-xs" title={pos.pk}><%= short_key(pos.pk || "") %></td>
                              <td class="py-2 pr-3 text-right tabular-nums"><%= pos.create_height || "—" %></td>
                              <td class="py-2 pr-3 text-right tabular-nums"><%= format_zat(pos.initial_zat) %></td>
                              <td class="py-2 text-right tabular-nums font-medium"><%= format_zat(pos.latest_zat) %></td>
                            </tr>
                          <% end %>
                        </tbody>
                      </table>
                    </div>
                  <% end %>
                </div>
                <div>
                  <h3 class="text-sm font-medium text-gray-500 dark:text-gray-400 mb-2">Withdrawable</h3>
                  <%= if @data.positions.withdrawable == [] do %>
                    <p class="text-sm text-gray-400">None</p>
                  <% else %>
                    <div class="overflow-x-auto">
                      <table class="w-full text-sm">
                        <thead class="text-xs uppercase text-gray-500">
                          <tr>
                            <th class="text-left py-2 pr-3">Bond pk</th>
                            <th class="text-right py-2">Value</th>
                          </tr>
                        </thead>
                        <tbody class="divide-y divide-gray-100 dark:divide-gray-700">
                          <%= for pos <- @data.positions.withdrawable do %>
                            <tr>
                              <td class="py-2 pr-3 font-mono text-xs" title={pos.pk}><%= short_key(pos.pk || "") %></td>
                              <td class="py-2 text-right tabular-nums font-medium"><%= format_zat(pos.latest_zat) %></td>
                            </tr>
                          <% end %>
                        </tbody>
                      </table>
                    </div>
                  <% end %>
                </div>
              </div>
            <% end %>
          </div>

          <div class="rounded-xl shadow-sm border border-gray-200 dark:border-gray-700 bg-white dark:bg-gray-800">
            <button
              type="button"
              phx-click="toggle_raw"
              class="w-full px-5 py-4 flex items-center justify-between text-left hover:bg-gray-50 dark:hover:bg-gray-700/40 transition"
            >
              <span class="font-semibold">Recency Status (raw)</span>
              <span class="text-gray-400 text-sm">
                <%= if @show_raw, do: "Hide ▲", else: "Show ▼" %>
              </span>
            </button>
            <%= if @show_raw do %>
              <div class="px-5 pb-5">
                <pre class="text-xs overflow-x-auto bg-gray-50 dark:bg-gray-900 p-4 rounded-lg text-gray-700 dark:text-gray-300 max-h-96 overflow-y-auto"><%= inspect(@data.recency, pretty: true, limit: :infinity) %></pre>
              </div>
            <% end %>
          </div>
        </main>
      </body>
    </html>
    """
  end
end
