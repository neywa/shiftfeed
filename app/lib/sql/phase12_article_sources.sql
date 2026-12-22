-- phase12: article_sources, the distinct (source, submitted_by) pairs of the
-- feed's articles, for the app's sources list (desktop left panel SOURCES,
-- phone feed source pills). View only: the articles table and its policies
-- are unchanged. Safe to run twice (`create or replace` + an idempotent
-- revoke/grant).
--
-- Why: ArticleRepository.fetchSources used to select `source` from every
-- visible article and de-duplicate in the app. PostgREST returns at most
-- 1000 rows, and articles holds ~2400, so sources went missing (2026-12-22:
-- Aqua Security and Azure Red Hat OpenShift). This view returns one row per
-- source and owner, far under the cap however many articles there are.
--
-- Columns:
--   source        the article's source label.
--   submitted_by  null for curated rows, the owner's auth.users id for a
--                 Pro user's custom-feed rows. It is here so the app can
--                 apply its client-side RLS mirror (`_visibleToCurrentUser`)
--                 to this read like every other articles read. A source can
--                 appear twice: once public, once as the caller's own.
--
-- RLS: `security_invoker = true` is REQUIRED, not decoration. It makes the
-- view run with the CALLER's privileges, so it obeys the two phase6 select
-- policies on articles (public rows, plus the caller's own custom-feed
-- rows). Without it a Postgres view runs as its owner (postgres in
-- Supabase), bypasses RLS on articles, and shows every user's custom feed
-- names to everyone.
--
-- Red Hat CVE pages: the `url not like` prefix leaves out the per-CVE
-- announcement articles, which the feed hides too. It is a paired contract
-- with `CVE_URL` in scraper/sources/vex/announce.py and
-- `kRedHatCvePageUrlPrefix` in app/lib/repositories/article_repository.dart;
-- TestDartFeedExclusionContract in scraper/tests/test_vex_announce.py fails
-- if any of the three drifts. The view has no url column, so the app can't
-- apply that filter itself.
--
-- Grants: select only, for anon and authenticated. Supabase grants those
-- roles full privileges on new relations by default; the revoke drops them
-- first so the view can never be a write target.
--
-- Rollout: run this BEFORE merging the PR that makes fetchSources read the
-- view. Without the view the app's request fails and it shows no sources
-- at all.

create or replace view public.article_sources
  with (security_invoker = true) as
  select distinct a.source, a.submitted_by
    from public.articles a
   where a.url not like 'https://access.redhat.com/security/cve/%';

revoke all on public.article_sources from anon, authenticated;
grant select on public.article_sources to anon, authenticated;

-- ===== verification (run separately after the script) =====
-- select relname, reloptions from pg_class where relname = 'article_sources';
-- Expected: reloptions contains security_invoker=true.
--
-- select count(*) from public.article_sources where submitted_by is null;
-- select count(distinct source) from public.articles
--  where submitted_by is null
--    and url not like 'https://access.redhat.com/security/cve/%';
-- Expected: the two counts are equal.
--
-- select source from public.article_sources
--  where source in ('Aqua Security', 'Azure Red Hat OpenShift');
-- Expected: both rows.
