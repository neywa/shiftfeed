-- phase7: Red Hat lifecycle dates on ocp_versions, filled by
-- scraper/sources/ocp_lifecycles.py. Columns only; the table and its
-- read policy already exist live. Safe to run twice.
alter table public.ocp_versions
  add column if not exists ga               date,
  add column if not exists is_eus           boolean,
  add column if not exists full_support_end date,
  add column if not exists maintenance_end  date,
  add column if not exists eus_end          date,
  add column if not exists lifecycle_synced_at timestamptz;
