defmodule LS.TechIndexTest do
  use ExUnit.Case, async: true

  alias LS.Clickhouse
  alias LS.TechIndex

  @schema Path.expand("../../clickhouse/schema.sql", __DIR__)

  @moduledoc """
  The public tech, top, compare and directory pages read `tech_index`
  (2026-09-09) instead of scanning domains_current with LIKE: 1,844 scans a
  day at 29.5s average, 54,000 CPU-seconds, and the shape of the 09-07
  "Search unavailable" storm. These pin the index build and the rule that
  page inputs are bound as parameters, never spliced into SQL.
  """

  test "the server's build and the migration's first fill are the same statement" do
    migration = File.read!("clickhouse/migrations/024_tech_index.sql")
    [_, fill] = String.split(migration, "INSERT INTO ls.tech_index")
    from_migration = "INSERT INTO tech_index" <> fill

    # domains_current became `domains` on 2026-10-01 (data model v2); the
    # migration file keeps the name it was written with.
    norm = fn sql -> sql |> String.replace(~r/--[^\n]*/, "") |> String.replace(~r/\s+/, " ") |> String.replace("ls.", "") |> String.replace("domains_current", "domains") |> String.trim() |> String.trim_trailing(";") end
    assert norm.(TechIndex.build_sql("tech_index")) == norm.(from_migration)
  end

  test "the build dedups the source, explodes exact tokens and is bounded server-side" do
    sql = TechIndex.build_sql()
    assert sql =~ "FROM domains FINAL"
    assert sql =~ "ARRAY JOIN splitByChar('|', http_tech) AS tech"
    assert sql =~ "http_title != ''"
    assert sql =~ "max_execution_time = 1700"
    assert sql =~ "max_memory_usage = 3000000000", "the master shares 16G with ClickHouse's 7G cap and the app's 9G"
  end

  test "a rebuild frees the old copy and merged-away parts at once, not 8 minutes later" do
    # 2026-12-06 to 12-08: each rebuild took the master from 75% to 93% and
    # sent "Disk almost full" at 13:05 and 01:05 UTC. ClickHouse kept the
    # dropped 19 GB copy and every part merged away during the build for
    # 480 s (database_atomic_delay_before_drop_table_sec, old_parts_lifetime).
    steps = TechIndex.rebuild_steps()
    sqls = Enum.map(steps, &elem(&1, 1))
    drops = Enum.filter(sqls, &String.starts_with?(&1, "DROP TABLE"))

    assert length(drops) == 2
    assert Enum.all?(drops, &String.ends_with?(&1, " SYNC")), "a drop without SYNC keeps the data for 8 minutes"

    # The shadow sheds merged parts while it fills because it is created AS
    # tech_index and so copies the table's old_parts_lifetime. The schema a
    # fresh box is built from must carry the setting.
    assert "CREATE TABLE tech_index_build AS tech_index" in sqls
    [settings] = Regex.run(~r/CREATE TABLE ls\.tech_index\n[^;]*\nSETTINGS ([^\n;]*)/, File.read!(@schema), capture: :all_but_first)
    [_, seconds] = Regex.run(~r/old_parts_lifetime = (\d+)/, settings) || flunk("schema.sql: tech_index has no old_parts_lifetime")
    assert String.to_integer(seconds) <= 120

    build_at = Enum.find_index(steps, &match?({:build, _}, &1))
    assert Enum.at(sqls, build_at + 1) == "EXCHANGE TABLES tech_index AND tech_index_build", "readers never see an empty index"
    assert List.last(sqls) == "DROP TABLE tech_index_build SYNC"
  end

  test "no rebuild step needs ALTER, which the app user does not have" do
    # 2026-12-08 09:10 UTC: an ALTER ... MODIFY SETTING on the shadow stopped
    # the first rebuild after the deploy with Code 497 (ACCESS_DENIED), and
    # the index stayed at its 00:56 copy. Since the security audit of
    # 2026-09-09, ls_app has SELECT, INSERT, CREATE and DROP TABLE, TRUNCATE
    # and OPTIMIZE on ls.*. A setting the rebuild needs goes on tech_index.
    for {:ddl, sql} <- TechIndex.rebuild_steps() do
      assert sql =~ ~r/^(DROP TABLE|CREATE TABLE|EXCHANGE TABLES) /, "ls_app cannot run: #{sql}"
    end
  end

  test "an empty or aged index is stale; a fresh one is not" do
    assert TechIndex.stale?(:empty)
    assert TechIndex.stale?(8 * 3600)
    refute TechIndex.stale?(3 * 3600)
  end

  describe "query parameters" do
    test "values are URL-bound, so a name with quotes or semicolons cannot alter the SQL" do
      assert Clickhouse.params_qs(%{t: "Vue.js"}) == "&param_t=Vue.js"
      assert Clickhouse.params_qs(%{t: "O'Neil; DROP TABLE x"}) == "&param_t=O%27Neil%3B+DROP+TABLE+x"
      assert Clickhouse.params_qs(%{}) == ""
    end

    test "array parameters take ClickHouse's literal form with quotes and backslashes escaped" do
      assert Clickhouse.array_param(["Shopify", "Klaviyo"]) == "['Shopify','Klaviyo']"
      assert Clickhouse.array_param(["O'Neil", "back\\slash"]) == "['O\\'Neil','back\\\\slash']"
    end
  end

  test "no public tech query interpolates the technology name or reads domains_fast with LIKE" do
    tech_section = File.read!("lib/ls/clickhouse/tech.ex")
    refute tech_section =~ ~r/LIKE '%#\{/, "a LIKE over an interpolated name is the 09-07 storm"
    refute tech_section =~ "FROM domains_fast"
    assert tech_section =~ "{t:String}"
  end
end
