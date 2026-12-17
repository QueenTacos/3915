-- Phase 2 post-install check (READ-ONLY, one result). Every row must show OK.
with c(check_name, value, expected) as (
  select 'new tables with RLS on', (select count(*)::text from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'public' and c.relname in ('svs_schedule_days','svs_appointments') and c.relrowsecurity), '2'
  union all select 'direct write grants (anon/authenticated)', (select count(*)::text from information_schema.role_table_grants where table_name in ('svs_schedule_days','svs_appointments') and privilege_type <> 'SELECT' and grantee in ('anon','authenticated')), '0'
  union all select 'schedule functions visitors can run', (select count(*)::text from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname like 'svs_%schedule%' and has_function_privilege('anon', p.oid, 'execute')), '0'
  union all select 'conflict protection (one per slot / one slot per member per day)', (select string_agg(conname, ', ' order by conname) from pg_constraint where conrelid = 'public.svs_appointments'::regclass and contype in ('p','u')), 'svs_appointments_event_id_day_user_id_key, svs_appointments_pkey'
  union all select 'schedule functions installed', (select count(*)::text from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname in ('svs_save_schedule_day','svs_set_schedule_published','svs_published_schedule','svs_my_appointments','svs_schedule_status')), '5'
  union all select 'starts empty', (select (select count(*) from public.svs_schedule_days) || ' | ' || (select count(*) from public.svs_appointments)), '0 | 0'
)
select check_name, value, expected, case when value = expected then 'OK' else 'CHECK' end as status from c order by status, check_name;
