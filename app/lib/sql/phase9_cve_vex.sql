-- phase9: CVE catalogue built from Red Hat's CSAF VEX files, written by the
-- Phase 2 VEX store (scraper/sources/vex/). New tables only: articles and
-- cve_alerts are untouched. Safe to run twice.
--
-- Tables:
--   cve_records         one row per CVE: score, severity (Red Hat vocabulary
--                       only), fix rollup, and the families/products/components
--                       it touches. node_os_only = true marks CVEs whose only
--                       OpenShift exposure is RHCOS (the node OS), stored
--                       rather than dropped so the app can filter them.
--   cve_product_status  per (cve, family, product, stream) status and the
--                       advisories / fixed versions that close it.
--   rh_advisories       cache of RHSA/RHBA/RHEA advisories -> fixed versions.
--   vex_sync_state      singleton (id = 1): changes.csv watermark + last run.
--   vex_sync_failures   per-file retry ledger for VEX paths that failed.
--
-- RLS: the first three are public catalogue data, select-only for anon and
-- authenticated. The two sync tables have RLS on and no policies, so only the
-- service role sees them. There are no write policies anywhere: the scraper
-- writes with the service-role key, which bypasses RLS.
--
-- Rollout order: run this script, run the verification queries at the
-- bottom (separately), then deploy the Phase 2 store that writes here.

-- ===== tables =====
create table if not exists public.cve_records (
  cve_id          text primary key check (cve_id ~ '^CVE-[0-9]{4}-[0-9]+$'),
  cve_year        int  generated always as (split_part(cve_id, '-', 2)::int) stored,
  cve_seq         int  generated always as (split_part(cve_id, '-', 3)::int) stored,
  title           text not null,
  description     text,
  severity        text check (severity in ('low','moderate','important','critical')),
  cvss_score      numeric(3,1),
  cvss_vector     text,
  cwe             text,
  public_date     timestamptz,
  vex_modified    timestamptz not null,
  fix_status      text not null check (fix_status in ('none','partial','full')),
  first_fix_date  date,
  last_fix_date   date,
  families        text[] not null default '{}',
  products        text[] not null default '{}',
  components      text[] not null default '{}',
  node_os_only    boolean not null default false,
  content_hash    text not null,
  updated_at      timestamptz not null default now()
);

create table if not exists public.cve_product_status (
  cve_id           text not null references public.cve_records(cve_id) on delete cascade,
  family           text not null,
  product          text not null,
  stream           text not null,
  major_only       boolean not null default false,
  status           text not null check (status in ('fixed','affected','investigating','will_not_fix')),
  components       text[] not null default '{}',
  fixed_components text[] not null default '{}',
  advisories       text[] not null default '{}',
  fixed_in         text[] not null default '{}',
  fix_date         date,
  primary key (cve_id, family, product, stream)
);

create table if not exists public.rh_advisories (
  advisory_id   text primary key check (advisory_id ~ '^RH[SBE]A-[0-9]{4}:[0-9]+$'),
  title         text,
  release_date  timestamptz,
  versions      jsonb not null default '{}'::jsonb,
  fetch_error   text,
  fetched_at    timestamptz not null default now()
);

create table if not exists public.vex_sync_state (
  id                    int primary key default 1 check (id = 1),
  changes_watermark     timestamptz,
  last_run_at           timestamptz,
  last_run_stats        jsonb,
  last_error            text,
  deletions_checked_at  timestamptz
);

create table if not exists public.vex_sync_failures (
  path            text primary key,
  attempts        int not null default 1,
  first_failed_at timestamptz not null default now(),
  last_failed_at  timestamptz not null default now(),
  last_error      text
);

-- ===== indexes =====
create index if not exists cve_records_public_date_idx on public.cve_records (public_date desc nulls last, cve_id);
create index if not exists cve_records_last_fix_idx    on public.cve_records (last_fix_date desc nulls last, cve_id);
create index if not exists cve_records_number_idx      on public.cve_records (cve_year desc, cve_seq desc);
create index if not exists cve_records_severity_idx    on public.cve_records (severity);
create index if not exists cve_records_fix_status_idx  on public.cve_records (fix_status);
create index if not exists cve_records_families_gin    on public.cve_records using gin (families);
create index if not exists cve_records_products_gin    on public.cve_records using gin (products);
create index if not exists cve_records_components_gin  on public.cve_records using gin (components);
create index if not exists cve_product_status_cve_idx  on public.cve_product_status (cve_id);

-- ===== RLS =====
-- Public catalogue data: read-only for everyone. Writes come only from the
-- scraper's service-role key, which bypasses RLS, so there are NO write policies.
-- (This is NOT the articles table: the no-using(true) rule there is about
-- user custom feeds, which never live in these tables.)
alter table public.cve_records        enable row level security;
alter table public.cve_product_status enable row level security;
alter table public.rh_advisories      enable row level security;
alter table public.vex_sync_state     enable row level security;  -- no policies: service role only
alter table public.vex_sync_failures  enable row level security;  -- no policies: service role only

drop policy if exists "cve_records_public_read" on public.cve_records;
create policy "cve_records_public_read" on public.cve_records
  for select to anon, authenticated using (true);

drop policy if exists "cve_product_status_public_read" on public.cve_product_status;
create policy "cve_product_status_public_read" on public.cve_product_status
  for select to anon, authenticated using (true);

drop policy if exists "rh_advisories_public_read" on public.rh_advisories;
create policy "rh_advisories_public_read" on public.rh_advisories
  for select to anon, authenticated using (true);

-- ===== grants (defense in depth) =====
-- RLS already blocks writes (no write policies), but Supabase grants anon and
-- authenticated full table privileges by default. Revoking them means a future
-- permissive policy still can't open a write path. Run on the live DB
-- 2026-12-04.
revoke insert, update, delete, truncate on public.cve_records, public.cve_product_status, public.rh_advisories from anon, authenticated;
revoke all on public.vex_sync_state, public.vex_sync_failures from anon, authenticated;

-- ===== verification (run separately after the script) =====
-- select tablename, policyname, cmd, roles, qual, with_check
--   from pg_policies
--  where schemaname = 'public'
--    and tablename in ('cve_records','cve_product_status','rh_advisories','vex_sync_state','vex_sync_failures')
--  order by tablename, policyname;
-- Expected: exactly three rows, all cmd = SELECT, qual = true, with_check null.
-- Any INSERT/UPDATE/DELETE/ALL row is a dashboard-created policy: drop it.
--
-- select relname, relrowsecurity from pg_class
--  where relname in ('cve_records','cve_product_status','rh_advisories','vex_sync_state','vex_sync_failures');
-- Expected: relrowsecurity = true on all five.
--
-- select t,
--        has_table_privilege('anon', 'public.' || t, 'select') as anon_select,
--        has_table_privilege('anon', 'public.' || t, 'insert') as anon_insert
--   from unnest(array['cve_records','cve_product_status','rh_advisories',
--                     'vex_sync_state','vex_sync_failures']) as t;
-- Expected: anon_select = true, anon_insert = false on cve_records,
-- cve_product_status and rh_advisories; anon_select = false (and
-- anon_insert = false) on vex_sync_state and vex_sync_failures.
