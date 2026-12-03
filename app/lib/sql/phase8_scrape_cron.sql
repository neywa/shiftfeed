-- The GitHub token is NOT in this file. It is stored separately, once, via
-- vault.create_secret('...', 'gh_scrape_dispatch_token', ...).
--
-- Phase 8: fire the Scrape workflow hourly from Supabase.
-- GitHub's own cron drops most top-of-hour ticks and auto-disables after
-- 60 days without a commit. Safe to run twice.
create extension if not exists pg_cron;
create extension if not exists pg_net;

-- Not in an API-exposed schema, so PostgREST can never call it.
create schema if not exists private;
revoke all on schema private from public, anon, authenticated;

create or replace function private.dispatch_scrape()
returns bigint
language plpgsql
security definer
set search_path = ''
as $fn$
declare
  v_token text;
begin
  select decrypted_secret into v_token
    from vault.decrypted_secrets
   where name = 'gh_scrape_dispatch_token';
  if v_token is null then
    raise exception 'vault secret gh_scrape_dispatch_token is missing';
  end if;
  -- Async: returns a request id; the response lands in net._http_response.
  return net.http_post(
    url := 'https://api.github.com/repos/neywa/shiftfeed/actions/workflows/scrape.yml/dispatches',
    body := '{"ref":"main"}'::jsonb,
    headers := jsonb_build_object(
      'Authorization', 'Bearer ' || v_token,
      'Accept', 'application/vnd.github+json',
      'X-GitHub-Api-Version', '2022-11-28',
      'User-Agent', 'shiftfeed-pg-cron',
      'Content-Type', 'application/json'
    ),
    timeout_milliseconds := 10000
  );
end;
$fn$;

revoke all on function private.dispatch_scrape() from public, anon, authenticated;

-- :05, not :00. Same job name on a re-run updates the job instead of adding one.
select cron.schedule(
  'dispatch-scrape-hourly',
  '5 * * * *',
  $job$select private.dispatch_scrape()$job$
);
