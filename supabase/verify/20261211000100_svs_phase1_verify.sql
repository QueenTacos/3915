-- SVS Phase 1 — verification queries (read-only). Run AFTER the migration.
-- (Before/after comparison is done by 00_baseline_snapshot.sql.)

-- 1. Existing data unchanged (counts must match before/after)
select 'profiles' t, count(*) from public.core_profiles
union all select 'owner', count(*) from public.core_owner
union all select 'admins', count(*) from public.core_admins
union all select 'alliances', count(*) from public.core_alliances
union all select 'audit_log', count(*) from public.core_audit_log
union all select 'svs_events', count(*) from public.svs_events
union all select 'svs_scores', count(*) from public.svs_scores
union all select 'transfer_cycles', count(*) from public.transfer_cycles
union all select 'transfer_applications', count(*) from public.transfer_applications
union all select 'transfer_groups', count(*) from public.transfer_groups;

-- 2. Owner still the Owner (expect: 672856265 | active)
select p.gamer_id, p.account_status from public.core_owner o join public.core_profiles p on p.user_id = o.user_id;

-- 3. AFTER only: new tables exist with RLS on (expect 3 rows, all true)
select c.relname, c.relrowsecurity from pg_class c join pg_namespace n on n.oid = c.relnamespace
 where n.nspname = 'public' and c.relname in ('core_state_settings', 'svs_bags', 'svs_battle_signups');

-- 4. AFTER only: visitors (anon) have no access to bags or signups (expect 0 rows)
select table_name, privilege_type from information_schema.role_table_grants
 where grantee = 'anon' and table_name in ('svs_bags', 'svs_battle_signups');

-- 5. AFTER only: policies (expect 8)
select count(*) from pg_policies where schemaname = 'public' and tablename in ('core_state_settings', 'svs_bags', 'svs_battle_signups');

-- 6. AFTER only: state settings row (expect 3915 | FC10 | FC10 until changed in Admin)
select state_number, max_furnace_level, max_troop_building_level from public.core_state_settings;

-- 7. AFTER only: new column on svs_events is empty for existing events (expect all null)
select id, battle_alliance_id from public.svs_events;

-- 8. AFTER only: Security Advisor shows no new errors (Dashboard → Advisors).
