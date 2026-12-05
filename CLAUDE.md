# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

ShiftFeed — OpenShift / Kubernetes news + intelligence aggregator. Two independent subprojects share a single Supabase backend:

- `scraper/` — Python 3.11 ingestion job (RSS + GitHub Releases + Red Hat CVE API → Supabase). Also generates a daily AI briefing and sends FCM push notifications.
- `app/` — Flutter client (Android, iOS, web, desktop) that reads from the same Supabase tables and subscribes to FCM topics.

They never import from each other. The contract is the Supabase schema (curated tables: `articles`, `cve_records` and the other phase9 VEX tables, `digests`, `ocp_versions`, `submissions`; per-user tables: `user_bookmarks`, `user_alert_rules`, `user_device_tokens`, `user_digest_prefs`, `user_rss_sources`) plus FCM topic names and the per-token push payload shape. `cve_alerts` is **retired**: nothing reads or writes it since phase 4, and it is to be dropped by hand 30 days after that merge.

## Commands

### Scraper (run from repo root, not from `scraper/`)

```bash
# Install deps. The CI workflow installs them inline; pyproject.toml lists the same set.
# google-auth needs the [requests] extra — the FCM sender uses google.auth.transport.requests.
pip install httpx feedparser supabase python-dotenv beautifulsoup4 "google-auth[requests]" anthropic pyyaml
# or
pip install -e scraper/

# Run the full scrape (RSS + GitHub releases + Red Hat CVEs → upsert → notify → digest)
python -m scraper.main
```

Loads `.env` from CWD (root `.env`). Required: `SUPABASE_URL`, `SUPABASE_SECRET_KEY`. Optional: `GITHUB_TOKEN` (raises GitHub API rate limit), `ANTHROPIC_API_KEY` (digest generation), `FIREBASE_SERVICE_ACCOUNT_JSON` or `FIREBASE_SERVICE_ACCOUNT_FILE` (FCM push), `NVD_API_KEY` (raises the NVD rate limit for CVE enrichment from 5 to 50 requests/30s; without it NVD calls are spaced 6.5s apart). Without the optional ones the scraper still runs — it just skips that feature with a warning.

```bash
# One-time backfill of CVSS scores onto historical cve-tagged articles.
# NOT part of the hourly job — the ingest hook keeps new articles scored.
# Writes articles only (cve_alerts is retired); resolves from cve_records first.
python -m scraper.backfill_cve_scores            # dry run (default, writes nothing)
python -m scraper.backfill_cve_scores --commit   # apply

# Measure Red Hat's full CSAF VEX set (weekly ~430 MB archive, streamed, cached
# in ~/.cache/shiftfeed/) and optionally write it to the phase9 tables.
# Dry run by default (writes nothing). Needs the optional extra:
# pip install -e "scraper/[backfill]".
python -m scraper.backfill_vex --limit 2000              # smoke run
python -m scraper.backfill_vex --json-out vex_report.json
python -m scraper.backfill_vex --commit                  # write to Supabase
```

`backfill_vex --commit` (~5 min; first full write 2026-12-04: 8,143 CVEs, 30,642 stream rows, 3,616 advisories):
- **Pass 1** streams the CSAF *advisories* archive (~130 MB, cached + sha256-checked like the VEX one). It parses only the RHSA/RHBA/RHEA ids that in-scope CVEs reference, into `rh_advisories`. Ids missing from the archive are fetched one by one via `advisory_url()`, max 200. A failed fetch gets a row with only `fetch_error` set, which never overwrites a good row.
- **Pass 2** writes every in-scope CVE via [store.py](scraper/sources/vex/store.py). It also removes stored CVEs whose VEX file *in this archive* is now out of scope. It never removes "stored minus archive", which would delete CVEs newer than the snapshot.
- **The watermark is set only if neither pass had a write error.** `vex_sync_state.changes_watermark` takes the archive's snapshot time, which is its newest member mtime and never a constant. Rows `to_rows` refuses are counted as *rejected*, not as write errors.
- **A re-run is idempotent and reports ~everything skipped.** CVEs are compared by `content_hash`, advisories by their content.
- `--commit` refuses `--limit`, because a partial archive would set a wrong watermark.

### Flutter app (from `app/`)

```bash
flutter pub get
flutter run                        # picks a connected device/emulator
flutter test                       # all tests
flutter test test/widget_test.dart # single test file
flutter analyze                    # lints (uses analysis_options.yaml → flutter_lints)

# Web build (matches deploy_web.yml)
flutter build web --release \
  --dart-define=SUPABASE_URL=... \
  --dart-define=SUPABASE_ANON_KEY=...
```

The app prefers `--dart-define`d Supabase creds; if those are empty it falls back to `assets/.env` (loaded via `flutter_dotenv`). Web CI uses `--dart-define` and writes an empty `assets/.env` placeholder so the asset bundle doesn't fail.

## Architecture notes

### Scraper data flow

`scraper/main.py` orchestrates five stages:

1. **Fetch + tag** — `sources/rss.py::fetch_all_rss()`, `sources/github_releases.py::fetch_github_releases()`, `sources/ocp_versions.py::fetch_ocp_version_updates()`, `sources/operator_lifecycles.py::fetch_operator_lifecycles()`. Right after the OCP versions fetch, `sources/ocp_lifecycles.py::fetch_ocp_lifecycles()` writes Red Hat lifecycle dates onto the existing `ocp_versions` rows. It emits no articles, never creates rows, and runs inside its own `try/except` in `main()`, so a failure there can never block the article upsert. Each result is run through `sources/cve_tagger.py::enrich_with_cve_tags()` which scans title+summary for `CVE-YYYY-N` patterns and adds `cve` / `security` / `CVE-…` tags. After the curated fetches, `sources/user_rss.py::fetch_user_sources()` pulls every enabled row from `user_rss_sources` and ingests each user feed via `fetch_articles_for_source()` — those articles are stamped with `submitted_by=user_id` and tagged `custom_feed`. Per-user fetch errors are recorded back to `user_rss_sources.last_error` (cleared on success). There is **no Red Hat CVE fetcher in this stage**: the Hydra list fetch (`security.py`) is retired, and Red Hat CVE articles come only from the VEX announcements (1a′). Regex-tagged articles get their `cvss:X.X` in 1b, and that string is the contract read by `sources/alert_rule_matcher.py`.
1a. **VEX sync** — [sources/vex/sync.py](scraper/sources/vex/sync.py)`::sync_vex()` runs right after the fetches (user RSS included) and before 1b and the upsert. It sits inside its own `try/except` in `main()`, the same pattern as `fetch_ocp_lifecycles`, so a failure logs and the curated pipeline carries on. It keeps the phase9 catalogue (`cve_records`, `cve_product_status`, `rh_advisories`) current from Red Hat's `vex/changes.csv`. The sync itself emits no articles and no pushes: step 1a′ turns the new records into articles. Its budget (12 min / 1.5 GB) bounds how long it can delay the upsert. It prints one `VEX sync: seen=… processed=… written=… … stopped=…` line per run, and the same stats go to `vex_sync_state.last_run_stats`. See the VEX bullet under "Adding a source" for the watermark, poison and budget rules.
1a′. **VEX announcements** — [sources/vex/announce.py](scraper/sources/vex/announce.py) runs right after `sync_vex`, inside its own `try/except`. It turns newly eligible `cve_records` rows into Articles that join `all_articles` **before** 1b and the upsert. From there they go through the same upsert, `notified` ledger, severity routing, alert rules and digest as every other article, with no push code of their own. Rules:
   - **Eligible** means `announced_at IS NULL` ([phase11](app/lib/sql/phase11_cve_announce.sql)), `node_os_only = false`, and `public_date` within the last 14 days. Rows go oldest first, at most 100 per run (the cap is logged, and the rest go next run). A null `public_date` is never announced; the count is logged. RHCOS-only CVEs are refused twice: the query excludes them, and `article_from_record` raises on one (pinned in `test_vex_announce.py`).
   - **Shape:** the url is `https://access.redhat.com/security/cve/<ID>`, the url the retired Hydra list fetch used, so its old rows are updated in place, not duplicated. Tags are `security, advisory, cve, vex`, then the **raw Red Hat severity word** (never mapped to NVD's), then the CVE id, then exactly one `cvss:X.X` if scored. `enrich_with_cve_tags` runs for parity, and the one-cvss / at-most-one-severity invariants are then checked. A bad row is skipped, not raised.
   - **Url overlap:** `merge_vex_articles` de-duplicates by url against every other article this run (an RSS or user feed entry can link the same CVE page), and the **VEX article wins**. The run prints `VEX announcements: N (capped: yes/no)` and `VEX url overlap: N`.
   - **The ledger:** `mark_announced` stamps `announced_at` only for VEX articles whose `upsert_article` returned `True` (it now returns a bool). A failed or dropped one stays eligible and is retried next run. Re-upserting the same url is harmless, because `notified` stops a second push.
   - **`--dry-run-push`** reports the VEX announcements separately (id, severity, topic, public_date). It does **not** upsert them, and never calls `mark_announced`.
1b. **Score CVEs** — `sources/cve_enrichment.py::enrich_articles()` runs after CVE tagging and **before** the upsert. The `cve_tagger` regex path mints cve-tagged articles with no score (Istio bulletins, blog mentions), and an unscored article can never satisfy a Pro CVSS-threshold rule, so this closes the gap at ingest. Scores come from four places, cheapest first: (1) **`cve_records`** (`load_cached_scores`, ~8k VEX-scored CVEs, `CveScore.source == "redhat"`, severity already Red Hat's word); (2) for an article with an id `cve_records` can't score, **its own stored `articles` row** (`load_stored_scores`), reused as a whole if it already carries a `cvss:` tag and still names every CVE id the fresh copy does; (3) Red Hat Hydra's *detail* endpoint; (4) NVD on 404. RSS re-serves the same articles hourly, so layers 1 and 2 are what keep a steady-state run at ~0 API calls. Reusing the whole stored result keeps the exactly-one / max-score rule for multi-CVE bulletins, and an id a past run stripped as rejected misses the reuse, so it is re-decided by lookup. Rejected CVEs are dropped (the article is skipped) when the article IS the CVE record, otherwise just de-tagged. **A `vex`-tagged article never gains a severity word here**: VEX is authoritative for Red Hat severity. An unscored one may gain exactly one `cvss:` tag, and a scored one is untouched (`decide(add_severity=False)`). Non-vex articles still gain the looked-up word. The old `cve_alerts` score cache is gone (see stage 2).
2. **Upsert** — `SupabaseClient.upsert_article()` writes to `articles` (`ON CONFLICT url`) and returns `True`/`False`, which 1a′ uses for `announced_at`. That is the only write. **`cve_alerts` is retired**: it is no longer written (here, by `backfill_cve_scores`, or anywhere else) and no longer read. The table is kept, to be dropped by hand 30 days after the phase 4 merge.
3. **Notify** — `FCMSender` + `NotifiedCache`. `notified_cache.py` uses the `articles.notified` boolean column as the dedupe ledger; only un-notified articles tagged `cve` or `release` produce pushes. A single new alert sends a detailed notification; multiple new alerts collapse into one batch notification. Releases go to the `releases` topic. CVEs are **routed by severity** through `main.py::push_cve_alerts()` — one of four `cve_*` topics per [sources/cve_severity.py](scraper/sources/cve_severity.py) (see "CVE severity routing" below); each bucket decides single-vs-batch on its own count, so one new critical plus three new highs is a detailed critical push and a high batch, not one lump. CVE articles come from two places: VEX announcements (1a′, Red Hat) and the regex path (Istio bulletins, blogs, user feeds). Both are ordinary `cve` articles here, with the same ledger and routing. `python -m scraper.main --dry-run-push` reports what the stage *would* send (topic + CVE id + severity) without calling Firebase or touching the ledger, then exits before the release/alert-rule/digest stages. After the curated pushes, `sources/alert_rules.py` + `sources/alert_rule_matcher.py` walk every newly-arrived article from this run against each Pro user's enabled rules and dispatch per-token FCM pushes via `FCMSender.send_to_token()`. 404/410 from FCM trigger `fcm.prune_stale_token()` against `user_device_tokens`.
4. **Digest** — `digest.py::DigestGenerator.generate()` queries today's articles, calls Claude Haiku (`claude-haiku-4-5-20251001`) with a fixed briefing-format prompt, upserts into `digests` (`ON CONFLICT digest_date`), and sends an FCM push to topic `all`. Idempotent per day via `_already_generated_today()`.
5. **Personalised digests** — `digest_personal.py::run_personal_digests()` joins `user_digest_prefs` with `user_device_tokens` and matches each Pro user's `delivery_hour` against their IANA timezone vs UTC-now (uses stdlib `zoneinfo`). For matching users it calls `DigestGenerator.generate_filtered()` (no `digests` upsert, no FCM topic broadcast), then per-token pushes the result. Personal digests are ephemeral — only the curated digest hits the `digests` table.

### The wire format

`scraper/models.py::Article` is the single dataclass between fetchers and Supabase. `Article.to_dict()` defines the exact row shape — adding a column means updating both this method and the Supabase table. The Flutter side mirrors it in `app/lib/models/article.dart::Article.fromJson` (note `published_at` → `publishedAt`, plus a `created_at` field that the scraper does not set explicitly — Supabase fills it). `submitted_by` is set on the scraper side for user-RSS rows and read by Supabase RLS to scope visibility — the Flutter `Article` model can ignore it.

### What lives where

- **Supabase reads** from the Flutter client go through two repositories. [app/lib/repositories/article_repository.dart](app/lib/repositories/article_repository.dart) reads `articles`, `digests` and `ocp_versions`. `CveRepository` (next bullet) reads the CVE catalogue: `cve_records`, `cve_product_status`, `rh_advisories` and the `cve_family_facets` / `cve_component_facets` views. **The app no longer reads `cve_alerts`.** The desktop sidebar was its last reader. The scraper stopped writing it in phase 4, so the table is retired (see stage 2). `ArticleRepository` uses a `_client` getter that re-reads `Supabase.instance.client` at call time so mid-session auth changes are picked up immediately.
- **CVE catalogue reads** (phase9 tables + phase10 facet views) go through [app/lib/repositories/cve_repository.dart](app/lib/repositories/cve_repository.dart) (`CveRepository`): `fetchCveRecords` (filters + sorts, every sort ending in `cve_id` as the pagination tiebreak), `fetchCveDetail` (record + stream rows + one `in` query for advisories), `fetchFamilyFacets`, `searchComponentFacets`, `fetchLatestCveRecords`. Same call-time `_client` getter, plus an optional `client:` seam that `test/cve_repository_query_test.dart` uses to pin the exact PostgREST params. It deliberately does **not** use `_visibleToCurrentUser`: that is the `articles` RLS mirror, and these tables hold no per-user rows. Models live in [cve_record.dart](app/lib/models/cve_record.dart) and [cve_fix_status.dart](app/lib/models/cve_fix_status.dart). The CVE screen and the desktop sidebar's LATEST CVES block read through it (see "The CVE screen" under Flutter app shape). The old article-based CVE reads (`fetchCveArticles`, `fetchCveAlerts`, the `CveAlert` model, `cvssFromTags` / `cveIdsFromTags`) are gone.
- **Supabase writes** from the Flutter client (anon key + RLS):
  - `submissions` — anonymous link submissions ([submit_screen.dart](app/lib/screens/submit_screen.dart); unique `url` → `23505` surfaces as "already submitted").
  - `user_bookmarks` — cross-device bookmark sync ([bookmark_service.dart](app/lib/services/bookmark_service.dart)).
  - `user_alert_rules` — custom Pro alert rules ([alert_rule_service.dart](app/lib/services/alert_rule_service.dart)).
  - `user_device_tokens` — FCM tokens for per-user push ([device_token_service.dart](app/lib/services/device_token_service.dart)).
  - `user_digest_prefs` — personalised digest schedule ([digest_pref_service.dart](app/lib/services/digest_pref_service.dart)).
  - `user_rss_sources` — Pro custom feeds ([custom_rss_service.dart](app/lib/services/custom_rss_service.dart)).

  Every `user_*` table follows the same shape: `user_id uuid references auth.users(id)`, RLS scoping `select` / `all` to `auth.uid() = user_id`. All article writes still come from the scraper using the service-role key (which bypasses RLS).
- **On-device only** (not in Supabase): nothing user-facing — bookmarks now sync via Supabase. `SharedPreferences` is still used for transient client preferences (theme, last-seen counters) but not for portable user data.

### Authentication, Pro tier, and RLS

Two stacked auth systems on the app side:
- [`UserService`](app/lib/services/user_service.dart) wraps Supabase magic-link auth (deep-link redirect). The signed-in `auth.users.id` is the foreign key for every `user_*` table.
- [`EntitlementService`](app/lib/services/entitlement_service.dart) wraps RevenueCat and exposes `isPro()`. Most user-scoped features (alert rules, digest scheduling, custom RSS feeds, notifications) are paywall-gated via [`PaywallSheet`](app/lib/widgets/paywall_sheet.dart) with `PaywallReason.{briefing, notifications, sync}`.

RLS rules:
- All `user_*` tables: `select`/`all` policy = `auth.uid() = user_id`. The anon key sees nothing without a session JWT.
- `articles` (after [phase6_custom_rss.sql](app/lib/sql/phase6_custom_rss.sql)): two select policies — global rows where `submitted_by IS NULL` are visible to everyone; rows where `submitted_by = auth.uid()` are visible only to the owner. **History:** a legacy broad `using (true)` select policy once OR-combined with these and leaked one user's custom feed into the global firehose — when touching `articles` policies, make sure no permissive `using (true)` survives alongside them.
- The scraper uses the service-role key (`SUPABASE_SECRET_KEY`) which bypasses RLS entirely — no insert/update policies are needed for it.

**Client-side mirror of the `articles` RLS policies.** Every `articles` read in [article_repository.dart](app/lib/repositories/article_repository.dart) is wrapped in `_visibleToCurrentUser()`, which applies `submitted_by IS NULL` (signed out) or `submitted_by.is.null,submitted_by.eq.<uid>` (signed in) as defense-in-depth. RLS is still authoritative — this is a second layer so a future RLS regression can't silently leak custom feeds. If you change the `articles` select policies, change this helper to match (and vice-versa); they are a paired contract.

When adding a new per-user feature: add the table with `user_id uuid references auth.users(id) on delete cascade`, the matching RLS policy, and a singleton service that guards every method on `UserService.instance.currentUser?.id` (no-op when null). Pattern: see [alert_rule_service.dart](app/lib/services/alert_rule_service.dart) or [custom_rss_service.dart](app/lib/services/custom_rss_service.dart).

### Deduplication invariants

- `articles.url` is the unique key. Anything that changes how URLs are extracted (canonicalization, query-string trimming) will create duplicates. **Caveat (Phase 6):** because `url` is global, two users adding the same custom feed race on `submitted_by` — the last writer wins and the loser loses RLS visibility. Fixing this needs a compound key or per-user article copies; out of scope today but worth knowing.
- `cve_records.cve_id` is the unique key for the CVE catalogue, and `cve_records.announced_at` makes each CVE announce once. (`cve_alerts.cve_id` keyed the retired `cve_alerts` table.)
- `digests.digest_date` is the unique key for daily digests.
- All per-entry failures inside fetcher loops are swallowed and logged — one bad feed entry never kills the run. Don't add `raise`s inside those loops without reconsidering this.

### Tag conventions

Tags on `articles.tags` aren't just labels — several are read by other modules as a contract:

- `cve` / `release` — drive the global FCM topic pushes in stage 3. `cve` selects an article for CVE routing; its *severity* tag then picks which topic (below). `security` is just a label now — it once named the single CVE topic, which is retired.
- `CVE-YYYY-N` (uppercase) — the CVE ids an article is about. 1b scores by them (`cve_records` first). They no longer trigger any write. **Retired `cve_alerts`** (for whoever drops it): it has no schema file anywhere, because it was created ad hoc in the dashboard. Its live columns are `id, cve_id, title, article_url, severity, cvss, detected_at, notified`. Nothing reads or writes it since phase 4, so drop it by hand 30 days after that merge. The VEX catalogue (`cve_records` + `cve_product_status`, see "Supabase migrations") replaces it. RHCOS-only CVEs are stored there with `node_os_only = true` and are never announced.
- `cvss:X.X` — the CVSS base score. Format is `cvss:` + one-decimal float; consumed by [alert_rule_matcher.py](scraper/sources/alert_rule_matcher.py) for the CVSS threshold check on Pro alert rules. Emitted by [announce.py](scraper/sources/vex/announce.py) from `cve_records.cvss_score`, and by [cve_enrichment.py](scraper/sources/cve_enrichment.py) for everything the `cve_tagger` regex path mints. **Exactly one `cvss:` tag per article, always** — `alert_rule_matcher` iterates a *set* of tags keeping the last one it sees with no `break`, so a second tag makes the winning score vary between runs. A multi-CVE article carries the **max** score of its CVEs plus that CVE's severity.
- **Severity is two vocabularies, deliberately not merged.** Red Hat says `low/moderate/important/critical`; NVD says `low/medium/high/critical`. They are different scales (Red Hat's `important` spans NVD's `high` *and* `critical`), so `cve_enrichment` never maps between them — it records which source won in `CveScore.source`. Both appear in `articles.tags` (NVD's only on regex-tagged articles scored by NVD; `cve_records.severity` refuses NVD words). Anything filtering by severity must handle both. `article_card.dart` currently styles only `critical`/`important`/`moderate`, so NVD-sourced `high`/`medium` render as a plain `SECURITY` badge.

  **Red Hat's vocabulary carries almost all the traffic — this is a silent-failure trap.** Measured over all 331 cve-tagged articles (2026-07-17): `important` 194, `moderate` 111, `high` 11, `medium` 2, `critical` 6, `low` 5, no severity 2. Red Hat outnumbers NVD ~15:1. Code that handles only the NVD words looks correct, compiles, and passes any test asserting `high → High` — while silently dropping **307 of 331 articles (93%)**. Never treat `important`/`moderate` as droppable synonyms.
- `custom_feed` — Phase 6 marker on user-RSS articles; combined with `submitted_by != NULL` on the row.
- `layered-release` + `layered-product` — a Red Hat layered-product GA from [operator_lifecycles.py](scraper/sources/operator_lifecycles.py). **Deliberately NOT tagged `release`**, so these are push-silent: `release` is the exact string [main.py:368](scraper/main.py#L368) tests to build the `releases` topic push list, and `layered-release` matches nothing in any FCM path. The decision is to hold pushes until we've seen the real GA volume across ~60 operators; re-adding `release` here silently turns pushes back on. Tripwire tests live in `scraper/tests/test_operator_lifecycles.py` under "Push silence". Caveat: a Pro user's *custom alert rule* with empty categories matches every new article regardless of tag, so it can still push these per-token — the guarantee is zero **topic** pushes, not zero pushes.

### CVE severity routing (a cross-language paired contract)

A `cve`-tagged article pushes to one of four per-severity topics —
`cve_critical` / `cve_high` / `cve_medium` / `cve_low` — chosen from its severity
tag. Two mappings implement this, in two languages, and **they must agree**:

| | |
|---|---|
| [scraper/sources/cve_severity.py](scraper/sources/cve_severity.py) | `SEVERITY_TOPICS` — raw word → FCM topic. Read at push time. |
| [app/lib/models/cve_severity.dart](app/lib/models/cve_severity.dart) | `CveSeverity.fromWord` — raw word → display bucket. Drives the CVE screen's severity filter *and* the notification topics (`kCveTopics` in `notification_service.dart` derives them from the enum). |

The mapping, both vocabularies, all six words:

```
critical  → cve_critical      moderate → cve_medium   (Red Hat)
important → cve_high  (Red Hat)   medium → cve_medium   (NVD)
high      → cve_high  (NVD)          low → cve_low
```

Why it's a contract and not a coincidence: a user filters the CVE screen to HIGH
and enables the HIGH switch expecting the same set of CVEs. `app/` and `scraper/`
never import from each other, so nothing at compile time connects the two — but
`scraper/tests/test_cve_severity.py::TestDartContract` **parses the Dart source
text** and fails if either side is edited alone (same trick `nav_tabs_test.dart`
uses for tab order). If that parser breaks, fix it; deleting it silently retires
the only thing checking the contract.

Rules when touching any of this:
- **Never drop `important`/`moderate`** as apparent synonyms — see the traffic
  numbers under "Tag conventions". That edit passes review and kills 93% of pushes.
- Both sides take the **max** severity on a multi-CVE article, matching the max
  `cvss:` score the scraper already stamps. Take-first would disagree the day a
  second severity word appears.
- **Unmapped or missing severity is logged and skipped, never guessed** — a guess
  either wakes people for a low or swallows a critical. 2 of 331 live articles are
  in this state (Istio 2019 bulletins the regex path minted with no score). They
  are still marked notified, so they don't re-log hourly forever.
- Topic strings are the wire format. Renaming one on either side yields an app
  subscribed to a topic nobody publishes to — pushes stop, nothing errors.
  `app/test/cve_notifications_test.dart` pins the four names as literals.

**Retired: the `security` topic.** It once carried every CVE at every severity.
The scraper no longer sends to it, and `kRetiredTopics` in
[notification_service.dart](app/lib/services/notification_service.dart) unsubscribes
every device from it on **every launch, Pro or not** — dropping a topic from
`kProNotificationTopics` without retiring it leaves old installs subscribed forever
with no switch to turn it off. Unsubscribe is idempotent, so retirement is
self-healing across offline launches.

### CVE fix status (a cross-language paired contract)

`cve_records.fix_status` is one of exactly three wire words, `none` / `partial` / `full`, and three places must agree:

| | |
|---|---|
| [scraper/sources/vex/parser.py](scraper/sources/vex/parser.py) | `rollup()` and its `Rollup` literal type. Writes the value. |
| [phase9_cve_vex.sql](app/lib/sql/phase9_cve_vex.sql) | the `fix_status in ('none','partial','full')` check constraint. |
| [app/lib/models/cve_fix_status.dart](app/lib/models/cve_fix_status.dart) | `CveFixStatus.fromWire` / `.wire`. Reads it. |

`scraper/tests/test_vex_parser.py::TestDartFixStatusContract` parses the Dart source text (one `case 'word':` per line in `fromWire`, one `=> 'word',` per line in `wire`) and the SQL check, and fails if any side changes alone. Same technique, same rule as the severity contract: if the parser breaks, fix it. An unknown value is **null, logged once, never guessed** — a guess shows an unfixed CVE as fixed. `CveFixStatus.colorOf` picks a per-theme red/amber/green, each ≥3:1 against `surfaceOf` in its theme (`test/cve_fix_status_test.dart` measures it).

**Product labels are a second paired contract.** `cve_product_status.product` is the CPE *token*, so the app carries `kCveProductLabels` in [cve_record.dart](app/lib/models/cve_record.dart), a literal copy of `PRODUCT_LABELS` in [products.py](scraper/sources/vex/products.py). Matching rows back to `cve_records.products[]` labels doesn't work: ACM's `acm` and `multicluster_engine` both have 2.x streams, and an unversioned stream has only its product to show. `TestDartProductLabelsContract` (same file) fails on drift. **Adding a VEX product means a label on both sides.** An unknown token renders as the raw token, not a crash.

**The whole-product marker is a third.** The parser records a status that names a whole product, not a component, with the component `"(product)"` (`PRODUCT_COMPONENT` in [parser.py](scraper/sources/vex/parser.py)). That string lands in `cve_records.components`, `cve_product_status.components` and the `cve_component_facets` view. The app's copy is `kWholeProductComponent` in [cve_record.dart](app/lib/models/cve_record.dart), and it is **never displayed raw**:
- The list row shows no components at all, so the marker only matters in the detail and the facets.
- The detail lists it last, as "Entire product" in muted italic.
- `searchComponentFacets` drops it client-side. It fetches `limit + 1` rows so a page stays full, and the SQL is unchanged.

`TestDartWholeProductContract` (same file) fails if the two strings drift.

Severity filtering over `cve_records` uses `CveSeverity.wordsFor(bucket)`, the exact inverse of `fromWord`: HIGH sends `important` **and** `high` (see "Tag conventions" for why dropping `important` empties the bucket).

### Adding a source

- **RSS feed (curated):** append a `{url, source, tags}` dict to `RSS_SOURCES` in `scraper/sources/rss.py`.
- **GitHub repo releases:** append a `{repo, source, tags}` dict to `GITHUB_REPOS` in `scraper/sources/github_releases.py`. Drafts and prereleases are filtered out.
- **Security advisories:** Red Hat CVEs come **only** from the VEX catalogue: the sync (1a) plus the announcements (1a′). Scope is the CPE table in [products.py](scraper/sources/vex/products.py), so a new product to cover means a prefix and a label there (see the VEX bullet below), not a keyword list. The Hydra *list* fetch (`security.py`, per-package keyword queries) was retired in phase 4. Hydra's *detail* endpoint survives only as 1b's score lookup for CVEs outside `cve_records`. The shared keyword filter lives on in [relevance.py](scraper/sources/relevance.py) for `rss.py`'s broad feeds.
- **OCP stable-channel versions:** auto-discovered by [scraper/sources/ocp_versions.py](scraper/sources/ocp_versions.py) from the `stable-<major>.<minor>.yaml` files in `openshift/cincinnati-graph-data` (`STABLE_CHANNEL_RE`; releases matched by `OCP_RELEASE_RE` — both `\d+` for the major, so 5.x and 10.x work). Upserts into `ocp_versions` (`ON CONFLICT minor_version`) and emits an `Article` for new channels and new stable promotions. Promotion articles get a `#<version>` fragment on the channel-file URL (`…/stable-4.20.yaml#4.20.47`) because `articles.url` is the global unique key: a bare URL would upsert each promotion onto the previous row, which keeps `notified=true`, so the `releases` push would never fire again for that channel. New-channel articles keep the bare URL, which is already unique per channel, and changing it would duplicate the existing rows. Both are built by `_channel_file_url()`, and the tripwires live in `test_ocp_versions.py` under "Promotion URLs". There is no per-source config — the fetcher enumerates active channels itself via `is_active_channel(major, minor)`: every major above `ACTIVE_MAJOR_MINIMUM` (4), plus 4.x at `ACTIVE_4_MINOR_MINIMUM` (14) or later. Channels sort by the `(major, minor)` tuple — never lexically or by minor alone, or 5.0 lands below 4.20. **Mirror constants on the Flutter side:** `kOcpActiveMajorMinimum` + `kOcpActive4MinorMinimum` in [app/lib/models/ocp_version.dart](app/lib/models/ocp_version.dart), applied through `OcpVersion.isActive` and ordered by `OcpVersion.compareChannelTo` — bump both sides together when Red Hat EOLs a minor. `scraper/tests/test_ocp_versions.py::TestDartContract` parses the Dart constants and fails if either side is edited alone; if its parser breaks, fix it rather than deleting it. Anything that builds a Release Status link takes the release stream from the version's own major (`5.0.1` → `5-stable`) via `ocpReleaseStatusUrl`, never a literal `4-stable`. The Versions screen's phase badge and EUS tag come from the `ocp_versions` lifecycle columns (see "OCP lifecycle dates" below) — the old hardcoded `kOcpLifecycle` table is gone, so a new minor needs no app change. First-ever run uses `seed_only=True` so the table is primed without flooding the feed with historical articles. The Flutter side reads the table directly for [app/lib/screens/versions_screen.dart](app/lib/screens/versions_screen.dart) and the desktop sidebar widget.

- **OCP lifecycle dates:** [scraper/sources/ocp_lifecycles.py](scraper/sources/ocp_lifecycles.py) reads Red Hat's Product Life Cycle API (`/product-life-cycles/api/v1/products?name=Red Hat OpenShift Container Platform`) through `safe_fetch.fetch_feed_bytes`. It fills the six phase-7 columns on `ocp_versions` ([phase7_ocp_lifecycle.sql](app/lib/sql/phase7_ocp_lifecycle.sql)): `ga`, `is_eus`, `full_support_end`, `maintenance_end`, `eus_end`, `lifecycle_synced_at`. Notes when touching it:
  - Phase names are matched exactly. `eus_end` is the **max** of `Extended update support` and its `Term 2` / `Term 3`. `"N/A"` means undated. Only `^\d+\.\d+$` version names count, which drops the API's `"3"` and `"4.6 EUS"` entries.
  - It **only updates existing rows**, with `.update().eq("minor_version", …)` and never upsert, because `ocp_versions.py` owns row creation and `latest_stable`.
  - It **never sends `updated_at`**. That column drives "Updated X ago" on the version cards. The sync stamp is `lifecycle_synced_at`, and it records the last lifecycle *change*: rows whose stored values already match are skipped, so an unchanged hourly run writes nothing.
  - Parsing is defensive at every level. A missing product raises `ValueError` inside the parser. `fetch_ocp_lifecycles` itself never raises.
  - Tests use a pruned real response at `scraper/tests/fixtures/ocp_product_lifecycle.json`. It keeps the junk versions and the N/A phases on purpose.
  - **App side:** `OcpVersion.fromJson` parses these columns into `OcpVersion.lifecycle` ([ocp_version.dart](app/lib/models/ocp_version.dart)), and `ocpPhaseFor(v.lifecycle)` in [ocp_lifecycle.dart](app/lib/models/ocp_lifecycle.dart) turns them into the badge. Dates are parsed as **UTC calendar dates** by splitting `"YYYY-MM-DD"` into `DateTime.utc(y, m, d)` — never `DateTime.parse(...).toUtc()`, which reads local midnight and shifts every phase boundary by the device's UTC offset. Any missing/malformed required column gives `lifecycle == null` (never a throw), which renders **UNKNOWN — meaning "not yet lifecycle-synced"**. EOL rows stay hidden. The desktop sidebar shows no phase badges.

- **Layered-product (operator) GAs:** auto-discovered by [scraper/sources/operator_lifecycles.py](scraper/sources/operator_lifecycles.py) by scraping the Red Hat Operator Life Cycles page. There is no operator list in code — operators are enumerated from the page. Unlike every other fetcher this source has **no release event**, only page state, so new GAs are detected by diffing each operator's version against the `operator_versions` table (`ON CONFLICT operator_key`); the schema is documented in the module header, as with `ocp_versions.py`. Notes when touching it:
  - The **hardcoded landmarks** are the tier `<h1>` ids (`platform-agnostic`, `rolling-stream`) and nothing else. `platform-aligned` is deliberately skipped — those operators track OCP and are `ocp_versions.py`'s job. If either section can't be found the fetcher aborts cleanly, emitting nothing and leaving state untouched.
  - State is keyed on the accordion `data-id` (`operator_key`), **not the operator name** — some operators appear in two tiers (Red Hat Connectivity Link is both Agnostic and Rolling) and a name key would cross-contaminate them.
  - Only `latest_version` is compared. The page churns constantly on support-end dates; date-only edits must stay invisible.
  - `articles.url` gets an operator+version fragment (`…openshift_operators#redHatOpenshiftGitops-Agnostic-1-21`) precisely because `url` is the global unique key — a version-less URL would overwrite the prior GA in place and, with `notified` still true, silently stop all future pushes for that operator.
  - First-ever run uses `seed_only=True` (same pattern as `ocp_versions.py`): ~60 operators would otherwise land in the feed at once. The `operator_versions` table was seeded against the live page on 2026-07-16, so this path is already spent — it only re-arms if the table is emptied.
  - Tests parse a pruned fixture of the real page at `scraper/tests/fixtures/openshift_operators.html`. It intentionally retains the page's real malformed entries (a prose table row, an `N/A` version, a name-only entry) — don't "clean it up".

- **VEX CVE catalogue (phase9 tables):** lives in [scraper/sources/vex/](scraper/sources/vex/). The parser is `parser.py` and `advisories.py`, the one-off load is `backfill_vex --commit`, and the hourly incremental sync is [sync.py](scraper/sources/vex/sync.py) (stage 1a). Notes when touching it:
  - **Scope is the CPE table in [products.py](scraper/sources/vex/products.py):** one product token per prefix, grouped into families. The families are OCP, ACM (adds Global Hub), ACS, GitOps, Pipelines, Service Mesh, Virtualization, Logging and Observability (adds distributed tracing, Network Observability and power monitoring), and **Other Red Hat operators**. That last family holds ODF (and `openshift_container_storage`, ODF's legacy name), Serverless (both tokens), OADP, Builds, sandboxed containers, cert-manager, External Secrets, Compliance, File Integrity, Security Profiles, Custom Metrics Autoscaler, Kube Descheduler, Update Service, Multiarch Tuning, Secondary Scheduler, Kueue, Run Once Duration Override, the seven `workload_availability_*` tokens, Connectivity Link and Quay.
  - **Deliberately out of scope:** `openshift_ai`, `openshift_devspaces`, `openshift_lightspeed` and `lightspeed_*` are separate products with high volume; `openshift_service_on_aws` is a managed service; `hummingbird` is Red Hat Hardened Images. Adding a product means a prefix plus a `PRODUCT_LABELS` entry. The label is what gets stored in `cve_records.products`, so the app never needs the CPE table.
  - **The trap:** every prefix ends in `:`, so `cpe:/a:redhat:openshift:` never matches `openshift_*`. Without the colon, ODF, Builds, AI and the rest would all file under OCP. `test_vex_products.py` pins this.
  - **Node OS** has one shared rule, [node_os.py](scraper/sources/vex/node_os.py): `rhcos`, `openshift/ose-rhel-coreos(-N)` or `rhcos-*`. It drives both `cve_records.node_os_only` and report section k, and node-OS CVEs are flagged, never dropped.
  - **[store.py](scraper/sources/vex/store.py) is the only module that writes VEX data to Supabase.** Each CVE carries a `content_hash` (sha256 of both row sets, `updated_at` excluded), and an equal hash means no write. Writes go record (hash `"pending"`) → stream rows → stale-row delete → record with the real hash, so a half-written CVE is rewritten on the next run instead of being skipped forever.
  - **Severity is stored raw, in Red Hat's words.** NVD words are refused, never mapped.
  - **RHCOS-only CVEs are stored, not dropped**, with `cve_records.node_os_only = true`. This holds for both the backfill and the hourly sync.
  - **Hourly sync: the watermark.** `changes.csv` has no header and holds `"path","ISO-ts"` rows, newest first, with one row per path (its latest change). The sync reads rows while `ts >= changes_watermark` and stops at the first older row. It is `>=`, not `>`, because rows tie on timestamps and a run can stop between two rows of the same second. The re-processed tie rows are hash skips. The rows are handled **oldest first**, and the watermark advances to each row's timestamp right after that row is handled (written, unchanged, removed, poison-skipped, or recorded as a failure). It **never advances past a row whose handling raised**: a DB error, or a CVE write that `write_result` reports as `failed`, stops the run there and sets `last_error`. Without a watermark the sync refuses to run (backfill first).
  - **Hourly sync: failures and poison.** A file-level failure (HTTP 4xx, over the 256 MB per-file cap, malformed JSON, a document `parse_vex_or_raise` or `to_rows` refuses) is recorded in `vex_sync_failures`, and the watermark moves past it. A transport error or 5xx records one attempt and **stops the run without advancing**, so it is retried next hour. At 3 attempts a path is poison-skipped: no download, the watermark advances, and one log line per run gives the count. That way one stuck file can't stall the queue, and a Red Hat outage costs one attempt per run, not hundreds of poisoned files. A success clears the path's ledger row. A poisoned path stays skipped even if Red Hat later fixes the file; delete its ledger row to re-arm it.
  - **Hourly sync: scope changes.** A file that parses as out of scope (every in-scope product dropped out) removes the stored CVE through `store.remove_cve`.
  - **Hourly sync: budget.** A run stops cleanly after 12 min (with 1 min of it reserved for advisories) or 1.5 GB downloaded, whichever comes first, and logs `backlog=`. The rest drains over the next runs. Files average ~2 MB but reach 159 MB, so the byte budget is usually the one that binds: the first live drain handled ~730 files per 1.5 GB in under 5 min. Each file is streamed to a temp file that is deleted in every case. The largest takes ~770 MB RSS to parse. Downloads go through plain `httpx` against Red Hat's fixed host, not `safe_fetch`, and a path must match `YYYY/cve-YYYY-N.json`.
  - **Hourly sync: advisories.** Advisory ids referenced by `cve_product_status` but missing from `rh_advisories` are fetched with `advisory_url()`, at most 50 per run, with this run's writes first. The DB scan makes over-cap leftovers drain on later runs too. A 404 or an unparseable advisory gets an error row (`fetch_error`) and is retried only once its `fetched_at` is 7 days old. A 5xx or transport error leaves no row and is retried next run. The affected CVEs then get `fixed_in` recomputed by `store.refresh_fixed_in`, which goes through the same pending-hash protocol and re-spells PostgREST's timestamps the way `to_rows` does, so the hash matches a fresh parse.
  - **Hourly sync: deletions.** At most once per UTC day (`vex_sync_state.deletions_checked_at`), `vex/deletions.csv` (~15 MB, same row format) is streamed, and each CVE we hold is removed, **unless its stored `vex_modified` is newer than the deletion** (deleted, then re-published). The gate is set only if the download succeeded and every removal landed.
  - **Announcements** (`announce.py`, stage 1a′) are the only path from the catalogue to `articles`. A CVE is announced once, keyed on `cve_records.announced_at`. The rules are under stage 1a′.
  - **No new dependencies:** the sync is stdlib + `httpx`, so the `scrape.yml` pip line is unchanged.

For curated sources there is no config file — everything is in code. **Per-user RSS feeds (Phase 6) are different:** they live in `user_rss_sources` and are added by Pro users via the app, not in code. The scraper picks them up automatically each run via [`fetch_user_sources()`](scraper/sources/user_rss.py).

**Untrusted-URL safety.** Because Pro users supply arbitrary feed URLs, [`sources/rss.py`](scraper/sources/rss.py) fetches feed bytes through [`sources/safe_fetch.py::fetch_feed_bytes()`](scraper/sources/safe_fetch.py) — a scheme allowlist (http/https only), DNS+IP guard that rejects loopback/link-local/private/cloud-metadata addresses, redirect re-validation on every hop, and connect/read timeouts plus a hard response-size cap. feedparser is deliberately handed the already-fetched bytes, **never the URL**, because it would otherwise do its own unguarded network I/O (and would resolve `file://`). Keep that invariant when touching feed fetching.

### FCM: topics + per-token sends

Two delivery modes coexist:

1. **Topic broadcasts** — used for the curated firehose. The Flutter client subscribes on launch (Android/iOS only) to:
   - `all` — daily digest notifications
   - `releases` — release alerts (single + batch)
   - `cve_critical` / `cve_high` / `cve_medium` / `cve_low` — CVE alerts (single + batch), one topic per severity bucket; see "CVE severity routing" above. These four default **off** (`defaultTopicEnabled`) — a Pro user opts into each level on the CVE notifications screen. `all` and `releases` keep the historical opt-out default.
   - `security` — **retired.** Nothing publishes to it; every device unsubscribes on launch. See "CVE severity routing".

   Subscription is decided by `NotificationService.planTopicSubscriptions()` (pure, prefs-only, testable) and performed by `applyTopicSubscriptions()` (the Firebase I/O). Keep that split — the reconcile rules are untestable otherwise, since `FirebaseMessaging.instance` throws without a live Firebase. For the same reason every `FirebaseMessaging.instance` access sits *inside* a try/catch: a failed Firebase init must not propagate out of a settings toggle.
2. **Per-token sends** — used for Pro user-scoped pushes (custom alert rules, personalised digests). [`DeviceTokenService`](app/lib/services/device_token_service.dart) registers the device's FCM token in `user_device_tokens` after sign-in / token refresh; the scraper joins that table when dispatching via [`FCMSender.send_to_token()`](scraper/fcm.py). On 404/410 the token is pruned automatically.

Notification channel ID is `shiftfeed_alerts` and must match between [scraper/fcm.py](scraper/fcm.py) and [app/lib/services/notification_service.dart](app/lib/services/notification_service.dart). The Firebase project ID is hardcoded in `scraper/fcm.py::FCM_URL`.

### Flutter app shape

[app/lib/main.dart](app/lib/main.dart) initializes Supabase, then conditionally initializes Firebase + `NotificationService` only when `!kIsWeb && (Android || iOS)` — Linux/macOS/Windows/web skip Firebase. `ArticleRepository` ([app/lib/repositories/article_repository.dart](app/lib/repositories/article_repository.dart)) serves the feed: both `HomeScreen` and `DigestScreen` go through it. The VEX catalogue goes through `CveRepository`, read by `CveScreen` and by `HomeScreen`'s LATEST CVES sidebar block. `ThemeNotifier` + `provider` drive light/dark switching.

**Mobile vs desktop layout split.** `HomeScreen.build` routes at `_desktopBreakpoint = 900` between `_buildMobile` (BottomNav + IndexedStack of feed/versions/cves/saved/settings) and `_buildDesktop` (left sidebar nav + grid + right sidebar with OCP versions, latest CVEs, top sources, popular tags). Same state, repository, and search backing — completely different shells. Editing the feed UI usually means updating both paths.

**The desktop sidebar's LATEST CVES block** is `LatestCvesSidebar` in [home_screen.dart](app/lib/screens/home_screen.dart). It is a public widget, not a `HomeScreen` method, so `test/latest_cves_sidebar_test.dart` can pump it without Supabase. It shows `fetchLatestCveRecords(limit: 4)`. Each row has two lines. Line 1 is a fix-status dot (`CveFixStatus.colorOf`, or a hollow muted ring when the status is unknown), the CVE id and a right-aligned `timeago(public_date)`. Line 2 is the title, up to two lines with ellipsis, indented under the id. A one-line row left the title ~8 characters in the ~240dp sidebar. The test pins at least 30 visible characters at text scale 1.0 and 1.3. The header and VIEW ALL open `CveScreen`. A row opens `CveScreen(initialCveId: id)`, pushed with `isTab: false`. The detail route is pushed once after the first frame, at every width. The CVE need not be on the list's first page, because the detail view fetches by id. The block hides when the list is empty or the load fails. Mobile has no such block: CVEs are a bottom-nav tab.

**Bottom-nav tabs are declared in [nav_tabs.dart](app/lib/screens/nav_tabs.dart), never as integer literals.** The `NavTab` enum is the source of truth for tab order; `bottomNavItems` builds the bar from it, and `NavTab.isValidIndex` is the bounds guard. This exists because the nav previously used bare indices (`_bottomNavIndex == 2` driving the Versions self-heal refetch and the Saved swipe hint, plus an `i > 3` guard), and inserting a tab meant hand-shifting every one — **a missed shift fails silently**: it still compiles, the analyzer says nothing, and the swipe hint just quietly fires on the wrong tab or a real tab routes to "Coming soon". Compare `_bottomNavIndex` to `NavTab.<tab>.index` only. The one invariant the enum can't enforce is that the `IndexedStack` children stay in the same order; `test/nav_tabs_test.dart` pins that (and the no-bare-literal rule) by asserting against the source text.

**Screen names are a trap.** [settings_screen.dart](app/lib/screens/settings_screen.dart) (`SettingsScreen`) is the *Settings* tab — the thing users change. [about_screen.dart](app/lib/screens/about_screen.dart) (`AboutScreen`) is a separate screen pushed from a row at the bottom of Settings, holding app identity (icon, version via `release_info.dart`, tagline), the Data section, external links, and the RevenueCat ID copy. Historically `AboutScreen` *was* the settings tab; don't conflate them.

**Settings' Notifications section is two switches plus a tile.** `_NotificationsSection` holds the `all` and `releases` switches inline; CVE alerts are a `ListTile` pushing [cve_notifications_screen.dart](app/lib/screens/cve_notifications_screen.dart), because four independent per-severity subscriptions don't collapse into one on/off. That screen's rows are generated from `CveSeverity.values` (labels, order and colours from the same enum the CVE screen filters by) — don't hand-write the four rows, or the notification labels drift from the badges. Pro-gating is the shared pattern: re-check `EntitlementService.isPro()` on **every flip** rather than trusting a cached value, revert the switch and show `PaywallSheet(reason: PaywallReason.notifications)` when it fails.

**One app bar across the four tabs.** [main_app_bar.dart](app/lib/widgets/main_app_bar.dart) renders the wordmark ([brand_title.dart](app/lib/widgets/brand_title.dart), which resolves the PRO badge itself off `EntitlementService`) plus four actions: search, view-mode toggle, AI Briefing (Pro-gated via the shared top-level `openDigest(context)` — web exempt), theme toggle. Actions a screen can't act on are **greyed, not dropped**, so the bar's shape never shifts: `onSearch` is null everywhere but the feed, `viewToggleEnabled` is true only on feed + Saved. `VersionsScreen` / `BookmarksScreen` / `SettingsScreen` each take an `isTab` flag — true inside the `IndexedStack` (wear `MainAppBar`), false when the desktop sidebar pushes them as routes (keep their own descriptive title + back arrow). Both paths exist in every one of those files.

**View mode is global.** `LayoutNotifier` (`ViewMode.grid` = full card, `ViewMode.list` = compact) is an app-wide provider persisted to `SharedPreferences`; the feed *and* the Saved list both pass `compact:` to `ArticleCard` from it. A new card list should honour it too.

**Saved screen.** Removal is swipe-only (`Dismissible` + Undo snackbar) plus the in-card bookmark icon; there is deliberately no bulk clear-all and no bookmark export — `ExportService` now shares the AI briefing and nothing else. Because the swipe isn't discoverable, the first card demos it on every visit (slide out, bounce back) until the user really swipe-deletes once, which sets the `saved_swipe_hint_done` pref. The replay hangs off the same `isActive` flag pattern `VersionsScreen` uses: the `IndexedStack` keeps the State alive, so `initState` fires once and `didUpdateWidget` is what sees a tab revisit.

**Theme awareness.** Don't hardcode `kSurface` / `kTextPrimary` etc. in widgets — use the helpers in [app/lib/theme/app_theme.dart](app/lib/theme/app_theme.dart) (`surfaceOf(context)`, `borderOf(context)`, `textMutedOf(context)`, etc.) or the theme-aware getters on widgets like `HomeScreen`'s `_textPrimary` / `_surface` / `_border`. That's how light mode stays correct.

**Selection controls are shared: [filter_pill.dart](app/lib/widgets/filter_pill.dart) (multi/single-select chips) and [toggle_button.dart](app/lib/widgets/toggle_button.dart) (single-select).** `FilterPill` is used by the feed and by every CVE control row; `ToggleButton` is now only the feed's full-size desktop Latest/Top. Reuse them rather than rolling a new chip. The CVE screen originally did roll its own, with a transparent fill and `kTextMuted` text — 2.61:1 in dark mode, under WCAG's 4.5:1 for text and even its 3:1 for UI. **Both now use a 6dp radius, matching the info cards** (CVE rows, version cards, submit form) so controls and content read as one language; `FilterPill` was squared off from 20. On the CVE screen the sort row (single-select) is the **same `FilterPill`** as the severity and fix-status rows (multi-select), so the only cues that tell them apart are the SORT / FILTER / FIX STATUS labels and the fill colours. If they ever need to read as more distinct, change fill or type, not the pill. `test/cve_controls_layout_test.dart` pins sort and severity pills to one height and one unselected body. Note the feed's `ArticleCard` is still 8dp, the one card that doesn't match the 6dp majority.

*History:* `ToggleButton` once had a `dense` mode for the CVE sort row, which had to defeat both `FilledButton`'s 48dp `minimumSize` and `MaterialTapTargetSize.padded` to match a 28dp pill. The sort row moved to `FilterPill` and `dense` was removed; if a pill-height `FilledButton` is ever needed again, padding alone won't do it.

**The CVE screen** ([cve_screen.dart](app/lib/screens/cve_screen.dart)) lists `cve_records` (the phase9 VEX catalogue), never articles. Sorting and filtering are all server-side, through `CveRepository.fetchCveRecords`. There are three sorts, labelled `Published` / `Fixed` / `CVE ID` (the `CveSort` enum is still `published` / `fixDate` / `number`; the short labels keep all three on one line at 384dp and text scale 1.0, and the `Wrap` takes over above that) and these filters: severity pills, fix status, product family (facet counts), components (debounced 300 ms search over `cve_component_facets`, AND semantics) and Hide RHCOS-only, which defaults **off**. Every sort or filter change goes through `_load()`. That resets pagination, and a generation counter drops responses from a superseded load. Navigation is the same at every width: a row tap pushes [CveDetailView](app/lib/widgets/cve_detail_view.dart) as a route, and there is no master-detail pane. Only the controls split at `kCveDesktopBreakpoint` (900, mirroring `home_screen`'s breakpoint), on the screen's *own* width, so the desktop sidebar's pushed route (`isTab: false`) gets the same treatment:
- **Below 900:** the list. The non-severity filters sit in a bottom sheet ([cve_filter_panel.dart](app/lib/widgets/cve_filter_panel.dart), `CveFilterSheet`) opened from a `FILTERS · N` pill at the end of the FILTER row. The sheet edits a draft and applies it on **any** close (Done, drag, barrier), reloading only if the draft changed. The keyboard inset pads the **sheet**, not the list inside it. Padding the list left its viewport running behind the keyboard, so the focused component search was never scrolled into view (`cve_filter_panel_test.dart` pins this). A row tap pushes [CveDetailView](app/lib/widgets/cve_detail_view.dart) as a route.
- **900 and up:** inline controls. Inline: SORT, FILTER (severity) and FIX STATUS, a third labelled row like the other two (label left, [`CveFixStatusPills`](app/lib/widgets/cve_filter_panel.dart) on the same line; the mobile sheet uses the same widget under a FIX STATUS heading, through `CveFilterPanel`). Product family, component and Hide RHCOS-only sit behind a `MORE FILTERS · N` toggle (`CveFilterSelection.moreCount`). The toggle sits at the right end of the FIX STATUS row, on the controls' right edge (the list's hPad), 8dp after the `Expanded` fix-status pills. The row is start-aligned, so if those pills wrap the toggle stays on their first line. The expanded panel is indented to the pill axis (`_onPillAxis`: a blank label slot plus `_labelGap`), so the first SORT, severity, fix-status and family pills share one left edge. `cve_screen_layout_test.dart` pins that at text scale 1.0 and 1.3, plus the toggle's right edge and its vertical centre against the first fix pill, and checks the toggle stays on that row at 900dp and scale 1.3. It is collapsed by default, and its expanded state is plain screen State, so it lasts one session and is never persisted. This took controls → first row from ~489 px to 180 px at 1280 wide (web, light); moving FIX STATUS from a heading-above row to a labelled row then saved its heading line too, and moving the toggle onto that row saved its own line (161.0 → 125.0dp in the widget test at 1280). The facets only render when expanded, and while loading they hold a placeholder row of exactly `FilterPill.heightOf`, so loading them never moves the list (`cve_screen_layout_test.dart` pins the first row's y across a facet load). The list (controls and rows together, so they share one left edge) spans the full window width with 12dp side padding. The pushed detail is capped at `kCveDetailMaxWidth` (860dp) and centred, through `CveDetailView(maxContentWidth:)`. Phones are far narrower, so mobile renders identically.

Rows are [CveRecordRow](app/lib/widgets/cve_record_row.dart): `Card(margin: zero)`, 6dp radius, the severity stripe as a left border (not an `IntrinsicHeight` row). A row has two lines. **Line 1:** the id, severity badge, CVSS badge and RHCOS chip in an `Expanded` `Wrap` on the left. The right side holds the date, which follows the sort (bare `3 Dec 2026` under Published and CVE ID, `Fixed 3 Dec 2026` / `No fix yet` under Fixed), then a `CveFixDot`. The date never ellipsises or clips. When space runs short, the badges wrap to a second run instead. The row is `crossAxisAlignment.start`, and a hidden zero-width strut (the id style plus a badge) makes the right group exactly as tall as the Wrap's first run. That keeps the date and dot centred on the id's line when badges wrap, and it is layout, not a build-time measurement (see `_rowLabel` below). **Line 2:** the title, at most two lines. Families and components are not on the row. The detail has them. **The row's fix light is the dot alone.** Its meaning rests on a `Tooltip` (the status label) and a `Semantics` label (`Fix status: Partially fixed`). The inner dot is excluded from semantics and the Tooltip's own semantics are off, so a screen reader reads it once. A plain tap on the dot still opens the row. The detail keeps `CveFixLight`, dot plus text. An unknown status is a hollow `textMutedOf` ring (`Fix status: unknown`), the same mark as the LATEST CVES sidebar, never a guessed colour. A status colour is a 3:1 mark, never text: any fix label is in a theme text colour. The date and RHCOS chip are `textSecondaryOf`, not muted: muted measured 2.33:1 (light) / 2.61:1 (dark) on the card, and secondary measures 4.91 / 6.84. `cve_row_layout_test.dart` pins the widest line 1 (6-digit id, CRITICAL, CVSS, RHCOS, partial) at 384dp, text scale 1.0 and 1.3, with both date forms, and checks that the date renders at its full intrinsic width. The detail groups streams by family → product with a numeric version order (`groupStreams`: minors ascending, then the major-only "N.x (other versions)" row), since the repository's text order puts "4" before "4.22". `FilterPill` gained an optional `leading` widget for the fix-status dots; it must stay no taller than the line box, or the pill outgrows `heightOf`. Widget tests inject a fake through `CveScreen(repository:)`, and `test/cve_test_support.dart` holds it.

**The CVE control block runs on an 8dp rhythm** (`_gap` in [cve_screen.dart](app/lib/screens/cve_screen.dart)): red rule → SORT → FILTER → (desktop: FIX STATUS, with MORE FILTERS at its right end → expanded panel, which sits 2 × `_gap` below that row) → grey divider → first card. Row labels are `FilterPill.fontSize` (w700, letterSpacing 1.5, `textSecondaryOf`), the same size as the pill text. The section headings inside `CveFilterPanel` (PRODUCT FAMILY, COMPONENTS, the mobile sheet's FIX STATUS) stay 9px. The pill rows are `Wrap`s with `runSpacing: _gap`, so a row that outgrows the line (large text scales) wraps instead of hiding a pill in a sideways scroll; at 384dp and text scale 1.0 the three sort pills fit one line (pinned). The block scrolls in the body, **not** in `MainAppBar.bottom`, so the CVE tab's `bottomHeight` is 0. Moving it into the app bar requires a measured `bottomHeight`, and `cve_controls_layout_test.dart` fails until you do. The row labels share one column width so every row's first pill shares a left edge. The column is as wide as the widest label **among the rows shown**: SORT / FILTER / FIX STATUS on desktop, SORT / FILTER only on mobile, which has no FIX STATUS row (a wider column would squeeze the sort pills at 384dp; `cve_controls_layout_test.dart` pins it). That width comes from **layout, not a build-time measurement**: each label slot (`_rowLabel`, given the label set) stacks invisible copies of the other labels. Consequence for tests: `find.text('FIX STATUS')` also finds those invisible copies, so find a label by its `cve-row-label-<LABEL>` key. The slot's height is `FilterPill.heightOf` measured in the slot's own context (a `Builder` under the Scaffold's Material). Measured with the screen State's context it resolved a different `DefaultTextStyle`, gave 23dp beside 28dp pills, and sat every label 2.5dp above its pills' centre. A `TextPainter` in `build()` measured the fallback font on web before IBM Plex had loaded, nothing rebuilt it when Plex arrived, and 'FILTER' lost the leg of its R. Don't hardcode the width, and don't go back to measuring it in build. Verify spacing by measuring pixel rows off a device screenshot. Measured on the S22 Ultra (both themes, profile build, 2026-12-04): rule → sort 20 px, sort → filter 20 px, between the FILTER row's two wrap lines 21 px, filter → divider 20 px, divider → first card 20 px. Nominal 8dp is 22.5 px at 450dpi. The box edges anti-alias about 1 px outward on each side, so a measured gap of 20 px is a nominal 22.5, and the rows' top-to-top pitch measured 100 px against 101.25 nominal. Don't chase the 2 px.

Text on a selected (solid accent) fill must come from `onAccent(color)`, never a hardcoded `Colors.white`: the severity amber `#FFAA00` renders at 1.91:1 against white. `onAccent`'s `kAccentLuminanceThreshold` is **0.40, not the conventional 0.5, on purpose** — amber measures 0.5001, so a 0.5 rule decides it by 0.0001 and any palette tweak flips it silently. Every color the feed passes sits below 0.31, so they all resolve to white and render unchanged; `test/filter_pill_test.dart` pins both facts. Known gap: `CveSeverity.high` and the feed's SECURITY chip share `#FF6600` at 2.94:1 white — under the 3:1 UI floor. Darkening that one shared orange fixes both screens at once.

**Selected fix-status pills fill with the status's own colour** (`CveFixStatus.selectedFillOf`), never `kRed`: a red "Fixed" pill reads as the opposite of what it says. Text and dot come from `onAccent(fill)`, and the dot becomes an onAccent disc with a ring so it stays visible on the fill. `selectedFillOf` equals `colorOf` except for dark-theme "Not fixed". There the bright `#FF5C5C` (which an *unselected* dot needs for 3:1 against the dark surface) gave white text at only 3.03:1, so the selected fill uses the light theme's `#C62828` instead. Measured text contrast on the fill: dark none 5.62, partial 11.48, full 11.77; light none 5.62, partial 4.67, full 5.13. `cve_filter_panel_test.dart` asserts ≥4.5 for all six, and that unselected dots keep `colorOf`.

**Links use `linkOf(context)`** ([app_theme.dart](app/lib/theme/app_theme.dart)), not `kRed`: `kRed` as text on `surfaceOf` is 3.84:1 dark / 4.16:1 light. `linkOf` is `#FF6B6B` (6.27:1) / `#C62828` (5.16:1). The CVE detail's advisory links and its "Show more" use it, and `test/link_color_test.dart` pins both themes at ≥4.5.

**`FilterPill.heightOf(context)` is measured, not computed.** `MainAppBar.bottomHeight` must be ≥ the chip row's real height (preferredSize is read before `bottom` is laid out), and the old call-site formula guessed `fontSize * 1.3 + padding` = 26.3dp against a real 28.0dp — the app bar had been silently under-reserving. There is no multiplier that predicts it: `Text` merges its style over the ambient `DefaultTextStyle`, so the line box depends on the theme's font metrics *and* its `height` multiplier. `heightOf` runs a `TextPainter` over the merged style. Same trap as [text_metrics.dart](app/lib/theme/text_metrics.dart) — measure, don't derive.

**Spacing is optical, and two things lie to you.** Gaps in this UI are measured to the *glyphs*, not the widget boxes, because a `Text`'s line box carries a blank strip above its glyphs and another below the baseline — a nominal 16dp can render as 21dp. [theme/text_metrics.dart](app/lib/theme/text_metrics.dart) (`inkTop(size, height)` / `inkBottom(size, height)`, constants measured off a device screenshot) is the shared compensation, used by [article_card.dart](app/lib/widgets/article_card.dart) and [settings_screen.dart](app/lib/screens/settings_screen.dart). It only applies to text that sets an explicit `height` + `leadingDistribution: TextLeadingDistribution.even`. Second liar: Material's `Card` defaults to a **4dp margin on every side** — set `margin: EdgeInsets.zero` or every gap between stacked cards is silently 8dp larger than written. When changing spacing, verify on a device (`adb exec-out screencap`) and measure pixel rows; the nominal numbers in the code will not match what you see otherwise.

### Two env files, two keys

| File | Key type | Consumer |
|---|---|---|
| `/.env` (gitignored) | `SUPABASE_SECRET_KEY` (service role), `ANTHROPIC_API_KEY`, optional `GITHUB_TOKEN`, optional Firebase SA | scraper, CI |
| `/firebase-service-account.json` (gitignored) | Firebase service account | scraper, local FCM |
| `/app/assets/.env` (bundled asset) | `SUPABASE_ANON_KEY` (publishable) | Flutter app, local builds |
| `--dart-define` (build-time) | `SUPABASE_URL`, `SUPABASE_ANON_KEY` | Flutter web CI |

Never put the service-role key in `app/assets/.env` — that file ships inside the built app.

### Android release signing

[app/android/app/build.gradle.kts](app/android/app/build.gradle.kts) reads `app/android/key.properties` (gitignored) for the release keystore at `keystore/shiftfeed-keystore.jks` (also gitignored — both paths are explicitly excluded in `.gitignore`). If `key.properties` is absent, release builds fall back to the debug signing config — useful locally, never for Play Store uploads.

When building a release AAB, follow the ritual in ~/coding/skills/flutter-aab-release.md. The version is tracked in three places that the ritual keeps in sync: `version: x.y.z+b` in [app/pubspec.yaml](app/pubspec.yaml), the `kAppVersion` / `kBuildNumber` / `kReleaseName` constants in [app/lib/release_info.dart](app/lib/release_info.dart) (rendered on the About screen alongside the live `package_info_plus` version), and a new row in [app/RELEASES.md](app/RELEASES.md). Codenames are alliterative and advance one letter per release.

### targetSdk 36 (Android 16) compliance — settled, don't re-litigate

**Status: done and verified.** `targetSdk = 36` at [app/android/app/build.gradle.kts:39](app/android/app/build.gradle.kts#L39), shipped in 1.3.2 / vc18. `compileSdk` was **already** 36 and `minSdk` stays `flutter.minSdkVersion` (resolves to 24) — the bump was a one-line change. AGP 8.11.1 and Kotlin 2.2.20 ([app/android/settings.gradle.kts](app/android/settings.gradle.kts)) plus Gradle 8.14 (wrapper) all sit well past the AGP 8.6 / Gradle 8.9 floor API 36 needs, so no toolchain work was required. 16 KB page alignment passes on the release artifact (all 12 `.so` at `2**14`/`2**16`, `zipalign -c -P 16` clean).

**Verify on hardware — the emulator does not work on this host.** The `Medium_Phone_API_36.1` AVD segfaults mid-boot under every GPU mode tried (windowed `swiftshader_indirect`, headless `swiftshader_indirect`, `-gpu off`) because the machine has no real GPU; `flutter doctor` reports `llvmpipe` software rendering. Verification was done on a physical Galaxy S22 Ultra (SM-S908B, Android 16 / API 36, 1080×2316 @ 450dpi, 384dp wide, 1dp = 2.8125px). Don't spend time re-trying the emulator here.

**The bump changed nothing visually, and that is measured, not assumed.** Installing the targetSdk 35 build (1.3.1 / vc17) and the targetSdk 36 build (1.3.2 / vc18) in turn on the same device and diffing the captures gives a mean absolute difference per channel of **0.00** across the app bar, feed body, bottom nav and system nav bar; the only non-zero region is the status bar (3.42), which is the clock digits between captures. The reason is that **Flutter has rendered edge-to-edge on Android since 3.27 regardless of `targetSdk`** — API 36 merely removes the `windowOptOutEdgeToEdgeEnforcement` escape hatch, which this app never set. Verified findings:

- **Edge-to-edge insets are correct.** The app window is full-bleed (`frame=[0,0][1080,2316]`). Bottom-nav content ends at y=2146, the system nav bar starts at y=2181 — **35px / 12.4dp clearance, no overlap**, same boundary in both themes. `Scaffold` applies the bottom inset for the `BottomNavigationBar` at [app/lib/screens/home_screen.dart:681](app/lib/screens/home_screen.dart#L681), and `SafeArea` holds the WebView clear in [app/lib/screens/article_detail_screen.dart](app/lib/screens/article_detail_screen.dart).
- **Back navigation works.** Routes pop and modal sheets dismiss with no crash and no blank frame — a fade/zoom (`ZoomPageTransitionsBuilder`, Flutter's default) completing in ~150ms. Dismissing the paywall sheet restores a screen pixel-identical to the one beneath it.
- **Status bar contrast is correct in both themes** — light icons on `rgb(13,13,13)`, dark icons on `rgb(255,255,255)`, from the opposing `systemOverlayStyle` values at [app/lib/theme/app_theme.dart:137](app/lib/theme/app_theme.dart#L137) and [:177](app/lib/theme/app_theme.dart#L177).

**Cosmetic quirk that is NOT a regression — don't "fix" it.** Under the light theme the system nav bar band renders dark grey `rgb(49,49,49)` directly beneath a near-white app surface `rgb(245,245,245)`. This is Android's own scrim for 3-button navigation under edge-to-edge, not app behavior, and the A/B above proves it is already present at `targetSdk 35`. Changing app colors will not move it.

**Known gap: no predictive back preview.** There is no `PredictiveBackPageTransitionsBuilder` — in fact no `pageTransitionsTheme` at all — anywhere in `app/lib/`, so Flutter falls back to `ZoomPageTransitionsBuilder` and Android 16's predictive back preview animation never renders. Back still *functions*. This is **not a compliance blocker and is unrelated to the targetSdk bump**; it was equally absent at 35. If it's ever wanted, the fix is a `pageTransitionsTheme` entry in [app/lib/theme/app_theme.dart](app/lib/theme/app_theme.dart).

**Open scope — untested, not failing.** Treat these as gaps in coverage, not known-good:

- **Predictive back under gesture navigation.** The test device runs 3-button nav (`navigation_mode=0`), where no back-swipe exists. It cannot be switched over adb: writing `navigation_mode=2` is accepted but One UI's SystemUI keeps rendering three buttons and reconciles by re-enabling the `threebutton` overlay. Testing this needs the nav mode changed by hand in device Settings.
- **Large-screen layout ≥600dp.** API 36 ignores `screenOrientation` / `resizableActivity` on large displays, which is the one behavior change that could reach the desktop shell at the 900dp breakpoint. The test device is 384dp wide, so only the mobile layout was exercised.
- **Pro-gated sheet content.** No account was signed in, so `_AlertRuleEditSheet`, `_DigestScheduleSheet` and `_AddRssSourceSheet` ([app/lib/screens/settings_screen.dart](app/lib/screens/settings_screen.dart)) all resolved to `PaywallSheet` rather than their own bodies.

### CI

- [.github/workflows/scrape.yml](.github/workflows/scrape.yml) runs `python -m scraper.main`. It is **dispatch-only** (`workflow_dispatch`), not on a GitHub cron; see "Scrape scheduling" below. **Deps are listed inline in the workflow's `pip install` line, not pulled from `pyproject.toml`. Adding a scraper dependency means updating BOTH [scraper/pyproject.toml](scraper/pyproject.toml) AND that pip install line.**
- [.github/workflows/deploy_web.yml](.github/workflows/deploy_web.yml) runs on every push to `main`: `flutter build web` with Supabase creds via `--dart-define`, then `peaceiris/actions-gh-pages` publishes `app/build/web` to the `gh-pages` branch (live at https://neywa.github.io/shiftfeed/, base href `/shiftfeed/`).

#### Scrape scheduling

The clock is the Supabase pg_cron job `dispatch-scrape-hourly` ([phase8_scrape_cron.sql](app/lib/sql/phase8_scrape_cron.sql)), which calls GitHub's `workflow_dispatch` API at :05 every hour. It authenticates with a fine-grained PAT (Actions read/write on `neywa/shiftfeed` only) stored in Supabase Vault as `gh_scrape_dispatch_token`. The token is never in the repo.

**Don't re-add `schedule:` to scrape.yml, not even as a fallback.** GitHub's cron actually ran ~4x/day, and GitHub auto-disables scheduled workflows after 60 days without a commit (outage 2026-11-13 to 2026-11-20). Re-adding the trigger brings the auto-disable back, and a disabled workflow also rejects dispatches, so it would take the pg_cron path down with it.

The workflow's `concurrency` group (`scrape`, no cancel-in-progress) keeps a manual run and the hourly dispatch from overlapping, which could double-send pushes before the `notified` ledger is written.

**Dead-man's switch:** the last step pings a healthchecks.io check (period 1h, grace 11h, so it alerts after 12h without a successful run) via the `HEALTHCHECK_PING_URL` repo secret. The ping runs only on success, and a failed ping doesn't fail the scrape. An alert usually means one of:

- **Expired token:** no new runs in Actions, and `net._http_response` shows 401. Replace the PAT in Vault. (If the Vault secret is *missing*, the function raises before any HTTP call, so look in `cron.job_run_details` instead.)
- **Supabase project paused:** no new runs in Actions, because pg_cron isn't running.
- **The scraper itself failing:** runs exist in Actions but are red.

## Supabase migrations

SQL migration files live in `app/lib/sql/`. Run them manually in the Supabase dashboard SQL editor in phase order. They are not executed by the app.

- **phase9** ([phase9_cve_vex.sql](app/lib/sql/phase9_cve_vex.sql)): VEX-sourced CVE catalogue — `cve_records`, `cve_product_status`, `rh_advisories` (public select-only) plus `vex_sync_state` / `vex_sync_failures` (RLS on, no policies: service role only). Written by the Phase 2 VEX store. It replaces `cve_alerts`, retired in phase 4. RHCOS-only CVEs are stored, flagged `node_os_only = true`, not dropped.
- **phase10** ([phase10_cve_facets.sql](app/lib/sql/phase10_cve_facets.sql)): two facet views, `cve_component_facets` (component → `cve_count`) and `cve_family_facets` (family → `cve_count`), select-only for anon/authenticated. Both are `security_invoker = true`, so they obey `cve_records`' RLS. **Without that flag a view runs as its owner and bypasses RLS**, so any new view over these tables needs it too.
- **phase11** ([phase11_cve_announce.sql](app/lib/sql/phase11_cve_announce.sql)): `cve_records.announced_at` plus a partial index for the announcement query (stage 1a′). **Its final UPDATE runs ONCE, right before merging the PR that turns announcements on**, to mark the history announced. Re-running it later stamps every CVE still waiting, and those CVEs never become articles or pushes, with no error. To re-announce one CVE, null its `announced_at`.
