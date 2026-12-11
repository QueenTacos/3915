-- SVS Phase 2 — verification queries (read-only). Run AFTER the migration.
-- 1. Tables exist with RLS on (expect 2 rows, true)
select c.relname, c.relrowsecurity from pg_class c join pg_namespace n on n.oid = c.relnamespace
 where n.nspname = 'public' and c.relname in ('svs_schedule_days', 'svs_appointments');
-- 2. Nobody can write the tables directly (expect 0 rows)
select grantee, table_name, privilege_type from information_schema.role_table_grants
 where table_name in ('svs_schedule_days', 'svs_appointments') and privilege_type <> 'SELECT'
   and grantee in ('anon', 'authenticated');
-- 3. Visitors cannot run the schedule functions (expect 0 rows)
select p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.proname like 'svs_%schedule%' and has_function_privilege('anon', p.oid, 'execute');
-- 4. Conflict protection in place (expect: svs_appointments_pkey, svs_appointments_event_id_day_user_id_key)
select conname from pg_constraint where conrelid = 'public.svs_appointments'::regclass and contype in ('p', 'u') order by 1;
-- 5. Starts empty (expect 0 | 0)
select (select count(*) from public.svs_schedule_days), (select count(*) from public.svs_appointments);
