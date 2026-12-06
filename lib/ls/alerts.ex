defmodule LS.Alerts do
  @moduledoc """
  Emails the operator when something that hurts the business is wrong.

  Two halves, kept apart so the judgement is testable without a cluster:

    * `evaluate/1` — PURE. Takes one gathered metrics map (see `gather/0`) and
      returns the list of firing alerts. Every threshold lives here, chosen
      from measured prod baselines (see `LS.Metrics`) with wide margins so a
      normal daily dip never pages anyone.
    * `run/0` — gathers metrics, evaluates, and routes each alert
      (`route/1`). Data loss and outages email at once, behind a per-key
      COOLDOWN (so a condition that persists for a day is four emails, not
      ninety-six). Everything else waits for ONE email a day at 08:00
      Singapore time (since 2026-12-06, when standing warnings had grown to
      6 to 16 emails a day).

  The whole point is to be quiet: silence means healthy, an email means act.
  Cooldowns and the weekly-report dedup share `ls.ops_email_log` (migration
  013) so a master restart cannot re-page or double-send.
  """

  require Logger
  alias LS.{Metrics, Clickhouse}

  # Thresholds (measured 2026-08-23). Wide margins on purpose.
  # normal ~500-800k/3h
  @ingestion_3h_floor 150_000
  # normal ~170-230k/6h; below this a node is effectively dead
  @worker_6h_floor 20_000
  # normal 5-9%; ~100% is the h1 split-brain
  @resolved_fail_ceiling 30.0
  # businesses should be < ~90 min old (compactor)
  @stale_seconds_ceiling 5_400
  # early runway: the CH backup needs ~1.5x the DB free
  @disk_pct_warn 80
  # 240G disk-full caused a 521 outage before
  @disk_pct_ceiling 88
  # hourly job; 6h means it has missed several
  @sqlite_backup_age_h 6
  # runs every 6h; businesses+biz_* = weeks of crawling
  @product_backup_age_h 14
  # weekly job (domains_history); >9d = it has skipped a run
  @ch_backup_age_h 216
  # Low-memory floor, twice recalibrated (2026-08-25/26).
  #
  # 900MB was written for the 16G master and applied to EVERY node. Then 10%
  # (200MB on a 2G box) still cried wolf: MEASURED healthy steady state on the
  # 1-core crawlers is 205-373MB available, because Linux fills a small box
  # with page cache and MemAvailable counts conservatively. Meanwhile the nodes
  # in genuine distress (chi1, ny2 — thousands of swap-ins/second) sat at
  # 241-277MB on 4G, i.e. BELOW 5% but above 10%.
  #
  # So the floor is 5% of the node's RAM, never below 100MB: a 2G crawler
  # alerts under 100MB (swap engaged, OOM killer near) and a 4G worker under
  # 195MB (which is where the real thrashing showed up). Cheap, honest, and
  # it fires on distress rather than on "busy".
  #
  # SUPERSEDED 2026-08-30 by PSI (see mem_pressure_band/2) wherever a node
  # reports it — which is every current node, since PSI needs only kernel
  # 4.20+. This raw-% floor stays ONLY as the fallback for a node too old to
  # expose /proc/pressure/memory, because "no PSI" must never mean "no check
  # at all". Workers were found to run with NO cgroup memory limit and swap
  # freely available (up to 13.7GB observed in use on one node) — running
  # near-full-with-swap is normal there, not dangerous, which is exactly the
  # distinction raw-% cannot make and PSI can: it measures whether tasks were
  # actually STALLED waiting on memory, not how much is merely occupied.
  @mem_avail_pct_floor 5
  @mem_avail_mb_min 100
  # Used only when a node does not report its total RAM at all.
  @mem_avail_mb_floor 900
  # PSI `full` = ALL runnable tasks stalled on memory reclaim, i.e. genuine
  # thrashing, not "memory is full" (which alone is fine — that is what RAM
  # is for). avg60 >= 5.0 means at least 5% of the last minute was spent with
  # nothing able to make progress; avg10 >= 15.0 is acute, last-breath-before-
  # OOM territory. Thresholds follow the common oomd/PSI convention, not a
  # measurement specific to this fleet — recalibrate once real fleet data
  # exists to compare against.
  @mem_pressure_warn_pct 5.0
  @mem_pressure_crit_pct 15.0
  @queue_pct_ceiling 92.0
  # 24h/12h download loops; >2 days = downloads failing
  @reputation_age_ceiling_h 50
  # a source stuck 'running' this long is wedged
  @verification_running_ceiling_h 8
  # Grace on top of a source's own cadence before it counts as overdue. The
  # scheduler ticks every 30 min and runs one source at a time, so real slip
  # is minutes; two days is slack for a long pass and a restart, not a
  # tolerance for the run being skipped.
  @verify_grace_s 2 * 86_400
  @cooldown_hours 6

  # Keys that flap on a single tick and are only meaningful when they hold
  # across two: a node that misses one 8 s probe mid-batch, an hourly
  # volume that dips while a deploy restarts the fleet, a rate window that
  # is empty after a restart. 2026-10-02 and 10-03: "1 node(s) report no
  # resources" twice, four "Ingestion rate" and three "Ingestion stalled"
  # emails, none of them a fault that lasted fifteen minutes.
  @sustained_prefixes ["unmonitored:", "data_quantity:", "ingestion_low"]
  @sustain_memory_s 40 * 60

  @doc """
  Pure: keep every alert, except that one whose key starts with a flappy
  prefix passes only if the same key was raised on the previous tick.
  """
  @spec sustain([map()], [String.t()]) :: [map()]
  def sustain(alerts, previous_keys) do
    prev = MapSet.new(previous_keys)

    Enum.filter(alerts, fn %{key: k} ->
      not Enum.any?(@sustained_prefixes, &String.starts_with?(k, &1)) or MapSet.member?(prev, k)
    end)
  end

  @doc false
  def flappy?(key), do: Enum.any?(@sustained_prefixes, &String.starts_with?(key, &1))

  # Remember this tick's keys for the next one; a memory older than two
  # ticks and change is stale (the node restarted) and counts as empty.
  defp remember_keys(alerts) do
    :persistent_term.put({__MODULE__, :last_keys}, {Enum.map(alerts, & &1.key), System.monotonic_time(:second)})
  end

  defp previous_keys do
    case :persistent_term.get({__MODULE__, :last_keys}, nil) do
      {keys, at} when is_list(keys) ->
        if System.monotonic_time(:second) - at <= @sustain_memory_s, do: keys, else: []

      _ ->
        []
    end
  end

  @doc "Gather everything `evaluate/1` needs. Master-only; each field is independently safe."
  def gather do
    %{
      ingestion_3h: Metrics.ingestion(3),
      ingestion_24h: Metrics.ingestion(24),
      per_worker: Metrics.per_worker(6),
      known_workers: known_discovery_workers(Metrics.known_workers(3), Metrics.lanes_by_node()),
      stale_seconds: Metrics.businesses_stale_seconds(),
      worker_health: Metrics.worker_health(),
      queue: Metrics.queue(),
      node_resources: Metrics.node_resources(),
      unmonitored_nodes: Metrics.unmonitored_nodes(),
      watchdog_restarts: Metrics.watchdog_restarts(24),
      clickhouse_log: Metrics.clickhouse_log_status(),
      data_check: LS.DataCheck.snapshot(),
      reputation_ages: Metrics.reputation_ages(),
      backups: Metrics.backup_status(),
      enrichment_queue: Metrics.enrichment_queue(),
      verification: Metrics.verification(),
      verification_freshness: Metrics.verification_freshness(),
      poller: Metrics.poller(),
      ctl_diff: LS.CTL.LogList.diff_current(),
      crawl_hygiene: Metrics.crawl_hygiene(2),
      recrawl: Metrics.recrawl()
    }
  end

  @doc "Pure: metrics map → firing alerts, most severe first."
  @spec evaluate(map()) :: [
          %{
            key: String.t(),
            severity: :critical | :warning,
            subject: String.t(),
            line: String.t()
          }
        ]
  def evaluate(m) do
    []
    |> ingestion(m)
    |> workers_dead(m)
    |> workers_quality(m)
    |> workers_quarantined(m)
    |> compaction(m)
    |> resources(m)
    |> queue(m)
    |> first_visits(m)
    |> reputation(m)
    |> backups(m)
    |> backup_offsite(m)
    |> backup_pulls(m)
    |> backup_last_run(m)
    |> enrichment_lane(m)
    |> enrichment_drops(m)
    |> verification(m)
    |> verification_overdue(m)
    |> ctl_sources(m)
    |> unmonitored(m)
    |> watchdog(m)
    |> clickhouse_log(m)
    |> data_check(m)
    |> crawl_hygiene(m)
    |> recrawl_silent(m)
    |> Enum.sort_by(&(&1.severity == :critical), :desc)
  end

  # ── checks (each prepends firing alerts) ──

  # "Stalled" means the workers stopped completing work, which the queue's
  # drain rate shows directly. Rows written are a proxy, and on 2026-10-01
  # the proxy changed meaning under the alert: the v2 crawl gate writes no
  # row for a filtered domain and the per-node fetch budget paced the fleet
  # to a fifth of its old volume, so "Ingestion stalled" fired on a pipeline
  # that was draining 390 domains a minute. Below the row floor AND below the
  # drain floor is a stall; below the row floor alone is a volume change,
  # which the data-quantity check already reports as a warning.
  @drain_floor_per_min 100

  # The floor is August's. The v2 crawl writes a row only for a fetched
  # domain, so a healthy fleet now sits at 135-150K in 3 hours and the
  # floor alone fired "Ingestion stalled" three times on 10-02 and 10-03
  # (146.1K against 150K). A stall is a volume well under the fleet's own
  # trailing day AND a queue that stops draining; a master that restarted
  # minutes ago has an empty rate window and is not a stall either.
  @ingestion_vs_baseline 0.5
  @boot_grace_s 900

  defp ingestion(acc, %{ingestion_3h: n} = m) when is_integer(n) and n < @ingestion_3h_floor do
    drain = get_in(m, [:queue, :drain_rate_per_min])
    uptime = get_in(m, [:queue, :uptime_seconds])
    baseline_3h = case m[:ingestion_24h] do d when is_integer(d) and d > 0 -> d / 8; _ -> nil end

    cond do
      is_number(drain) and drain >= @drain_floor_per_min -> acc
      is_number(uptime) and uptime < @boot_grace_s -> acc
      is_number(baseline_3h) and n >= baseline_3h * @ingestion_vs_baseline -> acc
      true ->
      [
        al(
          :critical,
          "ingestion_low",
          "Ingestion stalled",
          "only #{fmt(n)} domains crawled in the last 3h (floor #{fmt(@ingestion_3h_floor)})" <>
            if(is_number(drain), do: ", queue draining #{round(drain)}/min", else: "")
        )
        | acc
      ]
    end
  end

  defp ingestion(acc, _), do: acc

  # A worker is down when it falls far behind the FLEET, not behind a number
  # chosen in August. 2026-10-02: "Worker down" went out for ny1, ny2, dal1,
  # dal2, par1, par2, ny3 and h1 in one night while all thirteen were up and
  # claiming batches; the whole fleet had moved under the 20K floor together
  # (v2 crawl gate, fetch budget, twelve rolling deploys). One node at a
  # quarter of the fleet median is dead; a fleet that is uniformly low is a
  # volume change, reported elsewhere.
  @dead_vs_median 0.25

  defp workers_dead(acc, %{known_workers: known, per_worker: pw}) do
    live = Map.new(pw, &{&1.worker, &1.rows})
    median = fleet_median(known, live)

    Enum.reduce(known, acc, fn w, a ->
      rows = Map.get(live, w, 0)

      if rows < @worker_6h_floor and rows < median * @dead_vs_median,
        do: [
          al(
            :critical,
            "worker_dead:#{w}",
            "Worker down: #{short(w)}",
            "#{short(w)} produced #{fmt(rows)} rows in 6h (floor #{fmt(@worker_6h_floor)}, fleet median #{fmt(round(median))})"
          )
          | a
        ],
        else: a
    end)
  end

  @doc """
  Pure. The known workers that run the discovery lane: a connected node
  that reports lanes without "discovery" writes no discovery rows by
  design and is dropped from the dead check. 2026-10-03: h1 became
  enrichment-only and was reported dead against the fleet median within
  the day. A node that reports nothing (disconnected, old build) stays
  known, so a dead node is still caught.
  """
  @spec known_discovery_workers([String.t()], %{String.t() => [String.t()]}) :: [String.t()]
  def known_discovery_workers(known, lanes_by_node) do
    Enum.reject(known, fn w ->
      case Map.get(lanes_by_node, w) do
        lanes when is_list(lanes) -> "discovery" not in lanes
        _ -> false
      end
    end)
  end

  @doc false
  # Pure. The median of the known workers' row counts; a fleet of one or
  # none has no median, and the absolute floor alone decides.
  def fleet_median(known, live) do
    case known |> Enum.map(&Map.get(live, &1, 0)) |> Enum.sort() do
      [] -> @worker_6h_floor / @dead_vs_median
      [_] -> @worker_6h_floor / @dead_vs_median
      xs -> Enum.at(xs, div(length(xs), 2))
    end
  end


  defp workers_quality(acc, %{per_worker: pw}) do
    Enum.reduce(pw, acc, fn w, a ->
      if w.rows > 5_000 and w.resolved_fail_pct > @resolved_fail_ceiling,
        do: [
          al(
            :critical,
            "worker_quality:#{w.worker}",
            "Worker degraded: #{short(w.worker)}",
            "#{short(w.worker)} resolves DNS but #{w.resolved_fail_pct}% of those fail HTTP (split-brain resolver?)"
          )
          | a
        ],
        else: a
    end)
  end

  defp workers_quarantined(acc, %{worker_health: wh}) do
    q = for {w, h} <- wh, Map.get(h, :quarantined), do: w

    if q == [],
      do: acc,
      else: [
        al(
          :critical,
          "quarantined",
          "Worker(s) quarantined",
          "#{Enum.join(Enum.map(q, &short/1), ", ")}, hollow rows being dropped; fix then Inserter.release_worker/1"
        )
        | acc
      ]
  end

  defp compaction(acc, %{stale_seconds: s}) when is_integer(s) and s > @stale_seconds_ceiling,
    do: [
      al(
        :critical,
        "compaction_stale",
        "Product table stale",
        "businesses last updated #{div(s, 60)} min ago, compactor may be failing"
      )
      | acc
    ]

  defp compaction(acc, _), do: acc

  # Quality, quantity and speed of the data itself, from LS.DataCheck. The
  # infra checks above say the machines are fine; these say the ROWS are fine,
  # which machines cannot know (the h1 incident wrote 45M hollow rows while
  # every process was green).
  defp data_check(acc, %{data_check: snap}), do: LS.DataCheck.alerts(snap) ++ acc
  defp data_check(acc, _), do: acc

  # The watchdog restarting the web means the site WAS down. Alerting runs
  # inside the process that died, so nothing else can report it — and a silent
  # auto-recovery reads exactly like uptime. That is how the same stall
  # recurred four times before anyone looked (2026-08-27).
  defp watchdog(acc, %{watchdog_restarts: []}), do: acc

  defp watchdog(acc, %{watchdog_restarts: [%{at: at} | _] = restarts}) when is_list(restarts) do
    [
      al(
        :critical,
        "watchdog_restart:#{DateTime.to_unix(at)}",
        "Site auto-restarted #{length(restarts)}x in 24h",
        "The web watchdog restarted listsignal@master, the site was DOWN until it did. " <>
          "Most recent: #{DateTime.to_string(at)}. Check /var/log/listsignal_watchdog.log " <>
          "for the memory reading that preceded it."
      )
      | acc
    ]
  end

  defp watchdog(acc, _), do: acc

  # ── ClickHouse log (2026-11-05) ──
  # The master's ClickHouse logged through a file channel that, once a write
  # failed (disk at 97% on 2026-10-28), never recovered: 170K "Cannot log
  # message" stack traces an hour into journald for seven days, a CPU core
  # in journald, the journal's retention down to eleven hours, and nothing
  # here could see it. Third time (2026-08-22, 2026-09-23). The cron
  # /root/ch_log_check.sh counts it from the journal every five minutes
  # (LS.Metrics.clickhouse_log_status/0); these are the first alerts for it.
  @ch_log_stale_s 20 * 60
  @ch_log_lines_5m_ceiling 2_000
  @journald_cpu_pct_ceiling 25

  defp clickhouse_log(acc, %{clickhouse_log: %{age_s: age}}) when is_integer(age) and age > @ch_log_stale_s do
    [
      al(
        :warning,
        "clickhouse_log_check_stale",
        "ClickHouse log check is not running",
        "/var/log/listsignal_ch_log_status is #{div(age, 60)} minutes old (ceiling #{div(@ch_log_stale_s, 60)}): " <>
          "the cron /root/ch_log_check.sh on the master stopped writing, so a log storm would go unseen again. " <>
          "Check crontab -l and run the script by hand."
      )
      | acc
    ]
  end

  defp clickhouse_log(acc, %{clickhouse_log: %{storm_5m: n}}) when is_integer(n) and n > 0 do
    [
      al(
        :critical,
        "clickhouse_log_storm",
        "ClickHouse cannot write its log",
        "#{n} 'Cannot log message' lines from clickhouse-server in the last 5 minutes on the master: " <>
          "the log channel is stuck (it never recovers on its own) and journald is eating the stack traces. " <>
          "Restart clickhouse-server, then journalctl --vacuum-size=800M. " <>
          "Seen 2026-08-22, 2026-09-23 and 2026-10-28, each after the disk filled."
      )
      | acc
    ]
  end

  defp clickhouse_log(acc, %{clickhouse_log: %{lines_5m: n, journald_cpu_pct: cpu}})
       when (is_integer(n) and n > @ch_log_lines_5m_ceiling) or (is_integer(cpu) and cpu > @journald_cpu_pct_ceiling) do
    [
      al(
        :warning,
        "clickhouse_log_volume",
        "ClickHouse is flooding the journal",
        "#{n} journal lines from clickhouse-server in 5 minutes and journald at #{cpu}% CPU on the master " <>
          "(ceilings #{@ch_log_lines_5m_ceiling} lines and #{@journald_cpu_pct_ceiling}%). " <>
          "journalctl -u clickhouse-server -n 200 shows what it is complaining about."
      )
      | acc
    ]
  end

  defp clickhouse_log(acc, _), do: acc

  # A node the resource alerts cannot see is worse than a node with a problem:
  # its silence is indistinguishable from health. See Metrics.unmonitored_nodes/0.
  defp unmonitored(acc, %{unmonitored_nodes: []}), do: acc

  defp unmonitored(acc, %{unmonitored_nodes: nodes}) when is_list(nodes) do
    names = nodes |> Enum.map(&short/1) |> Enum.sort() |> Enum.join(", ")

    [
      al(
        :warning,
        "unmonitored:#{length(nodes)}",
        "#{length(nodes)} node(s) report no resources",
        "#{names} answer Erlang distribution but not LS.Ops.NodeResources, " <>
          "usually a stale release (restarted, never re-deployed). They are invisible " <>
          "to every RAM/disk/CPU alert until deployed."
      )
      | acc
    ]
  end

  defp unmonitored(acc, _), do: acc

  defp resources(acc, %{node_resources: nodes}) do
    Enum.reduce(nodes, acc, fn {node, r}, a ->
      a
      |> then(fn a ->
        cond do
          not is_integer(r[:disk_used_pct]) ->
            a

          r.disk_used_pct >= @disk_pct_ceiling ->
            [
              al(
                :critical,
                "disk:#{node}",
                "Disk almost full: #{short(node)}",
                "#{short(node)} disk #{r.disk_used_pct}% used (#{r[:disk_used_gb]}/#{r[:disk_total_gb]}GB)"
              )
              | a
            ]

          # Early warning: below this the ClickHouse dump (needs ~1.5x the DB
          # free) starts getting skipped silently — that is how the product DB
          # went unbacked in Aug 2026.
          #
          # Sustained only (2026-09-06): ClickHouse merges of the 59G
          # domains_history table and the 6-hourly product dump each need
          # tens of GB of scratch for 10-20 minutes, so a single reading over
          # the line is the box working, not filling. The owner got a "Disk
          # filling" email per merge (10 in two days) while usage sat at 69%
          # between them. Two consecutive ticks means the space is not coming
          # back on its own.
          r.disk_used_pct >= @disk_pct_warn ->
            case sustained?(:disk_warn, node) do
              {true, since_min} ->
                [
                  al(
                    :warning,
                    "disk_warn:#{node}",
                    "Disk filling: #{short(node)}",
                    "#{short(node)} disk #{r.disk_used_pct}% used (#{r[:disk_used_gb]}/#{r[:disk_total_gb]}GB) " <>
                      "for #{since_min} minutes straight, backups need headroom"
                  )
                  | a
                ]

              {false, _} ->
                a
            end

          true ->
            a
        end
      end)
      |> then(fn a -> mem_alert(a, node, r) end)
      |> then(fn a -> restart_alert(a, node, r) end)
    end)
  end

  # PSI when the node reports it (every current node); the raw-% floor is the
  # fallback for one that cannot. Never both at once — PSI already IS the
  # "is this dangerous" answer, so falling back on top of it would just be
  # the noise this replaced.
  #
  # :warning does NOT email (2026-08-30, owner instruction): "if it is not
  # about to crash don't send me email for these nodes." A moderate 60s
  # stall average alone did not correlate with the node being in trouble
  # (par2/sg2 both sat under 2% — comfortably below even the 5% warn line —
  # when this fired) and the process never crashed or restarted from it.
  # :critical stays, because it demonstrably does mean something: the one
  # time it fired (ny1, avg10=18%), the node's own batch log showed the
  # SAME symptom in parallel — batch sizes collapsed from the normal ~1,000
  # to 105-551 and cycle times stretched to 37-140s. That is real crawl
  # throughput lost, which is worth an email even though the process itself
  # never went down.
  defp mem_alert(a, node, r) do
    case mem_pressure_band(r[:mem_pressure_full_avg10], r[:mem_pressure_full_avg60]) do
      :critical ->
        # One critical tick is NOT an email (2026-09-05). Measured around the
        # 09-04/09-05 thrashing alerts: a single-tick swap storm dents ONE
        # node's throughput ~15-25% for 15-30 minutes and self-recovers —
        # roughly 0.2% of a fleet-day, while the emails arrived several times
        # a day from a rotating cast of workers. Only the same node still
        # critical on the NEXT 15-minute tick (a sustained stall, the kind
        # that does cost real output) is worth a send; the single spike goes
        # to the log and the weekly report.
        case sustained_critical?(node) do
          {true, since_min} ->
            [
              al(
                :critical,
                "mem_pressure:#{node}",
                "Memory thrashing: #{short(node)}",
                "#{short(node)} has had EVERY task stalled on memory reclaim for #{since_min} " <>
                  "minutes straight (first critical reading #{since_min}m ago, still critical " <>
                  "now: #{r.mem_pressure_full_avg10}% of the last 10s, 60s avg " <>
                  "#{r.mem_pressure_full_avg60}%). A stall this long is costing real crawl " <>
                  "throughput on this node. If this recurs on the same node across days, it " <>
                  "needs more RAM; a one-off usually follows a camoufox render burst."
              )
              | a
            ]

          {false, _} ->
            Logger.info(
              "[ALERTS] #{short(node)} PSI critical (#{r.mem_pressure_full_avg10}% avg10), " <>
                "first tick, transient swap storms self-recover, email only if still critical next tick"
            )

            a
        end

      :warning ->
        Logger.info(
          "[ALERTS] #{short(node)} memory pressure #{r[:mem_pressure_full_avg60]}% (60s avg), " <>
            "below the email threshold, logged not sent"
        )

        a

      :unknown ->
        if is_integer(r[:mem_avail_mb]) and r.mem_avail_mb < mem_floor_mb(r[:mem_total_mb]) do
          [
            al(
              :warning,
              "mem:#{node}",
              "Low memory: #{short(node)}",
              "#{short(node)} only #{r.mem_avail_mb}MB RAM available (floor #{mem_floor_mb(r[:mem_total_mb])}MB for a " <>
                "#{r[:mem_total_mb] || "?"}MB node), PSI unavailable on this kernel, falling back to raw %."
            )
            | a
          ]
        else
          a
        end

      :ok ->
        a
    end
  end

  # "Down or restarted, and why" (2026-08-30). Keyed on restart_count so the
  # SAME restart is reported once — a node that stays up afterward must not
  # re-alert on every 15-minute tick forever. A fresh restart_count is a
  # fresh key with no cooldown history, so a genuinely new event always fires
  # immediately regardless of the 6h cooldown window.
  defp restart_alert(a, node, %{restart_result: res, restart_count: n})
       when is_binary(res) and res != "success" and is_integer(n) do
    [
      al(
        :critical,
        "restart_reason:#{node}:#{n}",
        "#{short(node)} restarted: #{res}",
        "#{short(node)}'s service exited with result \"#{res}\" (restart ##{n} since boot). " <>
          "this was not a clean stop, so it was not a deploy."
      )
      | a
    ]
  end

  defp restart_alert(a, _node, _r), do: a

  # Sentinel evaluates every 15 minutes; "sustained" means this node was
  # ALSO critical on the previous tick. The marker is written on every
  # critical reading and expires after @sustained_window_ms, so an isolated
  # spike leaves a marker that ages out before the next spike months later.
  # persistent_term is fine here: one small map, updated at most every 15
  # minutes, and a master restart resetting the streak is correct behavior
  # (the node had a fresh chance to recover while alerts were down anyway).
  @sustained_window_ms :timer.minutes(35)

  # Returns {sustained?, minutes_since_streak_start}. The map tracks
  # {first, last} per node so the email can state the real time range of
  # the stall, not just "two ticks" (owner request 2026-09-05: the gravity
  # of the problem is its duration).
  defp sustained_critical?(node), do: sustained?(:psi_critical, node)

  # Generic streak tracker: {sustained?, minutes_since_streak_start} for one
  # (kind, node). Used for memory pressure and for the disk early warning.
  defp sustained?(kind, node) do
    key = {__MODULE__, kind, :streak_at}
    now = System.system_time(:millisecond)
    seen = :persistent_term.get(key, %{})

    {first, streak?} =
      case Map.get(seen, node) do
        {first, last} when now - last <= @sustained_window_ms -> {first, true}
        _ -> {now, false}
      end

    :persistent_term.put(key, Map.put(seen, node, {first, now}))
    {streak?, div(now - first, 60_000)}
  end

  @doc """
  PSI severity band. `:unknown` when the node has no PSI to report (old
  kernel), so the caller can fall back rather than silently skip the check.
  """
  @spec mem_pressure_band(number() | nil, number() | nil) :: :ok | :warning | :critical | :unknown
  def mem_pressure_band(a10, a60)
  def mem_pressure_band(nil, nil), do: :unknown

  def mem_pressure_band(a10, _a60) when is_number(a10) and a10 >= @mem_pressure_crit_pct,
    do: :critical

  def mem_pressure_band(_a10, a60) when is_number(a60) and a60 >= @mem_pressure_warn_pct,
    do: :warning

  def mem_pressure_band(_, _), do: :ok

  defp queue(acc, %{queue: %{queue_pct: p}}) when is_number(p) and p > @queue_pct_ceiling,
    do: [
      al(
        :warning,
        "queue_full",
        "Work queue near cap",
        "queue at #{p}%, discovery inflow being shed; add workers"
      )
      | acc
    ]

  defp queue(acc, _), do: acc

  # 2026-11-12, owner's rule: first visits of real businesses are
  # priority #1. Found by hand twice (11-07 and 11-09): Shopify first
  # visits expired at the queue's 24 h TTL, 300 to 1,733 an hour, while
  # nothing fired. When a lane is losing them the scheduler already holds
  # that lane's refreshes and known businesses wait behind first visits
  # (or, on the plain lane, are not queued); what is left is capacity,
  # which is the owner's call.
  defp first_visits(acc, %{queue: %{first_visits: %{} = fv}}) do
    for lane <- [:edge, :plain], Map.get(fv, lane) == :losing, reduce: acc do
      acc ->
        [
          al(
            :critical,
            "first_visits_losing_#{lane}",
            if(lane == :edge, do: "Shopify first visits are being lost", else: "First visits are being lost"),
            first_visits_line(lane, fv)
          )
          | acc
        ]
    end
  end

  defp first_visits(acc, _), do: acc

  @doc false
  def first_visits_line(:edge, fv),
    do:
      "#{fv[:edge_expired] || 0} never-read Shopify stores expired in the last hourly sweep, the oldest waiting #{inspect(fv[:edge_oldest_h])} h; " <>
        "Shopify refreshes are held and known stores already wait behind first visits. Each node adds one Shopify line, about 8,000 stores a day"

  def first_visits_line(:plain, fv),
    do:
      "#{fv[:plain_expired] || 0} first visits expired in the last hourly sweep, the oldest waiting #{inspect(fv[:plain_oldest_h])} h; " <>
        "refreshes are held and re-sightings of known businesses are not queued. Each node adds about 155 fetches a minute"

  # ── crawl hygiene (2026-10-24) ──
  #
  # Found by hand, a day late: 444,252 rows for 222,320 distinct domains in
  # 24 h (batches past the 10-minute in-flight timeout were requeued and a
  # second node fetched the same sites, the Vultr abuse-report pattern), and
  # 150K rows with no HTTP status and no error (the stage deadline's cut
  # tail, written anyway). A healthy fleet sits near 1.0 and under 1%.
  @dup_ratio_ceiling 1.10
  @hollow_pct_ceiling 5.0
  @hygiene_min_rows 5_000

  @doc false
  def dup_ratio_ceiling, do: @dup_ratio_ceiling
  @doc false
  def hollow_pct_ceiling, do: @hollow_pct_ceiling

  defp crawl_hygiene(acc, %{crawl_hygiene: %{rows: r, domains: d, hollow: h}})
       when is_integer(r) and is_integer(d) and is_integer(h) and r >= @hygiene_min_rows and d > 0 do
    ratio = r / d
    hollow_pct = 100 * h / r

    acc =
      if ratio > @dup_ratio_ceiling,
        do: [
          al(
            :critical,
            "crawl_duplicates",
            "Duplicate fetches across the fleet",
            "#{fmt(r)} rows for #{fmt(d)} distinct domains in 2h (#{Float.round(ratio, 2)}x); two nodes are visiting the same sites, check batch cycle time against the in-flight timeout"
          )
          | acc
        ],
        else: acc

    if hollow_pct > @hollow_pct_ceiling,
      do: [
        al(
          :warning,
          "crawl_hollow",
          "Hollow rows",
          "#{Float.round(hollow_pct, 1)}% of #{fmt(r)} rows in 2h have no HTTP status and no error; the HTTP stage is cutting candidates at its deadline"
        )
        | acc
      ],
      else: acc
  end

  defp crawl_hygiene(acc, _), do: acc

  # The refresh scheduler ticks every 30 minutes. Two hours without a
  # completed tick, once the VM has been up that long, is a crash loop or
  # a hang, and the signal product is not being refreshed.
  @recrawl_silence_s 2 * 3_600

  defp recrawl_silent(acc, %{recrawl: %{last_tick_age_s: age, vm_uptime_s: up}})
       when is_integer(up) and up > @recrawl_silence_s and (is_nil(age) or age > @recrawl_silence_s) do
    [
      al(
        :critical,
        "recrawl_silent",
        "Refresh scheduler silent",
        if(is_nil(age),
          do: "no refresh tick has completed since boot #{div(up, 3600)}h ago",
          else: "last refresh tick completed #{div(age, 60)} min ago; expected every 30"
        )
      )
      | acc
    ]
  end

  defp recrawl_silent(acc, _), do: acc

  defp reputation(acc, %{reputation_ages: ages}) do
    for {name, age} <- ages, is_integer(age) and age > @reputation_age_ceiling_h, reduce: acc do
      a ->
        [
          al(
            :warning,
            "reputation:#{name}",
            "#{name} download stale",
            "#{name} data is #{age}h old, download loop may be failing"
          )
          | a
        ]
    end
  end

  # Silent backup failure is the worst bug class: you learn about it only when
  # you need the backup. Severity follows how expensive the tier is to rebuild
  # (backup.sh's own reasoning): the product tier is weeks of crawling, sqlite
  # is irreplaceable-but-tiny, and the ClickHouse tier is domains_history,
  # which is history rather than derived state.
  # No backup directory (dev box, a worker, a fresh install) => nothing to judge.
  # Without this, a machine that never had backups reports three missing ones.
  defp backups(acc, %{backups: %{dir: nil}}), do: acc

  defp backups(acc, %{backups: b}) when is_map(b) do
    acc
    |> stale_backup(
      b[:product_age_h],
      @product_backup_age_h,
      :critical,
      "backup_product",
      "Product backup stale",
      "businesses + biz_*, weeks of crawling to rebuild"
    )
    |> stale_backup(
      b[:sqlite_age_h],
      @sqlite_backup_age_h,
      :critical,
      "backup_sqlite",
      "SQLite backup stale",
      "users/plans/Stripe, irreplaceable"
    )
    |> stale_backup(
      b[:ch_age_h],
      @ch_backup_age_h,
      :warning,
      "backup_ch",
      "ClickHouse backup stale",
      "domains_history weekly dump"
    )
  end

  defp backups(acc, _), do: acc

  # 2026-10-28: no product tar had reached the offsite box since 10-16.
  # Every 6-hourly ship failed on a full disk there, the local archive's
  # age stayed fresh (the tar is made before the ship), and nothing fired
  # for twelve days. The ship's own success line in backup.log is the
  # signal; the key is undated so a stalled offsite keeps paging on the
  # cooldown until a tar lands. A metrics map without the key (older
  # release, a worker) stays quiet; a map with nil has a log without a
  # single successful ship.
  @product_offsite_age_h 14

  defp backup_offsite(acc, %{backups: %{product_offsite_age_h: age}}) do
    stale_backup(
      acc,
      age,
      @product_offsite_age_h,
      :critical,
      "backup_offsite_product",
      "Offsite product copy stale",
      "no product tar has reached the offsite box in that time; the master holds the only copy"
    )
  end

  defp backup_offsite(acc, _), do: acc

  # 2026-10-30: the owner wants a copy on h1 and on their own machine every
  # day, and proof that it happens. Both are pulls, so the master cannot see
  # them; each puller writes `.pull_ok_<name>` into the backup directory when
  # its verified copy is complete, and `Metrics.backup_status/1` turns the
  # markers into ages. h1 pulls nightly on a box that is always on: a day
  # and a half without a marker is a broken leg. The laptop pulls when it is
  # open, so two days is a warning, not a page. "launchd runs the missed job
  # at the next wake" was wrong: on 11-01 and 11-02 the 07:30 job fired in a
  # two-second background wake of the closed laptop and died, so this fired
  # with no copy since 10-31. The pull now retries every 30 minutes and starts
  # only in a full wake (devops laptop/pull_backup.py). A leg that never
  # wrote a marker is reported under `_missing`, like a tier with no archive.
  # A metrics map without the key (older release, a worker) stays quiet.
  @pull_legs [{"h1", 36, :critical}, {"laptop", 48, :warning}]

  defp backup_pulls(acc, %{backups: %{pull_ages_h: ages}}) when is_map(ages) do
    Enum.reduce(@pull_legs, acc, fn {name, ceiling, severity}, acc ->
      stale_backup(
        acc,
        Map.get(ages, name),
        ceiling,
        severity,
        "backup_pull_#{name}",
        "#{name} backup pull stale",
        "#{name} has not confirmed a verified copy of the product tar in that time"
      )
    end)
  end

  defp backup_pulls(acc, _), do: acc

  # 2026-09-23: four failed nights in a row, each one taking the master's
  # disk to 100% for sixteen minutes, and the age check above saw a
  # three-day-old archive as fine. The run's own verdict is the signal.
  # The key carries the run's date so one failed run is one email, not one
  # per cooldown until the next run (three emails for the 09-23 failure).
  defp backup_last_run(acc, %{backups: %{ch_last_run: result} = b}) when result in [:error, :skipped],
    do: [
      al(
        :critical,
        backup_run_key(b[:ch_last_run_at]),
        "ClickHouse backup #{if result == :error, do: "failed", else: "skipped"} last night",
        "backup.sh's [ch] run of #{b[:ch_last_run_at] || "unknown time"} ended in #{result}; see /home/ls/backup.log"
      )
      | acc
    ]

  defp backup_last_run(acc, _), do: acc

  defp backup_run_key(at) when is_binary(at) and byte_size(at) >= 10, do: "backup_ch_run:" <> String.slice(at, 0, 10)
  defp backup_run_key(_), do: "backup_ch_run"

  # 2026-09-23: pipeline 2 ran at a third of its rate for two weeks while the
  # row-count alert stayed quiet, because the browser lane kept the count
  # above its floor. The HTTP lane's refill is the direct signal: a bucket
  # with room that the refill cannot fill, six refills running. That was 30
  # minutes at the 5-minute cadence and is two hours at the 20-minute
  # cadence of 2026-10-28; the pinned alert test holds the count at six, so
  # lowering it is the owner's decision.
  @lane_starved_streak 6

  defp enrichment_lane(acc, %{enrichment_queue: %{http_starved_streak: n}})
       when is_integer(n) and n >= @lane_starved_streak,
       do: [
         al(
           :critical,
           "enrichment_http_starved",
           "Enrichment HTTP lane starved",
           "#{n} refills in a row added under a quarter of what the HTTP bucket had room for; " <>
             "see [ENRICH] refilled lines and businesses_needing_enrichment in query_log"
         )
         | acc
       ]

  defp enrichment_lane(acc, _), do: acc

  # 2026-10-03: the lane dropped nine domains in ten for eight hours (the
  # discovery batches held the whole node fetch budget, each depth domain
  # queued past its 120 s task timeout) and nothing fired: the queue was
  # full, the refill healthy, the row count merely low. The drop share
  # over the last 50 batches is the direct signal.
  @lane_drop_pct 50
  @lane_drop_min_batches 20

  defp enrichment_drops(acc, %{enrichment_queue: %{drop_share: {pct, batches}}})
       when is_integer(pct) and pct >= @lane_drop_pct and batches >= @lane_drop_min_batches,
       do: [
         al(
           :critical,
           "enrichment_drops",
           "Enrichment lane dropping domains",
           "#{pct}% of depth domains over the last #{batches} batches came back dropped (120 s task timeout); " <>
             "check LS.HTTP.NodeBudget.lane_limit(:enrichment) and the [ENRICH] exceeded lines on dual nodes"
         )
         | acc
       ]

  defp enrichment_drops(acc, _), do: acc

  # One shape for all three tiers: missing entirely, or older than its cadence.
  defp stale_backup(acc, age, ceiling, severity, key, subject, what) do
    cond do
      is_nil(age) ->
        [
          al(
            severity,
            "#{key}_missing",
            "No #{subject |> String.downcase() |> String.replace(" stale", "")} exists",
            "no archive at all, #{what}"
          )
          | acc
        ]

      age > ceiling ->
        [
          al(
            severity,
            key,
            subject,
            "newest archive is #{age}h old (expected < #{ceiling}h), #{what}"
          )
          | acc
        ]

      true ->
        acc
    end
  end

  defp verification(acc, %{verification: %{sources: sources, scheduler: sched}})
       when is_list(sources) do
    running = sched && Map.get(sched, :running)

    Enum.reduce(sources, acc, fn s, a ->
      cond do
        running && to_string(running) == s.source && s.duration_s == 0 && stale_run?(s) ->
          [
            al(
              :warning,
              "verify_stuck:#{s.source}",
              "Verification wedged: #{s.source}",
              "#{s.source} has been running > #{@verification_running_ceiling_h}h"
            )
            | a
          ]

        s.status == "error" ->
          [
            al(
              :warning,
              "verify_error:#{s.source}",
              "Verification failed: #{s.source}",
              "last #{s.source} run errored: #{String.slice(s.error || "", 0, 100)}"
            )
            | a
          ]

        true ->
          a
      end
    end)
  end

  defp verification(acc, _), do: acc

  # INCIDENT 2026-09-15. The owner found every registry source 27 days stale
  # by reading `verification_runs` by hand, and asked why no alert had fired.
  # Because there was nothing to fire: `verify_error` needs a run that failed
  # and `verify_stuck` needs a task still holding the scheduler, and a source
  # that simply never gets scheduled produces neither. Nor did the data
  # QUANTITY check cover it — its three streams are domains_current,
  # businesses and biz_enrichment, so no verification table was watched at
  # all. Silence read as health. This check alerts on the run that did not
  # happen, measured against each source's own cadence.
  defp verification_overdue(acc, %{verification_freshness: sources}) when is_list(sources) do
    Enum.reduce(sources, acc, fn s, a ->
      case verify_freshness_band(s.age_s, s.cadence_s) do
        :ok ->
          a

        band ->
          [
            al(
              if(band == :critical, do: :critical, else: :warning),
              "verify_overdue:#{s.source}",
              "Verification overdue: #{s.source}",
              overdue_line(s)
            )
            | a
          ]
      end
    end)
  end

  defp verification_overdue(acc, _), do: acc

  defp overdue_line(%{age_s: nil, source: src}),
    do: "#{src} has never completed a run, so nothing it contributes to `businesses` has ever been refreshed"

  defp overdue_line(%{age_s: age, cadence_s: cadence, source: src}),
    do: "#{src} last completed #{dur(age)} ago against a #{dur(cadence)} cadence; the scheduler should have run it by now"

  @doc """
  Band for one verification source against its own cadence.

  `:ok` inside the cadence plus `@verify_grace_s`; `:warning` past that;
  `:critical` at twice the cadence, or when the source has never completed a
  run at all. A source the scheduler does not manage has no cadence and is
  never banded — adding it to the schedule is a decision about bandwidth,
  not something an alert should imply.
  """
  @spec verify_freshness_band(integer() | nil, pos_integer() | nil) :: :ok | :warning | :critical
  def verify_freshness_band(age_s, cadence_s)
  def verify_freshness_band(_age, nil), do: :ok
  def verify_freshness_band(nil, _cadence), do: :critical
  def verify_freshness_band(age, cadence) when age > cadence * 2, do: :critical
  def verify_freshness_band(age, cadence) when age > cadence + @verify_grace_s, do: :warning
  def verify_freshness_band(_age, _cadence), do: :ok

  defp dur(s) when s >= 86_400, do: "#{div(s, 86_400)}d"
  defp dur(s) when s >= 3600, do: "#{div(s, 3600)}h"
  defp dur(s), do: "#{div(s, 60)}m"

  defp ctl_sources(acc, %{ctl_diff: %{new: new, retired: retired}}) do
    acc
    |> then(fn a ->
      if new == [],
        do: a,
        else: [
          al(
            :warning,
            "ctl_new:#{keyify(new)}",
            "New CT log source(s) available",
            "Chrome lists ingestible CT logs we don't poll: #{Enum.join(new, ", ")}. The poller reconciles every 6h, if this alert persists, the reconcile loop is broken (check [CTL] lines in the master journal)."
          )
          | a
        ]
    end)
    |> then(fn a ->
      if retired == [],
        do: a,
        else: [
          al(
            :warning,
            "ctl_retired:#{keyify(retired)}",
            "CT log source(s) retiring",
            "Logs we poll are no longer ingestible in Chrome's list: #{Enum.join(retired, ", ")}. The poller retires them itself within 6h, if this alert persists, the reconcile loop is broken."
          )
          | a
        ]
    end)
  end

  defp ctl_sources(acc, _), do: acc

  # ── routing: email now, or wait for the morning ──
  #
  # 2026-12-06, owner: "I cannot be bothered every day with so many emails."
  # Measured over 11-22 to 12-06: 6 to 16 emails a day. 101 of 147 alert
  # lines were three standing conditions (HTTP lane starved 43, explorer
  # query speed 33, lane dropping domains 25) re-sent each time their 6h
  # cooldown expired, for weeks, with nothing to do about them that day.
  # Only one line in those two weeks needed someone within hours (master
  # disk at 88%). So: data being destroyed or the service down emails at
  # once, as before; everything else waits for one email a day.
  @urgent_prefixes ~w(ingestion_low worker_dead: worker_quality: quarantined compaction_stale disk: mem_pressure: clickhouse_log_storm)
  # 00:xx UTC is 08:xx in Singapore, where the owner reads it.
  @digest_hour_utc 0

  @doc """
  Pure: `{urgent, held}`. Urgent alerts email now (6h cooldown); held ones
  go in the morning digest. Only a critical alert on the urgent list is
  urgent: `mem_pressure:` raises a warning too, and that one can wait.
  """
  @spec route([map()]) :: {[map()], [map()]}
  def route(alerts), do: Enum.split_with(alerts, &urgent?/1)

  @doc false
  def urgent?(%{severity: :critical, key: key}),
    do: Enum.any?(@urgent_prefixes, &String.starts_with?(key, &1))

  def urgent?(_), do: false

  @doc """
  Pure: fold this tick's held alerts into the day's pile, newest line per
  key. A condition that fired at 14:00 and cleared by 18:00 still reaches
  the morning digest.
  """
  @spec hold(%{String.t() => map()}, [map()]) :: %{String.t() => map()}
  def hold(pile, alerts), do: Enum.reduce(alerts, pile, &Map.put(&2, &1.key, &1))

  @doc "Pure: is the morning digest due at `now`, given whether one went out in the last 20 hours?"
  @spec digest_due?(DateTime.t(), boolean()) :: boolean()
  def digest_due?(%DateTime{hour: h}, sent_recently?),
    do: h == @digest_hour_utc and not sent_recently?

  # ── run: gather → evaluate → route → email ──

  @doc "Evaluate now; email urgent alerts past their cooldown, and the morning digest when due. Returns the alerts sent."
  def run(now \\ DateTime.utc_now()) do
    raised = evaluate(gather())
    alerts = sustain(raised, previous_keys())
    remember_keys(raised)
    {urgent, held} = route(alerts)
    :persistent_term.put({__MODULE__, :held}, hold(held_pile(), held))

    # The email is the only record of what fired and why; two "Worker down:
    # lsny1" emails on 2026-10-25 could not be explained afterwards because
    # the node had written 2,500 rows an hour. One line per run with the
    # evidence, so the journal can answer next time.
    if raised != [],
      do: Logger.info("[ALERTS] raised #{Enum.map_join(raised, " | ", &"#{&1.key}: #{&1.line}")}")

    sent_now = urgent |> Enum.reject(&cooling_down?/1) |> deliver(&digest_subject/1)

    sent_digest =
      if digest_due?(now, sent_within?("daily_digest", 20)) do
        pile = held_pile() |> Map.values() |> Enum.sort_by(&(&1.severity == :critical), :desc)
        :persistent_term.put({__MODULE__, :held}, %{})
        sent = pile |> Enum.reject(&cooling_down?/1) |> deliver(&daily_subject/1)
        if sent != [], do: record_sent(%{key: "daily_digest", subject: "daily digest"})
        sent
      else
        []
      end

    sent_now ++ sent_digest
  end

  defp held_pile, do: :persistent_term.get({__MODULE__, :held}, %{})

  defp deliver([], _subject), do: []

  defp deliver(alerts, subject) do
    # The data-health section rides at the bottom of EVERY alert email, so
    # the owner sees the full quality/quantity/speed picture in the same
    # message that raised the alarm.
    body = digest_html(alerts) <> LS.DataCheck.html_section(LS.DataCheck.snapshot())

    case LS.Ops.Mail.send(subject.(alerts), body) do
      :ok ->
        Enum.each(alerts, &record_sent/1)
        alerts

      _ ->
        []
    end
  end

  defp sent_within?(key, hours) do
    case Clickhouse.query_raw(
           "SELECT count() FROM ops_email_log WHERE key = '#{Clickhouse.escape_public(key)}' AND sent_at > now() - INTERVAL #{hours} HOUR",
           5_000
         ) do
      {:ok, [[n]]} -> n not in [0, "0"]
      # Never risk a second digest on a read failure: skip this tick.
      _ -> true
    end
  end

  @doc """
  The quiet-week data email: every Monday morning, if not one alert went out
  in the past 7 days, send the data-health section alone. Silence for a week
  is either health or a dead alerting pipeline, and those must not read the
  same (the watchdog restarts stayed invisible for exactly that reason).
  """
  def send_quiet_week_email do
    body =
      """
      <div style="font-family:-apple-system,Segoe UI,Helvetica,Arial,sans-serif;max-width:640px">
        <h2 style="margin:0 0 4px">ListSignal data health</h2>
        <p style="color:#666;margin:0 0 12px;font-size:13px">No alerts this week. Here is the proof the data is healthy, not just quiet.</p>
      #{LS.DataCheck.html_section(LS.DataCheck.snapshot())}
      </div>
      """

    case LS.Ops.Mail.send("\u{1F7E2} ListSignal data health: quiet week", body) do
      :ok ->
        record_sent(%{key: "data_quiet_week", subject: "data health quiet week"})
        :ok

      other ->
        other
    end
  end

  @doc "True when zero alert emails went out in the past 7 days (weekly digests excluded)."
  def quiet_week? do
    sql =
      "SELECT count() FROM ops_email_log WHERE sent_at > now() - INTERVAL 7 DAY " <>
        "AND key NOT IN ('weekly_report', 'data_quiet_week')"

    case Clickhouse.query_raw(sql, 5_000) do
      {:ok, [[n]]} -> to_i(n) == 0
      _ -> false
    end
  end

  defp to_i(v) when is_integer(v), do: v
  defp to_i(v) when is_binary(v), do: String.to_integer(String.trim(v))
  defp to_i(_), do: 1

  # ── cooldown via ops_email_log ──

  # Keys that already embed the identity of a single, unrepeatable event
  # (which restart, which count) must be sent ONCE, ever — not once per
  # cooldown window. watchdog_restart:<node>:<unix-timestamp-of-that-restart>
  # and restart_reason:<node>:<restart-count> stay identical for as long as no
  # NEW event happens, so the ordinary 6h cooldown quietly re-sent the SAME
  # notification about the SAME single restart every 6 hours for up to 24h
  # after it happened (found 2026-08-30: one real restart, two identical
  # emails 6h9m apart). A genuinely new restart always gets a genuinely new
  # key, so "forever" costs nothing here.
  # backup_ch_run:<date> (2026-09-24): one failed night stays the newest
  # run until the next scheduled one, a week later; without this it would
  # be re-sent every 6h for a week. The undated key keeps the cooldown.
  @permanent_dedup_prefixes ["watchdog_restart:", "restart_reason:", "backup_ch_run:"]

  @doc false
  # Pure: is this alert key a single unrepeatable event that should dedup
  # forever, rather than every @cooldown_hours? Split out from cooling_down?/1
  # so the decision is testable without ClickHouse — CLAUDE.md: "make the
  # rule testable rather than testing around it."
  def permanent_dedup?(key), do: Enum.any?(@permanent_dedup_prefixes, &String.starts_with?(key, &1))

  defp cooling_down?(%{key: key}) do
    window = if permanent_dedup?(key), do: "1970-01-01", else: "now() - INTERVAL #{@cooldown_hours} HOUR"

    case Clickhouse.query_raw(
           "SELECT max(sent_at) FROM ops_email_log WHERE key = '#{Clickhouse.escape_public(key)}' AND sent_at > #{window}",
           5_000
         ) do
      {:ok, [[t]]} when is_binary(t) and t not in ["", "1970-01-01 00:00:00"] -> true
      _ -> false
    end
  end

  defp record_sent(%{key: key, subject: subject}) do
    body = Jason.encode!(%{key: key, sent_at: now_str(), subject: String.slice(subject, 0, 200)})
    Clickhouse.insert_raw("INSERT INTO ops_email_log FORMAT JSONEachRow", body)
  end

  # ── formatting ──

  defp digest_subject([%{severity: :critical} | _] = a),
    do: "🔴 ListSignal alert: #{hd(a).subject}" <> more(a)

  defp digest_subject(a), do: "🟡 ListSignal alert: #{hd(a).subject}" <> more(a)

  defp daily_subject(a), do: "ListSignal daily: #{hd(a).subject}" <> more(a)
  defp more([_]), do: ""
  defp more(a), do: " (+#{length(a) - 1} more)"

  defp digest_html(alerts) do
    rows =
      Enum.map_join(alerts, "", fn a ->
        color = if a.severity == :critical, do: "#dc2626", else: "#d97706"
        dot = if a.severity == :critical, do: "🔴", else: "🟡"

        "<tr><td style=\"padding:8px 12px;border-bottom:1px solid #eee;vertical-align:top\">#{dot}</td>" <>
          "<td style=\"padding:8px 12px;border-bottom:1px solid #eee\"><b style=\"color:#{color}\">#{esc(a.subject)}</b><br><span style=\"color:#555;font-size:13px\">#{esc(a.line)}</span></td></tr>"
      end)

    """
    <div style="font-family:-apple-system,Segoe UI,Helvetica,Arial,sans-serif;max-width:640px">
      <h2 style="margin:0 0 4px">ListSignal alerts</h2>
      <p style="color:#666;margin:0 0 16px;font-size:13px">#{length(alerts)} condition(s) need attention · #{now_str()} UTC</p>
      <table style="border-collapse:collapse;width:100%">#{rows}</table>
      <p style="color:#999;font-size:12px;margin-top:16px">Data loss and outages email at once, at most every #{@cooldown_hours}h. Everything else waits for one email a day at 08:00 Singapore time. Full picture: the /admin dashboard.</p>
    </div>
    """
  end

  defp al(sev, key, subject, line), do: %{severity: sev, key: key, subject: subject, line: line}
  @doc false
  # Size-aware low-memory floor: 5% of total RAM, never below 100MB;
  # @mem_avail_mb_floor when the node did not report its total.
  def mem_floor_mb(nil), do: @mem_avail_mb_floor

  def mem_floor_mb(total_mb) when is_integer(total_mb) and total_mb > 0,
    do: max(@mem_avail_mb_min, div(total_mb * @mem_avail_pct_floor, 100))

  def mem_floor_mb(_), do: @mem_avail_mb_floor

  defp short(w),
    do: w |> to_string() |> String.split("@") |> hd() |> String.replace("worker_", "")

  defp keyify(list),
    do:
      list
      |> Enum.join(",")
      |> then(&:crypto.hash(:md5, &1))
      |> Base.encode16()
      |> binary_part(0, 8)

  defp stale_run?(_s), do: true
  defp fmt(n) when is_integer(n) and n >= 1_000_000, do: "#{Float.round(n / 1_000_000, 1)}M"
  defp fmt(n) when is_integer(n) and n >= 1_000, do: "#{Float.round(n / 1_000, 1)}K"
  defp fmt(n), do: "#{n}"

  defp esc(s),
    do:
      s
      |> to_string()
      |> String.replace("&", "&amp;")
      |> String.replace("<", "&lt;")
      |> String.replace(">", "&gt;")

  defp now_str,
    do: NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second) |> NaiveDateTime.to_string()
end
