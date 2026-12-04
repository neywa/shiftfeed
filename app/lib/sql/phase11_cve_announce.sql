-- phase11: CVE announcements. Adds cve_records.announced_at, the ledger the
-- scraper's VEX announcement step (scraper/sources/vex/announce.py) uses to
-- turn newly eligible VEX CVEs into articles exactly once.
--
--   announced_at  null      = not yet announced. The hourly run selects these
--                             (node_os_only = false, public_date within the
--                             last 14 days, at most 100 per run), upserts each
--                             as an article, and stamps announced_at only
--                             after that upsert succeeded.
--                 not null  = done. Never selected again.
--
-- The partial index matches exactly the hourly selection's predicate.
--
-- Rollout order:
--   1. Run the ALTER and the CREATE INDEX now. Both are safe to run twice.
--   2. Deploy the scraper that reads the column (it only reports in
--      --dry-run-push until merged).
--   3. Run the final UPDATE exactly ONCE, right before merging the PR that
--      turns announcements on. It marks every CVE already stored as
--      announced, so the switch-over pushes nothing historical.
--
-- !! DO NOT RE-RUN THE UPDATE LATER. !!
-- Once announcements are live, the rows with announced_at null are the CVEs
-- waiting to be announced (new ones, or ones whose upsert failed and will be
-- retried next hour). Re-running the UPDATE stamps them all as announced:
-- they never become articles and never push, and nothing errors or logs.
-- To re-announce a single CVE, set its announced_at back to null instead.

alter table public.cve_records add column if not exists announced_at timestamptz;

create index if not exists cve_records_unannounced_idx
  on public.cve_records (public_date)
  where announced_at is null and node_os_only = false;

-- RUN ONCE, right before merging Prompt 11's PR: marks every CVE already
-- stored as announced, so the switch-over pushes nothing historical.
-- Re-running it later would silently swallow pending announcements.
update public.cve_records set announced_at = now() where announced_at is null;
