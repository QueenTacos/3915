-- Phase 1 post-install check (READ-ONLY, one result). Every row must show OK.
with c(check_name, value, expected) as (
  select 'owner', (select p.gamer_id || ' / ' || p.account_status from public.core_owner o join public.core_profiles p on p.user_id = o.user_id), '672856265 / active'
  union all select 'new tables with RLS on', (select count(*)::text from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'public' and c.relname in ('core_state_settings','svs_bags','svs_battle_signups') and c.relrowsecurity), '3'
  union all select 'visitor (anon) grants on bags/signups', (select count(*)::text from information_schema.role_table_grants where grantee = 'anon' and table_name in ('svs_bags','svs_battle_signups')), '0'
  union all select 'policies on new tables', (select count(*)::text from pg_policies where schemaname = 'public' and tablename in ('core_state_settings','svs_bags','svs_battle_signups')), '8'
  union all select 'state settings', (select state_number || ' | ' || max_furnace_level || ' | ' || max_troop_building_level from public.core_state_settings), '3915 | FC10 | FC10'
  union all select 'events with battle alliance set', (select count(*)::text from public.svs_events where battle_alliance_id is not null), '0'
  union all select 'new tables empty (bags + signups)', (select ((select count(*) from public.svs_bags) + (select count(*) from public.svs_battle_signups))::text), '0'
  union all select 'admin bag function: visitors cannot run', has_function_privilege('anon', 'public.svs_admin_save_bag(uuid,uuid,jsonb,integer,text)', 'execute')::text, 'false'
  union all select 'install wrote no audit rows', (select count(*)::text from public.core_audit_log where entity_type in ('state_settings','bag','battle_signup')), '0'
)
select check_name, value, expected, case when value = expected then 'OK' else 'CHECK' end as status from c order by status, check_name;
