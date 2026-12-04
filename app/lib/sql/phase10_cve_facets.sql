-- phase10: facet views over the phase9 VEX CVE catalogue, for the CVE
-- screen's family and component filters. Views only: no tables change.
-- Safe to run twice (`create or replace` + an idempotent revoke/grant).
--
-- Views:
--   cve_component_facets  component -> number of CVEs touching it. Backs the
--                         component search (ilike on component, ordered by
--                         cve_count desc).
--   cve_family_facets     family label -> number of CVEs in that family.
--
-- RLS: `security_invoker = true` makes each view run with the CALLER's
-- privileges, so it obeys cve_records' RLS policies. Without it a Postgres
-- view runs as its owner (postgres in Supabase) and silently bypasses RLS on
-- every table it reads. cve_records is public select-only today, so the
-- counts are the same either way; the flag is there so a future tightening
-- of cve_records' policies is honoured by these views too, instead of
-- leaking through them.
--
-- Grants: select only, for anon and authenticated. Supabase grants those
-- roles full privileges on new relations by default; the revoke drops them
-- first so the views can never be a write target.
--
-- Rollout: run after phase9. The app reads these views through
-- CveRepository.fetchFamilyFacets / searchComponentFacets.

create or replace view public.cve_component_facets
  with (security_invoker = true) as
  select c.component, count(*)::int as cve_count
    from public.cve_records r, unnest(r.components) as c(component)
   group by c.component;

create or replace view public.cve_family_facets
  with (security_invoker = true) as
  select f.family, count(*)::int as cve_count
    from public.cve_records r, unnest(r.families) as f(family)
   group by f.family;

revoke all on public.cve_component_facets, public.cve_family_facets from anon, authenticated;
grant select on public.cve_component_facets, public.cve_family_facets to anon, authenticated;

-- ===== verification (run separately after the script) =====
-- select relname, reloptions from pg_class
--  where relname in ('cve_component_facets', 'cve_family_facets');
-- Expected: reloptions contains security_invoker=true on both.
--
-- select family, cve_count from public.cve_family_facets order by cve_count desc;
-- select component, cve_count from public.cve_component_facets
--  where component ilike '%kube%' order by cve_count desc limit 20;
