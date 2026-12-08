defmodule LS.CTL.SightingsOutsideMarketsTest do
  @moduledoc """
  2026-12-08: once the CT fix of 12-06 had the poller reading every log,
  `ctl_log` took 50.2M rows in 24 hours. 48.2M were on suffixes outside
  the crawl's markets, written on every certificate, and 44.4M of those
  (92%) were for 3.3M domains that are not businesses. Nothing reads them:
  the poller never queues these domains and the compile reads `ctl_log`
  only for businesses. At that rate the table would hold about 55 GB at
  its 90-day TTL, on a master with 88 GB free. A sighting outside the
  markets is now kept only for a business already in the product, so the
  5.5M businesses on other suffixes still get their new certificate hosts.
  """
  use ExUnit.Case, async: false

  alias LS.Cluster.CrawlDedup
  alias LS.Reputation.Bloom

  @known {LS.Cluster.CrawlDedup, :known}
  @buffer :ctl_sightings_buffer

  # The app may run the real CrawlDedup in tests: restore its known ring.
  setup do
    saved = :persistent_term.get(@known, nil)
    if :ets.info(@buffer) == :undefined, do: :ets.new(@buffer, [:set, :public, :named_table])
    :ets.delete_all_objects(@buffer)

    on_exit(fn ->
      case saved do
        nil -> :persistent_term.erase(@known)
        ring -> :persistent_term.put(@known, ring)
      end

      if :ets.info(@buffer) != :undefined, do: :ets.delete_all_objects(@buffer)
    end)

    :ok
  end

  defp known_ring(domains) do
    bloom = Bloom.new(1_000, 0.01)
    Enum.each(domains, &Bloom.put(bloom, &1))
    :persistent_term.put(@known, %{blooms: [bloom], rotated_at: System.os_time(:second)})
  end

  defp buffered_domains do
    for {_, row} <- :ets.tab2list(@buffer), do: row |> String.split("\t") |> hd()
  end

  test "a business outside the markets keeps its certificate sighting" do
    known_ring(["bakery-berlin.de"])

    CrawlDedup.record_sighting_if_known(%{
      ctl_domain: "bakery-berlin.de",
      ctl_tld: "de",
      ctl_issuer: "R10",
      ctl_subdomain_count: 2,
      ctl_subdomains: "www|careers"
    })

    assert buffered_domains() == ["bakery-berlin.de"]
  end

  test "a domain outside the markets that is not a business is not written" do
    known_ring(["bakery-berlin.de"])
    CrawlDedup.record_sighting_if_known(%{ctl_domain: "paypal-login-x7.xyz", ctl_tld: "xyz"})
    assert buffered_domains() == []
  end

  test "without a known ring (worker node, fresh box) nothing is written, not everything" do
    :persistent_term.erase(@known)
    CrawlDedup.record_sighting_if_known(%{ctl_domain: "bakery-berlin.de", ctl_tld: "de"})
    assert buffered_domains() == []
  end

  test "hostile input is ignored, never a crash" do
    known_ring(["bakery-berlin.de"])

    for bad <- [nil, "", :atom, 42, %{}, %{ctl_domain: nil}, %{ctl_domain: ""}, %{ctl_domain: 42}, %{domain: ["x"]}] do
      assert CrawlDedup.record_sighting_if_known(bad) == :ok
    end

    assert buffered_domains() == []
  end

  test "the poller's market gate records through the known-business check" do
    source = File.read!("lib/ls/ctl/poller.ex")
    [_, rest] = String.split(source, "not LS.Crawl.Markets.crawl_tld?(cert_data.ctl_tld) ->", parts: 2)
    [branch, _] = String.split(rest, "true ->", parts: 2)

    assert branch =~ "CrawlDedup.record_sighting_if_known(cert_data)"
    refute branch =~ "CrawlDedup.record_sighting(cert_data)", "an unconditional write is the 48M rows a day"
  end
end
