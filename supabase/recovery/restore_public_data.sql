-- =============================================================================
-- LAST-RESORT data recovery (only if the verification shows that EXISTING data
-- changed). Run with psql — not the SQL editor — AFTER both rollback scripts:
--
--   pg_restore --data-only -n public -f restore_data.sql s3915_app_BEFORE.dump
--   psql "<session pooler connection string>" -f restore_public_data.sql
--
-- (restore_data.sql must be in the same folder.) Everything happens in one
-- transaction: either every public table is back exactly as in the backup, or
-- nothing changes. Table structure, policies, grants and functions are NOT
-- touched here — the rollback scripts already return those to the original
-- (proven by the baseline fingerprint).
-- =============================================================================
\set ON_ERROR_STOP 1
begin;
set local session_replication_role = replica;   -- load rows as-is (no triggers / audit entries during the reload)
do $$ begin
  if exists (select 1 from pg_tables where schemaname = 'public'
              and tablename in ('core_state_settings', 'svs_bags', 'svs_battle_signups', 'svs_schedule_days', 'svs_appointments')) then
    raise exception 'Run both rollback scripts first.';
  end if;
  execute (select 'truncate table ' || string_agg(format('public.%I', tablename), ', ') from pg_tables where schemaname = 'public');
end $$;
\i restore_data.sql
commit;
