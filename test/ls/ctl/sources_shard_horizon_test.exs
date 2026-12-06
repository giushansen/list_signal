defmodule LS.CTL.SourcesShardHorizonTest do
  use ExUnit.Case, async: true

  alias LS.CTL.{LogList, Sources}

  @moduledoc """
  A CT shard holds certificates by EXPIRY date, not issue date.

  Until 2026-12-06 the poller followed only shards whose window covered
  today. Every certificate issued after early October with a 90-day life
  expires in 2027, so it went to 2027h1 shards nobody polled. Discovery
  decayed for two months and then fell in steps: new Shopify businesses
  went from ~10K to ~3K a day on 11-26, and CT sightings from ~800K to
  ~430K a day on 12-01 (Google Trust Services WE1 halved). By late December
  almost nothing would have been left. LogList had the same rule, so the
  "new CT log available" alert stayed silent through all of it.
  """

  defp log(name, start, stop, state \\ "usable") do
    %{
      "description" => name,
      "url" => "https://#{String.downcase(name)}.example/",
      "state" => %{state => %{}},
      "temporal_interval" => %{
        "start_inclusive" => "#{start}T00:00:00Z",
        "end_exclusive" => "#{stop}T00:00:00Z"
      }
    }
  end

  defp chrome do
    %{
      "operators" => [
        %{
          "logs" => [
            log("Argon2026h1", "2026-01-01", "2026-07-01"),
            log("Argon2026h2", "2026-07-01", "2027-01-01"),
            log("Argon2027h1", "2027-01-01", "2027-07-01"),
            log("Argon2027h2", "2027-07-01", "2028-01-01"),
            log("Nimbus2027", "2027-01-01", "2028-01-01")
          ]
        }
      ]
    }
  end

  defp names(today), do: Sources.desired(chrome(), today) |> Enum.map(& &1.name) |> Enum.sort()

  test "next year's shards are polled before the year turns, the 2026-12 discovery collapse" do
    assert names(~D[2026-12-06]) == ["Argon2026h2", "Argon2027h1", "Nimbus2027"]
  end

  test "a 200-day certificate issued today has a shard: the furthest one opens inside the horizon" do
    # 2026-12-24 + 200 days = 2027-07-12, inside Argon2027h2 (opens 07-01).
    # 2026-12-06 + 200 days = 2027-06-24, before it opens.
    assert "Argon2027h2" in names(~D[2026-12-24])
    refute "Argon2027h2" in names(~D[2026-12-06])
  end

  test "a shard whose window has passed is still dropped, the 2026-08-24 zero-inflow bug" do
    refute "Argon2026h1" in names(~D[2026-08-25])
    refute "Argon2026h2" in names(~D[2027-01-01])
  end

  test "the backstop alert uses the same rule, so a missing 2027 shard shows up as new" do
    usable = LogList.parse(chrome()["operators"], ~D[2026-12-06])
    polled = [%{name: "Argon2026h2", url: "https://argon2026h2.example/ct/v1"}]

    assert LogList.diff(polled, usable).new == ["Argon2027h1", "Nimbus2027"]
  end

  test "hostile intervals degrade to 'take it' rather than raising or silently dropping" do
    for interval <- [
          nil,
          %{},
          %{"start_inclusive" => "garbage", "end_exclusive" => "2027-01-01T00:00:00Z"},
          %{"start_inclusive" => 5, "end_exclusive" => nil}
        ] do
      assert Sources.ingesting?(%{"temporal_interval" => interval}, ~D[2026-12-06])
    end
  end
end
