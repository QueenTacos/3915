-- Runbook step 1 — write-pause and recovery-permission check (READ-ONLY).
-- Every row must show OK before continuing to step 2.
-- The recovery script uses only table-owner rights (no superuser settings), so
-- the last five rows confirm those rights on the hosted database.
with c(check_name, value, expected) as (
  select 'registration open', (select registration_open::text from public.core_site_settings), 'false'
  union all select 'cycles accepting applications', (select count(*)::text from public.transfer_settings where accepting_applications), '0'
  union all select 'cycles accepting group registrations', (select count(*)::text from public.transfer_settings where accepting_group_registrations), '0'
  union all select 'cycles with leader edits enabled', (select count(*)::text from public.transfer_settings where leader_edits_enabled), '0'
  union all select 'member accounts besides the Owner', (select count(*)::text from public.core_profiles p where p.user_id not in (select user_id from public.core_owner)), '0'
  union all select 'active administrators besides the Owner', (select count(*)::text from public.core_admins where status = 'active'), '0'
  union all select 'SVS score entry open', (select count(*)::text from public.svs_events where score_entry_open), '0'
  union all select 'recovery: public tables not owned by me', (select count(*)::text from pg_tables where schemaname = 'public' and tableowner <> current_user), '0'
  union all select 'recovery: public tables with FORCE row security', (select count(*)::text from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'public' and c.relkind = 'r' and c.relforcerowsecurity), '0'
  union all select 'recovery: foreign keys from other schemas into public', (select count(*)::text from pg_constraint c join pg_class s on s.oid = c.conrelid join pg_namespace sn on sn.oid = s.relnamespace join pg_class t on t.oid = c.confrelid join pg_namespace tn on tn.oid = t.relnamespace where c.contype = 'f' and tn.nspname = 'public' and sn.nspname <> 'public'), '0'
  union all select 'recovery: may reference auth.users (re-create its foreign keys)', has_table_privilege('auth.users', 'REFERENCES')::text, 'true'
  union all select 'recovery: may create temporary tables', has_database_privilege(current_database(), 'TEMPORARY')::text, 'true'
)
select check_name, value, expected, case when value = expected then 'OK' else 'CHECK' end as status from c order by status, check_name;
