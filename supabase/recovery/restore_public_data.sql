-- =============================================================================
-- LAST-RESORT data recovery (only if the verification shows that EXISTING data
-- changed). Run with psql — not the SQL editor — AFTER both rollback scripts:
--
--   pg_restore --data-only -n public -f restore_data.sql s3915_app_BEFORE.dump
--   psql "<session pooler connection string>" -f restore_public_data.sql
--
-- (restore_data.sql must be in the same folder as this file.)
--
-- Works with the hosted Supabase "postgres" role's normal permissions: it only
-- uses rights a TABLE OWNER has (DISABLE/ENABLE TRIGGER USER, TRUNCATE, COPY).
-- No superuser setting (session_replication_role) and no extra grants.
-- Foreign keys are set aside during the load (the backup file lists tables in
-- an order that does not always follow them) and then re-created with their
-- exact original names and definitions, which re-checks every row against
-- every foreign key. Everything is ONE transaction: either
-- every public table is back exactly as in the backup with all triggers
-- re-enabled, or nothing changes (triggers included). Table structure,
-- policies, grants and functions are not touched — the rollback scripts
-- already return those to the original (proven by the baseline fingerprint).
-- =============================================================================
\set ON_ERROR_STOP 1
begin;
set local lock_timeout = '10s';

do $$
declare r record;
begin
  if exists (select 1 from pg_tables where schemaname = 'public'
              and tablename in ('core_state_settings', 'svs_bags', 'svs_battle_signups', 'svs_schedule_days', 'svs_appointments')) then
    raise exception 'Run both rollback scripts first.';
  end if;
  if exists (select 1 from pg_tables where schemaname = 'public' and tableowner <> current_user) then
    raise exception 'Every public table must be owned by %; stop and ask before continuing.', current_user;
  end if;
  -- Remember every foreign key on public tables, then set them aside.
  create temporary table _s3915_fk on commit drop as
    select format('%I.%I', n.nspname, cl.relname) as tbl, c.conname, pg_get_constraintdef(c.oid, true) as def
      from pg_constraint c join pg_class cl on cl.oid = c.conrelid join pg_namespace n on n.oid = cl.relnamespace
     where n.nspname = 'public' and c.contype = 'f';
  for r in select * from _s3915_fk loop
    execute format('alter table %s drop constraint %I', r.tbl, r.conname);
  end loop;
  -- Pause only user-defined triggers (audit, version, guards) so rows load
  -- exactly as backed up and the reload writes no audit entries.
  for r in select tablename from pg_tables where schemaname = 'public' loop
    execute format('alter table public.%I disable trigger user', r.tablename);
  end loop;
  execute (select 'truncate table ' || string_agg(format('public.%I', tablename), ', ') from pg_tables where schemaname = 'public');
end $$;

\ir restore_data.sql
set search_path = pg_catalog, public;

do $$
declare r record;
begin
  for r in select tablename from pg_tables where schemaname = 'public' loop
    execute format('alter table public.%I enable trigger user', r.tablename);
  end loop;
  -- Re-create every foreign key exactly as it was; this validates all rows.
  for r in select * from _s3915_fk loop
    execute format('alter table %s add constraint %I %s', r.tbl, r.conname, r.def);
  end loop;
  if (select count(*) from pg_constraint c join pg_namespace n on n.oid = c.connamespace where n.nspname = 'public' and c.contype = 'f')
     <> (select count(*) from _s3915_fk) then
    raise exception 'Foreign keys were not all re-created — rolling back the whole reload.';
  end if;
  if exists (select 1 from pg_trigger t join pg_class c on c.oid = t.tgrelid join pg_namespace n on n.oid = c.relnamespace
              where n.nspname = 'public' and not t.tgisinternal and t.tgenabled = 'D') then
    raise exception 'A trigger is still disabled — rolling back the whole reload.';
  end if;
end $$;
commit;
