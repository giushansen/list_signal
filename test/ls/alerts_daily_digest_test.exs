defmodule LS.AlertsDailyDigestTest do
  use ExUnit.Case, async: true

  alias LS.Alerts

  @moduledoc """
  2026-12-06: the owner got 6 to 16 alert emails a day. Over two weeks,
  101 of 147 alert lines were three standing conditions (HTTP lane starved,
  explorer query speed, lane dropping domains) re-sent every 6 hours. One
  line in those two weeks needed someone within hours. Now only data loss
  and outages email at once; the rest waits for one email a day.
  """

  defp al(sev, key), do: %{severity: sev, key: key, subject: key, line: key}

  describe "route/1" do
    test "data loss and outages still email at once" do
      for key <-
            ~w(ingestion_low worker_dead:worker_lsny1@10.0.0.2 worker_quality:worker_lsh1@10.0.0.7
                    quarantined compaction_stale disk:master@10.0.0.1 mem_pressure:worker_lsdal1@10.0.0.10
                    clickhouse_log_storm) do
        assert {[_], []} = Alerts.route([al(:critical, key)]), "#{key} should email at once"
      end
    end

    test "the three standing conditions behind the 2026-12 email flood wait for the morning" do
      alerts = [
        al(:critical, "enrichment_http_starved"),
        al(:critical, "enrichment_drops"),
        al(:warning, "data_speed:explorer first page ranking")
      ]

      assert {[], ^alerts} = Alerts.route(alerts)
    end

    test "a warning on an urgent prefix waits: disk_warn is not disk, memory warn is not thrashing" do
      assert {[], [_, _]} =
               Alerts.route([
                 al(:warning, "disk_warn:master@10.0.0.1"),
                 al(:warning, "mem_pressure:x")
               ])
    end

    test "an alert without a severity or key is held, never crashes the run" do
      assert {[], [_]} = Alerts.route([%{key: nil}])
    end
  end

  describe "hold/2" do
    test "a condition that fired at 14:00 and cleared by 18:00 still reaches the digest" do
      pile = Alerts.hold(%{}, [al(:warning, "backup_pull_h1")])
      pile = Alerts.hold(pile, [])
      assert Map.keys(pile) == ["backup_pull_h1"]
    end

    test "the same condition all day is one line, with the newest evidence" do
      pile =
        Alerts.hold(%{}, [%{al(:critical, "enrichment_drops") | line: "52%"}])
        |> Alerts.hold([%{al(:critical, "enrichment_drops") | line: "61%"}])

      assert %{"enrichment_drops" => %{line: "61%"}} = pile
      assert map_size(pile) == 1
    end
  end

  describe "digest_due?/2" do
    test "due once in the 00:xx UTC hour (08:xx in Singapore)" do
      assert Alerts.digest_due?(~U[2026-12-07 00:15:00Z], false)
      refute Alerts.digest_due?(~U[2026-12-07 00:30:00Z], true)
    end

    test "never outside that hour" do
      for h <- 1..23 do
        refute Alerts.digest_due?(%{~U[2026-12-07 00:15:00Z] | hour: h}, false)
      end
    end
  end
end
