-- =============================================================================
-- State 3915 — baseline snapshot (READ-ONLY). Run BEFORE and AFTER each
-- migration and compare: every row, and the final FINGERPRINT, must be
-- identical. Objects added by SVS Phase 1/2 are excluded, so a difference
-- means something that already existed was changed.
--
-- Covers: deterministic checksums of every existing public table, Owner
-- identity and permissions, administrators, RLS flags and policies, triggers,
-- constraints and indexes,
-- table and column privileges, function definitions/security/permissions,
-- Transfer data, and authentication account counts.
-- =============================================================================
with
new_tables(t) as (values ('core_state_settings'), ('svs_bags'), ('svs_battle_signups'), ('svs_schedule_days'), ('svs_appointments')),
new_functions(f) as (values ('forbid_delete'), ('svs_furnace_levels'), ('svs_building_levels'), ('svs_troop_levels'), ('svs_schedule_days'),
  ('svs_event_open'), ('svs_check_bag_doc'), ('svs_bags_guard'), ('svs_bags_audit'), ('svs_signup_guard'), ('svs_admin_save_bag'),
  ('svs_save_schedule_day'), ('svs_set_schedule_published'), ('svs_published_schedule'), ('svs_my_appointments'), ('svs_schedule_status')),
existing_tables as (
  select c.relname as t from pg_class c join pg_namespace n on n.oid = c.relnamespace
   where n.nspname = 'public' and c.relkind = 'r' and c.relname not in (select t from new_tables)),
-- 1. Every existing table: row count + order-independent checksum of all rows
--    (the one new column, svs_events.battle_alliance_id, is left out).
table_sums as (
  select 'table ' || t as check_name,
         (xpath('/row/v/text()', query_to_xml(format(
           'select count(*) || '' rows / '' || coalesce(md5(string_agg(h, '''' order by h)), ''empty'') as v
              from (select md5((to_jsonb(x) - ''battle_alliance_id'')::text) as h from public.%I x) s', t), false, true, '')))[1]::text as value
    from existing_tables),
owner_check as (
  select 'owner identity' as check_name,
         coalesce((select p.gamer_id || ' / ' || p.account_status || ' / ' || p.account_class || ' / user ' || o.user_id
                          || ' / is_owner=' || private.is_owner_uid(o.user_id) || ' / is_admin=' || private.is_admin_uid(o.user_id)
                     from public.core_owner o join public.core_profiles p on p.user_id = o.user_id), 'MISSING') as value),
admins as (
  select 'administrators' as check_name,
         count(*) || ' / ' || coalesce(md5(string_agg(user_id || ':' || status, ',' order by user_id)), 'none') as value
    from public.core_admins),
rls as (
  select 'rls enabled flags' as check_name,
         md5(string_agg(c.relname || '=' || c.relrowsecurity || '/' || c.relforcerowsecurity, ',' order by c.relname)) as value
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
   where n.nspname = 'public' and c.relkind in ('r', 'v') and c.relname not in (select t from new_tables)),
policies as (
  select 'rls policies' as check_name,
         count(*) || ' / ' || md5(string_agg(concat_ws('|', tablename, policyname, permissive, roles::text, cmd, qual, with_check), ',' order by tablename, policyname)) as value
    from pg_policies where schemaname = 'public' and tablename not in (select t from new_tables)),
triggers as (
  select 'triggers' as check_name,
         count(*) || ' / ' || md5(string_agg(c.relname || ':' || tg.tgname || ':' || pg_get_triggerdef(tg.oid), ',' order by c.relname, tg.tgname)) as value
    from pg_trigger tg join pg_class c on c.oid = tg.tgrelid join pg_namespace n on n.oid = c.relnamespace
   where not tg.tgisinternal and n.nspname = 'public' and c.relname not in (select t from new_tables)),
constraints as (
  select 'constraints (keys, checks, foreign keys)' as check_name,
         count(*) || ' / ' || md5(string_agg(cl.relname || ':' || c.conname || ':' || pg_get_constraintdef(c.oid), ',' order by cl.relname, c.conname)) as value
    from pg_constraint c join pg_class cl on cl.oid = c.conrelid join pg_namespace n on n.oid = cl.relnamespace
   where n.nspname = 'public' and cl.relname not in (select t from new_tables)
     and c.conname <> 'svs_events_battle_alliance_id_fkey'),
indexes as (
  select 'indexes' as check_name,
         count(*) || ' / ' || md5(string_agg(indexdef, ',' order by tablename, indexname)) as value
    from pg_indexes where schemaname = 'public' and tablename not in (select t from new_tables)),
table_grants as (
  select 'table privileges' as check_name,
         count(*) || ' / ' || md5(string_agg(concat_ws('|', table_name, grantee, privilege_type), ',' order by table_name, grantee, privilege_type)) as value
    from information_schema.role_table_grants
   where table_schema = 'public' and table_name not in (select t from new_tables)),
column_grants as (
  select 'column privileges' as check_name,
         count(*) || ' / ' || md5(string_agg(concat_ws('|', table_name, column_name, grantee, privilege_type), ',' order by table_name, column_name, grantee, privilege_type)) as value
    from information_schema.column_privileges
   where table_schema = 'public' and table_name not in (select t from new_tables)
     and not (table_name = 'svs_events' and column_name = 'battle_alliance_id')),
functions as (
  select 'functions (definitions, security, permissions)' as check_name,
         count(*) || ' / ' || md5(string_agg(concat_ws('|', n.nspname, p.proname, pg_get_function_identity_arguments(p.oid), p.prosecdef,
              p.provolatile, coalesce(p.proconfig::text, ''), coalesce(p.proacl::text, 'default'), md5(p.prosrc)), ',' order by n.nspname, p.proname, pg_get_function_identity_arguments(p.oid))) as value
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname in ('public', 'private') and p.proname not in (select f from new_functions)),
transfer as (
  select 'transfer summary' as check_name,
         (select count(*) from public.transfer_cycles) || ' cycles / ' || (select count(*) from public.transfer_applications) || ' applications / '
         || (select count(*) from public.transfer_groups) || ' groups / ' || (select count(*) from public.transfer_invitation_allocations) || ' invitations / '
         || (select count(*) from public.transfer_admin_notes) || ' notes' as value),
auth_counts as (
  select 'auth accounts' as check_name,
         (select count(*) from auth.users) || ' users / ' || (select count(*) from auth.identities) || ' identities / '
         || (select md5(coalesce(string_agg(id || ':' || coalesce(email, '') || ':' || created_at, ',' order by id), '')) from auth.users) as value),
all_checks as (
  select * from table_sums union all select * from owner_check union all select * from admins union all select * from rls
  union all select * from policies union all select * from triggers union all select * from constraints union all select * from indexes union all select * from table_grants union all select * from column_grants
  union all select * from functions union all select * from transfer union all select * from auth_counts)
select check_name, value from all_checks
union all
select '== FINGERPRINT (must match before/after) ==', md5(string_agg(check_name || '=' || value, ';' order by check_name)) from all_checks
order by 1;
