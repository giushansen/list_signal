# Engineering log

The running history of why this system is shaped the way it is. Newest first.

**Read this before changing anything load-bearing.** Most entries exist because
something broke in production, and the fix is often counter-intuitive without
the incident behind it. Commit messages carry the detail; this file is the
index so you do not have to read the whole log to find the relevant one.

**How to use git as the record** (see also CLAUDE.md, "The git history is the
memory"):

```bash
git log --grep='outage'          # find incidents
git log -S'MemoryHigh'           # find when a value was introduced or changed
git log --follow -p <file>       # the full story of one file
git notes show <sha>             # follow-up notes attached after the fact
git log --notes                  # log with notes inline
```

`git notes` are used for things learned *after* a commit landed: whether a fix
actually held, what the measurement looked like a day later, what it broke.
Add one with `git notes add -m "..." <sha>` and push with
`git push origin refs/notes/commits`.

---

## 2026-12-08: certificate sightings nobody read; the tech index's disk peaks

**92% of the sightings outside the markets were never read.** After the
CT fix of 12-06, `ctl_log` took 50.2M rows a day. The poller wrote one for
every certificate on a suffix outside the markets: 48.2M rows, 44.4M of
them (92%) for 3.3M domains that are not businesses. The compile reads
`ctl_log` only for businesses, so nothing else ever read them. The table
was on course for about 55 GB at its 90-day TTL, on a master with 88 GB
free. Such a sighting is now kept only when the domain is in CrawlDedup's
`known` ring, which holds every compiled business: about 6M rows a day.
The 5.5M businesses on other suffixes (Germany, Brazil, the Netherlands,
Japan) still get their new certificate hosts. The owner wants those
markets kept current, so the compile's load stays as it is. Dropping every
sighting outside the markets would have cut a fifth of it.

**The tech index rebuild kept dead data for 8 minutes.** Each rebuild took
the master from 75% to 93% and sent "Disk almost full" at 13:05 and 01:05
UTC. Beyond the second 19 GB copy, ClickHouse kept the parts merged away
during the build (`old_parts_lifetime`) and the dropped old copy
(`database_atomic_delay_before_drop_table_sec`) for 480 s each. Now both
drops are SYNC, and `tech_index` itself carries `old_parts_lifetime = 60`
(migration 032), which every shadow copies through `CREATE TABLE ... AS`.
The first deploy set it with an ALTER inside the rebuild. The app user
has no ALTER (security audit 2026-09-09), so the 09:10 UTC rebuild
stopped at that step with Code 497 and the pages kept the 00:56 copy. I
had tested the steps as `default`. The setting moved to the table rather
than widening the app user, as the catalog prune did on 10-01.

Same day, in devops: http_pages (15 GB of the 30 GB product tar, read only
by the reclassify backfill) moved from the 6-hourly tar to the weekly h1
archive. The master's journald cap had never applied, because its drop-in
lacked the `[Journal]` line. The journal is now capped at 1 GB and 7 days.

---

## 2026-12-06: CT discovery was following last year's shards; alerts go out once a day

**A certificate is logged by expiry date, and we polled by today's date.**
`LS.CTL.Sources` kept every log whose temporal shard covered today. A
certificate issued since early October with a 90-day life expires in 2027
and goes to a 2027h1 shard, which nobody polled. Discovery decayed for two
months, then fell in steps as shorter-lived cohorts crossed January 1st:
new Shopify businesses from ~10K to ~3K a day on 11-26 (the edge lane sat
empty, so it looked like a quiet day, not a fault), and CT sightings from
~800K to ~430K a day on 12-01 04:00 UTC (Google Trust Services WE1
halved). `LS.CTL.LogList` used the same rule, so the "new CT log" alert
could not fire. A log is now polled when its window overlaps today plus
200 days, the longest certificate allowed since 2026-03-15: 39 logs, not
17. New shards start at their tree head, so the certificates logged there
before the deploy are not read; their domains come back at renewal.

**Alert email: urgent now, the rest in one morning email.** 11-22 to 12-06
sent 6 to 16 emails a day. 101 of 147 alert lines were three standing
conditions (HTTP lane starved, explorer query speed, lane dropping domains)
re-sent every 6 h. One line in two weeks needed action within hours. Data
loss and outages still email at once; the rest is held and sent at 00:xx
UTC (08:xx Singapore), once.

## 2026-11-14: lean mode, the crawl on three workers

**A name filter could not pay for the cut; holding certificate re-reads
does.** Owner asked to halve the workers and to filter CT domains hard
before the fetch. Measured first: 259K first visits of 30 days with every
feature known before the fetch (name shape, TLD, issuer, MX provider, TXT
records, hosting network, nameservers, domain age), logistic and boosted
models, time split. The best-scored half held 65% of the sellable first
visits (AUC 0.67, 0.61 behind Shopify): the existing gates already leave
80% real English or French sites. The waste was elsewhere: half of 200K
rows a day were sites read successfully 40 to 75 days earlier, fetched
again on a certificate renewal, 39K of them sites with no `businesses`
row (read 09-07 to 10-03) that no ring knows. `LS_CRAWL_MODE=lean` on the
master (`LS.Crawl.Lean`): `LS.Recrawl.LeanGate` looks each sighting up in
`enrich_log` and holds it if the site was read with a 200 in the last 120
days; tier A Shopify stores refresh every 90 days, not 28. First visits
are untouched. Unset the variable and both rules stop; nothing is stored.
Three workers do about 82K fetches a day (23K behind Shopify). Numbers
and the stream table are in the moduledoc and the commit.

## 2026-11-13: tests may change again, one declared line per test

**The read-only test guard is gone; a changed test is declared in the
commit instead.** From 2026-09-15 existing tests were read-only for agents
(PreToolUse hook plus pre-commit), unlocked by an owner-created
`.claude/tests-unlock`. In practice the owner was asked to create and
remove that file in most sessions that touched load-bearing code, and the
guard also refused agents' own new test files whenever a shell command
named a test path next to a write. Owner's decision: drop the unlock and
require instead a `Tests changed:` section in the commit message, one
TLDR line per changed test file saying what changed and why.
`.githooks/commit-msg` refuses a commit that modifies, renames or deletes
a test file without its line; new files need none. The intent of 09-15
stands: a test moved to fit a wrong change is still a wrong change, and the
line is where that reasoning is read later. Rule text in CLAUDE.md,
"Tests".

## 2026-11-12: first visits first, refreshes when there is room, and the queue says when it is losing

Owner's rule: good business sites must be discovered and read first,
refreshed after a while second, and when the first starts failing the
refreshes wait and the less useful revisits go. The 11-09 fix put
Shopify sightings first but counted any sighting as new: on 11-11, 5,464
of 38,295 Shopify stores fetched in 24 h had been fetched under 29 days
before (certificate re-sightings of compiled stores, priority -1),
while 16,061 never-read stores waited up to 15 h and 14,637 tier A
refreshes waited behind them. Those never-read stores are worth it:
94.7% answer 200, 81.8% are live English or French stores, 20.2% have
an email. Now only a name we never compiled is a first visit (-1); a
re-sighting of a known store and the never-fetched backlog sort behind
refreshes (1). Each lane's first-visit health is measured every five
minutes: behind at 12 h holds that lane's refreshes, losing at 20 h or
100 expired an hour emails the owner (and on the plain lane stops
queueing re-sightings of compiled businesses, which share the plain
FIFO), because past that point the only lever left is another node (one
Shopify line, about 8,000 stores a day).

Two backlogs walk sorted domain ranges, since `enrich_log` (501M rows)
is sorted by domain and a range read costs 2 s where a hash shard reads
87 GB. `LS.Recrawl.EdgeBackfill` queues the 2.72M never-fetched Shopify
stores only into room nothing else uses. `LS.Backfill.Membership` (run
by hand) compiles the about 3.7M English or French sites with an email
that never got a `businesses` row: 127,616 missing against 305,614
present in the `be` range alone. Tests:
`test/ls/cluster/first_visits_before_revisits_test.exs`,
`test/ls/backfill/backlog_walk_test.exs`.

## 2026-11-09: Shopify stores found by DNS expired while refreshes took every slot

sg2 was destroyed on 11-08 at about 09:35 UTC. Non-Shopify output hardly
moved (rows -3%), but each node is one Shopify line at one request every
2 s, so Shopify stores fell 22% (2,780 to 2,180 an hour), rows with an
email 11%, and the Shopify backlog grew from 40.3K to 52.0K in 16 hours.
The queue gave every batch's Shopify slots to tier A refreshes first
(priority 0). Sighted stores, the ones a worker found behind Shopify by DNS
and handed back unfetched, sat at priority 1: 20,518 of them, 15,442
never fetched once since July, while 300 to 430 items an hour expired at
the TTL. A refresh that expires is due again the next day; a sighting
waits for its next certificate renewal. Sighted stores now dequeue first
(priority -1). Six nodes serve about 49K stores a day, first visits need
about 22K and steady-state refreshes about 4.7K, so no node is needed back.
Test: `test/ls/cluster/shopify_sightings_before_refreshes_test.exs`.

## 2026-11-07: the Shopify lane waited on a full budget line while two other lines sat idle

The 11-05 explanation of the Shopify ceiling was wrong twice (see
docs/crawl-capacity.md, 11-07 entries). Sampled on par1 at 03:47 UTC, one
read a second for two minutes: the node budget's depth line, which every
Shopify request books since 1b13634, was 13.5 s deep at the median and
never free, shared by the three batches' Shopify lanes and about four
depth-lane tasks. The discovery line was free in 47 of 120 reads and
Shopify's own 2 s line in all 120. A store of three requests waited
about 40 s for budget slots, a lane finished about eight a window, and
85,419 Shopify stores waited in the master's queue (45,506 of them all
of priority 0), expiring at 24 h.

What changed, and what did not:

- A Shopify-lane request books the shorter of the two budget lines
  (`NodeBudget.edge_line/0`). Each line still fires at its own rate, so
  the node's 155 a minute and Shopify's 2 s spacing are unchanged. The
  depth lane keeps its own line.
- The cap is pulled, not pushed: each worker asks for as many stores as
  its lane served last batch, a quarter more when it served everything,
  less when it was cut (`WorkerAgent.next_edge_ask/2`, 2..48). The master
  holds the ask to 1..48; a worker that does not ask gets
  `LS_EDGE_PER_BATCH` (back to 8 at 03:37 UTC, the 16 trial was a loss).
- Tier A Shopify stores are due after 28 days, other tier A after 14.
  Same-code visit pairs: Shopify tech changed 3.5% under 14 days and 6.9%
  at 14-30, SaaS 5% and 13.4%. Due Shopify stores: 208,824 to 131,581.
- Junk pages go into the 90-100 day ring and pages in another language
  into the 180-200 day ring on certificate renewals. On 11-06 they were
  17,264 fetches for 44 newly sellable businesses. No-language pages are
  never placed: they are the best yield of the day.
- The classifier can run on other nodes (`LS_ML_NODES`, `LS_ML_LOCAL`).
  30 texts from par1: 8.6 s on its own model, 2.0 s through h1, 3.1 s
  through the master. Trial on ny1 only.

Predictions, to check at +1 h and +6 h in git notes: Shopify rows from
about 17 a minute fleet-wide to 30-45; Shopify 429s under 1%; no node over
155 requests a minute; the depth line under 6 s at the median; rows per
dual from 24-27 to 28-34 a minute; ny1's worker RSS down 400-600 MB.

## 2026-11-06: fourth abuse report, a one-day-old "Sign in" site, 24 hours to answer

Vultr forwarded a report from skieselite.com dated 2026-10-29 06:29 UTC
and on 2026-11-06 01:26 UTC gave 24 hours to show progress before the
instance (sg2, 45.77.42.191) is powered down. The report names four
requests to /api/internal/session-meta at 22:08 UTC on 10-28 from a
browser-like user agent and a TLS fingerprint, and calls it a threat
actor seen at other providers. Our record: one discovery visit from sg2
at 22:06:04 UTC, robots.txt and the homepage, HTTP 200 in 107 ms, with
the declared ListSignalBot user agent (the only string LS.HTTP.Client
sends since d4fc311). The homepage was a "Sign in" page with the text
"Loading security check..." and one link, to that /api path; the page
reader records a link under /api but `secondary_plan/2` never fetches
one, the depth lane never took the domain (no row in
http_deep_fetch_log or http_deep_state, and that lane logs every attempt),
and the browser sidecar is camoufox, a Firefox build, not the WebKit
string in the report. The domain's certificate first appeared in the CT
logs on 10-28 itself, the same day it reported. Response: skieselite.com
is in `LS.HTTP.NeverContact` (test
`never_contact_skieselite_test.exs`), deployed to every node, and the
reply to Vultr states the two requests with their evidence. Same pattern
as the three before: identity, not volume, and nothing in the report
matches a request we made beyond the homepage visit.

## 2026-11-05: the master deploy never started the app; the watchdog did

The site was down from 03:29 to 03:47 UTC, 18 minutes, after a master
deploy run with the web watchdog's maintenance flag set. The flag was set
on the belief that the watchdog "raced" every deploy: each "web dead after
3 probes" restart of 11-02 to 11-04 came 5 to 7 minutes after a deploy.
Wrong reading. The deploy's remote block is `ssh ... bash <<DEPLOY`; bash
reads its script from stdin, and `mix ecto.migrate` (an Erlang VM)
swallowed the rest of it, so bash hit end-of-file after the migration and
exited 0 with the service still stopped. No master deploy since at least
11-02 ran its own start; the watchdog started the app three minutes later
every time, and the "Site auto-restarted" emails were that. With the
watchdog muted, nothing started it. Reproduced on the box with a
`bash -x <<EOF` of the same block. Fixed in devops 836c697: the mix calls
read /dev/null, the block traps EXIT to start the service, and the local
script reports the block's exit code. Never mute the watchdog around a
deploy.

## 2026-11-05: ClickHouse's log storm, third time, and the end of file logging

The master ran at load 3.2 on 4 cores with ClickHouse at 111% CPU and
journald at 49%. Cause: ClickHouse had not written its log files since
2026-10-28 18:33. The disk was at 97% that day (the OPTIMIZE FINAL on
`domains`; `NOT_ENOUGH_SPACE` 606 times, last at 20:41), one log write
failed, and Poco's file channel never recovers from that: every later
line became a "Cannot log message in OwnAsyncSplitChannel ... File access
error" stack trace on stderr, 170K lines an hour into journald, for seven
days. The journal's 2G cap then held eleven hours, which is why the
context of the morning's restarts was already gone. Same failure as
2026-08-22 and 2026-09-23, found the same way each time: by reading the
journal by hand.

Two changes. ClickHouse now logs to the console only
(`config.d/logging.xml`, `<console>1</console>`, `<log remove>`): the
console channel cannot get stuck and journald rotates and caps the
volume itself; read it with `journalctl -u clickhouse-server`. And a
root cron on the master (`/root/ch_log_check.sh`, devops repo, every 5
minutes) counts "Cannot log message" lines, clickhouse-server journal
lines and journald's live CPU, and leaves one line in
`/var/log/listsignal_ch_log_status` that `LS.Metrics.clickhouse_log_status/0`
reads and `LS.Alerts` turns into `clickhouse_log_storm` (critical),
`clickhouse_log_volume` and `clickhouse_log_check_stale` (warnings).
After the restart: 0 storm lines, ClickHouse at 11% CPU, journald at 0%,
load 0.47, journal 735M. Tests: `test/ls/alerts_clickhouse_log_test.exs`.

## 2026-11-05: the Shopify cap is an env var, raised from 8 to 16

One hour on 1b13634 (21:45 to 22:45 UTC, note on that commit): the lane
finished every store it took, and the per-batch cap of eight (3c5b03a)
was what held Shopify at 265 to 333 stores per 15 minutes fleet-wide,
half the 525 target (8 x 3 batches x ~1.5 batches per 15 min x 7 duals).
The right cap follows how fast the lane finishes, so it is now
`LS_EDGE_PER_BATCH` on the master (config `:edge_per_batch`,
`WorkQueue.edge_per_batch/0`), compiled default still eight, junk falls
back to eight. The master runs 16 (devops `.env.master`); the hour's
measurement goes in a git note on the commit. Tests:
`test/ls/cluster/work_queue_edge_cap_env_test.exs`.

## 2026-11-03: two crawl rules, and what the fleet was really doing

Owner: "FIRST we rate limit our calls per target, whether IP or
provider, on best practice and slightly under. SECOND we maximise that
limit; nodes never idle or wait." The rules are now at the top of
`docs/crawl-capacity.md` and in CLAUDE.md. What the measurement found
before the change:

- **The node was not idle, it was mis-accounted.** ny1's discovery line
  was booked 63 to 127 s ahead on every sample; its request counter read
  157 a minute over 95 h against a 120 ceiling, because redirect hops
  took no budget slot. The depth lane's reserve (30 of 120 on every dual)
  was idle on every sample of ny1, chi1, par1 and dal1: the depth lane
  fetched 107 pages a minute fleet-wide against 270 reserved on the nine
  duals. A quarter of each dual's ceiling was idle by construction.
- **92.4% of all 429s came from the Shopify edge**: 4,188 of 82,906
  Shopify fetches in the day (5.05%; sg2 15.9%, chi2 7.2%, ny1 4.4%) at
  one request a second per node to the edge, and Shopify fetches had
  doubled since the market gate (2.2K to 4.6K an hour) because the tier A
  backlog is 53% SaaS and Shopify. Cloudflare answered 429 on 0.15% of
  fetches, Amazon 0.29%. Nothing read Retry-After; the next request to a
  refusing edge left one spacing later. A 429 was written as the row's
  status, moving `http_last_checked_at` and shelving the store for a
  cadence.
- **Platform tolerances** (research, 2026-11-03): no CDN or host
  publishes a per-client-IP rate for page traffic; rules are per site
  and owner-set (Cloudflare one rule per 10 s on Free, AWS WAF minimum
  10 per 5 min, Akamai "never above 20 a second", Cloud Armor's default
  500 a minute). What refuses an unknown datacenter client is
  classification at the first request (Bot Fight Mode, AWS Bot Control,
  Imperva, Akamai Bot Manager, Vercel), which is the flat 403 band.
  Shopify tightened unsigned-bot limits on 2026-05-30 and crawler vendors
  run it at 500 ms between request starts with back-off. Cloudflare, AWS,
  Vercel and Shopify all honour Web Bot Auth (signed requests with a
  published key), which is the route out of the 403 band.
- **54% of 2xx pages carry an ETag or Last-Modified** and the client
  never sent them back (0 of 316K responses were 304), while the stored
  simhash matched on 2.8% of revisits, so the secondary-page skip never
  fired on a refresh.

Changes (one commit, trial on ny1 first):

- `LS.HTTP.IPRateLimiter`: the Shopify edge is held to two seconds per
  node; a 429, 430 or 503 pauses its key 5 s, doubling to 5 min within
  10 min, or Retry-After when longer (`penalize/2`); penalties counted
  in `stats/0`.
- `LS.HTTP.NodeBudget`: discovery borrows the depth reserve while the
  depth line has been idle for a minute, never past the ceiling, and
  drops back the moment the depth lane takes a slot; the wake minute can
  reach ceiling plus reserve. `count/1` and `counts/0` for hops and 304s.
- `LS.HTTP.Client`: a redirect hop takes a budget slot; `:validators`
  become If-None-Match and If-Modified-Since; a 304 returns with no body.
- `LS.Cluster.WorkerAgent`: a first 429 is requeued to the tail with
  `after_429: true` and no row (the politeness cache is not written for
  it); a secondary page is read only under an English or French
  homepage; validators ride with refresh items; stage stats carry
  `throttled` and `not_modified`.
- `LS.Pipeline.http`: a 304 is a row with status 304, no page, no model,
  no secondary, junk verdict ''. `LS.Clickhouse.Compact`: status,
  timing, wall and content type fold through `page_status_sql/1`, which
  skips 304; the junk line keeps its pinned shape (a 304 row carries ''
  and only never-junk rows are refreshed with validators).
- `LS.Recrawl.Scheduler` + `LS.Clickhouse.validators/1`: the validators
  of the last 200 ride with the refresh item; the due list keeps its
  three-tuple shape.
- The trial node runs `LS_FETCH_PER_MIN=140`, all requests counted, under
  the 157 it was really sending.

**30 minutes in (09:43 UTC):** ny1 answered 0 429s against 15.85% on ny2
(38.5% of ny2's Shopify fetches) and 1.94% on sg2, at the same Shopify
volume (306 fetches). Redirect hops were 27% of ny1's requests (1,008 of
3,728). Two faults: a 503 with Retry-After 249 paused a key and the next
task slept 249 s on it after taking a budget slot; and self-refusals rose
to 15% because a refused Shopify candidate was still written as a hollow
row. Fixed in the next commit: a pause is checked before the slot and a
wait over 10 s is a refusal; a refusal is requeued once like a 429. The
node's request rate read 109 a minute against 140 because the depth
lane was active on ny1 at the time (its line booked 2 to 10 s ahead), so
discovery ran at its 110 share; ceiling raised to 150 for the rest of
the trial.

**Two hours in (11:13 UTC, both releases):** ny1 wrote 24.9 rows a
minute against 30.6 to 33.2 on the eight old-code duals, with 0 429s
against 4.2% on ny2 (11.6% of its Shopify fetches) and 6.7% on sg2
(21.5% of Shopify), 2xx back at 80.2% (fleet 72.9 to 80.8), self-refusals
down from 15% to 5.7%. Its request counter read 127 a minute over the 86
minutes on the fixed release (141 in a 100 s window with both lines
booked ahead), hops 28% of requests, against 155 to 157 a minute on
ny2 and chi1 whose 120 ceiling counts no hop. The whole gap in rows is
the gap in requests: 127 counted against 157 uncounted. Where the rest
of the 150 ceiling went: the depth line on ny1 was booked 6 to 9 s ahead
on every sample (its 30 a minute fully used, so nothing to borrow), and
the discovery line drained to zero between batch phases about one
minute in ten. The remaining waste was our own refusals: the Shopify
candidates a batch starts at once all slept the edge's two seconds and
raced again, and each loser burned the node slot it already held.
Changed in the next commit: `IPRateLimiter.book/2` gives concurrent
callers consecutive places on a key's line (same spacing, no race), a
booking over 10 s out is a refusal that returns its node slot
(`NodeBudget.release/2`). The trial node then ran at a 155 ceiling, all
requests counted, under the 157 the old code really sent, with three
staggered batches (`LS_WORKER_BATCHES=3`) to close the inter-phase gaps.
The master's queue read 28,681 domains with 249 a minute coming in and
285 going out: the market gate has the fleet close to input-bound, which
is the case for removing nodes tomorrow.

**Two hours on the booking release (12:03 to 14:02 UTC, ceiling 155,
three batches):** ny1 wrote 33.0 rows a minute, the top of the fleet's
30.0 to 32.6, at 150 requests a minute counted (18,342 in 122 min, 28%
hops), 0 429s, self-refusals 1.5% (fleet 2.9 to 4.5%), 2xx 78% (fleet
66.4 to 82.9). The old code in the same window: sg2 12.4% 429 (41.5% of
its Shopify fetches), par1 4.6%, ny2 2.8%, dal1 2.8%. Memory on three
batches: BEAM 1.1 GB against 0.5 GB on two, 2.0 GB still available on the
4 GB node, flat across the two hours. Bookings refused as more than 10 s
out: 1,110 in two hours (9 a minute, 17 in the first half hour), each
slot reused at once; the Shopify edge's own line ran at about 7 of its
30 a minute because a batch starts its Shopify candidates together. The
10 s cap is pinned by `client_politeness_headers_test`; raising it to
20 s is the next knob and the owner's call. Verdict: the counted ceiling
of 155 with three batches gives the same rows as the old code's
uncounted 157 with none of its 429s. Rollout to master and the other
eight duals waits on the owner's master deploy.

**Rollout (owner's go, 14:20 UTC):** the booking horizon went to 30 s
for discovery (8bfd7a7; the depth lane keeps 10 s, four pages in a 120 s
task), the dual profile in devops became ceiling 155 with three batches,
the master was deployed at 14:23 UTC (magic link, market list,
validators for conditional GET, 0.1.0-202611032216), then the nine duals
one at a time in the order sg2, ny2, par1, dal1, chi2, par2, dal2, chi1,
ny1, each followed by `apply_profile.sh`, then h1; the last node came
back at 15:43 UTC. Verified by rpc right after: ten nodes connected, the
nine duals at ceiling 155 with three batches and the 30 s horizon, h1 on
its home profile at 120, BEAM process RSS 450 MB to 1.15 GB per dual.
Readings at one hour and six hours after the last node (git notes on
8bfd7a7): 429s went from 192-591 rows an hour to 10-22, sg2 from 12.4%
to 0.19%; fleet 2xx rows 225-232/min against 195-221 before; new sites
first fetched 4,700-5,600 an hour against 3,400-3,700; RSS 640-921 MB
per dual on three batches. The queue drained from 32K to 9.8K and sits
at priority depth 0, so the fleet is input-bound, which supports
removing ny2 and chi2.

**Fixed 2026-11-04 (the two changes below, shipped together):** the
worker's HTTP stage runs shared-edge targets (Shopify, Wix, Squarespace)
in a lane four wide per batch, both for homepages and for secondary
pages (`WorkerAgent.fetch_split/6`), so the edge line is fed in turn
until the stage deadline and nothing is refused for being booked too
far out; what does not fit is cut and returns to the queue with no row.
The recrawl scheduler's tier A allowance goes out in six slices of 750
inside the tick instead of one block (`Scheduler.slice_plan/0`), each
consumed before the next lands. Also on 2026-11-04: ny2 and chi2 left
the fleet (ff9e4d3, devops e47da10), seven duals remain.

**One hour after the lane went to the duals (2026-11-04, 01:40 UTC):**
the lane was four wide per batch and a dual runs three batches, so
twelve tasks kept the Shopify line 23 to 24 s deep on ny1 and sg2
between waves. The lane itself was never refused (30 s horizon), but
two other callers were: a redirect hop asked the limiter for a slot
within 5 s and gave up otherwise (`pace/1`, written 2026-10-26 for a
limiter that only spaced), and the depth lane's catalog fetch has a
10 s horizon. The row log had the first one all along: Shopify rows
ending as a bare 301 (apex-to-www hop not followed, no content) were
3 to 6% before the booking limiter went out at 15:43 and 17 to 25%
after, about 1,000 stores an hour for ten hours. Fixed: the edge width
is four per node, shared by the batches (`WorkerAgent.edge_width/1`,
one per batch on a dual, 8 s deep at most), and a hop books its place
on the line like any first contact, within its lane's horizon, same
host or not (`Client.hop_booking/2`). Each 429, 430 or 503 is now a
log line (`[http] slow-down`), because the row log never shows them:
a first 429 is requeued with no row, a hop's or a catalog page's
status is not recorded, yet sg2's Shopify edge reached penalty level 7
(a 5-minute pause) from seven unseen refusals in ten minutes and the
whole 01:30 wave on that node was refused. Also seen the same night:
Shopify answers a curl from a residential laptop with 429 and
Retry-After 60 on the first request to any store, so some of the
edge's 429s are fingerprint checks, not volume; and since 00:00 UTC
some stores serve a "Verify your browser" 403 (259 and 307 rows in the
first two hours, 8 to 30 an hour before). Both are facts to watch, not
settings to change.

**Four hours of the lane on the seven duals (2026-11-04, 05:45 UTC): the
lane is now off by default (`LS_EDGE_LANE=on` turns it on per node).**
What it fixed held: bare Shopify 301 rows 0% from 03:00 on, 0 to 2 own
refusals a node in the 03:00 and 03:30 waves. What it cost: a batch's
HTTP stage ran to its deadline whenever it held more Shopify stores
than the line serves, so all three batches sat in their HTTP stage at
once, each got a third of the node's slots, and the stage cut a third
to two thirds of its candidates after spending slots on them (1 to 68
cut an hour per node before the lane, 436 at four per batch, about
1,000 at one per batch). sg2 fell from 34 rows a minute to 24, the
fleet's 2xx rows from about 180 a minute (seven duals) to 56 to 130,
and the master queue grew 40K to 74K in three hours. Then from 04:00
the slow-down log showed what the row log never could: Shopify 429s
arrive in clusters of five to eight in five minutes on one node
(robots.txt, homepages, products.json, different stores and edge
addresses), the pause doubles 5 s to 5 min, and the lane then records
every store it reaches during the pause as our own refusal: 464 such
rows in the 04:00 hour, 1,539 in the 05:00 hour, more than the wave
shelving the lane was built to stop. Underneath both: the tier A tick
asks for more Shopify stores than seven nodes serve at the edge's 2 s
per request (about 3,400 stores an hour at four requests each:
robots.txt, homepage, hop, contact page), so something sheds. Refusing
at the horizon sheds at once and keeps every batch at its share; the
lane sheds late and takes plain candidates with it. Which shedding the
product wants, or whether Shopify stores should cost fewer requests,
is the owner's call; the numbers are in 067f5e4's note and here.

**The owner's call (2026-11-04, 07:00 UTC): the lane is on, fleet-wide.**
Rule 2 (never idle inside politeness) wins over rows a minute. The switch
is set in the devops profile (`LS_EDGE_LANE=on` in the dual and home
profiles, devops 7c9bf3e), applied to all eight workers at 07:0x UTC, so
the choice reads from fleet.conf and the app default stays off. The
master went to the sliced tier A tick at 07:37 UTC (first sliced tick
08:07). What to expect and watch: the line full between waves, zero
wave bursts of own refusals, rows a node near 24 rather than 34 until
Shopify stores cost fewer requests or more IPs join, the queue growing
until the B/C tiers are held back by the headroom rule. The post-switch
numbers go in the note on aa6794d.

**The sliced tick enqueued nothing (2026-11-04, 07:42 to 09:00 UTC).**
First sliced tick after the master deploy: 0, 6, 1, 0 names a slice
against 3,600 to 4,500 a tick before, so the fleet refreshed no tier A
business for ninety minutes and rows a node rose to 42 to 46 a minute on
plain discovery alone. The due list is oldest first and the names the
stable and dormant rings hold (refused even when forced) sit at its head,
about 17,000 that morning; the old tick's four blocks of 5,625 found
fresh names in the fourth, a slice's four blocks of 937 never left the
prefix, and every held name counted against the allowance ("750 taken,
refused %{recently_crawled: 750}"). Fix: a pass skips what the rings hold
before it takes (`WorkQueue.ring_held?/1`, the same test the queue
applies), a slice reads blocks of `a_block/0`, and a lane's reach is
50,000 rows whatever its block size. One due query costs 1.7 s at any
offset or block size (measured), so a slice is four to five queries.

**The edge lane draws on the depth lane's budget line (2026-11-04, 20:30
UTC).** With the lane keeping what it finished, ny1 still cut 7 to 11 of
every batch, one store a batch, 30 to 80 Shopify rows a quarter hour on
the fleet, the Shopify line idle. Read by rpc on ny1: the discovery line
of the node budget was booked 92 s ahead (300 fetch tasks, three batches
of 100, at 125 a minute), the depth lane's line 0. The lane's one task
waited its turn there for each of a store's four to six requests, so a
store took longer than the stage. The lane's fetches now tag themselves
with the depth lane (`WorkerAgent.edge_budget_lane/0`) and draw on its
reserved 30 a minute, which is the Shopify line's own rate and sat idle
on every dual sample since 2026-11-03. The ceiling is unchanged: the
reserve was always counted, discovery borrowed it only while idle and
drops back to 125 while stores are being served. Expected: about five
stores a minute a node, the plain side about 20% slower while the lane
is busy. Pinned by `test/ls/cluster/worker_edge_lane_budget_line_test.exs`.

**The edge lane keeps the stores it finished (2026-11-04, 19:30 UTC).**
One hour after the cap the duals were at 25 to 28 rows a minute (from 17
to 22), but the fleet wrote 11 to 59 Shopify rows a quarter hour against
250 to 360 before, every batch ran to its 420 s deadline and cut 6 to 26
candidates, and the Shopify line on ny1 sat booked 0.6 s ahead: idle. A
store in the lane waits its turn on the node budget behind the plain
fetches (one wide, a store is four to six requests), and when the store
in hand outran the deadline the whole lane task was shut down and every
store it had already fetched was dropped with it and counted as cut.
The earlier run batches show it: 69 of 82 cut, 13 kept, all 13 plain.
`WorkerAgent.fetch_split/6` now hands each finished store to the batch as
it completes and the deadline cuts only what is not done. Pinned by
`test/ls/cluster/worker_edge_lane_keeps_finished_test.exs`, which failed
on the old code. What stays open: a one-wide lane queued behind the
plain fetches serves two or three stores a batch, well under the line's
five a minute a node, so the line idles inside rule 1. Next lever, with
numbers after this deploy: the lane's place on the node budget.

**A batch holds at most eight shared-edge stores (2026-11-04, 16:20 to
17:30 UTC).** One hour after the Shopify share went live the duals still
did 17 to 22 rows a minute. The share was right and the order was not:
the queue hands names out in the runs they arrive in, the slice enqueues
its 120 stores back to back, and a cut batch returns its stores to the
tail together. The priority queue held 9,522 Shopify stores among
18,646 names in runs of up to 413 (measured by dumping it). A batch
that landed on a run fetched 13 of 82 stores in its whole 420 s stage
(ny1, 17:14 and 17:21 UTC) and returned 69 as the next run; the other
batches ran clean, 45 to 67 rows in two to seven minutes. The master's
queue now caps a batch at `WorkQueue.edge_per_batch/0` names tagged
`edge: true` and walks over the rest, which stay in place in order for
the batches after it. The scheduler tags its Shopify list, the worker
tags a store it cuts or that answered 429 (`WorkerAgent.edge_tag/2`),
and the stores already in the queue were tagged once by hand after the
deploy. Eight stores at six requests are about five minutes at a batch's
share of the node's 30 requests a minute, inside the stage; three
batches of eight keep the line at about 29. Meaning change: a batch is
never mostly stores, so when only stores wait a batch is eight names.

**Tier A Shopify stores are admitted at the edge's capacity (2026-11-04,
09:20 to 10:30 UTC).** With the slices enqueuing 750 names every five
minutes and the lane on, the batches choked: 42% of the due tier A list
is Shopify (250,923 of 594,488), tier A items are dequeued first, and a
node's stores all go through one 2 s edge line (30 requests a minute, a
store costs four to eight). The deadline cut 21 to 60 of 74 to 86
candidates a batch, the cut stores went back to the head of the queue
and refilled the next batch, plain names waited behind them: sg2 14 to
61 rows a batch, the fleet 2,000 rows a quarter hour against 3,100
before the tier A items arrived, the priority queue 2,614 deep and
growing. The scheduler now reads tier A as two lists (`is_shopify` in
the due query, `LS.Clickhouse.stale_domains/4`): plain names up to the
allowance less a Shopify share, Shopify stores up to the share (120 a
slice: 24 stores a minute on the fleet, 3.4 a node, 14 to 27 of the 30
edge requests a minute). Stores past the share stay due, oldest first.
What this means: tier A Shopify stores refresh at the fleet's edge
capacity, which is slower than 14 days while the backlog stands; the
honest cadence shows up in the due list's age over the coming days.
Raise the share when the priority queue sits at zero between slices;
lower it when batches cut stores again. More source addresses raise it
for real.

**Found in the readings (2026-11-03 evening):** the recrawl scheduler's tier A
tick (4,467 at priority 0 every 30 minutes) is Shopify-heavy, and a
batch that starts with more Shopify stores than the 2 s edge line can
book inside the 30 s horizon (16) refuses the rest. The first refusal
writes no row and goes back to the tail of priority 0, but it comes
back inside the same wave, is refused again and is then recorded as
rate_limited, which shelves the store for its cadence: 350-835 stores
per wave, about 45% of the tick's Shopify stores, and almost none is
fetched again (3 of thousands by 21:38). The old code lost 300-540 per
wave as 429 and rate_limited rows, so the 429s are gone but the shelved
stores roughly doubled, and between waves the Shopify line sits idle on
every node. Proposed: run edge-shared targets in a small sub-stream of
their own per batch (about 4 concurrent) so bookings stay inside the
horizon and the line is fed for the whole stage, and drip the tier A
tick over its 30 minutes.

Not changed, by measurement: the DNS pre-filter the owner asked for
already runs on the worker (`LS.HTTP.DomainFilter.verdict/5`: no fetch
without MX plus SPF or a known mail provider, except Tranco-ranked names
and the commerce edges); the 11% of new fetches without MX are those
deliberate bypasses, mostly stores on the Shopify, Wix and Squarespace
edges.

---

## 2026-11-03: the market list, twice

Owner, first pass: real businesses in any English- or French-speaking
market can buy ListSignal, keep all of them. Second pass, an hour later:
only markets with buying power that also buy from the competitors; a poor
country where English or French is spoken is not a market. The list
(`LS.Crawl.Markets`) gained India (.in 75% English, 1,466 sellable rows
from 5.6K fetches in the week before the gate, a better rate than .com;
7 to 8% of BuiltWith's customers), the Gulf (.ae 89% English, .qa) and
the rich small English territories (Malta, Channel Islands, Isle of Man,
Gibraltar), plus Réunion and net.nz. Pakistan, the Philippines, Malaysia,
Nigeria, Kenya, Ghana, Sri Lanka, the Caribbean and francophone Africa
were added in c1792bb and taken out again in the next commit. The large
non-market suffixes stay out on yield: .nl, .de, .it, .se, .dk, .es, .no,
.fi are 10 to 17% English and under 3% sellable per fetch, 240K fetches
a week for 3K sellable rows. Pinned in
`test/ls/crawl/markets_wider_test.exs`, which the second pass rewrote
under the owner's unlock. Sightings on the added suffixes between 11-02
07:02 and the deploy were recorded, not queued; they come back on the
next certificate.

---

## 2026-11-03: a confirmation link that expired before it was read

A signup registered at 06:29 UTC, opened the "Confirm your ListSignal
account" mail on a phone 22 minutes later, and got "Magic link is invalid
or it has expired" on an empty login form. The token lifetime was the
phx.gen.auth default of 15 minutes; the account stayed unconfirmed and the
person emailed a screenshot asking what was wrong. Nothing was broken in
the mail or the route: the token row was there, never used, just older
than the window.

- Magic links now live 24 hours (`LS.Accounts.UserToken`). A link is single
  use and whoever reads the mailbox can request a fresh one at any time, so
  the short window protected little and cost real signups.
- An expired or used link now lands on the login form with the address it
  was sent to already filled in and a sentence saying to send a fresh one.
- `test/ls/accounts/magic_link_lifetime_test.exs` pins the 22-minute case,
  the 11-hour case, the day-plus refusal, single use, and the prefill.

---

## 2026-11-02, evening: markets gate, public suffixes, and a restart that keeps its memory

Owner's decisions: crawl only what English- or French-speaking customers
buy, and stop losing state on every deploy. Measured on the 7 days to
11-02 (2.68 M fetches): 56.4% English pages on market suffixes, 5.8%
French, 11.5% other languages on .com and friends, 11.1% on country
suffixes outside the markets, 12.4% no page at all; the other-language
fetches had produced 36% of all sellable rows (email plus a classified
model), which the owner does not sell.

- **`LS.Crawl.Markets`.** The poller queues a new domain only on a market
  suffix (com, net, org, io, co, ai, app, dev, uk, us, ca, au, nz, ie, sg,
  hk, za, fr, be, ch, lu, eu and a few generic ones); other sightings are
  recorded, never fetched. The refresh schedule
  (`stale_domains_sql`) reads only pages last seen in English or French,
  so a business with no page or another language is not revisited every
  14 to 180 days. Expected saving: 22.5% of fetches from the language
  rule plus most of the 12.4% hollow refreshes, about two to three
  nodes' worth; to be measured over the week. Meaning change: businesses
  already in the table in other languages age out of refresh.
- **`LS.CTL.PublicSuffix`.** The parser used 54 hand-kept suffixes, so
  `shop.example.com.pl` was the name `com.pl`; businesses held 0 domains
  under com.pl, com.vn or com.hk, and `platforms` had learned 985 public
  suffixes (purged at boot, refused in `observe/2`, backed up on the
  master as `/root/platforms_public_suffixes_20261102.tsv`). The ICANN
  section of publicsuffix.org (6,948 rules) is vendored in punycode.
- **State across restarts.** `deploy_listsignal.sh` killed the app with
  `kill -9`, so no shutdown save had ever run: the cache snapshot, the
  dedup rings (saved every 6 h) and the queue all died with the VM. The
  deploy now runs the preflight first, then `systemctl stop` with a 90 s
  limit. `LS.Cache` writes the CT dedup table whole (`ctl_cache.ets`,
  `tab2file`, every 30 min and on stop; the snapshot kept a 1 M sample of
  5 M) and `LS.Cluster.WorkQueue` writes its items (`work_queue.ets`,
  every 15 min and on stop, re-keyed in order on restore). The daily
  bloom backfill reads 8 days instead of 3.

Not done: worker-side `LS.HTTP.DomainFilter` still lists .de, .jp and
.com.br (an existing test pins `bakery.de`); it only sees what the master
queued, so the market gate decides. Non-market domains already queued or
in flight finish normally.

## 2026-11-02: the alert emails were the weekly backup and a cached query; the email scorer had read "no MX" for every address since 10-27

**Alert emails.** 50 alert emails went out from 10-27 to 11-02:
- 18 were disk alerts;
- 17 were "Query speed: landing tech count";
- 6 were backups.
After the 10-30 cleanup the disk and backup emails all came from the
Sunday tier, which dumped enrich_log (~50 G) into a local dir and then
tarred it to h1. On 11-01 the master went from 68% to past 88% (03:38
"Disk almost full"). The dump now takes two hours, longer than the
55-minute sweep of stray working dirs at the top of `backup.sh`, so the
05:00 hourly run deleted the dir mid-stream. tar said "file changed as
we read it", and "ClickHouse backup failed last night" went out. The
same happened on 10-28, so the newest weekly archive was the 10-25 one.
The tier now streams each table from ClickHouse through zstd to h1
(devops 7726760) and writes nothing on the master. The guards from
10-04 stay:
- `.part` upload;
- `zstd -t` on h1;
- at least half the previous archive;
- the old archive is removed only after that.
h1's free-space floor went from 40 G to 110 G so the weekly archive
always fits. The tech-count probe timed a query the landing page serves
from a 30-minute background cache, so no visitor ever waited on it. It
was dropped (98c0d42).

**Email scorer.** `LS.Email.Verifier.mail_facts/1` selected
`is_disposable_email`, a column `businesses` does not have. Every facts
query failed, and the failure became an empty map, which reads as "no
MX". Every re-sighted address was written `undeliverable` over its
verdict: 202,846 on domains with MX by 10-31 (151,840 businesses,
52,809 named), and 720,891 undeliverable in all by 11-02. The fix
(1fa6d46) reads only real columns, and an unreadable query now writes
nothing. The rescore then took undeliverable from 720,891 to 207,613,
strong from 6.48 M to 6.79 M and good from 3.56 M to 3.79 M. The test
that could have caught it expected the same answer the bug gave.

**Found while measuring, not fixed.**
- **The crawl queue does not survive a master restart.** The 11-02
  deploy started it at 60 items against 153.5 K at 01:40. New domains
  are marked in the 7-to-8-day bloom when they are queued, not when
  they are crawled, so the dropped ones are not re-queued until that
  window has passed and a certificate is seen again.
- **Business types flip.** On re-crawled sites the label matches the
  previous visit only 59.7% of the time (title 90.5%, emails 74.3%).
- **`http_body_simhash` cannot detect change.** It matches the previous
  visit on 2.8% of re-crawls.

**Later the same day.**
- **The weekly archive held.** 01:38:52 to 04:12:23 UTC, 44 G streamed
  to h1, zstd verified, master disk 69% from start to end, no alert
  (note on devops 7726760).
- **The laptop pull never ran awake.** Its single 07:30 slot fired in a
  two-second background wake of the closed laptop on 11-01 and 11-02,
  so ssh died and `backup_pull_laptop` fired with no copy since 10-31.
  It now retries every 30 minutes, starts only in a full wake, holds off
  idle sleep and resumes partial downloads (devops b668c5e). First run:
  24.46 G in 61 min, marker 05:22:38Z.
- **A master restart forgets most of the certificate dedup cache.** The
  "Ingestion rate: new businesses" email at 03:08 came from the 01:48
  restart. First fetches fell from 4,413 an hour to 528, then 1,533 and
  2,181, while total fetches stayed at about 2,800 per 10 minutes.
  `LS.Cache` keeps up to 5 M certificate domains for 14 days, but
  `LS.CacheSnapshot` saves at most 1 M of them (`@ctl_max_rows`, a
  memory bound since 09-06). After four days of uptime the restart
  dropped about 4 M. Their certificate renewals came back as new and
  filled the discovery lane: 281 of 300 sampled items had been fetched
  before (median last fetch 09-06), and 1 was a business. The 10-28
  restart did the same for 2 hours; the master had been up only 11 hours
  then. New domains are delayed, not dropped: the queue started to
  shrink at 05:30 (435 a minute out, 225 in).
- **Whole country domains are invisible.** `LS.CTL.DomainParser` knows 54
  two-part suffixes (`signatures/cctlds.txt`, unchanged since 03-19), so
  `shop.example.com.pl` parses as `com.pl`. Every domain under com.pl,
  com.vn or com.hk collapses into one name, and businesses holds 0 of
  each (com.au 493,177, co.jp 96,076, com.sg 16,177). The collapsed
  names then crossed the certificate-rate rule: `platforms` holds 985
  public suffixes (com.pl and com.vn since 07-30, org.ph, net.ph, co.it,
  on.ca, gmina.pl...), so the poller drops their subdomains too. Not
  fixed yet: it needs the public suffix list in the parser, a purge of
  `platforms`, and a master restart.

---

## 2026-10-30: the domains table was 28% old versions; the two backup pulls had no alert

**`domains` collapse.** 301.8 M rows for 218.1 M distinct domains, 58.65 GiB
in 18 parts, two of them 33.3 G and 19.6 G. The table is a ReplacingMergeTree
that had not been fully merged since 2026-09-09, so every FINAL read (the
tech index rebuild every six hours, the store pages) carried 83 M dead
rows. `OPTIMIZE TABLE domains FINAL` refused to start with 87 G free:
ClickHouse assigns a merge only when twice the input is free and
unreserved (117.30 GiB required). Freed without touching product data:
the second local product tar (22 G, three other machines hold it), the
journal (3.9 G to 256 M after `--rotate`), `system.query_log` and its two
siblings (3 G), and the June partition of `enrich_log` (32.2 M rows,
6.24 G, 120 to 150 days old, the partition the 200-day TTL would have
dropped in December anyway). 122 G free, merge assigned at 01:38:45 UTC.
The merge ran 1,551 s (01:38 to 02:04 UTC, load 5 to 7 on 4 cores, under
65 MiB of merge memory) and left 8 parts, 40.16 GiB, 218,642,859 rows: the
83.2 M version rows and 18.5 GiB are gone once the old parts age out of
the 480 s grace. The product tar was rebuilt right after (`backup.sh
product`), so the local copy that was removed for the merge exists again.

**Backups, proof of the pulls.** All three legs were running on 2026-10-30
(opsbloc 00:38 UTC tar; h1 pull 20:30 UTC in 70 min; laptop pull 07:30
local in 65 min, checksums verified), but the master could only see the
push to opsbloc. Each puller now writes `.pull_ok_<name>` into
`/home/ls/backups` after its copy verified, `LS.Metrics.backup_status/1`
reads the markers as ages (`pull_ages_h`), and `LS.Alerts` raises
`backup_pull_h1` (critical past 36 h) and `backup_pull_laptop` (warning
past 48 h, a closed laptop catches up at the next wake). Pinned in
`test/ls/alerts_backup_pull_test.exs`. Local product retention is one tar
(devops 63d3b30). A restore drill of the laptop's copy into a fresh
database took 179 s for businesses (27.2 M rows) and under 30 s for the
seven other tables tried; product queries ran on the result.

**Email scoring, fixed the same day (owner: "I need all those emails under
our radar").** `email_checks` rated `youremail@mail.com` and
`esempio2@email.com` as `good`, `your@email.com` as `strong`, 32-character
Sentry keys on the business's own `sentry.<host>` as a person's mailbox and
`noreply@` as a role mailbox: about 250 K free-mail rows alone. The SQL
backfill of 10-27 knew the free-mail list and nothing else, and the live
path let generic locals through on free hosts. `LS.HTTP.EmailClass` now has
three more kinds (`:unattended`, `:tracking`, `:disposable`), placeholder
words in six languages with digit suffixes, and `rejected_reason_sql/2`,
the SQL twin of the rejecting branches, used by the compaction fold (what
reaches `http_emails`) and by `Score.backfill_sql/3`, which writes a
`rejected` or `undeliverable` row with the one reason so it replaces the
old verdict. Pinned against the harness in
`test/ls/email/placeholder_rejection_test.exs`. Re-run on prod the same
day: 1,848,727 rows now `rejected` (tracking 1.20 M, placeholder 643 K,
unattended 1.6 K), and a one-off `ALTER UPDATE` stripped them from
`businesses.http_emails` in 5 minutes (923,590 rows touched; 315 K
businesses had nothing else and now show no address). A second sweep
the same afternoon applied the whole publish rule
(`EmailClass.publishable_sql/2`) to rows compiled before the 10-26 rule,
which still carried site builders' support addresses (support@webador.com
on 38,808 businesses, filler@godaddy.com on 26,592) and template hosts
(contact@mysite.com on 23,345): businesses with an address went from
10.85 M to 8.97 M, and of the addresses rated strong or good only 41 were
missing afterwards, 40 of them placeholders with a stale verdict.

**What the score cannot do, measured on real sends (same day).** The
campaign session's 27 hard bounces and 1,753 deliveries scored the same
(mean 78.8 against 78.5): the score never contacts the mail server, so it
describes how well an address is published and how well the domain's mail
is set up, not whether the mailbox exists. `strong` delivered 96.3% over
462 sends, inside the 93 to 97% the moduledoc claims. The bounces exposed
two classifier defects, fixed in 1c91820: function words scored as people
(comercial@ 30 K rows, post@ 23 K, atendimento@ 17 K, ~150 K in all, now
roles) and role words cut on extraction rated deliverable (nfo@ 3,374,
contat@, ontact@, ~4.9 K, now rejected as `:artifact`). Known gap: the SQL
disposable list is 60 hosts; the crawler's domain blocklist knows 9,963,
and the live path only sees it when the business's own domain is one.

---

## 2026-10-28: the "similar businesses" block scanned the product table per page; the offsite copy had no alert

Second pass on the master's ClickHouse time, after the dashboard fix below
was committed but before it was deployed. The query log from 00:00 to
06:00 UTC, every statement over 2 s, by total time:

| statement | runs | avg | max | total |
|---|---|---|---|---|
| depth queue refill (two full selections per refill) | 122 | 28.6 s | 83.6 s | 3,490 s |
| hourly `OPTIMIZE businesses FINAL` (fixed below, not yet live) | 5 | 187 s | 219 s | 937 s |
| `similar_stores` per business model, a cache miss each | 176 | 3.0 to 5.8 s | 15.2 s | 710 s |
| compactor `changes_log` insert | 58 | 3.8 s | 10.4 s | 222 s |
| old `recent_stores` over `domains_fast` (fixed below, not yet live) | 11 | 12.3 s | 26.8 s | 135 s |
| old landing tech count over `domains` (fixed below, not yet live) | 11 | 7.2 s | 8.8 s | 79 s |

The similar block is the one not covered by the earlier commit. Its cache
key is model x country x revenue tier x rank band, and the visitors are
crawlers walking /website/* and /shopify/* (1,700 of 2,700 sessions in 30
days, Umami), each on a different company, so the 24 h cache misses as a
rule and each miss is a full scan of `businesses`. Migration 031 adds
`similar_pool`, at most 80 ranked and 40 recent candidates per group
sorted by the group key; `LS.SimilarPool` rebuilds it daily at 11:50 UTC
into a shadow table and swaps it in; the page reads one key range (5 ms on
the harness) and keeps the scan as a fallback while the pool is empty.

Backups, found the same morning: no product tar had reached the offsite
box between 2026-10-16 and 2026-10-28 (every 6-hourly ship failed on a
full disk there) and nothing alerted, because the local archive's age
stayed fresh and the only run verdict read is the weekly ClickHouse
tier's. `LS.Ops.BackupLog.last_product_offsite_ok_at/1` now reads the
ship's own success line and `backup_offsite_product` pages when it is
older than 14 h (two missed ships). The 54 G weekly archive that filled
the offsite box moved to h1 the same day.

Umami, 90 days, for the SEO question: search and AI referrals are under
80 sessions in total (Bing 20, Google 16, ChatGPT 10, Yep 15); ChatGPT
sends people to / and /developers. The pages that hold a visitor are the
lists: /latest-shopify-stores (23% bounce, 4 min) and
/latest-saas-businesses (0% bounce, 4 min), against 86 to 91% bounce and
zero seconds on /website, /shopify, /top, /trends and /tech, which are
crawler traffic. Sessions fell from 150 to 350 a day to about 25 after the
10-22 fleet cut: the site's traffic was site owners who saw the bot.

## 2026-10-28: the dashboard took 11 s; the box was rewriting the product table

The owner's explorer page took over 11 s at 02:26 UTC. The query log put it
inside the hourly `OPTIMIZE TABLE businesses FINAL` pass (02:25:12 to
02:28:22): 27 passes a day, 179.9 s each on average, a full rewrite of
11.7 GB on the 4-core master, while the same explorer query ran in 3.6 s on
a quiet box. The hour the owner opens the dashboard (00:00 to 03:00 UTC) is
also the busiest for web requests (17K an hour, almost all bots on
/website/*), the product backup dumps every table at 00:30 UTC, and the
depth queue ran two full-table selections (35 s and 20 s) every 5 minutes.

Changes, each measured on the master:

- `LS.Cluster.Optimizer` runs once a day at 11:30 UTC (the daily minimum,
  about 5K requests an hour). Duplicates grow about 0.07% an hour between
  passes (0.006% right after one); the explorer dedupes its page and counts
  are approximate by contract.
- The explorer page is two round trips: rank on narrow columns, then read
  the wide row by primary key with FINAL. One statement made ClickHouse
  evaluate the ranking twice: 3.6 s against 1.5 s plus 0.4 s. The default
  first page is cached five minutes; every session opens on it.
- Landing counts and the recent Shopify teaser read `businesses`, not
  `domains`/`domains_fast`: 9.0 s, 2.4 s and 9.5 s became 1.3 s, 0.9 s and
  0.66 s, 60 runs a day each.
- `similar_stores` (the neighbours on every /website page) is cached a day,
  not six hours: a miss is a 3 s full scan and it missed 600 times in 30 h.
- The depth queue refills every 20 minutes, not 5 (h1 drains 385 items per
  5 minutes against a depth of 5,000). The starved-lane alert keeps its
  six-refill streak (pinned by its test), which is now two hours instead of
  30 minutes; lowering it to two refills is the owner's call.
- `LS.DataCheck` has two new speed probes: the explorer ranking and the
  landing tech count, so a regression shows on the admin page.

The second commit adds a one-byte `has_email` MATERIALIZED flag on
`businesses` (migration 030, declared in `LS.Schema.Columns`); the ranking
spent 0.9 s of its 1.5 s decompressing the 243 MB `http_emails` array for
a yes/no. The migration must be applied on the master before that release
starts: `SELECT *` never includes MATERIALIZED columns, which is why the
export wrapper names the flag explicitly.

Also found in the same audit, not changed here: 176K /website requests in
30 h, average 1.2 s, 2,944 over 8 s, almost all bots; Umami counts 2,700
human sessions in 30 days, and search engines sent under 25 of them.

## 2026-10-27: one filter grammar, rows as the unit, free counts, and /data

Three grammars had grown: `LS.Explorer` (atom keys, the dashboard),
`LS.ApiData.conditions/1` (string keys, the API and the MCP) and the
export controller's own allow-list. `tech` meant hasAll on one and has()
on the other, the dashboard had no `has_named_email`, the API had no
`tech_not`, and the API excluded junk and title-less rows while the
dashboard did not, so one filter set counted differently on two
surfaces. `LS.Query` is now the vocabulary and the parser (41 names,
aliases kept, typed values, unknown names reported); the SQL lives once
in `LS.Explorer.clauses/1` and the API delegates to it except for the
few clauses whose exact text it had promised. The OpenAPI parameters,
the MCP input schemas, the /developers table and /data are generated
from the grammar. Every list, count and export runs in the base scope
`http_title != '' AND estimated_junk = ''` (3.66M and 373K of 26.9M rows
when it shipped); `include_junk=true` lifts the junk part. A dashboard
URL that names filters opens as that search, and the CSV link carries
the grammar's names, so the dashboard, the file, the API and the MCP
are one query string.

Plans: `LS.Plans` is the one table (Free 1,000 rows, Starter $49 2,500,
Pro $149 15,000, Scale $399 75,000, Done for you $999 = Scale plus a
person). The unit is rows a month on any surface: `api_usage.rows`
(migration 20261027100000) next to `calls`, a call charged for the rows
it returns, counts and stats free and never refused
(`ApiAuth.free_call?/1`), the CSV counter and the API counter summed in
`Accounts.rows_remaining/1`. Found on the way: `users.exports_reset_at`
had existed since the first migration and nothing read it, so the CSV
counter never reset; it now belongs to its month. Also found: a plan
without addresses could read them through "email added" change rows on
`/changes`, the Signals CSV and the MCP tool; `gate_changes/2` blanks
them. Free exports CSV now (addresses blanked), which is what a free API
key already got.

Stripe (live, 2026-10-27): Starter $49/$490, Pro $149 (kept)/$1,490,
Scale $399/$3,990, Done for you $999/mo, promotion code FOUNDING25 (25%
off for 3 months, quoted after a sample, never in the cold email). The
$39/$348 Starter, the $1,428 Pro yearly and the $499 one-off list are
archived, its payment link deactivated. Ids in `devops/listsignal/stripe.md`
and `.env.master`. There are no test-mode keys in the account, so there is
no test catalog to clean.

/data: every customer-facing column with a value on two fictional
businesses (`LS.Schema.Examples`, held to the dictionary by
`test/ls/schema_examples_test.exs`), the grammar, the signals, and three
questions in English with their dashboard, REST and MCP forms. The home
page shows the first question as a Claude conversation; the features
page shows both records. The MCP server gained `listsignal_count` (six
tools) and the REST API `/count` and `/query`.

## 2026-10-26: API keys can be shown again; the hash still does the authenticating

Keys were hash-only, the GitHub model, and the owner could not read his
own key back from Settings after creation. For a product whose keys get
pasted into claude.ai, Smithery and a CRM by one or two people, that was a
support ticket dressed as a security property. `api_keys.encrypted_key`
(migration 20261026120000) now holds an AES-256-GCM copy, keyed from
`secret_key_base` with a fixed salt the way `Phoenix.Token` is, so no new
secret exists to provision. Auth never reads it; only the owner's Settings
page does, behind sudo mode, through `ApiKeys.reveal/1`, which answers
`:unavailable` for the two keys that predate the column or after a
`SECRET_KEY_BASE` rotation, and Settings then says to rotate the key.
`backfill_plaintext/2` filled those two production keys and refuses any
plaintext whose hash does not match. Pinned in
`test/ls/api_keys_reveal_test.exs` and the Settings flow in
`test/ls_web/live/api_key_reveal_live_test.exs`.

---

## 2026-10-26: several API keys per user; the quota follows the user, not the key

The owner's one key served Claude Code, claude.ai and the Glama health
check at once, and /developers told users to "make a key per connector so
it can be revoked alone", which the code forbade (`create_key` refused a
second active key). Keys are now named, unique among a user's active keys
(partial unique index, migration 20261026100000), and revoking frees the
name. The commercial invariant moved with it: `within_quota?/2` now sums
the month across all of the owner's keys, revoked ones included, so a
second key is a second connector and never a second quota (a free user
with ten keys still has 1,000 calls). The per-minute limit stays per key,
an abuse guard, so one runaway connector cannot lock the others out.
Production had exactly one key (the owner's) when this landed, so nothing
migrated. Pinned in `test/ls/api_keys_multi_test.exs`.

---

## 2026-10-27: every published address scored, with the evidence, and no SMTP handshake

Decided with the owner after reading how Hunter verifies: the SMTP
handshake is defeated by catch-all domains (15 to 20% of B2B, about 8% of
Google and Microsoft business mail), answers identically on most
Microsoft 365 tenants, and probing from our addresses, the NUC's
residential one included, would put them on blocklists. What our own data
says is scored instead, and every point is a line a customer can read.

`LS.Email.Score` (pure): where the address was published (contact,
imprint or policy page 20, homepage 15, about or career 12, other 8),
what it is for the business (a person's or role mailbox on the domain 15,
a sister domain 10, the owner's free-mail box 8), the domain's mail setup
(MX 25 and required, known provider 5, SPF 3, DMARC 2), and how recently
it was seen on the site (20 within 30 days, 15 within 90, 8 within 180, 3
within a year). Verdicts: strong from 75, good from 55, weak below, and
undeliverable for no MX or a disposable host; a third party or a
placeholder is rejected and never stored. `LS.Email.Verifier` scores
every contact row the depth lane or discovery writes, off the request
path, into `email_checks` (migration 029), and `backfill/0` runs the same
rule as SQL over `businesses` in 32 shards, so the 11M addresses already
in the product were scored by ClickHouse in one pass without crossing
into the VM. The API and MCP `get_company` carry score, verdict and
evidence per address. Expected deliverability without a handshake, from
the published-address measurements: strong 93 to 97%, good 85 to 92%;
the external verifier is for what is weak, stale or explicitly requested,
at export time only.

---

## 2026-10-27: two "Ingestion stalled" emails, both right: strict tier A priority starved discovery

New businesses per hour: 3,017 at 12:00 UTC on 10-26, 1,583 at 14:00, 41
at 15:00, then zero for nine hours, while refreshes ran at 10,000 rows an
hour and the queue grew from 0 to 251K. The alerts at 18:02 ("only 12.3K
crawled in 3h") and 22:47 ("new businesses: 0 rows this hour") described
exactly that. Cause: the priority lane of 10-24 dequeued every tier A item
before any discovery item, the lane admits 4,500 every 30 minutes (150 a
minute), and the address page (10-26) took the fleet from 220 to 157
fetches a minute. Tier A alone now filled the fleet, and new names waited
behind it until the 24-hour TTL.

`WorkQueue.take_batch/1` now gives priority 0 at most 65% of a batch
while priority 1 items are waiting (`@priority_share`); tier A still comes
first in every batch and takes the whole batch when nothing else waits.
At 157 a minute that is about 100 a minute for tier A (the 3.13M plan in
about 22 days instead of 14) and about 55 for new names. The share is
the dial between the two, and the honest number behind it is the fleet
size the owner chose. The ingestion alert's absolute floor (150K per 3h)
dates from the 13-node fleet; the 24-hour baseline guard is what makes it
fire correctly, and it stays.

---

## 2026-10-27: the address page cost the fleet three quarters of its throughput for two hours

Two hours after the secondary-page change landed, each node did about 9
rows a minute at a full budget (was 37): 143 candidates per batch, 124
cut at the stage deadline, 18 kept, 12.7 requests per row. The homepage
fetch and the one or two secondary pages ran in sequence inside one task,
each paced by the node budget and spaced by the per-IP limiter, the stage
still assumed 2.2 slots per candidate, and a candidate cut in flight had
already spent its requests and went back to the queue to spend them
again. The address page is linked on most sites, where login and pricing
were on one in ten, so the cost that was marginal became the rule.

Now the HTTP stage runs in two phases (`WorkerAgent.enrich_http/3`): the
homepages first with their own deadline at 2.2 slots each, then the
secondary pages for the homepages that finished, as many as the stage
deadline allows, dropped if not (`LS.Pipeline.secondary/3`). A homepage
row is never lost to a slow contact page and nothing spent is thrown
away. The cap counts both phases (3.4 slots): 123 candidates at 60 slots
a minute. Two pinned stage-bound assertions updated under the owner's
unlock. Also from the first two hours: "Email Support" and "General
Contact" came out of mailto anchors as people; label words now disqualify
a name.

---

## 2026-10-26: one bounded query over the whole table, and the search default is the target ranking

The reviewer could filter with AND and page a hundred at a time through
the connector, and could not sort, count, group, choose fields, pass
several countries, or filter on a first-seen date or a named email, so
any measurement was one `get_company` call per row. `listsignal_query`
(API: `LS.ApiData.query/1`) takes the search filters (lists allowed for
country, model, revenue, employees; `has_named_email`, `has_email`,
`first_seen_after`, `last_checked_after`), a `sort` from a fixed list, a
`fields` list drawn from the search columns, an optional `group_by` from
a fixed list with the top 50 counts, and returns the total (no FINAL,
about 0.03% duplicates, said in the response). Row cap 500, two threads,
ten seconds of execution. Every value is parsed, matched against a list
or escaped; nothing from the caller reaches the SQL as written. The
search default order moved from Tranco to the explorer's target ranking:
by traffic the top of `business_model=Agency` was adtech platforms and
SaaS, two real agencies in twenty-five. `sort=tranco` keeps the old
order. Key hygiene was already in place (per-key rate limit, revocation,
audit rows for every tool call, read-only surface); what the owner has to
do is revoke the key that appeared in a screenshot and create a new one.

---

## 2026-10-26: the address pages first, every email classified, people and provenance

An outside review of live rows through the connector: on twelve ICP
businesses (US agencies, small Shopify stores) zero named addresses; the
two secondary fetches per homepage went to login and pricing for tech, so
a store spent them on /products and /checkout and nobody read
/pages/contact; form placeholders (`name@company.com`) scraped as
mailboxes and fired the "email found" event; third-party addresses
(`press@gymshark.com` on an unrelated store) sold unlabeled; two staff
pages visited and nothing kept because there was no Person entity; one
aggregated evidence string for the whole list.

What changed, same fetch budget (up to two secondary pages):

- `LS.Pipeline.secondary_plan/2`: the first slot is the page most likely to
  carry the business's own address (imprint, contact, about, career; on a
  Shopify store `/pages/contact` or `/pages/about-us`, newly recognised by
  `LS.HTTP.PageExtractor`), read for emails, people, phone and tech; the
  second is pricing or login for tech, or a `/policies/` page on a store.
  Shopify's default robots.txt disallows `/policies/` (checked on
  allbirds.com; gymshark.com allows `/pages/`), and the fetcher honours
  that, so the policy page is read only where the store allows it. The
  reviewer's suggestion to read the policy templates on every store is not
  compatible with the /bot promise.
- `LS.HTTP.EmailClass`: every address is classified at write time (named,
  role, free_mail, sister, third_party, placeholder); only the first four
  reach `http_emails`, in discovery and in the depth lane. Placeholder and
  value attributes are blanked before any email pattern runs. The fold
  publishes depth-lane contact rows only under the same rule
  (`sellable_sql/0` in the `http_contacts` join), which is where the
  third-party addresses were coming from. `email_pattern/1` reads the
  shape of the named addresses.
- `LS.HTTP.People`: JSON-LD Person nodes, mailto anchors with a name,
  imprint lines (Geschäftsführer, Directeur de la publication...) and
  team cards (name heading plus a title line). Precision first; at most
  ten per page.
- Provenance: discovery now writes one `http_contacts` row per address
  with the page it came from (the depth lane's table, same writer), and
  one `http_people` row per person (new child table, migration 028, no
  change to `enrich_log` or `businesses`). The worker sends them beside
  the batch (`WorkQueue` `:child_rows`), so the Inserter is untouched.
- The API and MCP `get_company` carry `email_details` (kind and source
  page per address), `email_pattern` and `people`, all derived at read
  time.

Not done, on purpose: pattern-based email guessing (no names to guess
for until `http_people` fills), SMTP verification (never from the crawler
fleet), alias-domain merging into one organisation (needs a canonical
organisation model; a later change).

---

## 2026-10-26: the crawler could be pointed at our own internal hosts

Found in the data by a reviewer, not by us: `becauseweponder.us` resolved
to `10.0.0.156`, a worker connected to it over the WireGuard mesh, and the
master's homepage (title, h1, `will@listsignal.com`) was written into that
business's row. 282 businesses carried our homepage title, 5,048 had a
private or loopback address on record, 4,562 of those with a 2xx. Two
causes. `LS.HTTP.Client` validated the address for the rate limiter and
then connected Mint by hostname, so the socket went wherever a second
resolution said, and a redirect to another host connected by name with no
check and no limiter at all. And the origin served the site under any Host
header, so `ctf-nm.org`, proxied through Cloudflare at our address, was
recorded as a business whose page was ours.

Now: `LS.HTTP.SafeAddress.public?/1` refuses RFC 1918, loopback,
link-local, CGNAT, documentation, multicast and reserved ranges, and IPv4
carried inside IPv6; the worker picks only a public address from DNS
(`first_public/1`), the client refuses a non-public address before any
request and connects to the validated address with `hostname:` for SNI and
Host, a cross-host redirect is resolved, checked and paced on the per-IP
limiter (`hop_address/4`), the enrichment agent re-checks the stored
address, and the browser lane resolves the name in Elixir before the
sidecar sees it. `LSWeb.Plugs.HostGuard` answers 421 for any Host that is
not the configured site, its `www.` form, a loopback or mesh probe, or
`LS_ALLOWED_HOSTS`. The 282 and 361 leaked rows were deleted from
`businesses` and `domains` by title; the private-address rows keep their
old data and record `private_address` on their next check. A refresh of a
known business that now resolves only to a private address is recorded as
unresolved. Residual risk: the sidecar re-resolves the name for the render
itself, so a rebinding between the two lookups is possible; its request
gate blocks private literals and non-standard ports.

---

## 2026-10-26: the due list had a head of zombies; failed DNS on a refresh now records the check

Day-and-a-half check after the 10-24 fixes: rows per distinct domain
1.000, hollow 0.0%, no same-node repeat, quality flat, product signals up
50 to 100% a day. But tier A refresh rows were 60K a day against 148K
admitted by the scheduler, and B and C 49K against 186K. The oldest due
tier A businesses were last fetched in June; the master resolver answers
SERVFAIL for them, which `LS.Recrawl.Liveness` passes on ("let a worker
try", the right call for a flaky minute), the worker's resolver times out,
and `classify/3` dropped a name with no address silently: no row, no
count. Their `http_last_checked_at` never moved, the oldest-first query
returned them next tick, and about 2,000 names took 45% of every tier A
tick for weeks (hand-probed 12: all SERVFAIL on the master, all timeouts on
the worker, none held by any ring). Now `WorkerAgent.unresolved_refresh/3`
lists the refresh items that resolved to nothing, the batch carries them to
the master, and `WorkQueue.record_unresolved_refresh/1` writes the same
dns_unresolved check the liveness pass writes for a dead name (a full copy
of the row, never a hollow one), off the queue process. They wait their
cadence like any checked business. Expected: tier A refresh at the planned
216K a day, taking fetch share from new names. Two smaller things in the
same change: certificate hostname events are dated by the pass that folded
them (`Changes.at/1`, `now()` for `ctl_*`), because a host sighted today on
an unfetched business was being dated by its last fetch and never showed in
the feed; and `Alerts.run/0` logs what it raised, because two "Worker down:
lsny1" emails on 10-25 could not be explained after the fact (the node had
written 2,500 rows an hour).

---

## 2026-10-26, later: known businesses never go through the first-contact gate again

The per-outcome lane log (f280000) answered the rest of the morning's
question in one tick: of the 4,500 oldest due tier A, 2,034 admitted, 24
dead, 2,442 refused by a ring; of 4,634 due B and C, 498 admitted and
4,135 refused. Not dead, not queued, parked. The path: a certificate
renewal re-sights a known business; the sighting enters the queue as an
ordinary first contact; the worker's name gate (`DomainFilter.verdict/5`,
listed TLDs, MX plus SPF or a known provider) says `{:skip, :no_mail}` or
`{:skip, :tld}`; `WorkQueue.remember_skipped/1` marks the stable or
dormant ring; the scheduler's forced refresh respects those rings. Every
renewal (60 to 90 days) repeated it, so a business on .shop or with a
custom mail host was never refreshed again, the oldest since June. The
2026-10-03 fix bypassed the gate for scheduler items only.

Now `LS.Cluster.CrawlDedup` keeps a `known` ring (every compiled non-junk
business, 2 windows of 200 days, marked by the compactor each pass and
backfilled once by `backfill_known/0`), `WorkQueue.enqueue/2` tags a
certificate item for a known business `known: true`
(`WorkQueue.tag_known/2`), and the worker's `refresh_set/1` treats it as a
refresh: the gate is skipped and a name that no longer resolves is
recorded (`unresolved_refresh/3`). A verified business is never gated
like a stranger again; the only rings that still apply to it are the
change-aware ones (unchanged 28-35 days, twice unchanged 60-90).

---

## 2026-10-24: half the rows were duplicate fetches, a third were hollow; batches now fit the budget and heartbeat

Found while checking why the scheduler had paused for 12 hours. Over the
previous 24 hours the fleet wrote 444,252 rows for 222,320 distinct
domains, and 150,530 rows had no HTTP status and no error. Three causes,
one root: every batch was a full 1,000 names since the fleet cut, which no
longer fit one batch's share of the node budget.

- **Duplicates.** A batch of 290 to 622 HTTP candidates at 60 slots a
  minute ran 11 to 22 minutes. `WorkQueue` requeued it at the 10-minute
  in-flight timeout, skipping only domains in the 30-minute
  `recently_crawled` table, which is filled at completion, so everything
  still in flight went to a second node: 692K requeued against 343K
  completed in 18 hours, about 75K domains a day visited from two of our
  IPs 20 minutes to 6 hours apart. That is the pattern of the 2026-08-28
  Vultr abuse report. Fix: the worker heartbeats every running batch every
  two minutes (`WorkQueue.heartbeat/2`), and the timeout only fires for a
  batch nobody is beating for.
- **Hollow rows.** `http_stage_timeout/2` counted 1.5 slots per candidate;
  a first contact costs about 2.1 (robots.txt is never cached at first
  contact, see 2026-10-23). The deadline cut 100 to 235 candidates per
  batch and `rows_to_write/3` wrote them because they were "attempted".
  Those rows advanced `http_last_checked_at`: 8,175 of the 27,827 tier A
  businesses touched that day got nothing else, so the scheduler believed
  they were refreshed. Fix: 2.2 slots per candidate in the bound,
  `http_candidate_cap/2` limits a batch to what its share finishes inside a
  7-minute window (190 at 60 a minute), the dequeue asks for only as many
  names as reach that cap at the learned pass rate (`dequeue_size/3`), the
  surplus goes back to the front of the queue untouched
  (`WorkQueue.requeue/3`), and a cut candidate gets no row and goes to the
  tail. Pinned bound assertions updated under the owner's unlock.
- **Tier A paused.** The scheduler's 150K headroom rule stopped all refresh
  while certificate inflow (470 to 565 a minute) alone outran six workers
  (300 to 350 a minute). The queue is now keyed `{priority, id}`: tier A
  refreshes are priority 0 and dequeue first, and the scheduler admits up to
  4,500 of them per tick whatever the queue holds (216K a day, the 14-day
  plan for 3.13M). B and C still yield over the headroom.

Second commit the same day, the three smaller leaks, with the owner's one
condition: a business we decide not to fetch must still get its hostnames.
That path existed in part (a suppressed sighting is written to `ctl_log`
and the fold unions those hosts into `ctl_subdomains`) but the pass only
recompiled domains `enrich_log` touched, so a new host on an unfetched
business waited for its next fetch, up to its cadence. The compaction
domain set now has a fourth leg, `sightings_with_new_hosts_sql/2`:
businesses whose window sightings name a host the compiled row lacks. A
renewal repeating the same hosts costs its log row and nothing else. Then:
the tier rings go from 7 to 10 windows (90-100 and 180-200 days, matching
the 10-23 cadences; a saved 7-window ring is padded, not discarded) and
`CrawlDedup.backfill_tiers/0` marks every existing B and C business into
the window its last check belongs to (the tier C ring held 2.8M of 10.3M);
a page that comes back parked or placeholder goes to the dormant ring at
completion (`WorkQueue.remember_junk/1`; a 404 or 5xx does not, that is the
down/back signal); and the measured low-yield list gains GlobalSign Atlas
R46 (13.7% real pages, 0.2% ICP); .top (21.3%) turned out to be an
unlisted TLD already, a settled skip by the existing rule. Not done, on
purpose: poller-side name verdicts. The master has no Tranco table, so it
cannot apply the exceptions the worker applies (abc.xyz is Tranco-ranked),
and the saving was about 1% of fetches.

Third and fourth commits, same day, from the two-hour check: 29,801 rows
for 23,497 domains, 0.1% hollow, 219 distinct fetches a minute, zero
in-flight requeues, but still 1.27 rows per domain. First cause: the due
query ordered by `http_last_checked_at`, which moves only when compaction
compiles the new row, so once tier A was fetched inside its tick the same
oldest rows came back the next tick (fixed: nothing fetched in the last day
is due). Second cause, visible once the first was gone: tier B and C items
still waiting behind discovery when the next tick selected them again,
2,180 pairs in two hours. The queue had no notion of "already here". It
now keeps one row per domain, queued or in flight (`:work_queue_index`),
and `enqueue/2` and `requeue/3` refuse a second copy whatever `force`
says; the scheduler skips queued domains before resolving them. One
pinned fixture name was changed under the owner's unlock because two test
modules enqueued the same domain and the second is now refused by design.

Also measured, for the record: by TLD, issuer, name shape, certificate
size, registration age and registrar, new domains come back as a real page
40 to 55% of the time everywhere (the 2026-10-02 finding holds); ICP yield
is 4.3% and tier A 0.4% of new-domain rows. The real distinct productive
fetch rate was 151K a day, not the 400 rows a minute the row count
suggested. Alerts `crawl_duplicates`, `crawl_hollow` and `recrawl_silent`
and `test/ls/data_contract_crawl_hygiene_test.exs` now watch all three.

---

## 2026-10-23: what a refresh costs, and secondary pages skipped when the homepage is unchanged

Measured before touching it: a refreshed domain in the discovery lane
costs the node budget (120 fetches a minute, the per-IP envelope) one
robots.txt request (24-hour cache, so always a miss at a 14-day cadence),
one homepage request, and, only for the domains that link a login or a
pricing page, up to two more. Redirect hops ride on the same slot. That is
about 2 slots a domain, which is why six workers do 40 to 58 rows a minute
each and no setting on the fetch side moves it: robots.txt is the opt-out
the /bot page promises and RFC 9309 says not to cache it past a day, and
the per-IP rate is the rule that keeps our addresses off blocklists. The
probe of 160 tier-A domains through the real client found the homepage
unchanged for most and a login or pricing path on one domain in sixteen,
so the one lever left in the lane is small: the stored homepage simhash
now rides along on every refresh item (`stale_domains` returns it, the
worker passes it to `LS.Pipeline.http/3`), and
`LS.Pipeline.refetch_secondary?/2` skips the two pages when the new text
is within Hamming distance 3 of the stored one. Anything unknown refetches.
9% of tier-A rows carry a hash today (the column is from 2026-10-01), so
the saving starts at near zero and reaches its ceiling, a few percent of
refresh fetches, after one full cadence. The honest conclusion for the
owner: with six IPs the refresh rate is fixed at about 300K a day; the
tier re-cut decides who gets it, and only more IPs raise it.

## 2026-10-23: refresh tiers re-cut for six workers, online businesses with money first

With six workers the fleet refreshes about 300K businesses a day after new
domains, and the tiers from 2026-10-03 asked for 773K: tier A (ICP with
money or a contact, 14 days) alone held 8.1M sites, 2.7M of them Ecommerce
with nothing but an email or a phone. The queue grew 25K an hour until the
scheduler paused itself at its 150K headroom and items started aging past
the 24-hour TTL, which is a random refresh lottery rather than a cadence.
Re-cut by what changes on the web and what a buyer pays for: A is
Ecommerce, SaaS, Tool or Marketplace with revenue over $1M, jobs or a
catalogue (3.1M, 14 days); B the rest of those models and the unclassified
(9.7M, 90 days); C everything that sells in person or by hand, Agency and
Consulting included, plus the top 100K (10.3M, 180 days). Nominal demand
387K a day, about 300K once unchanged tier-A sites drift to 28-35 days by
the rings. Pinned tier tests updated under the owner's unlock at the
owner's request. The tier_b and tier_c dedup rings still cover 70 and 140
days, so a certificate re-sighting can refresh a B or C site a little
before its cadence; harmless, and not worth re-aligning persisted blooms.
Expected in production: the queue draining from 390K toward the 150K
headroom within a day, tier-A rows the majority of refreshes, offline
classes a few percent.

## 2026-10-23: the dashboard opened on google.com; the default ranking now puts the prospect first

A customer's first page was `ORDER BY tranco_rank`: google.com, "Directory,
Marketing, 66%", "$1B+", SEO 43 in red. Nobody we sell to cold-emails
Google, and a wrong label on the most famous site on earth costs more
credibility than a hundred right ones on unknown shops. Two changes, both
in the explorer only (the data and the API are unchanged): the default
order is a target score (revenue $1M-$100M +3, an ICP class +2, an email
+2, a phone +1, Tranco 100K-1M +1, fresh within 30 days +1, known country
+1; Tranco top 1,000 -4, $1B+ -6), freshest first on ties; and a $1B+
company shows "Enterprise" instead of a page classifier's guess below 0.8
confidence, with the SEO score not shown for the Tranco top 10,000.
Measured on production: 0.87 s for the default page and 0.76 s for a
filtered page, against 0.09 s for the Tranco sort. The first page is now
hotels, shops and SaaS in the $1M-$100M brackets with contacts. Column
sorts still give the plain sort. The classifier's labels on giants are a
data problem left open (Check Point read Ecommerce on golden v7).

## 2026-10-22: a second detection layer from the open fingerprint base, 505 to 780 published technologies

The tech list grew by hand, a session at a time. Compared on the 616
cached golden homepages: our 230 rules find 2.9 technologies a page, the
community continuation of Wappalyzer (enthec/webappanalyzer, 7,647 entries,
GPL-3 data we keep as a file) finds 4.5, but its surplus is mostly jQuery
plugins and implied MySQL, and it misses nine vendors our pages carry. The
merge keeps our rules, adds `LS.HTTP.Fingerprints` reading a curated 275
vendors (script hosts, meta, headers, cookies only; CDN and library noise
and anything needing a rendered page left out; one false positive found in
review removed) and 14 DNS verification tokens. 2.87 to 3.02 technologies
a page, 91 new detections on 80 of 616 pages, 1.1 ms a page. Study and the
manual-versus-automated answer in `analysis/tech/README.md`: a quarterly
script run and diff review is enough; the thing worth building is a
script-host column so unknown vendors can be ranked by adoption.

## 2026-10-22: fleet cut from 13 workers to 6 plus h1, with the numbers that allowed it

Workers had been input-starved since October 9: the queue averaged 2 to 30
items, output tracked discovery inflow exactly (450 a minute on average,
640 at the recrawl bursts) and each of the 11 duals did about 35 rows a
minute against a safe envelope of 130 to 160 fetches a minute per IP. The
certificate poller is not the limit: 19 of 19 logs active, all within a few
hundred entries of their heads, 15 new domains a second written after
filtering. The two 1-core nodes did half a dual's work and swapped 1.1 GB
of 2 GB once the e5 encoder loaded. Shut down and powered off, in order:
services stopped and disabled, the master's worker health map cleared with
`LS.Cluster.Inserter.forget_worker/1`, WireGuard peers removed on the
master (config backed up as wg0.conf.bak-2026-10-22), then destroyed in
Vultr by the owner: sg1, syd1, ny3, chi3, chi2, dal2, par2. Left: ny1, ny2,
par1, chi1, sg2, dal1 (one dual per region for IP diversity) and h1. Capacity
after the cut: 6 x 130 = 780 fetches a minute, 1.1M a day, against about
900K a day of recrawl (scheduler cap 12,500 per half hour) plus new domains;
browser lane under one render a minute per sidecar. Saves about $107 a
month of a $323 bill. During the shutdown Erlang `global` briefly
partitioned par1 and h1 off the master ("disconnected ... to prevent
overlapping partitions"); both were back within a minute without a
restart. Still to do by the owner: delete the seven bot-*.listsignal.com A
records at Cloudflare. If the queue ever sits above a few hours of work,
add a $17 dual in the starved region before anything else.

## 2026-10-19: golden v7 says the revenue gain was in-sample; corporate floor, small cap, e5-small

Golden v7 (308 rows, none seen before, 83 with web-verified revenue) is
the first out-of-sample read of the 2026-10-05 tuning. Classifier gains
held (SaaS precision 78.7% on production's own predictions, Agency 82.8%,
Consulting 85.0%); the revenue gain did not: exact bracket 56.9% against
the 72.6% v6 claimed, with 80 over-estimates. Two opposite failures: the
estimator had learned to doubt enterprise evidence, so Acciona, Manheim,
Kemper and DLL read $10M-$100M, while 64 sites with "seven technologies
and a DMARC record" read $1M-$10M and 34 of them were under $1M. Fixes,
each measured on v7 before it stayed: a corporate floor that counts
enterprise-only facts instead of summing points, a small cap that asks
for one sign of a second person, and Microsoft 365 counted once instead
of three times. Revenue exact 62.2% to 74.0% offline (over 54 to 19),
employees 56.2% to 73.5%. Junk templates from v7 take the detector from
0 of 27 to 10 of 27. The ML encoder moves to multilingual-e5-small with
head v4 after a four-encoder bake-off (80.4% precision at 60% coverage
against MiniLM's 75.8% at 45%, same model size); coverage 63.7% to 74.4%
end to end. Not done: Ecommerce precision (58%), still waiting on the
product count. Details in `docs/data-quality.md` and
`analysis/distill/README.md` (v4); labels in 6e034b5, tuning in the
commit after it. Pinned tests moved under the owner's unlock file:
`test/ls/ml/head_test.exs` (head version v3 to v4, encoder repo pinned
alongside) and `test/ls/http/business_classifier_golden_v6_test.exs`
(SaaS ML floor 0.95 to 0.8, the owner's call the same evening, 27 of 30
right at 0.8 on v7). The `.claude/tests-unlock` file from 2026-10-06 is still
present and should be removed.

## 2026-10-17: why nobody pays, what the signals are worth, and a read of 17 live sites

**Accounts.** 25 rows in users: two are the owner's, 23 are signups since
June, about four a month, 21 of them on gmail.com. 22 of 23 confirmed
their email (magic links deliver), every one searched three to 28 times
on the day they signed up, almost all for a single named company or a
person's name, and none came back. Zero CSV orders, zero exports by
anyone but the owner, one paywall email each, 56 digest emails that
brought no one back. They are people, not bots (Mac and Windows
browsers, typed queries); they are the wrong people (a company lookup
habit, not a list-building job) arriving in tiny numbers (205 sessions on
the homepage in 90 days, 27 on the register page, all direct). Umami's
"signup" event fires more often than accounts appear (56 in September
against nine accounts), so it counts an attempt, not a success.

**Signals.** The product has them where a logged-in user looks
(/dashboard/signals, filterable, exportable, 120 to 250 ms for a field or
period filter, 2.3 s with a country filter) and in /api/v1/changes. The
API has had two calls in 30 days, both the owner's; MCP has had none and
had no changes tool at all until today (listsignal_changes, 046ff44).

**Quality, read by hand.** 17 recently fetched sites fetched live and
compared with the product row: 11 labels right, 3 wrong, 2 unverifiable
(redirect to Facebook; a shell), 2 unclassified that should be SaaS and
Ecommerce. The two wrong Marketplace labels were stale labels on pages
with 7 and 19 characters of text, kept because a thin 2xx page counted
as "not observed" and therefore never evaluated; 28,460 such labels in
one week's fetches. Fixed: a thin, unwalled, titled, non-JS 2xx page is
a verdict (19cbfb9). Industry was wrong on two of 17 (a testing lab
labeled Beauty), and the contact extractor missed a visible phone and a
visible info@ address on two sites.

## 2026-10-14: a week later, what the cluster looked like and what it needed

Fleet steady at 950K enrichment rows and 112K depth rows a day; the
backfill's first pass finished (683 batches after the last resume, 65K
verdicts) and the second pass over the 732K domains fetched before the
fold fix started today. Four things needed fixing, none of them from
last week's work.

- **The browser sidecar leaks into swap.** ny1's, up since 25 September,
  held 6.2 G in swap at 225 MB RSS; h1's held 19 G a week after its RAM
  cap was raised. The 2500M cap had been bounding the leak by killing the
  process; once it could spill to swap it did, and the duals' chronic
  "stale swap" was mostly this. `MemorySwapMax=1G` and `RuntimeMaxSec=1d`
  on every node (devops 6fcfab6); ny1 went from 7.6 G to 175 M of swap.
- **The weekly ClickHouse backup was skipped on 11 October** (54 G free
  against the 60 G the dump of an 87 G enrich_log needs) and the "stale"
  alert has fired every six hours since the 13th. The disk is at 76%:
  ClickHouse 201 G, of which `bak_businesses_v1` is 9.7 G of migration
  leftover the owner has not yet said to drop. Run by hand today with
  84 G free.
- **Two crawlers treated 429 as a quota**: 1,074 refusals in a day, a
  Paris hosting box on "/" and a Google Cloud box copying the store pages
  at the full 60 a minute. `LS_PUBLIC_DENY_IPS` answers 403 before any
  read (32c9ba5); Cloudflare is where an ASN block belongs.
- **The work queue bulged to 67% on 10 October** and is draining at
  about 80 a minute net; 21% of the domains enriched on the 13th were
  enriched twice that day, both times a failed fetch retried by another
  worker, which is the retry policy working.

Analytics for the record: 1,307 sessions in 30 days, 89 of them viewing a
second page, 6 Google referrals, 6 signups, one paying account. Outbound
is the only revenue channel for Q4; the plan is in the artifact linked
from the project memory.

## 2026-10-08: the NUC was never idle, the master was logging itself to death

Three findings from one "how is the cluster" question, all pre-existing.

**h1 produces no discovery rows because it is the depth node.** Since
2026-10-02 the home profile is `LS_LANES=enrichment`; the depth pass
writes `http_deep_*`, never `enrich_log`, which is where the fleet metrics
and the 10-06 report looked. Measured: 39,372 domains in 21 hours, about
37% of the fleet's depth output. What was wrong with it was the browser
sidecar: `MemoryMax=2500M` from the installer, sized for the 2c/4G duals,
pinned at 2.62G on a box with 7.9G free, Firefox content processes
OOM-killed inside the cgroup, 408 batches a day dropping domains at the
120 s wall, and the "Memory thrashing: lsh1" email (PSI 23% then 49%).
Fixed at the source: `apply_profile.sh` writes a per-profile drop-in
(home: 6G/5G), devops 92d863d.

**ClickHouse could not write its own log since 2026-09-23 03:31** and
sent every failure as a stack trace to stderr: 20,770 journal lines a
minute, systemd-journald at 95% of a core for 14 days, 4G of journal, and
the master's app warnings (the backfill's insert failures among them)
dropped under journald's rate limit. Same class as 2026-08-22; the fix is
again a restart (8 s, 01:49 UTC), after which the journal runs at 589
lines a minute and load fell from 6 to 2. The sentinel still has no check
for journal line rate; it is owed twice now.

**The backfill wrote hollow rows** into a table with a materialized view
behind it, and a Float32 literal failed every insert of the resumed run;
both in the 2026-10-07 entry's commits (99e87a3, 65420b2, 487ca9c).

## 2026-10-07: a withheld label never reached the product table

The day after the golden v6 classifier shipped, the enrichment log showed
the fixes working (WooCommerce-only pages called Ecommerce 86.9% -> 26.2%)
and `businesses` showed nothing: 4.68M WooCommerce-only domains still
Ecommerce at 97%. The classification fold took the newest row with a
non-empty label, so a run that read the page and declined looked exactly
like a failed fetch, and the old label survived with a fresh `as_of`. On 78
sampled refetched domains, 10 served a label the newest run had withheld;
8 were Ecommerce and all 8 were wrong when read. `classification_source`
folded the same way, so it could not even tell the stale ones apart.

Fixed in two parts. The worker writes `classification_source` "none" when
it evaluated an observed page and declined (`LS.Pipeline.classification_source/2`),
and the fold keys the four classification columns on "evaluated" (a label,
or source "none"; `LS.Clickhouse.Compact.evaluated_sql/1`), so a withheld
verdict clears an older label while a failed, walled or DNS-only row still
cannot blank anything, which keeps the rule from the h1 incident intact.
Then `LS.Backfill.Reclassify` revisits the 1.8M stored homepage block sets
on the master, borrowing the workers' ML heads over erpc, and writes a
classification-only row wherever the verdict differs from the served label.
Numbers from the run are in the git note on the backfill commit.

## 2026-10-05: golden v6 and what it did to the ICP classes

Golden v6 (320 rows from the stored page blocks, ICP-weighted) found the
product's best-selling labels at the bottom of the table: Ecommerce 49%
precision, SaaS 59%, Marketplace 14%, Tool 44%, LocalBusiness 39% recall,
revenue exact 61.5% with four over-estimates for every under. Three causes
carried most of it: WooCommerce counted as a shop on consultancies and
chambers of commerce (right 1 in 14 when alone), nothing scored the plain
ways a SaaS or a plumber describes itself, and the ML head reached for SaaS
on anything technical (2 right in 14 on the rows it decided). The
estimator read hosting-provider ASNs, Network Solutions, old domains,
autodiscover and p=reject as enterprise signals; all six are small-business
defaults. Tuned after the labels were frozen (99b0e2e), with an offline
harness per change: SaaS 58.8% -> 73.2%, Ecommerce 49.1% -> 77.4%,
LocalBusiness recall 39% -> 85%, revenue exact 61.5% -> 72.6%, over/under
83/22 -> 43/29. Coverage fell 88.9% -> 64.4% offline, mostly wrong calls
the per-class ML floors now withhold. In-sample until v7. Details in
`docs/data-quality.md`.

## 2026-10-04 (night)

**Nineteen alert emails in two days, and the load behind the last ones.**
The owner's inbox, from `ops_email_log`: six "Worker down: lsh1" (h1 had
become enrichment-only and writes no discovery rows), three "Ingestion
stalled" (146.1K rows in 3h against a 150K floor chosen in August; a rate
window empty after a master restart), four "Ingestion rate" data-quantity
dips (deploy restarts, the estimate gating halving changes by design, one
real depth-lane starvation), two "1 node(s) report no resources" (a dual
missing one 8 s probe mid-batch), one "Worker degraded: master" and one
"Data quality: HTTP errors" (the dead-check rows of the new liveness pass
counted as fetches). Then at 00:00 UTC a client fetched /website and
/shopify pages at 130 to 1,000 a minute. Each page is a FINAL point read
of the 58-column `domains` table (77 MB of granules, 169 MB of memory),
ClickHouse ran at 350% CPU on four cores, load reached 20, the 00:30
product backup's businesses dump and a compaction pass both hit the 6.5 GB
server ceiling, in-flight batches timed out and 18K domains were requeued,
the depth lane stranded 400 items. The backup log still said "product ok":
the pipeline's status was zstd's.

Fixed, same night: `LSWeb.Plugs.PublicRateLimit`, 60 a minute per client
on the public pipeline (Cloudflare's address, loopback exempt), 429 with
Retry-After; the store row read by version column instead of FINAL (78 ms
and 103 MB against 116 and 169); backup.sh with `set -o pipefail`, dumps at
`--max_threads=1` (62 s and 147 MiB for businesses against 4.19 GiB and a
failure) and a failed table recorded instead of archived; alerts that flap
on one tick (unmonitored, data_quantity, ingestion_low) must hold across
two sentinel ticks; a stall is relative to the fleet's own trailing day,
with a 15-minute boot grace; enrichment-only nodes and dead-check rows are
out of every fleet metric (shipped at 22:00 the day before).

## 2026-10-04 (early morning): the weekly backup backed up nothing

The 10-01 data model v2 migration renamed `domains_history` to `enrich_log`.
The weekly ClickHouse tier dumps exactly that one table and still named the
old one, so the first weekly run after the rename (03:15 UTC, cron
`15 3 * * 0`) matched no table, tarred an empty directory and logged
"clickhouse ok (12K)" in one second where a real run takes 25 minutes and
46.8G. An hour later the hourly sqlite run's pending-chw retry (added 10-02)
found that 10 KB file, deleted the previous offsite archive as that path
always does to fit a 120G box, shipped the 10 KB in its place and removed the
local copy. The 46,830,131,200-byte archive of 09-27 was the only backup of
crawl history anywhere; the laptop pull keeps product archives only. No data
was lost (`enrich_log` is live, 83.15 GiB, append-only) but history had no
backup for an hour.

Five fixes in devops a32fdb1: the right table name, every requested name must
resolve before the dump starts, a dump that produced zero files is an ERROR
and never an archive, the archive is streamed offsite to `<name>.part` and
verified there before the previous one is deleted, and the legacy retry
refuses anything under 1G or under half of what is already offsite. The
stale 1.5x-whole-database space check (286G on a 361G disk, which is why
every six-hourly run logged "ERROR need 262G free") is replaced by one sized
from the tables being dumped. The local tar is gone: 46G of archive beside
46G of dump dir no longer fits next to a 191G ClickHouse.

App side (66011b3 follow-up): `LS.Ops.BackupLog.plausible_ch_size?/1`. A
"clickhouse ok" line whose size is in bytes, kilobytes or megabytes is a
failed run, and the age of the last good dump ignores it, so the same shape
of failure now fires both the run alert and the stale-backup alert instead of
reading as a healthy week.

## 2026-10-03

**Tiers, membership, estimate gating, two batches, and a budget that held.**
Commits a2f877f, 54fffb0, bd930a2, 4a4d27e and the lane reserve that
followed. What was measured and what changed:

- *Membership.* The compactor and the page writer required a classification
  before a domain became a business or kept its pages. 58K observed sites a
  day with a title and no junk marker were thrown away on the estimator's
  silence. An observed 2xx with a title and no junk is now a business, pages
  kept, classification empty until a later pass fills it (the UI already
  filters on it). Measured after: 330,375 businesses added in the five hours
  from 06:30 UTC against 60,108 in the same window the day before.
- *Refresh tiers* (`LS.Crawl.Tiers`): A (ICP with money or motion) every 14
  days, B (other ICP, unclassified) 60, C (non-ICP, top-100K) 120. A flat two
  weeks for 14.6M ICP sites was 2.8x the refresh budget (1.04M fetches a day
  against 367K). Rings tier_b (7x10d) and tier_c (7x20d) in `CrawlDedup`
  gate the CT re-emissions; the scheduler forces through the daily and tier
  rings, never the stable or dormant ones.
- *Estimate gating.* On 10-02 the change log held 24K revenue-bracket and
  14K model changes, 34% and 47% of them next to any fact change on the same
  domain; the rest was the estimator re-reading the same evidence. An
  estimate event is recorded only next to a fact event of the same domain in
  the same pass. After: estimates are 13% of events (33,749 against 220,294
  facts).
- *Pre-fetch filter.* Over 951K first-time fetches every pre-fetch feature
  yielded 10-25% businesses except ZeroSSL-issued names (4.7%, 11K fetches a
  day) and .xyz (5.3%, 5K a day): those two are settled skips, nothing else
  is, the data does not support more.
- *Two batches per node under 120/min.* The budget sat idle a third of every
  cycle (DNS, merge, ML). Two staggered batches fill it (`LS_WORKER_BATCHES`,
  2 on 4 GB nodes, 1 on 1-core nodes with 500/50). The ceiling is 120, two a
  second, under the 130-160 envelope.
- *The budget leaked* (54fffb0): every caller finding the line idle was
  admitted at once, and the ETS table died with the fetch task that created
  it, so each batch boundary restarted an idle line. Nodes did 136 a minute
  on average, dal1 186. One atomic idle claim and a long-lived owner. After:
  47-71 a minute per node, none over 120.
- *Stage deadline and scheduler block* (bd930a2, 4a4d27e): the HTTP stage was
  sized for the whole ceiling while two batches shared it (ny1 cut at
  319.5 s); the scheduler's 150K block every six hours drew batches that were
  93% known businesses, 930 candidates and 25 minutes each, and chi2 lost two
  whole batches at their outer timer. Deadline per batch share; scheduler
  12,500 every 30 minutes (same 600K a day); outer timer deadline + 180 s.
- *The depth lane starved* (same evening). With the budget airtight, two
  discovery batches kept the line full and every depth fetch queued behind
  a minute of discovery slots. A depth domain visits up to four pages and
  blew its 120 s task timeout: ny1 dropped 108 of 120 domains in an hour,
  chi1 101 of 112, the fleet wrote 1,200 depth rows an hour against 5,300
  the day before, and no alert fired (queue full, refill healthy). The
  enrichment lane now has its own line with 30 of the 120
  (`LS_ENRICH_FETCH_PER_MIN`), discovery the other 90; the shares add up to
  the ceiling. The master keeps the drop share over the last 50 batches and
  alerts at 50% (`enrichment_drops`).

- *The refresh was re-asking the dead* (night). A worker writes no row for
  a name whose DNS fails, so a known business that went dark never advanced
  its last check, and the oldest-first due query returned it every 30
  minutes: 34 of the first 40 due names failed DNS from a laptop, 7 to 11
  of every run's 11 batches wrote 0 to 2 rows, 65K enqueued in three hours
  for 7.5K refreshed. `LS.Recrawl.Liveness`: the master resolves the due
  list itself (three anchor names must resolve or the run is suspect and
  goes to the workers as before), records a check for each dead name as a
  full copy of its newest `domains` row with `http_error` 'dns_unresolved',
  `http_status` NULL, `worker` 'master' (nothing blanked; the fold keeps the
  last known signals), and enqueues only the live ones. A dead name costs
  one lookup per cadence, never a batch. Refresh items also bypass the
  first-contact name filter on the worker (a known business without MX was
  soft-skipped on every refresh and never checked again). Measured after:
  73% of each 12,500 block dead and recorded in 7 minutes, zero near-empty
  batches in the next hour. Two follow-ups the same night: the dead-check
  rows (worker 'master') are excluded from per-worker, known-worker and
  the HTTP-errors data check (they fired worker_quality:master and a data
  quality alert within the hour), and a tick reads up to four blocks at
  successive offsets until it has 12,500 live names, since one block gave
  about 3,150.

Tests: tiers_test, tier_rings_test, compaction_membership_test,
changes_estimate_gating_test, domain_filter_low_yield_test,
worker_parallel_batches_test, node_budget_race_test, scheduler_plan_test,
node_budget_lanes_test, alerts_enrichment_drops_test, liveness_test,
worker_refresh_prefilter_test.

## 2026-10-01 (evening) to 2026-10-02

**A per-node fetch budget, done twice.** After the crawl-gate change workers
averaged 119 fetch attempts a minute with one-minute peaks of 355, against
the 130-160 envelope in docs/crawl-capacity.md (the per-IP limiter never
capped our own source address). The first budget counted per wall-clock
minute: 100 concurrent tasks spent it in the first seconds, 12.9% of
fetches gave up as rate_limited, and the HTTP stage, legitimately 150 s
for 350 paced candidates, overran its fixed 120 s await and lost whole
batches of pages. The second version reserves evenly spaced slots
(`LS.HTTP.NodeBudget`, 140/min, `LS_FETCH_PER_MIN`) and the stage await
scales with candidates. Note that enrich_log's `enriched_at` is the batch
merge time, so per-minute counts from it are batch artifacts; the real
per-source rate is batch HTTP candidates over cycle time.

**par2's resolver served a parking address.** The deploy's git clone failed
with "certificate subject name (domainblip.com) does not match github.com":
par2's local unbound (cache-max-ttl 86400) held a poisoned entry. 961 of
par2's 154K rows that day resolved to 173.236.243.45 (DreamHost, a
DomainBlip parking page), 0 on the previous ten days, 0.02% fleet-wide.
Flushed the cache, re-queued the 961 domains with force. Same family as
the h1 resolver incident (docs/recovery-h1-resolver-2026-07.md): a
sentinel check comparing each worker's share of the top parking IPs
against the fleet is owed.

**par1 and par2 crash-looped on BGP for two hours** because
whois.cymru.com:43 is unreachable from Paris and the resolver's
GenServer.call exit killed the batch task (4029eb1 fails soft). Cymru TCP
from Paris is still blocked; those rows lack BGP fields until it returns.

## 2026-10-01 (afternoon)

**Cost and quality pass after the v2 morning, from measurements.** Rows:
60% of everything the fleet wrote were domains that resolved and were then
filtered (TLD, name, no MX+SPF), never fetched: 345M of 506M rows in
enrich_log, 189M of 305M in domains, and 64.5% of what the CT logs
re-sight. Those domains now write no row and sleep in a dormant ring
(60-90 days) or, for a missing mail setup, 28-35 days; twice-unchanged
businesses go dormant too, and any recorded change puts a domain back on
7 days. Inventory: 18M never-fetched domains sit on the Shopify, Wix and
Squarespace edges (4.56M on Shopify's, 1.75M with MX) and 19M have MX at a
known business mail provider without SPF; both now crawl (the TLD list
had .xyz but not .shop, .store or .au). Quality: pages were lost to one
Latin-1 byte per batch (45% coverage, fixed with scrubbing), the feed had
www and first-fill noise (two rule options), 132K businesses on parking
nameservers had no junk flag (LS.DNS.Parking; Hostinger's dns-parking.com
is hosting, not parking), and `estimated_realness` with its evidence
string answers "real businesses only" from facts already in the row. Also
captured from now on: ETag and Last-Modified (conditional GET, phase two)
and a simhash of the visible text (template clustering). Migration 026 is
online (ADD COLUMN plus two mutations). The two-week A/B numbers to watch:
detected changes per 1,000 fetches, rows written per day, 429 rate. Owner
decisions pending: the changes_log noise DELETE, the enrich_log TTL on
hollow rows, dropping bak_* tables, fleet size, Metabase off the master.

## 2026-10-01

**Data model v2: one spec, prefixed names, arrays, a page store, a change
log.** Measured first (2026-09-26 to 10-01): the stored "body snippet" was
the first 500 visible characters, median 502 bytes of navigation menu, 32.6
GiB across the two domain tables, catching an email on 7% of homepages
while the footer carries one on 23%. The app detector's humanised Shopify
handles had produced 7,304 distinct "apps", 6,262 on fewer than 100 stores.
A 22.8M-row array column timed at 0.5 s for `has()` against 0.74 s for
`LIKE`, bloom filter or not, so one array is as fast as a split. Shopify
answered 3.6% of fetches with 429 against 0.37% fleet-wide because the
per-IP limiter keyed its 1.4M stores on a handful of edge addresses.

What changed: `LS.Schema.Columns` declares the product table once and
generates DDL, fold, v1 transform, change detection, API shape and docs.
Prefix = producing pipeline, `estimated_` with `_confidence`/`_evidence`,
`verified_` for registries, `_source` retired. Lists are Arrays; `http_tech`
holds platforms, vendors, plugins and apps through `LS.Tech.Catalog` (a
closed list, aliases resolved, raw handles kept in
`http_shopify_app_handles`). `dns_email_provider` and `dns_tech` come from
`LS.DNS.Vendors`, one rule list for Elixir and SQL. Workers run
`LS.HTTP.PageBlocks`: header, ordered body blocks, footer, JSON-LD and the
footer scalars (phone, address, company id, social links) into `http_pages`
and the log; measured 2,014 compressed bytes per page with ZSTD, 27 GB for
the 13.4M real businesses, the same disk the snippet costs. Emails and social
links fold as a union. Each compaction pass lands in a scratch table,
`changes_log` is written from the scratch-vs-current diff (rules per column
on the spec), then the rows move into `businesses`. Tables renamed to
`<pipeline>_log` / `<pipeline>_<things>` / `domains` / `businesses`; legacy
column names stay one release as ALIAS columns. The dashboard gained a
Signals tab with its own CSV on the same quota; `/api/v1/changes` and the
data dictionary on /developers are generated from the spec. The limiter
keys Shopify, Wix and Squarespace edges as one client each.

**The production run (2026-10-01, 08:05 to 08:26 UTC).** Backup verified
first (product tier 10.4 GB, businesses.native.zst decodes, copy offsite).
Migration SQL took 15 min 16 s, renames 4 s, product table swapped with v1
kept as `bak_businesses_v1`; the MV recreate step of the runbook failed on
TSV-escaped quotes and the six views were recreated from `schema.sql` by
hand (runbook now dumps with TSVRaw). Two surprises worth keeping: the web
watchdog cron restarted the stopped v1 release at 08:08, so for 17 minutes
every Inserter and enrichment batch 404'd against renamed tables (the
discovery rows re-enter through CTL, the enrichment batches are recrawled
by cadence; fixed with `/run/listsignal_maintenance`, which the runbook now
requires); and the app user lacked `ALTER DELETE` on `tech_catalog`, so the
first catalog sync logged a failure after a successful insert (prune is
now a soft step, the grant is the owner's to apply). First v2 pass on the
new master: 1,142 businesses refolded in 28 s, 698 changes written. Counts
after: 23.60M businesses, 6.72M changes (6.70M imported from `biz_signal`),
506 catalog names. `bak_businesses_v1`, `biz_signal`, `bak_nxfix_20260730`
and the `http_body_snippet` columns await the owner's drop.

Migration: `clickhouse/migrations/025_data_model_v2.sh`, additive first,
one atomic product-table swap, v1 kept as `bak_businesses_v1`. Twenty-two
committed test files pinned the v1 names and need the owner's unlock.

**Fourth abuse report, from the first domain ever put on the never-contact
list.** expoBMS (the WAF behind morbihan-genealogie.bzh, reporter of
2026-08) reported one GET / from chi3 at 05:46 UTC on 09-30. The list
held for `.bzh`: that name was refused at the gate on 09-30 00:34. The
same owner runs the same site on eight TLDs (.bzh .net .org .be .info
.biz .fr .eu) on one OVH address, and seven nodes fetched the other seven
names on 09-30 (503 on .net, 403 on .fr, 200 on .be); the WAF logs every
one under its canonical .bzh host. The list matched exact names and
parents, and the 09-25 word rule covered only "shinhan". Now every listed
domain's first label is a stem that blocks that label under any suffix
(`NeverContact.stems/0`, minimum six characters, checked at compile
time), and the stems go to the browser gate with the words. An IP rule
was considered and rejected: 164.132.235.17 hosts 31,337 of our domains.
What this still does not cover: a reporter whose other sites carry a
different name. Those are added when they report.

---

## 2026-09-26

**dal1 quarantined for twelve hours over a poisoned BGP cache; the guard
now releases a recovered node by itself.** "Worker(s) quarantined" and
"Worker down: lsdal1" from 18:24 UTC on 09-25. dal1 was healthy: DNS,
egress, HTTP, RDAP all fine, and its rows scored 94% on the guard's
metric while every other node scored 100%. The missing 6% were all
domains resolving to two AWS parking addresses (13.223.25.84 and
54.243.117.197, thousands of domains each). One Team Cymru batch had
failed around 17:33, and `LS.BGP.Resolver` cached the nil answers for
its 14-day TTL: 45 poisoned entries on dal1, none on any other node. The
rolling window dipped to 89.97% against a 90% floor and the Inserter
quarantined the node, dropping 265K rows that carried real data. A
second bug in the same function: the failure counter was computed by
running the whole Cymru batch a second time, so every batch was sent
twice and the counter read zero forever. Fixed: a nil answer is never
cached (`Resolver.cacheable?/1`), failures are counted from the batches
actually run, and the guard keeps scoring the rows it drops and releases
a worker whose next full window scores above the floor (h1's 0.000 in
2026-07 would never release). Two new test files; the existing guard
tests pass unchanged.

---

## 2026-09-25

**Third abuse report from the Shinhan Financial Group CERT, via Vultr:
a connection from ny2 (207.246.126.235) to one of their hosts on port
10243 at 07:32:40 UTC.** No Shinhan domain was crawled; the never-contact
list held. Our HTTP client only ever opens port 443 and drops the port
of any redirect, so it cannot have made that connection. The browser
sidecar can: ny2's camoufox rendered abbotts.com (07:32:28 to 07:32:34)
and abacedin.com.br (07:32:31 to 07:32:37), and a real browser loads
every script, frame and beacon a page references, on whatever host and
port the page names. One of those two pages referenced a resource on
the bank's customer's host on port 10243; their IDS reads any hit on
that port as an attack. The 09-07 fix covered our own requests by domain
and said nothing about what a rendered page makes the browser request.

Three rules now: (1) `browser_sidecar.py` gates every request a page
triggers (only http/https on 80/443, never an IP literal or a private
address, never a host on the never-contact list the app sends with each
render) and logs what it blocks with host and port, so the next report
can be traced to the page; shipped to all eleven dual nodes with a
restart, h1 pending. (2) `LS.HTTP.NeverContact` blocks the whole group
by the word "shinhan" and five more of their brand domains. (3)
`LS.HTTP.Client.resolve_redirect/3` refuses a Location naming a
non-standard port, an IP literal, or a blocked host. What this does not
cover: a page on port 443 of a host that has never reported us and is
not on any list; that is what a crawler is, and no rule removes it.

---

## 2026-09-24

**The emails after the 09-23 fixes, and what each one was.** "ClickHouse
backup failed last night" arrived three times (08:12, 14:12, 20:27 UTC):
the new alert was right about the 03:15 failure, which predates the fix,
but its key had no date, so every cooldown re-sent the same fact. The key
now carries the run's start date from `backup.sh`'s log: one failed run,
one email. "Disk almost full: master" at 14:27 with the disk at 74% at
rest: the 42G archive on the ClickHouse disk left so little headroom that
a domains_history merge, the 13G tech_index shadow table and a third
product tar mid-rotation together crossed 88%. The archive now lives
offsite (opsbloc, one copy, weekly on Sundays instead of nightly) and is
deleted here after a remote size check; the master rests at ~58%. "1
node(s) report no resources" nine times in a week: the 3-second resource
probe missing a 2-core worker mid-batch once; a second, 8-second probe
now runs before a node is called unmonitored. h1 was back in the mesh
from 07:56 UTC on its 09-07 build (the master holds no key for it).

---

## 2026-09-23

**Production check, three findings.** (1) The nightly ClickHouse dump
(chw, 42G, domains_history only) failed with "No space left on device" on
4 of the last 5 nights, and each attempt took the master's root disk to
100% for ~16 minutes (03:15-03:31): ClickHouse refused inserts ("Cannot
reserve 1.00 MiB", 23 errors on 09-23: 448 crawl rows and two enrichment
batches lost) and "Disk almost full: master" went out every night at
03:29. The dump needs its directory and its tar at once (2x) while the
previous archive is kept, next to 157G of ClickHouse and 36G of product
tars, on 361G. `backup.sh` now keeps two product tars (they ship to
opsbloc every six hours anyway) and refuses to start a dump that cannot
fit, removing the previous archive first if that is what stands in the
way. Journald was also 4G against a 2G cap that had never been applied
(vacuumed, journald restarted). Disk after: 74%, 91G free.

(2) **The 09-10 landing-cache change never cached anything.** `cached/3`
stores only `{:ok, _}` results; the slow counters and samples return
plain values, so they kept running every minute: 36 runs an hour each,
about half a ClickHouse core for two weeks. `slow/2` now wraps the value.
Found by ranking query_log by CPU time; the master sat at load 10 with
ClickHouse at 1.3 busy cores.

(3) **Pipeline 2 ran at a third of its rate because stranded batches were
requeued in a loop.** After the 09-10 refill fix, throughput settled at
~200K rows a day, not the ~400K before 09-06. Cause: a batch that does
not come back in 10 minutes was requeued straight into the bucket, past
the SQL's 7-day exclusion (no row) and past the 24h cooldown (a direct
ETS insert), so the same heavy sites (shopeemobile.com, meituan.com...)
stranded batch after batch: 2,696 requeues a day, and 77% of the 5,000
candidates each refill returned had been attempted in the last 24 hours
with nothing written. The HTTP lane refilled 100 to 1,200 domains per
five minutes instead of 3,500. A stranded item is now written down as a
`render_engine = 'stranded'` row (excluded for seven days, never folded
into businesses) and dropped; a worker that finishes late still writes
its results. Also seen: h1 (home) offline since 09-22 06:38, the source of
every "Worker down" and "no resources" alert; nothing to fix from here.

---

## 2026-09-10

**Pipeline 2 ran at a fifth of its rate for two days: the HTTP-lane
refill query no longer fit in memory.** `biz_enrichment` rows per day:
~420K through 09-05, 306K on 09-06, 235K, 197K, 80K on 09-09, with the
`http` engine down to 395 rows on 09-10 while camoufox kept going. The
master's `[ENRICH] refilled` lines read `browser=N http=0` for 48 hours.
query_log: `businesses_needing_enrichment` for the HTTP lane failed with
"(total) memory limit exceeded: would use 4.6 GiB" on 101 of 251 runs on
09-07 and 262 of 266 on 09-08, and on every run since. The query sorted
the full 30-column row of every candidate and carried a 30-day NOT IN set
over `biz_enrichment` that had grown to 14M domains (1.8 GiB on its own);
next to the compactor's 1.7 GiB it crossed the server's 6.5 GiB total. The
browser lane survived only because its filter matches far fewer rows.
Fix: two phases (choose domains on narrow columns, then read the wide
row for those), "done in the last 30 days" from the compiled
`depth_enriched_at`, and a 7-day NOT IN for failed attempts and
compaction lag. Measured on prod: 1.9s and 534 MB. Meaning change: a
failed enrichment is retried after 7 days instead of 30. Found while
answering "how is the data flowing"; nothing alerted, because the
enrichment-rate alert watches `biz_enrichment` rows, which the browser
lane kept above the floor.

---

## 2026-09-09

**Architecture review and security audit, shipped as one series.** The
review ranked ten performance items and ten security items (the owner
dropped the Cloudflare load-balancer item and the release-tarball item);
everything below is measured on prod before the change, and the follow-up
numbers live in `git notes` on each commit.

**The public tech pages read an index, not a 193M-row scan.** Every
`/tech`, `/top`, `/compare`, directory and sitemap query ran
`http_tech LIKE '%X%'` over `domains_fast`, a view on `domains_current`
whose only sorting key is the domain. 24h of query_log before the change:
1,844 such queries, 29.5s average, 119s p95, 54,483 CPU-seconds and
7.6 TiB read; with the other `domains_fast` readers, 72% of all ClickHouse
read time on the customer-serving box. It is the shape of the 09-07
"Search unavailable" storm too. Migration 024 adds `ls.tech_index`, one
row per (technology, titled domain) sorted by (tech, rank, domain);
`LS.TechIndex` rebuilds it every six hours into a shadow table and swaps
it in (`EXCHANGE TABLES`), so readers never see it empty. The first fill on
prod took 5m05s and 13.2 GiB (146.8M rows, 292 technologies); a dry run of
the read side alone was 33s at 96 MB. Two meaning changes, deliberate and
documented in the migration: exact-token matching ("React" no longer counts
"React Router", which the directory already did), and directory counts and
per-tech distributions now count titled domains only, as the page's own
total always did. Names are bound as ClickHouse query parameters
(`{t:String}`), the first use of parameters in the codebase. (The review
said `escape/1` strips quotes; it does not: it escapes quotes and
backslashes correctly and drops only semicolons. Parameters are still the
better tool for visitor text, but the explorer's interpolations were not
an injection hole.)
Commit: see `git log --grep='tech_index'`.

**Half the FINAL cost was two landing-page samples, and the hourly
`OPTIMIZE domains_current` cost more than every FINAL read together.**
query_log, 24h: 32,434 FINAL reads for 12,340s, of which 2,200 were
`sample_shopify_stores` / `sample_online_businesses` (3.3s and 3 GB each,
every 60s from LS.LandingCache) for 7,061s, 57% of the total. Those now
read without FINAL, dedupe their ten rows with `LIMIT 1 BY domain`, and
refresh every 30 minutes. `OPTIMIZE TABLE domains_current FINAL` ran 20
times a day at 566s each: 3.1 hours of merge CPU and a 33 GB rewrite per
hour, for a table nothing reads without FINAL that cares (point lookups
use FINAL; the tech index build reads FINAL once per six hours). Dropped
from `LS.Cluster.Optimizer`; `businesses` keeps its 94s hourly pass, which
holds duplicates at 0.07% (13,077 of 19.2M rows) and is what makes the
explorer's option lists safe to read without FINAL (0.7s/500 MB to
0.1s/80 MB each). CSV exports no longer aggregate every `biz_contact` row
with FINAL per export; the contact side is scoped to the exported domains.
Store point lookups (29,768/day at 102ms, `SELECT * ... FINAL WHERE
domain = ?`) were left alone: they are correct and cheap per call.

**Security audit findings and fixes.** In severity order: (S1) the users
database `/home/ls/ls_prod.db` and its WAL were mode 644 on the master;
now 600, with `UMask=0077` in the unit. (S2) Erlang distribution and epmd
listened on 0.0.0.0 on all 15 nodes behind nothing but iptables, which has
failed once before; `rel/env.sh.eex` binds both to the wg0 address. (S3)
the app queried ClickHouse as the passwordless `default` superuser (FILE,
URL, REMOTE, DROP with grant option); every call now goes through
`LS.Clickhouse.post/3` with the `ls_app` user (SELECT, INSERT, CREATE/DROP
TABLE, TRUNCATE, OPTIMIZE on `ls.*`, SELECT on `system.*`). (S4) no systemd
sandboxing; `devops/listsignal/systemd/30-hardening.conf` (ProtectSystem=
strict, PrivateTmp, NoNewPrivileges, no capabilities, address families
limited) applied by `apply_hardening.sh`. (S6) no Content-Security-Policy;
`LSWeb.Plugs.CSP` with a per-request nonce, enforced, every inline script
and handler converted. (S7) magic-link sends were unlimited; `LS.Throttle`
+ `LSWeb.MagicLink`, 5 per address per hour, 300 per hour in total. (S8)
request logs masked only "password"; keys, tokens, secrets and signatures
now filtered. (S9) `mix sobelow` in `make check`; it found one real bug, an
atom built from request input in SubscriptionController. Nothing here
slows a page or adds a step for a user.

**Change-aware revisits: a domain that came back unchanged waits four
weeks.** Measured on prod (2% of domains, 45 days): 73.9% of the week's
579,895 sampled crawls were revisits, and 88.9% of the 184,714 revisit
pairs at least 7 days apart returned the same title, technologies, apps
and status. Two thirds of the fleet's fetches confirmed that nothing had
changed. The compactor now asks `LS.Clickhouse.stable_domains/2`, before
each pass compiles the window, which touched domains match their compiled
row (observed 2xx/3xx only, top-100K excluded) and `LS.Cluster.CrawlDedup`
puts them in a ring of five weekly blooms that `WorkQueue.enqueue/2`
checks before the daily ring and that `force: true` does not bypass. The
ring is saved to the state dir and rotated forward across restarts. This
is the item that lets the fleet shrink: at steady state about half of all
fetches are skipped, so the same crawl fits about seven fetch IPs.
`LS_STABLE_REVISIT=false` turns it off. Decide the worker count on 09-11
from `total_deduped_stable` against `total_enqueued`.

**Two modules split, two left alone.** `LS.Clickhouse` was 2,187 lines;
the tech index readers are their own surface with their own table, so they
became `LS.Clickhouse.Tech` (308 lines, callers repointed). `LSWeb.ExplorerLive`
was 2,268 lines; its 430 lines of pure formatting and lookup helpers became
`LSWeb.ExplorerLive.Format`, imported back. Both are moves, no behaviour
change; the tests that scan source text follow the files. The compaction
SQL stays in `LS.Clickhouse`: the 09-07 fold rewrite is days old and its
tests pin that file, so a move now is risk without a gain. `revenue/
estimator.ex` (1,418) and `dashboard_live.ex` (1,315) are also left as they
are for the same reason; each is one cohesive thing, not two.

**Node state left /tmp.** `LS.CacheSnapshot` wrote to `/tmp`, which
systemd-tmpfiles prunes after 10 days and which blocked `PrivateTmp`.
`LS.State.dir/0` resolves `/var/lib/listsignal` (`LS_STATE_DIR`), created
by the deploy script and the hardening script; the old file is read once
so the move does not cost a cold start.

---

## 2026-09-15

**INPI has never produced a row, because we ask for gzip and never inflate
it.** Found while investigating the above. `HTTP.download/3` sends
`accept-encoding: gzip` on every request, but a streamed download (`into:`
with `decode_body: false`) writes the raw transport bytes and Req never
inflates them. The INPI ratios CSV is served gzipped, so on 2026-08-19 we
wrote 391 MB of gzip to a file named `ratios_inpi_bce.csv`; the line parser
read binary, every row failed `Sirene.parse_ratio/2`, and the run finished
`records: 0`, `status: ok`. That file is still on the box and still starts
`1f 8b 08`; gunzipping it by hand gives exactly the header the parser
expects, so the parser was never the problem. Companies House and Sirene
were untouched only because their payloads are .zip, which servers do not
gzip again.

Cost: `verification_inpi_ratios` is the staging table Sirene reads to attach
French revenue to a company. It has been empty for 27 days, so not one of
Sirene's 136,035 facts has ever carried a revenue figure — the entire reason
that file is downloaded.

Two fixes. `HTTP.download/3` now inflates when the response declares
`content-encoding: gzip`, streamed at 512 KB so a 391 MB → 900 MB payload is
never held whole; the decision is on content-encoding, not magic bytes, so a
source that deliberately fetches a .gz artifact still gets its bytes
untouched. And `Store.effective_status/2` records a run that downloaded
bytes and parsed zero records as an error rather than ok, so the existing
`verify_error` alert fires: succeeding at nothing must not read as
succeeding. Gated on `bytes > 0`, because wikidata and yc are API-backed and
legitimately report zero bytes.

No scheduler change was needed and none was made: INPI is step 1 of the
Sirene run, so it already refreshes on Sirene's monthly cadence. It was
broken, not unscheduled. The 09-18 run will exercise both fixes, and the
zero-record guard means a repeat now emails instead of going quiet.

**Verification looked dead, was on cadence, and nothing would have told us
either way.** The owner read `verification_runs` by hand and found every
registry source 27 days old. Checked: all five scheduled sources were inside
their own cadence (wikidata and yc weekly, last run 09-09 and 09-08;
sec_edgar, companies_house and sirene monthly, all last run 08-19, next due
09-18). Nothing was stuck and nothing had failed. But the alerting could not
have said so, and could not have said the opposite either: `verify_error`
needs a run row with status "error" and `verify_stuck` needs a task still
holding the scheduler, so a source that simply stops being scheduled emits
neither. The data QUANTITY check does not cover it — its three streams are
domains_current, businesses and biz_enrichment, and no verification table is
watched at all, which is worth knowing because "quantity monitoring" is what
the owner reasonably assumed covered this. The error path does work: the 13
failed wikidata runs on 08-26 did email twice.

Fix: `LS.Metrics.verification_freshness/0` reports each scheduled source's
age against `Scheduler.cadence_s/1` (now public, so the cadence and the alert
cannot drift apart), and `LS.Alerts.verify_freshness_band/2` bands it — `:ok`
inside cadence plus a two-day grace, `:warning` past that, `:critical` at
twice cadence or when a source has never completed a run at all. Replayed
against today's real rows it stays silent with 2 to 5.5 days of slack per
source, and would fire on 09-20 if the 09-18 monthly run never happens.

Two things left for the owner to decide, not changed here: `inpi` and
`companies_house_accounts` are not in `LS.Verification.sources/0`, so they
ran once on 08-19 and can never refresh (verification_ch_accounts is frozen
at 3.26M rows and verification_inpi_ratios is empty, so that ingest may never
have produced anything); scheduling them starts month-scale downloads, which
is a bandwidth and disk call.

**The test guard now distinguishes committed tests from uncommitted ones.**
Writing the test above hit the guard shipped this morning: it locked a file
the same session had just created, so a test could not be iterated on while
being written. An uncommitted test is not part of the owner's suite and
`.githooks/pre-commit` already lets new test files through (it refuses only
modify, delete and rename), so the PreToolUse hook now asks `git ls-files`
and blocks only tracked files, failing closed if git cannot answer. Committed
tests are as locked as they were.

**The login page locked the email field for anyone whose browser still
held a session.** The generated auth page made the email input read-only
whenever `current_scope` existed and said only "Re-authenticate to
continue", so the owner, arriving with a stale session, saw a page where
only the password could be typed and read it as a broken login. There was
no earlier fix for this in git; the behaviour dates from the auth
generator (04-06). Now the field is always editable (the session
controller logs in whichever account the credentials belong to, so that
is safe), and a signed-in visitor is told who they are with a dashboard
link and a log-out link. Pinned in a new file,
`login_signed_in_test.exs`; the existing sudo-mode test was left as it
was and still passes.

**Existing tests are now read-only for agents, enforced, not just
written.** Owner's rule after agents rewrote test assertions to fit their
own changes (including four in the 09-07 compaction work). Two layers:
`.claude/hooks/protect-tests.sh` (PreToolUse, registered in
`.claude/settings.json`) denies Edit/Write/MultiEdit/NotebookEdit on an
existing test file and any shell command that could rewrite or delete one
(rm, mv, sed -i, redirects, interpreters, git rm and friends), and
`.githooks/pre-commit` refuses to commit a modified, renamed or deleted
test (`git config core.hooksPath .githooks` per clone). New test files
are always allowed. Consent is the owner creating `.claude/tests-unlock`
(git-ignored) or `TESTS_CHANGE_OK=1` for one commit. Rule text in
CLAUDE.md, "Tests are protected".

## 2026-09-07

**Brand v1: the LS letter box is gone, the "Live list" mark is in.** The
logo is one frozen SVG path (`LSWeb.BrandComponents`, `@mark_path`) and
every favicon, tile, lockup and the share card is generated from the same
path and two colours by `docs/brand/gen_brand_assets.py`. The pack arrived
with `DARK = #0a0e17`; Tailwind `ls-dark` is `#080E1E`, so the assets were
regenerated before install (`brand_test.exs` pins the manifest colour to
the config). `head_icons/1` is shared by `public_root/1` and `root/1`.
Emails deliberately get no logo. Rules in `docs/brand/README.md`.

How it landed: the component, rollout and assets were still an uncommitted
working tree when a concurrent session ran `git add -A` and committed them
inside 1740612 ("An unknown /tech/<slug> is a free 404"), then pushed and
deployed. That commit therefore carries two unrelated changes, plus a stray
`listsignal-brand-pack.zip` removed in the next commit. `git notes show
1740612` has the detail. Lesson for concurrent sessions: stage by path,
never `git add -A`, when another session may have work in the tree.

**Compaction no longer reads the whole history table: the pass folds the
window into the compiled row.** The 09-06 finding stood: with
`domains_history` ordered by domain, `domain IN (touched)` for ~20K domains
hits all 47K granules, so every five-minute pass read 378M rows / 80 GB
(query_log 09-01 to 09-07: mean 218 s rising to 327 s with growth alone,
5-7 GB memory) and the 1190 s ceiling only changed which passes died: two
a day still hit the server's 6 GB cap, and "Ingestion rate: new businesses"
went out at 09-06 12:32 and 18:39 (the 18:00 hour also had three deploys
that SIGKILLed passes mid-flight). The fix is the compactor the 09-06 entry
described and did not build: `LS.Clickhouse.history_rows_sql/2` feeds the
unchanged `argMaxIf` fold from three sources under one UNION ALL, the
window's history rows (partition-pruned, ~1M rows read), each touched
business's newest compiled row replayed as two synthetic history rows (a
"verified" row at last_verified_at holding the 2xx columns, a "latest" row
at as_of holding the rest, status masked when it was 2xx), and the whole
history of the few hundred window domains that could newly qualify.
Measured alone on the box: a five-minute window (a real pass) runs in
32 s, reads 100M rows / 12.8 GB and peaks at 2.4 GB; the 13-minute
reference window runs in 141 s / 21 GB / 4.1 GB against the old form's
369 s / 82 GB on the same window under load. Output on that window: 9,633
rows against the old form's 9,612, every column equal on the 9,609 common
rows except ctl_subdomains ordering (same set, 0 set differences) and the
depth-side columns of rows the enrichment pass touched between the two
runs. Three things found on the way, each now a test: an
unscoped `NOT IN (SELECT domain FROM businesses)` is a 3.3 GB hash set on
a 6 GB server; the 1.5 GB spill setting, right for a rebuild, wrote 628
spill files for 36 MB and made a 44 s fold take 165 s; and blanking
`domain` on the verified row folded 2,082 of 9,633 businesses into an
empty-string group. FINAL on the businesses read is out: 33 s against
10 s on the count probe, and 966 s / 7 GB / killed on the server cap in the
full statement; the newest version is taken by an ordered LIMIT 1 BY, and
two versions sharing as_of with different content occur in 8 of 186,558
sampled domains.
Three rows in 9,612 are no longer refreshed by non-qualifying crawls: they
qualified only through a block flag a later browser render had cleared in
the compiled row, which the fold cannot see; they keep their row and
refresh on the next qualifying crawl. Remaining cost per pass:
the businesses read (all granules, because touched domains land in every
one) and the candidates' older history (85M rows, 23 s on the reference
window); the businesses half would shrink with a smaller
index_granularity, left for a measured follow-up. The 1190 s ceiling stays as headroom until a week of passes
shows the steady state. Live after the deploy: the first calm pass ran
64 s at 2.3 GB; the first catch-up pass over a 30-minute slice ran 208 s
at 5.4 GB, so the catch-up slice is now 600 s (three cheap passes 2 s
apart instead of one that can die on the cap). A five-minute live window
then still ran 336 s at 5.3 GB with 749 spill files: the server default
max_bytes_ratio_before_external_group_by = 0.5 spills past half the cap
whatever the byte threshold says (now 0 for the incremental form), and
that window had 989 candidates against the probe's 349, the pass's one
variable cost. Candidates are now only blocked or 4xx domains with no
classified crawl in the window (a classified 2xx crawl carries every
field; 121 and 31 on those two windows) and capped at 500 a pass.

## 2026-09-07

**Third abuse report, from a bank's CERT: one GET.** Shinhan Financial
Group's security centre reported, through Vultr, a "sophisticated attack"
from sg1 (139.180.191.194) at 17:05:10 KST. Our record: one HTTP GET to
the homepage of shinhangroup.com (106.249.55.48) at 08:05:10 UTC, HTTP 200,
1.3 s, with the declared ListSignalBot user agent, on a site whose
robots.txt allows every agent on `/`; the only other contact with that
network in 30 days was two fetches of shinhantrust.kr on 08-26. A bank's
intrusion detection treats any unknown crawler as an attack and the
report language is a template. Response: the whole Shinhan group is in
`LS.HTTP.NeverContact` (nine domains), and the reply to Vultr states the
single request with its evidence. The pattern across the three reports:
none was about volume; all were single fetches judged by a WAF or IDS on
identity. The honest UA, /bot page, robots.txt compliance and the
never-contact list are the defence; the exposure that remains is any
site whose security team reports on sight.

**Every worker-side revenue estimate has been blind to Tranco and Majestic.**
Found through google.com again: a forced recrawl at 07:00 UTC came back
"$10M-$100M" with an evidence trail of mail records and a cookie banner,
and the compactor took it as the newest estimate over the "$1B+" at 0.95
from 09-04. Workers hold a Tranco bloom (membership only) and no Majestic
table; `LS.Reputation.fill/1` adds the ranks on the master AFTER the
worker computed the estimate, and nothing re-estimated. Measured: of
101,243 ranked domains crawled in the last day with an estimate, 0 carry a
rank in `revenue_evidence`; in `businesses`, 533K of 1.15M ranked rows
still do, from crawls before the bloom change. Two fixes: the master's
Inserter re-runs the estimator after the fill (`Inserter.reestimate/1`),
and the compactor keeps the best-evidenced estimate (argMax on
`(revenue_confidence, enriched_at)`) instead of the newest, so a sparse
recrawl (rank and RDAP lookups served from cache, columns empty in that
row) can no longer replace a rich one. The ~616K degraded rows recover as
their domains are recompacted: history still holds the richer estimate.

**"Search unavailable" on a customer dashboard: a crawler walking invented
/tech/ slugs starved ClickHouse.** 05:15-05:40 UTC: 145 distinct /tech/<slug>
URLs in 25 minutes, slugs that are page titles, not technologies. Each
unknown slug fell through `canonical_tech_name/1` to a capitalised guess
and then `stores_by_tech_full_ilike/2`, a full scan of the 188M-row
`domains_fast` view, uncached because every slug is a new cache key, then
the six distribution queries. 415 concurrent scans of 18-25 minutes, load
average 120 on the 4-core master, every ClickHouse query timing out
(inserts, recrawl, DataCheck, and the explorer, whose failure message is
the one the owner saw). Killed 372 queries by hand, ran a 15-minute kill
loop, and shipped 1740612: a slug the tech directory does not know is a
404 that costs nothing, and the ILIKE fallback is deleted. Lesson, again:
a public page must never let a visitor-chosen string reach a full table
scan; the directory is the contract for what a URL may cost.

**Store pages read a `SELECT *` row by the inserter's column positions.**
`StoreController.parse_store/2` and `Tools.Lookup.parse_row/2` indexed the
domains_current row with `LS.Cluster.Inserter.columns/0`. That list gained
nine columns on 09-06/07 that domains_current does not have (the
email-auth, infrastructure, observation and provenance columns live on
domains_history and businesses only), so every field after dns_cname read
its neighbour: from the 09-06 morning deploy titles rendered as page lists
without an error, and once the shift reached classification_confidence a
float hit decode_html/1 (104 FunctionClauseErrors in ten minutes, found
by the other session at 04:5x UTC). Fix (e4d2fb0): `get_store/1` returns
maps keyed by domains_current's own column order, read once from
system.columns; cached lookup rows keep the inserter order they are built
in; a contract test reads a real row and asserts the title is text. Rule
for next time: a positional row must be zipped with the column list of the
query that produced it, never with a list that happens to look similar.

## 2026-09-06

**The dashboard's depth row is always on screen.** `/dashboard` hid the
whole Depth row (email, hiring, pricing, catalogue, SEO) until a business
model or tech was chosen, so the two filters that apply to every business,
Hiring and SEO, were unreachable from a fresh page. The row now always
shows; the type-specific controls still follow the chosen type
(`LSWeb.ExplorerLive.filter_shape/1`): catalogue and price band only for a
commerce model or platform, published pricing only for SaaS. Switching type
blanks the filters whose control just disappeared
(`prune_hidden_depth/1`), on every path that can change the type (form,
dropdown, tag removal, column clear), so a leftover "min products 10" can
never silently empty a SaaS list. The results table keeps its Products and
Avg $ columns; only the filter controls are gated. Pinned by
`test/ls_web/live/explorer_depth_toolbar_test.exs`.

**Provenance on every row.** `pipeline_version` (git sha at compile time),
`http_fingerprint` (script hosts, generator, server headers, size: the
evidence the detectors read, 2 KB, no raw HTML), `classification_source`
(`heuristic` or `ml:<head version>`) on `domains_history` and folded into
`businesses`; `pipeline_version` on enrichment rows (migration 023). The
motivation was tonight's google.com row: the wrong value could be traced
to a time and a table but the reasoning had to be reconstructed by hand.
`Clickhouse.compact_domains/1` recompacts a named list; the 98 Tranco
top-10K businesses still carrying a mis-linked Wikidata fact were
re-queued for a crawl so the plausibility guard applies through the
rewritten compactor's fast path (8ba7401, the other session's change,
measured 32 s per pass). Wikidata's Google entity (Q95) lists about.google
as its website and carries no revenue statement, so google.com has no
legitimate verified revenue; the estimate ($1B+, 5001+) is the value to
show, and the guard now blanks the mis-linked facts.

**Compaction has always read the entire domains_history table on every
pass, and no filter placement changes that.** Found while chasing why
passes failed continuously after the change-event fix: `system.query_log`
shows every incremental pass since at least 09-05 11:00 reading 376-399M
rows and 50-104 GB, and EXPLAIN shows "Condition: true, Granules
47494/47494" on domains_history. A pass touches 25K-97K domains (discovery
inserts ~5K domains a minute, so any window is tens of thousands of
random keys over 47K granules): no primary-key pruning is possible, and
measured on prod with the real INSERT into a throwaway table, a literal IN
list and an explicit PREWHERE read the same 109 GB (slower, in fact). The
pass alone takes 110-130s; it timed out at 290s, then 590s, only under
contention (concurrent probes, the /top cache warm-up every master deploy
fires, ClickHouse merges), which is the entire history of "compaction
timeouts on bad days", the 09-05 orphaned pass and today's two hours of
staleness. c0a366d moved the filter inside the subselect on the strength
of a 13-second measurement that was a `SELECT count() FROM (...)`
artefact (ClickHouse dropped the unreferenced aggregate columns); the
move is harmless but not a fix, and its commit message overstates it (see
its git note). What holds tonight: the touched set computed once
(3848f0a), the ceiling at 1190s under a 1200s client (c4b0b0b) so a
contended pass finishes instead of failing, and the observation rule at
insert time (`http_observed`, migration 022) because the SQL form over the
body snippet added IO to a pass that had none to spare. The structural fix
is a different compactor: fold the WINDOW's rows into the existing
`businesses` row (last non-empty wins per column) instead of
re-aggregating each touched domain's whole history, which reads the
current month's partition plus one businesses row per domain instead of
the whole table. Not done tonight.

**Change events audited: a stub crawl was recorded as "not present".**
Inventory: 3.8M events in 90 days (tech_removed 1.55M, tech_added 1.36M,
app_removed 502K, app_added 370K, started_hiring 34K). Persistence at 8
weeks (free metric, now in the weekly report as "Signal quality"):
tech_added 86.7%, tech_removed 83.5%, app_removed 84.8%, app_added 78.7%;
63,863 (domain, technology) pairs flapped 3+ times in 90 days (275K events,
7.4%). Sampled 2,000 "started showing" and 1,000 "stopped showing" events
with their crawl history: 13.3% of additions had a before-crawl that was a
stub (224 of 267 under 200 characters of visible text: bot wall served as
200, redirect shell, "Index of /", empty body) and 16.6% of removals had
an after-crawl of the same kind; 6% of additions had been seen in an
earlier crawl and vanished in between (detector variance across edges,
not fixable by this change). Re-fetching the 200-event subset with the
pipeline's own detectors: 84.3% present now; 66.0% both present now AND
absent in a healthy before-crawl (+/- 6.7pp). Fix: `Clickhouse.observed_sql/1`,
one predicate for "this crawl observed the site" (2xx-3xx, not blocked,
200+ characters of visible text, no bot-wall title), used by record_signals,
the signals backfill and the compactor's http_tech/http_apps fold. On the
sampled domains' histories it removes 30.5% of tech events and 40.8% of
flapping pairs while suppressing 0 of the 1,578 clean adoptions. A note on
method: an LLM reading a text fetch cannot verify technographics (WebFetch
strips the script tags the evidence lives in; a Sonnet spot-check called 32
of 40 events "absent" on that basis), so Eval 1 uses the pipeline's own
detectors on a fresh fetch, which cannot see the detector's own systematic
errors; the spot-check did surface two: a WooCommerce plugin and Odoo
detected on Shopify stores (loose signatures, see the counts in the commit).

**Subdomains are now a union, and the depth pass estimates revenue with
everything it knows.** `businesses.ctl_subdomains` used to be the newest
certificate's SAN list; it is now the distinct union over every certificate
in `domains_history` plus the last 90 days of `ctl_sightings` (the ones the
7-day gate suppressed), capped at 300 names, with `ctl_subdomain_count`
following. The expression is written twice in the compactor on purpose: an
alias column would break the positional INSERT list, and a WITH clause is
stripped by the contract test that executes the SELECT alone.

**More DNS that says how big the IT is.** `LS.DNS.Infra`: reverse DNS of the
web host (cached per IP, 300K cap) and the Microsoft records that only exist
with Exchange, Teams federation or Entra/Intune enrolment
(`_autodiscover._tcp`, `_sipfederationtls._tcp` SRV, `enterpriseregistration`
CNAME; MX domains only). Columns `dns_ptr`, `dns_ms_enterprise` (migration
021). The estimator gained `signal_ms_enterprise`, `signal_hosting_ptr`,
`signal_site_size`, `signal_depth` (catalog, hiring).

**Sitemap snapshot.** `LS.Enrichment.Sitemap` reads the sitemap named by the
robots.txt we already fetch (else `/sitemap.xml`), samples up to three child
sitemaps of an index and extrapolates: URL count, product and blog URL
counts, child count, newest lastmod, and a 64-bit simhash of the URL paths
so a restructure becomes a change signal. Full tier only, at most four
requests per business. `sitemap_*` columns on `biz_enrichment` and
`businesses`.

**Depth-pass revenue estimate.** The queue item now carries the 27 columns
the estimator reads (`Clickhouse.estimator_columns/0`), and
`Agent.depth_estimate/2` re-runs the estimator with apps, catalog, sitemap
and jobs on top. Stored as `depth_estimated_*` on `biz_enrichment`; the
compactor prefers it over the discovery-time estimate when present (fold
aliases `d_*`, because an alias equal to a source column inside another
argMaxIf condition is a nested aggregate to ClickHouse, Code 184).

**The classifier sees structure.** `LS.ML.Features.hint/1` renders
platform, apps, mail setup, catalog, jobs and page counts as a short
fixed-vocabulary sentence appended to the text MiniLM embeds, in the
pipeline and in the training embedding script alike, so the head is trained
and served on one shape. Head v3 is trained on the distill v3 teacher
labels once they are complete (in progress, `analysis/distill/`).

**robots.txt cost, measured after 6 hours fleet-wide:** 5,016 of 512,781
HTTP attempts refused (0.98%); 1,250 of the 5,408 refused domains were
already known businesses. Sites that allow only Googlebot are correctly
refused: the group for `*` applies to a declared bot.

**Discovery is gated to one fetch per 7 days, and what it gates is kept.**
`LS.Cluster.CrawlDedup` moved from two 3.5-day blooms (guaranteed 3.5, at
most 7) to eight daily windows of 10M entries (~96MB): a crawled domain is
suppressed for 7 to 8 days, and the recrawl scheduler, which IS the 7-day
schedule, bypasses the gate with `enqueue(data, force: true)`. A suppressed
certificate sighting is no longer discarded: issuer, subdomain count and
subdomains go to the new `ctl_sightings` table (migration 020, 90-day TTL)
from an ETS buffer the CrawlDedup GenServer flushes every 30s. Deliberately
not `domains_history`: `domains_current` is newest-row-wins on it and a
certificate-only row would blank a domain's DNS and HTTP columns. For the
record, pipeline 2 (depth enrichment: catalog, contacts, careers, pricing)
re-runs a business every 30 days (`businesses_needing_enrichment`, "NOT IN
biz_enrichment last 30 DAY"), while pipeline 1's recrawl of the homepage is
7 days for digital business models and 30 for the rest.

**DMARC, BIMI and DKIM are looked up; the DMARC revenue signal had never
fired.** `LS.DNS.EmailAuth` runs in the discovery DNS stage for domains
with MX only: one `_dmarc` query, BIMI only when DMARC enforces, at most two
DKIM selector probes chosen from the MX provider. New columns `dns_dmarc`,
`dns_bimi`, `dns_dkim` on `domains_history` and `businesses`. The
estimator's `signal_dmarc_policy` had scanned the apex TXT, where DMARC
never lives, so it voted "micro" for every domain since it was written; it
now reads the column, and BIMI (trademark + VMC) and DKIM (Microsoft 365
selectors, marketing platforms) are new voters.

**Shopify apps beyond the signature list, and what kind of store.**
`AppDetector` reads theme-app-extension handles generically from
`cdn.shopify.com/extensions/<id>/<handle>-<version>/` (every extension-based
app, not only the 135 domains on the list), app-proxy pages (`/apps/...`),
and HubSpot hub loaders (Forms, CTA, Chat, Meetings, Ads, CMS). The depth
pass (`Agent.deep_apps/5`) scans the homepage, the secondary pages and the
first product page of Shopify stores, and reads theme, theme store id,
currency, locale count and a Plus hint from `window.Shopify`
(`LS.Enrichment.ShopifyStore`). `biz_enrichment.apps_deep` is unioned into
`businesses.http_apps` by the compactor; `shop_*` are new columns.

**google.com was a "<$1M, 51-500 people" company.** Several Wikidata items
list google.com as their official website (a school founded in 1544 among
them; Google LLC itself was not in the fetched set), the compactor's
`LIMIT 1 BY domain, fact, source` picked one arbitrarily, and the store page
prefers a verified fact over the estimate. Two fixes: among same-source
candidates the largest value now wins (a subsidiary is never bigger than
its parent), and a verified fact that contradicts a Tranco top-10K rank
(revenue under $10M, headcount under 50) is blanked at compaction. Both
apply to rows as they are recompacted; run `Compactor.rebuild_sharded/1`
to sweep the existing table. `data_contract_test` pins the invariant.

**ClickHouse's own log writer was wedged for 15 days, burning one core.**
The 08-22 03:23 UTC disk-full event (the backup-dir pile-up cleaned on
08-24) hit ClickHouse's main log stream mid-line. The disk was freed, the
stream never recovered: every message after that threw "File access error"
inside the log channel and the exception plus a 25-frame stack trace went to
stderr, so journald received millions of lines per minute and answered with
"Suppressed ~6M messages / 30s". sar shows the cost: system CPU 6-7% and
idle 51-61% on 08-20/21, then system 21-22% and idle 15-24% every day
through 09-06; journald alone sat at 60-93% of a core, and the 4G journal
only held ~35h of history because it was full of this noise. Nothing in the
app saw it: the file was writable, ClickHouse answered queries, the site
was up. Found on 09-06 while reading the restart journal by eye. Fixed by
`systemctl restart clickhouse-server` at 04:42 UTC (main log writes again,
zero suppressed messages after). Prevention still owed: a Sentinel check
that the ClickHouse main log mtime moves while the server runs, or that
journald reports no suppression, so a wedged logger is an email and not a
15-day silent tax. Unrelated to the 02:30 restart below, which is memory
inside the BEAM.

**The master's daily restart, root-caused and removed: cache eviction copied
the 5M-row CT cache into every poller worker at once.** The forensics trap
(watch-zone snapshots to `ops_memory_snapshots`, shipped 09-05) caught the
09-06 02:30 spike: `processes` went 429 MB to 9,894 MB in 38 s, held by 14
anonymous boot-time processes at 200-620 MB each, with `ctl_cache` at
exactly 5,000,000 rows. Those pids are `LS.CTL.Poller`'s spawn_link'd
workers, and `LS.Cache.evict_to/3` did `:ets.tab2list` + `Enum.sort_by` on
the whole table inside whichever process inserted the entry that crossed
the cap; ~28 workers cross it within the same second. The snapshot
timeline shows the sawtooth: the 6-hourly TTL sweep trims the cache to
~1.5M, inflow refills it at ~400K/h, and whenever it reaches 5M before the
next sweep the BEAM blows up (09-03 19:19 at 5.0M rows, 09-06 02:30 at 5.0M
rows; 14 watchdog restarts since 08-21). Nothing in ClickHouse: no query in
either spike window returned more than 5 MB. Fix (commit below): eviction
samples 20K rows for the age cutoff, deletes with `:ets.select_delete`
(inside ETS, nothing copied), and is single-flight per table; ties at the
cutoff second are trimmed by count so a burst cannot empty a table.
`cache_bounds_test.exs` runs a 400K-row eviction under a 16 MB heap cap.
Same change: `CacheSnapshot` reads the CT cache with a limited select
instead of tab2list + take (its GenServer sat at 292 MB, 825 MB during the
spike), forensics now records where each top process is executing
(`at`), and the disk early warning is sustained-only (two ticks) because
ClickHouse merges of the 59 GB history table legitimately borrow tens of GB
for 10-20 minutes several times a day.

**robots.txt is honoured, fleet-wide.** `/bot` promised "add a Disallow and
ListSignalBot will not visit again" while no code read robots.txt.
`LS.HTTP.Robots` (RFC 9309 groups, longest-match, wildcards, 24h cache,
hostile-input bounded) gates `Client.fetch/3`, so discovery, recrawl,
secondary pages, ATS boards and `fetch_url` all consult it, and
`Browser.render/2` refuses too: the camoufox lane is not a way around an
opt-out. A refusal is recorded as `http_error = robots_disallow`, which
`stale_domains` and both enrichment lanes exclude. Cost: one small extra
request per crawled domain-day, through the same politeness limiter.

**Disk: master alerts were merges, opsbloc was full.** Master sits at 69%
of 361 GB between merges and 78-81% during them; the alert fired per merge.
Real waste found: 12.4 GB of ClickHouse system logs disabled on 07-26 but
never dropped (`trace_log` 8.2 GB), 8 x 7.3 GB product archives (58 GB;
retention was chosen when they were 1.6 GB), and opsbloc holding every
product archive twice (`backup.sh` ships to `/root/ls-backups`,
`offsite_backup.sh` to `/root/listsignal-offsite`) until its 120 GB disk hit
100% and Umami's Postgres dropped into recovery. Retention cut to 4 local /
3 offsite, the duplicate shipper retired, and the laptop pull
(`devops/listsignal/laptop/pull_backup.py`) is now the deep copy.

## 2026-09-04

**Second Vultr abuse report in a week; crawler identity overhauled.** Report
named www.xayann-services.com: two requests to `/`, 6h13m apart, from ny1
and dal2, both 503'd by the WAF, flagged as "Honey Pot verification / Rogue
User-Agent identification". Matched our records to the second. Root cause
is structural, not volume: (1) the HTTP lane rotated six fake desktop
Chrome/Firefox UAs from a client that cannot pass a JS challenge, which is
the exact fingerprint of malware to a WAF; (2) `stale_domains` re-selected
WAF-blocked domains on schedule forever — 2.64M domains sat at 403/429/503
(2.05M/388K/206K), each re-hit from a rotating IP; (3) 217K domains were
crawled twice ~6h apart on 09-03 alone (separate follow-up: the CTL dedup
cache holds ~1h of inflow at 1,400/s, so multi-log cert entries re-enqueue;
not fixed in this change). Fixes shipped together: honest
`ListSignalBot/1.0 (+https://listsignal.com/bot)` UA with a public
transparency/opt-out page at /bot; blocked statuses excluded from plain-HTTP
recrawl (the camoufox lane, a real browser that passes challenges, keeps
them); and `LS.HTTP.NeverContact`, a permanent blocklist of abuse-reporting
domains enforced in `Client.fetch/3` and `Browser.render/2` — the two choke
points every engine goes through. Expected trade-off: some sites 403 a
declared bot that tolerated a fake browser; those now exit the rotation
after one clean refusal, which is the defensible behavior. Measure the
200-rate before/after and log it here.

**Same day, the duplicate-crawl waste got its fix: `LS.Cluster.CrawlDedup`.**
Two rotating 50M-entry blooms (114MB total, 3.5-day rotation, suppression
window 3.5-7 days) consulted by `WorkQueue.enqueue/1`; entries expire by
day 7 so the weekly recrawl tier always passes, and the requeue path
bypasses it by construction (direct ETS insert). Fails open, backfills the
last 24h from ClickHouse in 16 shards after every restart. Also: 503 joined
401/403 as a browser-lane wall (`enrichment_lane_filter`,
`Agent.needs_browser?`), while 429 stayed OUT of every exclusion on the
2026-08-02 lesson: rate limiting is patience, not a wall, and the
regression suite caught exactly that mistake in review before it shipped —
the first draft wrongly excluded 429 from recrawl and routed it to the
browser lane, which would have silently lost 388K domains and drowned the
camoufox bucket again.

## 2026-08-31

**`NodeResources.local/0` forked `systemctl` twice per erpc poll, tipping
already-thrashing workers into false "unmonitored" alerts.** `restart_info`
was called once per field (`:result`, `:count`), each shelling out to
`systemctl show` separately, even though one call returns both. Forking is
the slow path under real memory pressure (swap-in page faults), so the
redundant fork made the master's 3s `erpc` timeout more likely to trip on a
node that was already thrashing — turning one real `mem_pressure` event
into a second, confusing "node unmonitored" alert. `unmonitored` and
`mem_pressure` alerts clustered in the same windows all day (13:34-19:05,
22:20-01:50). Fixed to one `systemctl` call
(`lib/ls/ops/node_resources.ex`); deployed fleet-wide.

**Real thrashing, not a leak: dual-profile enrichment concurrency was tuned
against CPU, never against memory.** chi1 measured 4.5GB in swap on a 3.8GB
box (more swapped than the box physically has). No single runaway process —
BEAM 752MB, camoufox sidecar 220MB, unbound 268MB — the swap comes from
bursty `LS_ENRICH_CONCURRENCY=10` (2026-08 tuning was against load: 12
caused load 13-15, never re-measured against RAM after the camoufox sidecar
landed, exactly as flagged in `fleet.conf`'s own comment). Cut to 6.
Post-cut throughput held at 20,650/h, above the prior 24h average of
19,895/h — free win, no backlog cost.

**`apply_profile.sh` silently skipped 4 of 9 dual nodes for weeks.**
sg2/par2/dal1/dal2 carry inline `# 2026-08-25: ...` history notes in
`fleet.conf` after their profile field. The fd3 read never stripped
trailing comments, so `$profile` picked up the whole comment text,
`profile_env` hit its `unknown profile` branch, and `|| continue` skipped
the node — with no error surfaced anywhere. Those 4 had been stuck at
`LS_ENRICH_CONCURRENCY=12` (the value already known to cause CPU load
13-15) through every prior "tuned to 10" change. Found via a dry run.
Fixed by stripping `#.*` before the read (devops repo,
`listsignal/apply_profile.sh`).

**Backfilled the cut capacity: chi3/ny3 resized 1c/2G -> 2c/4G, moved to
the dual profile.** syd1 and sg1 held back — syd1 has a documented chronic
outbound TLS/RDAP degradation unrelated to compute, a weak multiplier for
enrichment specifically; sg1 is healthy but held pending a longer post-cut
throughput read before spending more.

## 2026-08-27

**Common Crawl probe: not worth a pipeline for our population.** Sampled 150
businesses with MX but no email (population 3.55M) against CC-MAIN-2026-34
plus two older indexes. CC covers only 24% of them: our edge is precisely the
fresh, small tail CC does not visit. Funnel: 150 sampled, 37 in CC, 13 with a
contact-like page, 5 yielding an email we lack (3.3%). Careers, team, login
and pricing pages: 0-2 of 150. First-crawl date as an age substitute for the
2.85M businesses on registries that publish no creation date: 28% get a bound
but three quarters of those are 2026 first-crawls we already know from CT, so
only ~7.6% gain a real age. Better levers: crawl /about ourselves for the
no-email subset (we reach 100% of them, CC reaches 24%), and use first
certificate date from CT history for age on .de/.it/.ch/.com.au.

**RDAP: failures were cached as done for 90 days.** 47.9% of businesses had no
creation date. 3.74M of the 7.34M missing are on TLDs where RDAP answers
(.com sat at 63.5%) and were frozen by the worker error branch writing to the
90-day done-cache on ANY failure; recrawls saw a hit and never retried. Fixed;
the gap now closes with each recrawl wave. The other 2.85M are structural:
DENIC, .it, .ch, .com.au publish no date via RDAP, and no pipeline change can
conjure one.

**Country attribution was 62.8% correct and is now 76.7%, with 2.15M
unsupportable labels withdrawn.** A customer found a Nashville nurse-triage
service (`intellatriage.com`) in a list of French companies. Three more
followed: `eapc-us.com`, `geteino.com` and `tryeino.com`, all English-language
with no legal page, French only because they sit on OVH. And `knowunity.fr`,
a Berlin company carrying German VAT `DE326705352` on its own site.

Measured on 566 live generic-TLD sites, scored against evidence the businesses
print about themselves (VAT and registration numbers, schema.org
`addressCountry`, dialling prefixes):

| signal | fired | correct | precision |
|---|---:|---:|---:|
| page evidence (cross-validated) | 35 | 30 | 85.7% |
| language to country | 19 | 14 | 73.7% |
| BGP with the old infra filter | 35 | 20 | 57.1% |
| the whole rule as it stood | 43 | 27 | 62.8% |

Two results overturned the assumptions the module was built on. **Language is
more accurate than BGP**, so it was not demoted below it, contrary to the
advice given before measuring. And the BGP failures were nearly all ordinary
hosting the `@infra_asn_markers` list did not name: Hostinger alone produced
7 wrong answers, with GoDaddy, Hetzner, dogado and eTOP behind it. GoDaddy
also failed to match at all, because ASN org strings hyphenate inconsistently
and `AS-26496-GO-DADDY-COM-LLC` does not contain `godaddy`. Punctuation is now
stripped before matching, in both implementations.

Also removed: `es`, `pt`, `ar`, `hi`, `bn`, `ta`, `te` and `sco` from the
language map. Each named ONE country for a language spoken across many, so
Spanish named Spain for a Mexican business. Scored with page evidence withheld
so it is never measured against itself, the rules alone went from 62.8% to
**76.7%** and halved the wrong rows, 16 to 7.

**The RDAP tier had been dead since it was written.** The crawler fetches the
registrant country (`LS.RDAP.Client.find_registrant_country/1`) and `infer/5`
accepts it, but it was never given a column, and the compactor recomputes
`inferred_country` from stored columns on every pass via `sql_expr/4`, which
had no RDAP argument. So the value was used once at crawl time and discarded
within minutes. Migration 018 gives it a column, along with
`http_country_evidence` from the new `LS.HTTP.CountryEvidence`. The contract
test that keeps the Elixir and SQL paths in lockstep was itself passing
`_rdap` and dropping it, so the tier was untested on the SQL side too; it now
passes every input to both.

Fleet-wide projection over 13.0M live businesses: 9.34M labelled before, 7.19M
after, **2,150,661 withdrawn** and 118,776 reassigned. Coverage falls from
71.8% to 55.3% and that is the point, the same trade made on 2026-08-06.
Coverage returns as recrawl fills the two new columns.


**Workers hold Tranco as a bloom filter.** `tranco_ranks` was 402MB of a 675MB
BEAM on nodes with 1,968MB total, and it existed to answer one question:
`LS.HTTP.DomainFilter` asks whether a domain is ranked and bypasses the
TLD/MX/SPF heuristics when it is (worth ~150K domains per 1.5 days). Workers
now keep a 4.9MB bloom filter for that test and the master fills `tranco_rank`
from its own copy, as it already does for `majestic_rank`. Verified on prod:
zero false negatives across 300 sampled ranked domains, 1.1% false positives,
BEAM 675MB to 236MB. Bloom filters have no false negatives, so the only cost
is crawling a domain we would have skipped, which is the direction the filter
already errs in. Both Tranco and Majestic remain on every `businesses` record
and both still drive the enrichment tier and ordering: Tranco measures
traffic, Majestic measures link authority.

**Public copy reads as human-written, enforced by a test.** Em dashes, en
dashes, curly quotes and ellipsis characters removed from every page template
and every string that goes out by email. `test/ls_web/human_copy_test.exs`
fails if they come back. Style notes in a document get forgotten by the next
session; a failing test does not.

**Master outage 07:30-07:46 local, the fourth of its kind.** The BEAM's
anonymous memory passed the 6G cgroup soft limit; with `MemorySwapMax=0` the
kernel had nothing to reclaim, so it throttled the process until it stalled
for 2.5 minutes with no log output at all. Finch's ClickHouse pool exhausted,
Erlang `global` disconnected all 14 workers, and the watchdog restarted it.
Two fixes: background ClickHouse work (compaction, `OPTIMIZE FINAL`, signal
recording) moved to its own small `LS.Finch.CHBackground` pool so a 110-second
compaction can never hold connections the web tier needs; and a watchdog
restart is now a **critical alert**, because the previous three occurrences
were silent and silence read as uptime. Limits raised to 9G/11G to match the
post-CT-v2 working set. See `listsignal-master-stall-outages` in memory and
`devops/listsignal/systemd/20-memory.conf`.

**Reference data lives once.** Workers loaded Tranco (403MB) *and* Majestic
(101MB) into ETS on nodes with 1,968MB total. Majestic is only ever an output
column, so the master backfills it (`LS.Reputation.fill/1`); Tranco stays on
workers because `LS.HTTP.DomainFilter` uses it as a crawl bypass worth ~150K
domains per 1.5 days. Measured alternative for Tranco membership: a bloom
filter is 4.9MB versus 402MB, and 0.09us versus 3.16us on misses.

**Crawler caches bounded by size, not only TTL.** `LS.Cache`'s http/bgp/rdap
tables were bounded only by their TTL (14/14/90 days), so nothing was evicted
until an entry was two weeks old: ~1.7GB of ETS on 2-4GB nodes. Now capped at
a share of each node's own RAM with oldest-first eviction, which keeps the
recent window politeness depends on.

## 2026-08-26

**Monitoring covered 2 of 14 nodes and nobody could tell.** `LS.Ops.NodeResources`
was `:undef` on every worker that had been restarted but never re-deployed, so
`Metrics.node_resources/0` silently dropped them. `Metrics.unmonitored_nodes/0`
now alerts on the blind spot itself. **Restarting is not deploying.**

**Wikidata verification had been dead for days.** `year/1` took the first four
characters of any date and `String.to_integer/1` raised on `"unknown value"`,
aborting the whole source after 22 seconds while every other source reported ok.

## 2026-08-25

**CT ingestion v2.** Precertificates were skipped entirely (most CAs, Let's
Encrypt included, log nothing else), only the first SAN of each certificate was
read, and the Static CT API was unsupported. Inflow went from ~210 to ~1,400
domains/second. Sources are now derived from Chrome's log list and reconciled
every 6 hours rather than hand-maintained.

**Page caches persist across deploys** (`LS.CacheSnapshot`), because caching
cut ClickHouse read CPU from 13.7 cores to 0.86 and thereby made every restart
a cold start. Boot order versus `LSWeb.Endpoint` is load-bearing and pinned by
a test.
