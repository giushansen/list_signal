-- ═══════════════════════════════════════════════════════════════════════════
-- ListSignal ClickHouse schema — AUTHORITATIVE, generated from production.
--
--   Regenerate:  bash clickhouse/dump_schema.sh > clickhouse/schema.sql
--   Last dumped: 2026-10-01
--   Source:      root@45.63.7.58
--
-- Read docs/data-model-standards.md for the naming rules and
-- docs/architecture.md for how the tables fit together. In short:
--
--   LOGS (append-only)       enrich_log ──MV──> domains ──view──> domains_fast
--                            http_deep_log · ctl_log · verified_log · http_pages
--                            plus the persistent `platforms` registry
--   CURRENT STATE            http_deep_state · http_contacts · hr_jobs
--                            · http_deep_prices · shop_products · shop_collections
--                            · news_items · tech_catalog
--   COMPACTED PRODUCT        businesses          (folded every 5 min)
--   CHANGES                  changes_log         (one row per change of a tracked column)
--   ANALYTICS                daily_* + their mv_daily_* triggers
--
-- This file DOCUMENTS the live schema; it is not applied on deploy. Pending
-- changes live in clickhouse/migrations/ and are applied during a deploy
-- window, then dumped back here. If a migration listed there is absent from
-- this dump, it has not been applied to production yet.
--
-- Views are dumped too. bak_* tables are migration safety copies awaiting the
-- owner's drop decision.
-- ═══════════════════════════════════════════════════════════════════════════

-- ═══ bf1_class ═══
CREATE TABLE ls.bf1_class
(
    `domain` String,
    `bm` String,
    `conf` Float32
)
ENGINE = Join(ANY, LEFT, domain)
;

-- ═══ bf1_junk ═══
CREATE TABLE ls.bf1_junk
(
    `domain` String,
    `j` String
)
ENGINE = Join(ANY, LEFT, domain)
;

-- ═══ bf1_rev ═══
CREATE TABLE ls.bf1_rev
(
    `domain` String,
    `r` String,
    `conf` Float32
)
ENGINE = Join(ANY, LEFT, domain)
;

-- ═══ mv_daily_blocked ═══
CREATE MATERIALIZED VIEW ls.mv_daily_blocked TO ls.daily_blocked
(
    `day` Date,
    `vendor` LowCardinality(String),
    `cnt` UInt64
)
AS SELECT
    toDate(enriched_at) AS day,
    http_blocked AS vendor,
    count() AS cnt
FROM ls.enrich_log
WHERE http_blocked != ''
GROUP BY
    day,
    vendor
;

-- ═══ mv_daily_country ═══
CREATE MATERIALIZED VIEW ls.mv_daily_country TO ls.daily_country
(
    `day` Date,
    `country` LowCardinality(String),
    `cnt` UInt64
)
AS SELECT
    toDate(enriched_at) AS day,
    inferred_country AS country,
    count() AS cnt
FROM ls.enrich_log
WHERE inferred_country != ''
GROUP BY
    day,
    country
;

-- ═══ mv_daily_real_businesses ═══
CREATE MATERIALIZED VIEW ls.mv_daily_real_businesses TO ls.daily_real_businesses
(
    `day` Date,
    `cnt` UInt64
)
AS SELECT
    toDate(enriched_at) AS day,
    count() AS cnt
FROM ls.enrich_log
WHERE (dns_mx != '') AND (industry != '')
GROUP BY day
;

-- ═══ mv_daily_stats ═══
CREATE MATERIALIZED VIEW ls.mv_daily_stats TO ls.daily_stats
(
    `day` Date,
    `rows_enriched` UInt64
)
AS SELECT
    toDate(enriched_at) AS day,
    count() AS rows_enriched
FROM ls.enrich_log
GROUP BY day
;

-- ═══ mv_daily_tech ═══
CREATE MATERIALIZED VIEW ls.mv_daily_tech TO ls.daily_tech
(
    `day` Date,
    `tech` String,
    `cnt` UInt64
)
AS SELECT
    toDate(enriched_at) AS day,
    arrayJoin(splitByChar('|', http_tech)) AS tech,
    count() AS cnt
FROM ls.enrich_log
WHERE http_tech != ''
GROUP BY
    day,
    tech
;

-- ═══ mv_domains ═══
CREATE MATERIALIZED VIEW ls.mv_domains TO ls.domains
(
    `enriched_at` DateTime,
    `worker` LowCardinality(String),
    `domain` String,
    `ctl_tld` LowCardinality(String),
    `ctl_issuer` LowCardinality(String),
    `ctl_subdomain_count` Nullable(Int32),
    `ctl_subdomains` String,
    `dns_a` String,
    `dns_aaaa` String,
    `dns_mx` String,
    `dns_txt` String,
    `dns_cname` String,
    `http_status` Nullable(Int32),
    `http_response_time` Nullable(Int32),
    `http_blocked` LowCardinality(String),
    `http_content_type` LowCardinality(String),
    `http_tech` String,
    `http_apps` String,
    `http_language` LowCardinality(String),
    `http_title` String,
    `http_meta_description` String,
    `http_pages` String,
    `http_emails` String,
    `http_error` LowCardinality(String),
    `http_h1` String,
    `http_body_snippet` String,
    `business_model` LowCardinality(String),
    `industry` LowCardinality(String),
    `classification_confidence` Nullable(Float32),
    `http_schema_type` LowCardinality(String),
    `http_og_type` LowCardinality(String),
    `bgp_ip` String,
    `bgp_asn_number` LowCardinality(String),
    `bgp_asn_org` LowCardinality(String),
    `bgp_asn_country` LowCardinality(String),
    `bgp_asn_prefix` String,
    `inferred_country` LowCardinality(String),
    `rdap_domain_created_at` Nullable(DateTime),
    `rdap_domain_expires_at` Nullable(DateTime),
    `rdap_domain_updated_at` Nullable(DateTime),
    `rdap_registrar` LowCardinality(String),
    `rdap_registrar_iana_id` LowCardinality(String),
    `rdap_nameservers` String,
    `rdap_status` String,
    `rdap_error` LowCardinality(String),
    `tranco_rank` Nullable(Int32),
    `majestic_rank` Nullable(Int32),
    `majestic_ref_subnets` Nullable(Int32),
    `is_malware` LowCardinality(String),
    `is_phishing` LowCardinality(String),
    `is_disposable_email` LowCardinality(String),
    `is_junk` LowCardinality(String),
    `estimated_revenue` LowCardinality(String),
    `estimated_employees` LowCardinality(String),
    `revenue_confidence` Nullable(Float32),
    `revenue_evidence` String
)
AS SELECT
    enriched_at,
    worker,
    domain,
    ctl_tld,
    ctl_issuer,
    ctl_subdomain_count,
    ctl_subdomains,
    dns_a,
    dns_aaaa,
    dns_mx,
    dns_txt,
    dns_cname,
    http_status,
    http_response_time,
    http_blocked,
    http_content_type,
    http_tech,
    http_apps,
    http_language,
    http_title,
    http_meta_description,
    http_pages,
    http_emails,
    http_error,
    http_h1,
    http_body_snippet,
    business_model,
    industry,
    classification_confidence,
    http_schema_type,
    http_og_type,
    bgp_ip,
    bgp_asn_number,
    bgp_asn_org,
    bgp_asn_country,
    bgp_asn_prefix,
    inferred_country,
    rdap_domain_created_at,
    rdap_domain_expires_at,
    rdap_domain_updated_at,
    rdap_registrar,
    rdap_registrar_iana_id,
    rdap_nameservers,
    rdap_status,
    rdap_error,
    tranco_rank,
    majestic_rank,
    majestic_ref_subnets,
    is_malware,
    is_phishing,
    is_disposable_email,
    is_junk,
    estimated_revenue,
    estimated_employees,
    revenue_confidence,
    revenue_evidence
FROM ls.enrich_log
;

-- ═══ tmp_exclude ═══
CREATE TABLE ls.tmp_exclude
(
    `domain` String
)
ENGINE = Memory
;

-- ═══ tmp_sig_domains ═══
CREATE TABLE ls.tmp_sig_domains
(
    `domain` String
)
ENGINE = Memory
;

-- ═══ api_request_log ═══
CREATE TABLE ls.api_request_log
(
    `ts` DateTime DEFAULT now(),
    `user_id` String,
    `email` String,
    `plan` LowCardinality(String),
    `key_prefix` String,
    `surface` LowCardinality(String),
    `endpoint` LowCardinality(String),
    `target` String,
    `filters` String,
    `result_count` UInt32 DEFAULT 0
)
ENGINE = MergeTree
ORDER BY (ts)
TTL ts + toIntervalYear(2)
SETTINGS index_granularity = 8192
;

-- ═══ bak_nxfix_20260730 ═══
CREATE TABLE ls.bak_nxfix_20260730
(
    `src` String,
    `domain` String,
    `enriched_at` DateTime,
    `worker` LowCardinality(String),
    `http_error` LowCardinality(String)
)
ENGINE = MergeTree
ORDER BY (src, domain, enriched_at)
SETTINGS index_granularity = 8192
;

-- ═══ ctl_log ═══
CREATE TABLE ls.ctl_log
(
    `domain` String,
    `seen_at` DateTime,
    `ctl_tld` LowCardinality(String),
    `ctl_issuer` LowCardinality(String),
    `ctl_subdomain_count` UInt16,
    `ctl_subdomains` String
)
ENGINE = MergeTree
ORDER BY (domain, seen_at)
TTL seen_at + toIntervalDay(90)
SETTINGS index_granularity = 8192
;

-- ═══ enrich_log ═══
CREATE TABLE ls.enrich_log
(
    `enriched_at` DateTime DEFAULT now(),
    `worker` LowCardinality(String) DEFAULT '',
    `domain` String,
    `ctl_tld` LowCardinality(String) DEFAULT '',
    `ctl_issuer` LowCardinality(String) DEFAULT '',
    `ctl_subdomain_count` Nullable(Int32),
    `ctl_subdomains` String DEFAULT '',
    `dns_a` String DEFAULT '',
    `dns_aaaa` String DEFAULT '',
    `dns_mx` String DEFAULT '',
    `dns_txt` String DEFAULT '',
    `dns_cname` String DEFAULT '',
    `http_status` Nullable(Int32),
    `http_response_time` Nullable(Int32),
    `http_blocked` LowCardinality(String) DEFAULT '',
    `http_content_type` LowCardinality(String) DEFAULT '',
    `http_tech` String DEFAULT '',
    `http_apps` String DEFAULT '',
    `http_language` LowCardinality(String) DEFAULT '',
    `http_title` String DEFAULT '',
    `http_meta_description` String DEFAULT '',
    `http_pages` String DEFAULT '',
    `http_emails` String DEFAULT '',
    `http_error` LowCardinality(String) DEFAULT '',
    `http_h1` String DEFAULT '',
    `http_body_snippet` String DEFAULT '',
    `business_model` LowCardinality(String) DEFAULT '',
    `industry` LowCardinality(String) DEFAULT '',
    `classification_confidence` Nullable(Float32),
    `http_schema_type` LowCardinality(String) DEFAULT '',
    `http_og_type` LowCardinality(String) DEFAULT '',
    `bgp_ip` String DEFAULT '',
    `bgp_asn_number` LowCardinality(String) DEFAULT '',
    `bgp_asn_org` LowCardinality(String) DEFAULT '',
    `bgp_asn_country` LowCardinality(String) DEFAULT '',
    `bgp_asn_prefix` String DEFAULT '',
    `inferred_country` LowCardinality(String) DEFAULT '',
    `rdap_domain_created_at` Nullable(DateTime),
    `rdap_domain_expires_at` Nullable(DateTime),
    `rdap_domain_updated_at` Nullable(DateTime),
    `rdap_registrar` LowCardinality(String) DEFAULT '',
    `rdap_registrar_iana_id` LowCardinality(String) DEFAULT '',
    `rdap_nameservers` String DEFAULT '',
    `rdap_status` String DEFAULT '',
    `rdap_error` LowCardinality(String) DEFAULT '',
    `tranco_rank` Nullable(Int32),
    `majestic_rank` Nullable(Int32),
    `majestic_ref_subnets` Nullable(Int32),
    `is_malware` LowCardinality(String) DEFAULT '',
    `is_phishing` LowCardinality(String) DEFAULT '',
    `is_disposable_email` LowCardinality(String) DEFAULT '',
    `is_junk` LowCardinality(String) DEFAULT '',
    `estimated_revenue` LowCardinality(String) DEFAULT '',
    `estimated_employees` LowCardinality(String) DEFAULT '',
    `revenue_confidence` Nullable(Float32),
    `revenue_evidence` String DEFAULT '',
    `http_country_evidence` LowCardinality(String) DEFAULT '',
    `http_country_evidence_src` LowCardinality(String) DEFAULT '',
    `rdap_registrant_country` LowCardinality(String) DEFAULT '',
    `dns_dmarc` LowCardinality(String) DEFAULT '',
    `dns_bimi` String DEFAULT '',
    `dns_dkim` LowCardinality(String) DEFAULT '',
    `dns_ptr` String DEFAULT '',
    `dns_ms_enterprise` LowCardinality(String) DEFAULT '',
    `http_observed` UInt8 DEFAULT 1,
    `http_fingerprint` String DEFAULT '',
    `pipeline_version` LowCardinality(String) DEFAULT '',
    `classification_source` LowCardinality(String) DEFAULT '',
    `http_phone` String DEFAULT '',
    `http_address` String DEFAULT '',
    `http_social_links` String DEFAULT '',
    `http_company_id` String DEFAULT '',
    `http_nav_links` String DEFAULT '',
    `http_shopify_app_handles` String DEFAULT '',
    `http_etag` String DEFAULT '',
    `http_last_modified` String DEFAULT '',
    `http_body_simhash` UInt64 DEFAULT 0
)
ENGINE = MergeTree
PARTITION BY toYYYYMM(enriched_at)
ORDER BY (domain, enriched_at)
TTL enriched_at + toIntervalDay(365)
SETTINGS index_granularity = 8192
;

-- ═══ http_deep_fetch_log ═══
CREATE TABLE ls.http_deep_fetch_log
(
    `domain` String,
    `page_kind` LowCardinality(String),
    `path` String,
    `outcome` LowCardinality(String),
    `status` Int32 DEFAULT 0,
    `elapsed_ms` UInt32 DEFAULT 0,
    `seen_at` DateTime
)
ENGINE = MergeTree
ORDER BY (domain, seen_at, page_kind)
TTL seen_at + toIntervalDay(90)
SETTINGS index_granularity = 8192
;

-- ═══ http_deep_log ═══
CREATE TABLE ls.http_deep_log
(
    `domain` String,
    `enriched_at` DateTime,
    `render_engine` LowCardinality(String),
    `product_count` Nullable(UInt32),
    `price_min` Nullable(Float32),
    `price_avg` Nullable(Float32),
    `price_max` Nullable(Float32),
    `new_products_30d` Nullable(UInt32),
    `last_product_at` Nullable(DateTime),
    `oos_ratio` Nullable(Float32),
    `discount_depth` Nullable(Float32),
    `vendor_count` Nullable(UInt32),
    `catalog_age_days` Nullable(UInt32),
    `product_types` String,
    `job_count` Nullable(UInt16),
    `ats_platform` LowCardinality(String),
    `job_departments` String,
    `job_locations` String,
    `seo_score` Nullable(UInt8),
    `seo_issues` String,
    `seo_word_count` Nullable(UInt32),
    `seo_alt_ratio` Nullable(Float32),
    `perf_lcp_ms` Nullable(UInt32),
    `perf_cls` Nullable(Float32),
    `perf_ttfb_ms` Nullable(UInt32),
    `about_text` String,
    `mission` String,
    `hq_location` String,
    `job_locations_top` String,
    `positions_overview` String,
    `apps_deep` String DEFAULT '',
    `shop_theme` LowCardinality(String) DEFAULT '',
    `shop_theme_store_id` Nullable(UInt32),
    `shop_currency` LowCardinality(String) DEFAULT '',
    `shop_locales` Nullable(UInt8),
    `shopify_plus` Nullable(UInt8),
    `sitemap_urls` Nullable(UInt32),
    `sitemap_products` Nullable(UInt32),
    `sitemap_blog` Nullable(UInt32),
    `sitemap_children` Nullable(UInt16),
    `sitemap_lastmod` Nullable(DateTime),
    `sitemap_hash` Nullable(UInt64),
    `depth_estimated_revenue` LowCardinality(String) DEFAULT '',
    `depth_estimated_employees` LowCardinality(String) DEFAULT '',
    `depth_revenue_confidence` Nullable(Float32),
    `depth_revenue_evidence` String DEFAULT '',
    `pipeline_version` LowCardinality(String) DEFAULT ''
)
ENGINE = MergeTree
ORDER BY (domain, enriched_at)
TTL enriched_at + toIntervalDay(365)
SETTINGS index_granularity = 8192
;

-- ═══ ops_email_log ═══
CREATE TABLE ls.ops_email_log
(
    `key` LowCardinality(String),
    `sent_at` DateTime,
    `subject` String
)
ENGINE = MergeTree
ORDER BY (key, sent_at)
TTL sent_at + toIntervalDay(180)
SETTINGS index_granularity = 8192
;

-- ═══ ops_memory_snapshots ═══
CREATE TABLE ls.ops_memory_snapshots
(
    `node` LowCardinality(String),
    `at` DateTime,
    `self_rss_mb` UInt32,
    `erlang_total_mb` UInt32,
    `native_gap_mb` Int32,
    `processes_mb` UInt32,
    `ets_mb` UInt32,
    `binary_mb` UInt32,
    `top_ets` String,
    `top_processes` String,
    `alarm` UInt8
)
ENGINE = MergeTree
ORDER BY (node, at)
TTL at + toIntervalDay(14)
SETTINGS index_granularity = 8192
;

-- ═══ tech_index ═══
CREATE TABLE ls.tech_index
(
    `tech` LowCardinality(String),
    `rank` UInt32,
    `domain` String,
    `http_title` String,
    `http_tech` String,
    `country` LowCardinality(String),
    `tranco_rank` Nullable(Int32),
    `majestic_rank` Nullable(Int32),
    `is_shopify` UInt8,
    `http_status` Nullable(Int32),
    `http_response_time` Nullable(Int32),
    `http_language` LowCardinality(String),
    `rdap_registrar` LowCardinality(String),
    `rdap_domain_created_at` Nullable(DateTime),
    `bgp_asn_org` LowCardinality(String),
    `dns_mx` String,
    `http_emails` String,
    `enriched_at` DateTime,
    `built_at` DateTime DEFAULT now()
)
ENGINE = MergeTree
ORDER BY (tech, rank, domain)
SETTINGS index_granularity = 8192, old_parts_lifetime = 60
;

-- ═══ tmp_compiled_1790843770_11715 ═══
CREATE TABLE ls.tmp_compiled_1790843770_11715
(
    `domain` String,
    `compiled_at` DateTime,
    `ctl_first_seen_at` DateTime,
    `ctl_last_seen_at` DateTime,
    `http_first_seen_at` Nullable(DateTime),
    `http_last_seen_at` DateTime,
    `http_last_checked_at` DateTime,
    `estimated_business_model` String,
    `estimated_business_model_confidence` Nullable(Float32),
    `estimated_business_model_evidence` String,
    `estimated_industry` String,
    `estimated_industry_confidence` Nullable(Float32),
    `estimated_revenue` Nullable(String),
    `estimated_revenue_confidence` Nullable(Float32),
    `estimated_revenue_evidence` Nullable(String),
    `estimated_employees` Nullable(String),
    `estimated_employees_confidence` Nullable(Float32),
    `estimated_employees_evidence` Nullable(String),
    `estimated_country` String,
    `estimated_country_evidence` String,
    `estimated_country_confidence` Nullable(Float64),
    `estimated_hq_location` Nullable(String),
    `estimated_hq_location_evidence` String,
    `estimated_summary` Nullable(String),
    `estimated_summary_evidence` String,
    `estimated_junk` String,
    `estimated_at` Nullable(DateTime),
    `estimated_version` String,
    `http_tech` Array(String),
    `http_apps` String,
    `http_shopify_app_handles` Array(String),
    `http_script_domains` Array(String),
    `dns_tech` Array(String),
    `dns_email_provider` String,
    `http_emails` Array(String),
    `http_emails_evidence` String,
    `http_phone` String,
    `http_address` String,
    `http_social_links` Array(String),
    `http_company_id` String,
    `http_nav_links` Array(String),
    `http_title` String,
    `http_meta_description` String,
    `http_h1` String,
    `http_language` String,
    `http_schema_type` String,
    `http_pages_found` Array(String),
    `http_status` Nullable(Int32),
    `http_error` String,
    `http_blocked` String,
    `http_crawlable` Nullable(UInt8),
    `http_response_ms` Nullable(Int32),
    `http_deep_seo_score` Nullable(UInt8),
    `http_deep_seo_issues` Array(String),
    `http_deep_word_count` Nullable(UInt32),
    `http_deep_alt_ratio` Nullable(Float32),
    `http_deep_lcp_ms` Nullable(UInt32),
    `http_deep_cls` Nullable(Float32),
    `http_deep_ttfb_ms` Nullable(UInt32),
    `http_deep_render_engine` String,
    `http_deep_pricing_points` Nullable(UInt64),
    `http_deep_sitemap_urls` Nullable(UInt32),
    `http_deep_sitemap_products` Nullable(UInt32),
    `http_deep_sitemap_blog` Nullable(UInt32),
    `http_deep_sitemap_children` Nullable(UInt16),
    `http_deep_sitemap_lastmod` Nullable(DateTime),
    `http_deep_sitemap_hash` Nullable(UInt64),
    `http_deep_last_seen_at` Nullable(DateTime),
    `hr_job_count` Nullable(UInt16),
    `hr_ats` String,
    `hr_departments` Array(String),
    `hr_locations` Array(String),
    `hr_last_seen_at` Nullable(DateTime),
    `ctl_has_hiring_subdomain` UInt8,
    `shop_product_count` Nullable(UInt32),
    `shop_new_products_30d` Nullable(UInt32),
    `shop_last_product_at` Nullable(DateTime),
    `shop_price_min` Nullable(Float32),
    `shop_price_avg` Nullable(Float32),
    `shop_price_max` Nullable(Float32),
    `shop_oos_ratio` Nullable(Float32),
    `shop_discount_depth` Nullable(Float32),
    `shop_vendor_count` Nullable(UInt32),
    `shop_catalog_age_days` Nullable(UInt32),
    `shop_product_types` Array(String),
    `shop_theme` String,
    `shop_theme_store_id` Nullable(UInt32),
    `shop_currency` String,
    `shop_locales` Nullable(UInt8),
    `shop_plus` Nullable(UInt8),
    `shop_last_seen_at` Nullable(DateTime),
    `verified_revenue` Nullable(String),
    `verified_revenue_evidence` Nullable(String),
    `verified_employees` Nullable(String),
    `verified_employees_evidence` Nullable(String),
    `verified_industry` String,
    `verified_founded_year` Nullable(UInt16),
    `verified_at` Nullable(DateTime),
    `dns_a` Array(String),
    `dns_mx` Array(String),
    `dns_dmarc` String,
    `dns_bimi` String,
    `dns_dkim` String,
    `dns_last_seen_at` DateTime,
    `ctl_tld` String,
    `ctl_issuer` String,
    `ctl_subdomain_count` UInt64,
    `ctl_subdomains` Array(String),
    `rdap_created_at` Nullable(DateTime),
    `rdap_expires_at` Nullable(DateTime),
    `rdap_updated_at` Nullable(DateTime),
    `rdap_registrar` String,
    `rdap_nameservers` Array(String),
    `rdap_status` Array(String),
    `rdap_registrant_country` String,
    `rdap_last_seen_at` DateTime,
    `bgp_asn` String,
    `bgp_asn_org` String,
    `bgp_country` String,
    `bgp_last_seen_at` DateTime,
    `tranco_rank` Nullable(Int32),
    `majestic_rank` Nullable(Int32),
    `majestic_ref_subnets` Nullable(Int32),
    `news_count` Nullable(UInt64),
    `news_last_funding_usd` Nullable(UInt64),
    `news_last_seen_at` Nullable(DateTime)
)
ENGINE = MergeTree
ORDER BY domain
SETTINGS index_granularity = 8192
;

-- ═══ verified_keys ═══
CREATE TABLE ls.verified_keys
(
    `name_key` String,
    `country` LowCardinality(String),
    `domain` String
)
ENGINE = MergeTree
ORDER BY (name_key, country)
SETTINGS index_granularity = 8192
;

-- ═══ bak_businesses_v1 ═══
CREATE TABLE ls.bak_businesses_v1
(
    `domain` String,
    `first_seen` DateTime,
    `as_of` DateTime,
    `last_verified_at` DateTime,
    `last_worker` String,
    `crawlable` Nullable(UInt8),
    `last_http_status` Nullable(Int32),
    `last_http_error` String,
    `last_http_blocked` String,
    `dns_alive` UInt8,
    `ctl_tld` String,
    `ctl_issuer` String,
    `ctl_subdomain_count` Nullable(Int32),
    `ctl_subdomains` String,
    `dns_a` String,
    `dns_aaaa` String,
    `dns_mx` String,
    `dns_txt` String,
    `dns_cname` String,
    `http_status` Nullable(Int32),
    `http_response_time` Nullable(Int32),
    `http_blocked` String,
    `http_content_type` String,
    `http_tech` String,
    `http_apps` String,
    `http_language` String,
    `http_title` String,
    `http_meta_description` String,
    `http_pages` String,
    `http_emails` String,
    `http_h1` String,
    `business_model` String,
    `industry` String,
    `classification_confidence` Nullable(Float32),
    `http_schema_type` String,
    `http_og_type` String,
    `bgp_ip` String,
    `bgp_asn_number` String,
    `bgp_asn_org` String,
    `bgp_asn_country` String,
    `bgp_asn_prefix` String,
    `inferred_country` String,
    `rdap_domain_created_at` Nullable(DateTime),
    `rdap_domain_expires_at` Nullable(DateTime),
    `rdap_domain_updated_at` Nullable(DateTime),
    `rdap_registrar` String,
    `rdap_registrar_iana_id` String,
    `rdap_nameservers` String,
    `rdap_status` String,
    `tranco_rank` Nullable(Int32),
    `majestic_rank` Nullable(Int32),
    `majestic_ref_subnets` Nullable(Int32),
    `is_disposable_email` String,
    `is_junk` LowCardinality(String) DEFAULT '',
    `estimated_revenue` String,
    `estimated_employees` String,
    `revenue_confidence` Nullable(Float32),
    `revenue_evidence` String,
    `product_count` Nullable(UInt32),
    `price_min` Nullable(Float32),
    `price_avg` Nullable(Float32),
    `price_max` Nullable(Float32),
    `new_products_30d` Nullable(UInt32),
    `last_product_at` Nullable(DateTime),
    `oos_ratio` Nullable(Float32),
    `discount_depth` Nullable(Float32),
    `vendor_count` Nullable(UInt32),
    `catalog_age_days` Nullable(UInt32),
    `product_types` String,
    `job_count` Nullable(UInt16),
    `ats_platform` LowCardinality(String),
    `job_departments` String,
    `job_locations` String,
    `seo_score` Nullable(UInt8),
    `seo_issues` String,
    `seo_word_count` Nullable(UInt32),
    `seo_alt_ratio` Nullable(Float32),
    `perf_lcp_ms` Nullable(UInt32),
    `perf_cls` Nullable(Float32),
    `perf_ttfb_ms` Nullable(UInt32),
    `render_engine` LowCardinality(String),
    `depth_enriched_at` Nullable(DateTime),
    `pricing_points` Nullable(UInt8),
    `about_text` String,
    `mission` String,
    `hq_location` String,
    `job_locations_top` String,
    `positions_overview` String,
    `news_count` Nullable(UInt16),
    `last_funding_usd` Nullable(UInt64),
    `verified_revenue` LowCardinality(String) DEFAULT '',
    `verified_revenue_source` LowCardinality(String) DEFAULT '',
    `verified_employees` LowCardinality(String) DEFAULT '',
    `verified_employees_source` LowCardinality(String) DEFAULT '',
    `mission_summary` String DEFAULT '',
    `is_shopify` UInt8 MATERIALIZED http_tech LIKE '%Shopify%',
    `is_saas` UInt8 MATERIALIZED business_model = 'SaaS',
    `http_country_evidence` LowCardinality(String) DEFAULT '',
    `http_country_evidence_src` LowCardinality(String) DEFAULT '',
    `rdap_registrant_country` LowCardinality(String) DEFAULT '',
    `dns_dmarc` LowCardinality(String) DEFAULT '',
    `dns_bimi` String DEFAULT '',
    `dns_dkim` LowCardinality(String) DEFAULT '',
    `shop_theme` LowCardinality(String) DEFAULT '',
    `shop_theme_store_id` Nullable(UInt32),
    `shop_currency` LowCardinality(String) DEFAULT '',
    `shop_locales` Nullable(UInt8),
    `shopify_plus` Nullable(UInt8),
    `dns_ptr` String DEFAULT '',
    `dns_ms_enterprise` LowCardinality(String) DEFAULT '',
    `sitemap_urls` Nullable(UInt32),
    `sitemap_products` Nullable(UInt32),
    `sitemap_blog` Nullable(UInt32),
    `sitemap_children` Nullable(UInt16),
    `sitemap_lastmod` Nullable(DateTime),
    `sitemap_hash` Nullable(UInt64),
    `pipeline_version` LowCardinality(String) DEFAULT '',
    `classification_source` LowCardinality(String) DEFAULT '',
    INDEX idx_product_count product_count TYPE minmax GRANULARITY 4,
    INDEX idx_job_count job_count TYPE minmax GRANULARITY 4,
    INDEX idx_seo_score seo_score TYPE minmax GRANULARITY 4
)
ENGINE = ReplacingMergeTree(as_of)
ORDER BY domain
SETTINGS index_granularity = 8192
;

-- ═══ biz_signal ═══
CREATE TABLE ls.biz_signal
(
    `kind` LowCardinality(String),
    `value` String,
    `domain` String,
    `changed_at` DateTime,
    INDEX idx_biz_signal_domain domain TYPE bloom_filter(0.01) GRANULARITY 1
)
ENGINE = ReplacingMergeTree
ORDER BY (kind, value, domain, changed_at)
TTL changed_at + toIntervalDay(730)
SETTINGS index_granularity = 8192
;

-- ═══ businesses ═══
CREATE TABLE ls.businesses
(
    `domain` String,
    `compiled_at` DateTime,
    `ctl_first_seen_at` DateTime,
    `ctl_last_seen_at` Nullable(DateTime),
    `http_first_seen_at` Nullable(DateTime),
    `http_last_seen_at` Nullable(DateTime),
    `http_last_checked_at` DateTime,
    `estimated_business_model` LowCardinality(String) DEFAULT '',
    `estimated_business_model_confidence` Nullable(Float32),
    `estimated_business_model_evidence` String DEFAULT '',
    `estimated_industry` LowCardinality(String) DEFAULT '',
    `estimated_industry_confidence` Nullable(Float32),
    `estimated_revenue` LowCardinality(String) DEFAULT '',
    `estimated_revenue_confidence` Nullable(Float32),
    `estimated_revenue_evidence` String DEFAULT '',
    `estimated_employees` LowCardinality(String) DEFAULT '',
    `estimated_employees_confidence` Nullable(Float32),
    `estimated_employees_evidence` String DEFAULT '',
    `estimated_country` LowCardinality(String) DEFAULT '',
    `estimated_country_evidence` String DEFAULT '',
    `estimated_country_confidence` Nullable(Float32),
    `estimated_hq_location` String DEFAULT '',
    `estimated_hq_location_evidence` String DEFAULT '',
    `estimated_summary` String DEFAULT '',
    `estimated_summary_evidence` String DEFAULT '',
    `estimated_junk` LowCardinality(String) DEFAULT '',
    `estimated_at` Nullable(DateTime),
    `estimated_version` LowCardinality(String) DEFAULT '',
    `http_tech` Array(LowCardinality(String)),
    `http_apps` String DEFAULT '',
    `http_shopify_app_handles` Array(String),
    `http_script_domains` Array(String),
    `dns_tech` Array(LowCardinality(String)),
    `dns_email_provider` LowCardinality(String) DEFAULT '',
    `http_emails` Array(String),
    `http_emails_evidence` String DEFAULT '',
    `http_phone` String DEFAULT '',
    `http_address` String DEFAULT '',
    `http_social_links` Array(String),
    `http_company_id` String DEFAULT '',
    `http_nav_links` Array(String),
    `http_title` String DEFAULT '',
    `http_meta_description` String DEFAULT '',
    `http_h1` String DEFAULT '',
    `http_language` LowCardinality(String) DEFAULT '',
    `http_schema_type` LowCardinality(String) DEFAULT '',
    `http_pages_found` Array(String),
    `http_status` Nullable(Int32),
    `http_error` LowCardinality(String) DEFAULT '',
    `http_blocked` LowCardinality(String) DEFAULT '',
    `http_crawlable` Nullable(UInt8),
    `http_response_ms` Nullable(Int32),
    `http_deep_seo_score` Nullable(UInt8),
    `http_deep_seo_issues` Array(LowCardinality(String)),
    `http_deep_word_count` Nullable(UInt32),
    `http_deep_alt_ratio` Nullable(Float32),
    `http_deep_lcp_ms` Nullable(UInt32),
    `http_deep_cls` Nullable(Float32),
    `http_deep_ttfb_ms` Nullable(UInt32),
    `http_deep_render_engine` LowCardinality(String) DEFAULT '',
    `http_deep_pricing_points` Nullable(UInt8),
    `http_deep_sitemap_urls` Nullable(UInt32),
    `http_deep_sitemap_products` Nullable(UInt32),
    `http_deep_sitemap_blog` Nullable(UInt32),
    `http_deep_sitemap_children` Nullable(UInt16),
    `http_deep_sitemap_lastmod` Nullable(DateTime),
    `http_deep_sitemap_hash` Nullable(UInt64),
    `http_deep_last_seen_at` Nullable(DateTime),
    `hr_job_count` Nullable(UInt16),
    `hr_ats` LowCardinality(String) DEFAULT '',
    `hr_departments` Array(LowCardinality(String)),
    `hr_locations` Array(String),
    `hr_last_seen_at` Nullable(DateTime),
    `ctl_has_hiring_subdomain` UInt8,
    `shop_product_count` Nullable(UInt32),
    `shop_new_products_30d` Nullable(UInt32),
    `shop_last_product_at` Nullable(DateTime),
    `shop_price_min` Nullable(Float32),
    `shop_price_avg` Nullable(Float32),
    `shop_price_max` Nullable(Float32),
    `shop_oos_ratio` Nullable(Float32),
    `shop_discount_depth` Nullable(Float32),
    `shop_vendor_count` Nullable(UInt32),
    `shop_catalog_age_days` Nullable(UInt32),
    `shop_product_types` Array(LowCardinality(String)),
    `shop_theme` LowCardinality(String) DEFAULT '',
    `shop_theme_store_id` Nullable(UInt32),
    `shop_currency` LowCardinality(String) DEFAULT '',
    `shop_locales` Nullable(UInt8),
    `shop_plus` Nullable(UInt8),
    `shop_last_seen_at` Nullable(DateTime),
    `verified_revenue` LowCardinality(String) DEFAULT '',
    `verified_revenue_evidence` String DEFAULT '',
    `verified_employees` LowCardinality(String) DEFAULT '',
    `verified_employees_evidence` String DEFAULT '',
    `verified_industry` String DEFAULT '',
    `verified_founded_year` Nullable(UInt16),
    `verified_at` Nullable(DateTime),
    `dns_a` Array(String),
    `dns_mx` Array(String),
    `dns_dmarc` LowCardinality(String) DEFAULT '',
    `dns_bimi` String DEFAULT '',
    `dns_dkim` LowCardinality(String) DEFAULT '',
    `dns_last_seen_at` Nullable(DateTime),
    `ctl_tld` LowCardinality(String) DEFAULT '',
    `ctl_issuer` LowCardinality(String) DEFAULT '',
    `ctl_subdomain_count` Nullable(Int32),
    `ctl_subdomains` Array(String),
    `rdap_created_at` Nullable(DateTime),
    `rdap_expires_at` Nullable(DateTime),
    `rdap_updated_at` Nullable(DateTime),
    `rdap_registrar` LowCardinality(String) DEFAULT '',
    `rdap_nameservers` Array(String),
    `rdap_status` Array(LowCardinality(String)),
    `rdap_registrant_country` LowCardinality(String) DEFAULT '',
    `rdap_last_seen_at` Nullable(DateTime),
    `bgp_asn` LowCardinality(String) DEFAULT '',
    `bgp_asn_org` LowCardinality(String) DEFAULT '',
    `bgp_country` LowCardinality(String) DEFAULT '',
    `bgp_last_seen_at` Nullable(DateTime),
    `tranco_rank` Nullable(Int32),
    `majestic_rank` Nullable(Int32),
    `majestic_ref_subnets` Nullable(Int32),
    `news_count` Nullable(UInt16),
    `news_last_funding_usd` Nullable(UInt64),
    `news_last_seen_at` Nullable(DateTime),
    `is_shopify` UInt8 MATERIALIZED has(http_tech, 'Shopify'),
    `is_saas` UInt8 MATERIALIZED estimated_business_model = 'SaaS',
    `has_email` UInt8 MATERIALIZED notEmpty(http_emails),
    `as_of` DateTime ALIAS compiled_at,
    `first_seen` DateTime ALIAS ctl_first_seen_at,
    `last_verified_at` Nullable(DateTime) ALIAS http_last_seen_at,
    `business_model` LowCardinality(String) ALIAS estimated_business_model,
    `classification_confidence` Nullable(Float32) ALIAS estimated_business_model_confidence,
    `classification_source` String ALIAS estimated_business_model_evidence,
    `industry` LowCardinality(String) ALIAS estimated_industry,
    `revenue_confidence` Nullable(Float32) ALIAS estimated_revenue_confidence,
    `revenue_evidence` String ALIAS estimated_revenue_evidence,
    `inferred_country` LowCardinality(String) ALIAS estimated_country,
    `hq_location` String ALIAS estimated_hq_location,
    `is_junk` LowCardinality(String) ALIAS estimated_junk,
    `pipeline_version` LowCardinality(String) ALIAS estimated_version,
    `dns_ms_enterprise` LowCardinality(String) ALIAS dns_email_provider,
    `last_http_status` Nullable(Int32) ALIAS http_status,
    `last_http_error` LowCardinality(String) ALIAS http_error,
    `last_http_blocked` LowCardinality(String) ALIAS http_blocked,
    `crawlable` Nullable(UInt8) ALIAS http_crawlable,
    `http_response_time` Nullable(Int32) ALIAS http_response_ms,
    `seo_score` Nullable(UInt8) ALIAS http_deep_seo_score,
    `seo_word_count` Nullable(UInt32) ALIAS http_deep_word_count,
    `seo_alt_ratio` Nullable(Float32) ALIAS http_deep_alt_ratio,
    `perf_lcp_ms` Nullable(UInt32) ALIAS http_deep_lcp_ms,
    `perf_cls` Nullable(Float32) ALIAS http_deep_cls,
    `perf_ttfb_ms` Nullable(UInt32) ALIAS http_deep_ttfb_ms,
    `render_engine` LowCardinality(String) ALIAS http_deep_render_engine,
    `pricing_points` Nullable(UInt8) ALIAS http_deep_pricing_points,
    `sitemap_urls` Nullable(UInt32) ALIAS http_deep_sitemap_urls,
    `sitemap_products` Nullable(UInt32) ALIAS http_deep_sitemap_products,
    `sitemap_blog` Nullable(UInt32) ALIAS http_deep_sitemap_blog,
    `sitemap_children` Nullable(UInt16) ALIAS http_deep_sitemap_children,
    `sitemap_lastmod` Nullable(DateTime) ALIAS http_deep_sitemap_lastmod,
    `sitemap_hash` Nullable(UInt64) ALIAS http_deep_sitemap_hash,
    `depth_enriched_at` Nullable(DateTime) ALIAS http_deep_last_seen_at,
    `job_count` Nullable(UInt16) ALIAS hr_job_count,
    `ats_platform` LowCardinality(String) ALIAS hr_ats,
    `product_count` Nullable(UInt32) ALIAS shop_product_count,
    `new_products_30d` Nullable(UInt32) ALIAS shop_new_products_30d,
    `last_product_at` Nullable(DateTime) ALIAS shop_last_product_at,
    `price_min` Nullable(Float32) ALIAS shop_price_min,
    `price_avg` Nullable(Float32) ALIAS shop_price_avg,
    `price_max` Nullable(Float32) ALIAS shop_price_max,
    `oos_ratio` Nullable(Float32) ALIAS shop_oos_ratio,
    `discount_depth` Nullable(Float32) ALIAS shop_discount_depth,
    `vendor_count` Nullable(UInt32) ALIAS shop_vendor_count,
    `catalog_age_days` Nullable(UInt32) ALIAS shop_catalog_age_days,
    `shopify_plus` Nullable(UInt8) ALIAS shop_plus,
    `verified_revenue_source` String ALIAS verified_revenue_evidence,
    `verified_employees_source` String ALIAS verified_employees_evidence,
    `rdap_domain_created_at` Nullable(DateTime) ALIAS rdap_created_at,
    `rdap_domain_expires_at` Nullable(DateTime) ALIAS rdap_expires_at,
    `rdap_domain_updated_at` Nullable(DateTime) ALIAS rdap_updated_at,
    `bgp_asn_number` LowCardinality(String) ALIAS bgp_asn,
    `bgp_asn_country` LowCardinality(String) ALIAS bgp_country,
    `last_funding_usd` Nullable(UInt64) ALIAS news_last_funding_usd,
    `mission` String ALIAS estimated_summary,
    `mission_summary` String ALIAS estimated_summary,
    `dns_alive` UInt8 ALIAS toUInt8(notEmpty(dns_a)),
    `http_country_evidence` String ALIAS estimated_country_evidence,
    `bgp_ip` String ALIAS arrayElement(dns_a, 1),
    `http_etag` String DEFAULT '',
    `http_last_modified` String DEFAULT '',
    `http_body_simhash` UInt64 DEFAULT 0,
    `estimated_realness` Float32 DEFAULT 0,
    `estimated_realness_evidence` String DEFAULT '',
    INDEX idx_shop_product_count shop_product_count TYPE minmax GRANULARITY 4,
    INDEX idx_hr_job_count hr_job_count TYPE minmax GRANULARITY 4,
    INDEX idx_http_deep_seo_score http_deep_seo_score TYPE minmax GRANULARITY 4,
    INDEX idx_http_tech http_tech TYPE bloom_filter(0.01) GRANULARITY 4
)
ENGINE = ReplacingMergeTree(compiled_at)
ORDER BY domain
SETTINGS index_granularity = 8192
;

-- ═══ changes_log ═══
CREATE TABLE ls.changes_log
(
    `domain` String,
    `field` LowCardinality(String),
    `change` LowCardinality(String),
    `value` String,
    `prev_value` String,
    `changed_at` DateTime,
    INDEX idx_domain domain TYPE bloom_filter(0.01) GRANULARITY 1,
    PROJECTION by_domain
    (
        SELECT *
        ORDER BY
            domain,
            changed_at
    )
)
ENGINE = ReplacingMergeTree
ORDER BY (field, value, changed_at, domain)
TTL changed_at + toIntervalDay(730)
SETTINGS index_granularity = 8192, deduplicate_merge_projection_mode = 'rebuild'
;

-- ═══ domains ═══
CREATE TABLE ls.domains
(
    `enriched_at` DateTime,
    `worker` LowCardinality(String),
    `domain` String,
    `ctl_tld` LowCardinality(String),
    `ctl_issuer` LowCardinality(String),
    `ctl_subdomain_count` Nullable(Int32),
    `ctl_subdomains` String,
    `dns_a` String,
    `dns_aaaa` String,
    `dns_mx` String,
    `dns_txt` String,
    `dns_cname` String,
    `http_status` Nullable(Int32),
    `http_response_time` Nullable(Int32),
    `http_blocked` LowCardinality(String),
    `http_content_type` LowCardinality(String),
    `http_tech` String,
    `http_apps` String,
    `http_language` LowCardinality(String),
    `http_title` String,
    `http_meta_description` String,
    `http_pages` String,
    `http_emails` String,
    `http_error` LowCardinality(String),
    `http_h1` String,
    `http_body_snippet` String,
    `business_model` LowCardinality(String),
    `industry` LowCardinality(String),
    `classification_confidence` Nullable(Float32),
    `http_schema_type` LowCardinality(String),
    `http_og_type` LowCardinality(String),
    `bgp_ip` String,
    `bgp_asn_number` LowCardinality(String),
    `bgp_asn_org` LowCardinality(String),
    `bgp_asn_country` LowCardinality(String),
    `bgp_asn_prefix` String,
    `inferred_country` LowCardinality(String),
    `rdap_domain_created_at` Nullable(DateTime),
    `rdap_domain_expires_at` Nullable(DateTime),
    `rdap_domain_updated_at` Nullable(DateTime),
    `rdap_registrar` LowCardinality(String),
    `rdap_registrar_iana_id` LowCardinality(String),
    `rdap_nameservers` String,
    `rdap_status` String,
    `rdap_error` LowCardinality(String),
    `tranco_rank` Nullable(Int32),
    `majestic_rank` Nullable(Int32),
    `majestic_ref_subnets` Nullable(Int32),
    `is_malware` LowCardinality(String),
    `is_phishing` LowCardinality(String),
    `is_disposable_email` LowCardinality(String),
    `is_junk` LowCardinality(String) DEFAULT '',
    `estimated_revenue` LowCardinality(String),
    `estimated_employees` LowCardinality(String),
    `revenue_confidence` Nullable(Float32),
    `revenue_evidence` String,
    `country` LowCardinality(String) MATERIALIZED multiIf(inferred_country != '', inferred_country, multiIf(transform(lower(ctl_tld), ['net.uk', 'gov.za', 'com.sg', 'ac.za', 'com.tr', 'co.il', 'co.jp', 'org.za', 'com.au', 'com.my', 'com.mx', 'com.co', 'net.au', 'net.nz', 'edu.cn', 'com.ua', 'co.zw', 'com.hk', 'co.au', 'co.id', 'gov.au', 'org.uk', 'com.sa', 'com.ng', 'co.uk', 'com.cn', 'co.za', 'net.br', 'com.ph', 'gov.uk', 'co.th', 'co.in', 'co.ke', 'com.eg', 'co.kr', 'edu.au', 'net.cn', 'com.gh', 'net.za', 'org.cn', 'ac.uk', 'com.ar', 'org.nz', 'com.ve', 'com.br', 'ac.nz', 'org.au', 'com.pk', 'com.pe', 'com.tw', 'co.nz', 'co.tz'], ['GB', 'ZA', 'SG', 'ZA', 'TR', 'IL', 'JP', 'ZA', 'AU', 'MY', 'MX', 'CO', 'AU', 'NZ', 'CN', 'UA', 'ZW', 'HK', 'AU', 'ID', 'AU', 'GB', 'SA', 'NG', 'GB', 'CN', 'ZA', 'BR', 'PH', 'GB', 'TH', 'IN', 'KE', 'EG', 'KR', 'AU', 'CN', 'GH', 'ZA', 'CN', 'GB', 'AR', 'NZ', 'VE', 'BR', 'NZ', 'AU', 'PK', 'PE', 'TW', 'NZ', 'TZ'], '') != '', transform(lower(ctl_tld), ['net.uk', 'gov.za', 'com.sg', 'ac.za', 'com.tr', 'co.il', 'co.jp', 'org.za', 'com.au', 'com.my', 'com.mx', 'com.co', 'net.au', 'net.nz', 'edu.cn', 'com.ua', 'co.zw', 'com.hk', 'co.au', 'co.id', 'gov.au', 'org.uk', 'com.sa', 'com.ng', 'co.uk', 'com.cn', 'co.za', 'net.br', 'com.ph', 'gov.uk', 'co.th', 'co.in', 'co.ke', 'com.eg', 'co.kr', 'edu.au', 'net.cn', 'com.gh', 'net.za', 'org.cn', 'ac.uk', 'com.ar', 'org.nz', 'com.ve', 'com.br', 'ac.nz', 'org.au', 'com.pk', 'com.pe', 'com.tw', 'co.nz', 'co.tz'], ['GB', 'ZA', 'SG', 'ZA', 'TR', 'IL', 'JP', 'ZA', 'AU', 'MY', 'MX', 'CO', 'AU', 'NZ', 'CN', 'UA', 'ZW', 'HK', 'AU', 'ID', 'AU', 'GB', 'SA', 'NG', 'GB', 'CN', 'ZA', 'BR', 'PH', 'GB', 'TH', 'IN', 'KE', 'EG', 'KR', 'AU', 'CN', 'GH', 'ZA', 'CN', 'GB', 'AR', 'NZ', 'VE', 'BR', 'NZ', 'AU', 'PK', 'PE', 'TW', 'NZ', 'TZ'], ''), transform(lower(ctl_tld), ['is', 'ec', 'cn', 'th', 'bd', 'hk', 'ar', 'fi', 'ee', 'gr', 'eu', 'zw', 'sa', 'mn', 'tz', 'be', 'kh', 'mt', 'fr', 'eg', 'pl', 'de', 'np', 'hn', 'ch', 'se', 've', 'mm', 'sk', 'bo', 'us', 'cy', 'au', 'si', 'it', 'vn', 'pa', 'hr', 'ro', 'mx', 'ie', 'id', 'es', 'lk', 'sg', 'ru', 'cl', 'hu', 'kr', 'gt', 'ae', 'gh', 'ke', 'jp', 'lv', 'no', 'cz', 'ca', 'ph', 'br', 'pk', 'in', 'tw', 'py', 'cr', 'nz', 'dk', 'my', 'nl', 'lu', 'ba', 'za', 'uk', 'lt', 'pe', 'bg', 'rs', 'ua', 'tr', 'uy', 'at', 'il', 'ng', 'pt'], ['IS', 'EC', 'CN', 'TH', 'BD', 'HK', 'AR', 'FI', 'EE', 'GR', 'EU', 'ZW', 'SA', 'MN', 'TZ', 'BE', 'KH', 'MT', 'FR', 'EG', 'PL', 'DE', 'NP', 'HN', 'CH', 'SE', 'VE', 'MM', 'SK', 'BO', 'US', 'CY', 'AU', 'SI', 'IT', 'VN', 'PA', 'HR', 'RO', 'MX', 'IE', 'ID', 'ES', 'LK', 'SG', 'RU', 'CL', 'HU', 'KR', 'GT', 'AE', 'GH', 'KE', 'JP', 'LV', 'NO', 'CZ', 'CA', 'PH', 'BR', 'PK', 'IN', 'TW', 'PY', 'CR', 'NZ', 'DK', 'MY', 'NL', 'LU', 'BA', 'ZA', 'GB', 'LT', 'PE', 'BG', 'RS', 'UA', 'TR', 'UY', 'AT', 'IL', 'NG', 'PT'], '') != '', transform(lower(ctl_tld), ['is', 'ec', 'cn', 'th', 'bd', 'hk', 'ar', 'fi', 'ee', 'gr', 'eu', 'zw', 'sa', 'mn', 'tz', 'be', 'kh', 'mt', 'fr', 'eg', 'pl', 'de', 'np', 'hn', 'ch', 'se', 've', 'mm', 'sk', 'bo', 'us', 'cy', 'au', 'si', 'it', 'vn', 'pa', 'hr', 'ro', 'mx', 'ie', 'id', 'es', 'lk', 'sg', 'ru', 'cl', 'hu', 'kr', 'gt', 'ae', 'gh', 'ke', 'jp', 'lv', 'no', 'cz', 'ca', 'ph', 'br', 'pk', 'in', 'tw', 'py', 'cr', 'nz', 'dk', 'my', 'nl', 'lu', 'ba', 'za', 'uk', 'lt', 'pe', 'bg', 'rs', 'ua', 'tr', 'uy', 'at', 'il', 'ng', 'pt'], ['IS', 'EC', 'CN', 'TH', 'BD', 'HK', 'AR', 'FI', 'EE', 'GR', 'EU', 'ZW', 'SA', 'MN', 'TZ', 'BE', 'KH', 'MT', 'FR', 'EG', 'PL', 'DE', 'NP', 'HN', 'CH', 'SE', 'VE', 'MM', 'SK', 'BO', 'US', 'CY', 'AU', 'SI', 'IT', 'VN', 'PA', 'HR', 'RO', 'MX', 'IE', 'ID', 'ES', 'LK', 'SG', 'RU', 'CL', 'HU', 'KR', 'GT', 'AE', 'GH', 'KE', 'JP', 'LV', 'NO', 'CZ', 'CA', 'PH', 'BR', 'PK', 'IN', 'TW', 'PY', 'CR', 'NZ', 'DK', 'MY', 'NL', 'LU', 'BA', 'ZA', 'GB', 'LT', 'PE', 'BG', 'RS', 'UA', 'TR', 'UY', 'AT', 'IL', 'NG', 'PT'], ''), transform(splitByChar('-', lower(http_language))[1], ['sv', 'te', 'zh', 'th', 'ar', 'fi', 'bn', 'ta', 'ms', 'fr', 'pl', 'sco', 'de', 'he', 'hi', 'it', 'ko', 'ro', 'id', 'es', 'cs', 'ru', 'hu', 'vi', 'no', 'da', 'el', 'nl', 'uk', 'bg', 'tr', 'ja', 'pt'], ['SE', 'IN', 'CN', 'TH', 'SA', 'FI', 'BD', 'IN', 'MY', 'FR', 'PL', 'GB', 'DE', 'IL', 'IN', 'IT', 'KR', 'RO', 'ID', 'ES', 'CZ', 'RU', 'HU', 'VN', 'NO', 'DK', 'GR', 'NL', 'UA', 'BG', 'TR', 'JP', 'BR'], '') != '', transform(splitByChar('-', lower(http_language))[1], ['sv', 'te', 'zh', 'th', 'ar', 'fi', 'bn', 'ta', 'ms', 'fr', 'pl', 'sco', 'de', 'he', 'hi', 'it', 'ko', 'ro', 'id', 'es', 'cs', 'ru', 'hu', 'vi', 'no', 'da', 'el', 'nl', 'uk', 'bg', 'tr', 'ja', 'pt'], ['SE', 'IN', 'CN', 'TH', 'SA', 'FI', 'BD', 'IN', 'MY', 'FR', 'PL', 'GB', 'DE', 'IL', 'IN', 'IT', 'KR', 'RO', 'ID', 'ES', 'CZ', 'RU', 'HU', 'VN', 'NO', 'DK', 'GR', 'NL', 'UA', 'BG', 'TR', 'JP', 'BR'], ''), ((positionCaseInsensitive(bgp_asn_org, 'cloudflare') > 0) OR (positionCaseInsensitive(bgp_asn_org, 'fastly') > 0) OR (positionCaseInsensitive(bgp_asn_org, 'akamai') > 0) OR (positionCaseInsensitive(bgp_asn_org, 'shopify') > 0) OR (positionCaseInsensitive(bgp_asn_org, 'squarespace') > 0) OR (positionCaseInsensitive(bgp_asn_org, 'amazon') > 0) OR (positionCaseInsensitive(bgp_asn_org, 'google') > 0) OR (positionCaseInsensitive(bgp_asn_org, 'microsoft') > 0) OR (positionCaseInsensitive(bgp_asn_org, 'wix') > 0) OR (positionCaseInsensitive(bgp_asn_org, 'netlify') > 0) OR (positionCaseInsensitive(bgp_asn_org, 'vercel') > 0) OR (positionCaseInsensitive(bgp_asn_org, 'automattic') > 0)), '', length(bgp_asn_country) = 2, upper(bgp_asn_country), '')),
    `is_shopify` UInt8 MATERIALIZED http_tech LIKE '%Shopify%'
)
ENGINE = ReplacingMergeTree(enriched_at)
ORDER BY domain
SETTINGS index_granularity = 8192
;

-- ═══ hr_boards ═══
CREATE TABLE ls.hr_boards
(
    `platform` LowCardinality(String),
    `slug` String,
    `domain` String,
    `company` String,
    `country` LowCardinality(String),
    `first_seen` DateTime DEFAULT now(),
    `last_synced` DateTime DEFAULT toDateTime(0),
    `job_count` Int32 DEFAULT -1
)
ENGINE = ReplacingMergeTree(last_synced)
ORDER BY (platform, slug)
SETTINGS index_granularity = 8192
;

-- ═══ hr_jobs ═══
CREATE TABLE ls.hr_jobs
(
    `domain` String,
    `job_id` UInt64,
    `title` String,
    `location` String,
    `url` String,
    `posted_at` String,
    `seen_at` DateTime
)
ENGINE = ReplacingMergeTree(seen_at)
ORDER BY (domain, job_id)
SETTINGS index_granularity = 8192
;

-- ═══ http_contacts ═══
CREATE TABLE ls.http_people
(
    `domain` String,
    `name` String,
    `title` String DEFAULT '',
    `email` String DEFAULT '',
    `source_page` LowCardinality(String),
    `seen_at` DateTime
)
ENGINE = ReplacingMergeTree(seen_at)
ORDER BY (domain, name)
SETTINGS index_granularity = 8192
;

CREATE TABLE ls.email_checks
(
    `domain` String,
    `email` String,
    `kind` LowCardinality(String),
    `score` UInt8,
    `verdict` LowCardinality(String),
    `evidence` Array(String),
    `provider` LowCardinality(String),
    `source_page` LowCardinality(String),
    `last_seen` Nullable(DateTime),
    `checked_at` DateTime
)
ENGINE = ReplacingMergeTree(checked_at)
ORDER BY (domain, email)
SETTINGS index_granularity = 8192
;

-- ═══ similar_pool (migration 031, rebuilt daily by LS.SimilarPool) ═══
CREATE TABLE ls.similar_pool
(
    `business_model` LowCardinality(String),
    `country` LowCardinality(String),
    `revenue` LowCardinality(String),
    `kind` LowCardinality(String),
    `rank` UInt32,
    `domain` String,
    `http_title` String,
    `tranco_rank` Nullable(Int32),
    `is_shopify` UInt8,
    `compiled_at` DateTime,
    `built_at` DateTime DEFAULT now()
)
ENGINE = MergeTree
ORDER BY (business_model, country, revenue, kind, rank)
SETTINGS index_granularity = 8192
;

CREATE TABLE ls.http_contacts
(
    `domain` String,
    `email` String,
    `source_page` LowCardinality(String),
    `seen_at` DateTime,
    `on_domain` UInt8 DEFAULT 0
)
ENGINE = ReplacingMergeTree(seen_at)
ORDER BY (domain, email)
SETTINGS index_granularity = 8192
;

-- ═══ http_deep_prices ═══
CREATE TABLE ls.http_deep_prices
(
    `domain` String,
    `price` Float32,
    `currency` LowCardinality(String),
    `seen_at` DateTime
)
ENGINE = ReplacingMergeTree(seen_at)
ORDER BY (domain, currency, price)
SETTINGS index_granularity = 8192
;

-- ═══ http_deep_state ═══
CREATE TABLE ls.http_deep_state
(
    `domain` String,
    `enriched_at` DateTime,
    `render_engine` LowCardinality(String),
    `product_count` Nullable(UInt32),
    `price_min` Nullable(Float32),
    `price_avg` Nullable(Float32),
    `price_max` Nullable(Float32),
    `new_products_30d` Nullable(UInt32),
    `last_product_at` Nullable(DateTime),
    `oos_ratio` Nullable(Float32),
    `discount_depth` Nullable(Float32),
    `vendor_count` Nullable(UInt32),
    `catalog_age_days` Nullable(UInt32),
    `product_types` String,
    `job_count` Nullable(UInt16),
    `ats_platform` LowCardinality(String),
    `job_departments` String,
    `job_locations` String,
    `seo_score` Nullable(UInt8),
    `seo_issues` String,
    `seo_word_count` Nullable(UInt32),
    `seo_alt_ratio` Nullable(Float32),
    `perf_lcp_ms` Nullable(UInt32),
    `perf_cls` Nullable(Float32),
    `perf_ttfb_ms` Nullable(UInt32),
    `about_text` String,
    `mission` String,
    `hq_location` String,
    `job_locations_top` String,
    `positions_overview` String,
    `apps_deep` String DEFAULT '',
    `shop_theme` LowCardinality(String) DEFAULT '',
    `shop_theme_store_id` Nullable(UInt32),
    `shop_currency` LowCardinality(String) DEFAULT '',
    `shop_locales` Nullable(UInt8),
    `shopify_plus` Nullable(UInt8),
    `sitemap_urls` Nullable(UInt32),
    `sitemap_products` Nullable(UInt32),
    `sitemap_blog` Nullable(UInt32),
    `sitemap_children` Nullable(UInt16),
    `sitemap_lastmod` Nullable(DateTime),
    `sitemap_hash` Nullable(UInt64),
    `depth_estimated_revenue` LowCardinality(String) DEFAULT '',
    `depth_estimated_employees` LowCardinality(String) DEFAULT '',
    `depth_revenue_confidence` Nullable(Float32),
    `depth_revenue_evidence` String DEFAULT '',
    `pipeline_version` LowCardinality(String) DEFAULT ''
)
ENGINE = ReplacingMergeTree(enriched_at)
ORDER BY domain
SETTINGS index_granularity = 8192
;

-- ═══ http_pages ═══
CREATE TABLE ls.http_pages
(
    `domain` String,
    `page_kind` LowCardinality(String),
    `http_fetched_at` DateTime,
    `http_header_tags` Array(LowCardinality(String)),
    `http_header_texts` Array(String) CODEC(ZSTD(3)),
    `http_body_tags` Array(LowCardinality(String)),
    `http_body_texts` Array(String) CODEC(ZSTD(3)),
    `http_footer_tags` Array(LowCardinality(String)),
    `http_footer_texts` Array(String) CODEC(ZSTD(3)),
    `http_jsonld` String CODEC(ZSTD(3))
)
ENGINE = ReplacingMergeTree(http_fetched_at)
ORDER BY (domain, page_kind)
SETTINGS index_granularity = 8192
;

-- ═══ ml_teacher_labels ═══
CREATE TABLE ls.ml_teacher_labels
(
    `domain` String,
    `labeled_at` DateTime DEFAULT now(),
    `teacher` LowCardinality(String),
    `business_model` LowCardinality(String),
    `industry` String,
    `revenue_bracket` LowCardinality(String),
    `employees_bracket` LowCardinality(String),
    `confidence` Float32,
    `source` String,
    `verified` UInt8,
    `dataset` LowCardinality(String)
)
ENGINE = ReplacingMergeTree(labeled_at)
ORDER BY (dataset, domain, teacher)
SETTINGS index_granularity = 8192
;

-- ═══ news_items ═══
CREATE TABLE ls.news_items
(
    `domain` String,
    `news_id` UInt64,
    `title` String,
    `url` String,
    `source` LowCardinality(String),
    `category` LowCardinality(String),
    `amount_usd` Nullable(UInt64),
    `published_at` String,
    `seen_at` DateTime
)
ENGINE = ReplacingMergeTree(seen_at)
ORDER BY (domain, news_id)
SETTINGS index_granularity = 8192
;

-- ═══ platforms ═══
CREATE TABLE ls.platforms
(
    `domain` String,
    `platform_name` String,
    `category` LowCardinality(String),
    `detection_reason` LowCardinality(String),
    `cert_count` UInt64,
    `cert_rate_per_hour` Float32,
    `max_subdomain_count` UInt32,
    `estimated_hosted_domains` UInt64,
    `first_detected` DateTime,
    `last_seen` DateTime,
    `source` LowCardinality(String) DEFAULT 'auto'
)
ENGINE = ReplacingMergeTree(last_seen)
ORDER BY domain
SETTINGS index_granularity = 8192
;

-- ═══ shop_collections ═══
CREATE TABLE ls.shop_collections
(
    `domain` String,
    `collection_id` UInt64,
    `title` String,
    `handle` String,
    `products_count` UInt32,
    `updated_at` Nullable(DateTime),
    `seen_at` DateTime
)
ENGINE = ReplacingMergeTree(seen_at)
ORDER BY (domain, collection_id)
SETTINGS index_granularity = 8192
;

-- ═══ shop_products ═══
CREATE TABLE ls.shop_products
(
    `domain` String,
    `product_id` UInt64,
    `title` String,
    `handle` String,
    `vendor` String,
    `product_type` String,
    `price` Nullable(Float32),
    `available` UInt8,
    `variant_count` UInt16,
    `image_count` UInt16,
    `created_at` Nullable(DateTime),
    `seen_at` DateTime
)
ENGINE = ReplacingMergeTree(seen_at)
ORDER BY (domain, product_id)
SETTINGS index_granularity = 8192
;

-- ═══ tech_catalog ═══
CREATE TABLE ls.tech_catalog
(
    `name` String,
    `category` LowCardinality(String),
    `ecosystem` LowCardinality(String)
)
ENGINE = ReplacingMergeTree
ORDER BY name
SETTINGS index_granularity = 8192
;

-- ═══ verified_ch_accounts ═══
CREATE TABLE ls.verified_ch_accounts
(
    `company_number` String,
    `period_end` Date,
    `turnover` Nullable(Float64),
    `employees` Nullable(UInt32),
    `file` String,
    `month` String,
    `fetched_at` DateTime
)
ENGINE = ReplacingMergeTree(fetched_at)
ORDER BY (company_number, period_end)
SETTINGS index_granularity = 8192
;

-- ═══ verified_facts ═══
CREATE TABLE ls.verified_facts
(
    `domain` String,
    `fact` LowCardinality(String),
    `source_id` String,
    `value` String,
    `raw_value` String,
    `period` String,
    `source` LowCardinality(String),
    `source_url` String,
    `match_method` LowCardinality(String),
    `fetched_at` DateTime
)
ENGINE = ReplacingMergeTree(fetched_at)
ORDER BY (domain, fact, source, value)
SETTINGS index_granularity = 8192
;

-- ═══ verified_inpi_ratios ═══
CREATE TABLE ls.verified_inpi_ratios
(
    `siren` String,
    `closing` Date,
    `revenue_eur` Float64,
    `kind` LowCardinality(String),
    `fetched_at` DateTime
)
ENGINE = ReplacingMergeTree(fetched_at)
ORDER BY (siren, closing, kind)
SETTINGS index_granularity = 8192
;

-- ═══ verified_log ═══
CREATE TABLE ls.verified_log
(
    `source` LowCardinality(String),
    `source_id` String,
    `content_hash` String,
    `name` String,
    `name_key` String,
    `country` LowCardinality(String),
    `website` String,
    `website_domain` String,
    `revenue_usd` Nullable(Float64),
    `revenue_raw` String,
    `employees` Nullable(UInt32),
    `employees_band` String,
    `period` String,
    `extra` String,
    `matched_domain` String,
    `match_method` LowCardinality(String),
    `source_url` String,
    `fetched_at` DateTime
)
ENGINE = ReplacingMergeTree(fetched_at)
ORDER BY (source, source_id, content_hash)
SETTINGS index_granularity = 8192
;

-- ═══ verified_runs ═══
CREATE TABLE ls.verified_runs
(
    `source` LowCardinality(String),
    `started_at` DateTime,
    `finished_at` Nullable(DateTime),
    `status` LowCardinality(String),
    `url` String,
    `snapshot` String,
    `bytes` UInt64,
    `records` UInt64,
    `matched_website` UInt64,
    `matched_name_country` UInt64,
    `error` String,
    `updated_at` DateTime
)
ENGINE = ReplacingMergeTree(updated_at)
ORDER BY (source, started_at)
SETTINGS index_granularity = 8192
;

-- ═══ daily_blocked ═══
CREATE TABLE ls.daily_blocked
(
    `day` Date,
    `vendor` LowCardinality(String),
    `cnt` UInt64
)
ENGINE = SummingMergeTree
ORDER BY (day, vendor)
SETTINGS index_granularity = 8192
;

-- ═══ daily_country ═══
CREATE TABLE ls.daily_country
(
    `day` Date,
    `country` LowCardinality(String),
    `cnt` UInt64
)
ENGINE = SummingMergeTree
ORDER BY (day, country)
SETTINGS index_granularity = 8192
;

-- ═══ daily_real_businesses ═══
CREATE TABLE ls.daily_real_businesses
(
    `day` Date,
    `cnt` UInt64
)
ENGINE = SummingMergeTree
ORDER BY day
SETTINGS index_granularity = 8192
;

-- ═══ daily_stats ═══
CREATE TABLE ls.daily_stats
(
    `day` Date,
    `rows_enriched` UInt64
)
ENGINE = SummingMergeTree
ORDER BY day
SETTINGS index_granularity = 8192
;

-- ═══ daily_tech ═══
CREATE TABLE ls.daily_tech
(
    `day` Date,
    `tech` LowCardinality(String),
    `cnt` UInt64
)
ENGINE = SummingMergeTree
ORDER BY (day, tech)
SETTINGS index_granularity = 8192
;

-- ═══ domains_fast ═══
CREATE VIEW ls.domains_fast
(
    `enriched_at` DateTime,
    `worker` LowCardinality(String),
    `domain` String,
    `ctl_tld` LowCardinality(String),
    `ctl_issuer` LowCardinality(String),
    `ctl_subdomain_count` Nullable(Int32),
    `ctl_subdomains` String,
    `dns_a` String,
    `dns_aaaa` String,
    `dns_mx` String,
    `dns_txt` String,
    `dns_cname` String,
    `http_status` Nullable(Int32),
    `http_response_time` Nullable(Int32),
    `http_blocked` LowCardinality(String),
    `http_content_type` LowCardinality(String),
    `http_tech` String,
    `http_apps` String,
    `http_language` LowCardinality(String),
    `http_title` String,
    `http_meta_description` String,
    `http_pages` String,
    `http_emails` String,
    `http_error` LowCardinality(String),
    `http_h1` String,
    `http_body_snippet` String,
    `business_model` LowCardinality(String),
    `industry` LowCardinality(String),
    `classification_confidence` Nullable(Float32),
    `http_schema_type` LowCardinality(String),
    `http_og_type` LowCardinality(String),
    `bgp_ip` String,
    `bgp_asn_number` LowCardinality(String),
    `bgp_asn_org` LowCardinality(String),
    `bgp_asn_country` LowCardinality(String),
    `bgp_asn_prefix` String,
    `inferred_country` LowCardinality(String),
    `rdap_domain_created_at` Nullable(DateTime),
    `rdap_domain_expires_at` Nullable(DateTime),
    `rdap_domain_updated_at` Nullable(DateTime),
    `rdap_registrar` LowCardinality(String),
    `rdap_registrar_iana_id` LowCardinality(String),
    `rdap_nameservers` String,
    `rdap_status` String,
    `rdap_error` LowCardinality(String),
    `tranco_rank` Nullable(Int32),
    `majestic_rank` Nullable(Int32),
    `majestic_ref_subnets` Nullable(Int32),
    `is_malware` LowCardinality(String),
    `is_phishing` LowCardinality(String),
    `is_disposable_email` LowCardinality(String),
    `estimated_revenue` LowCardinality(String),
    `estimated_employees` LowCardinality(String),
    `revenue_confidence` Nullable(Float32),
    `revenue_evidence` String,
    `country` LowCardinality(String),
    `is_shopify` UInt8
)
AS SELECT
    *,
    country,
    is_shopify
FROM ls.domains
;

