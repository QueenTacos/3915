-- Runbook step 1 — write-pause and recovery-permission check (READ-ONLY).
-- Every row must show OK before continuing to step 2.
with c(check_name, value, expected) as (
  select 'registration open', (select registration_open::text from public.core_site_settings), 'false'
  union all select 'cycles accepting applications', (select count(*)::text from public.transfer_settings where accepting_applications), '0'
  union all select 'cycles accepting group registrations', (select count(*)::text from public.transfer_settings where accepting_group_registrations), '0'
  union all select 'cycles with leader edits enabled', (select count(*)::text from public.transfer_settings where leader_edits_enabled), '0'
  union all select 'member accounts besides the Owner', (select count(*)::text from public.core_profiles p where p.user_id not in (select user_id from public.core_owner)), '0'
  union all select 'active administrators besides the Owner', (select count(*)::text from public.core_admins where status = 'active'), '0'
  union all select 'SVS score entry open', (select count(*)::text from public.svs_events where score_entry_open), '0'
  -- recovery script requirements on the hosted database
  union all select 'postgres may SET session_replication_role', has_parameter_privilege('postgres', 'session_replication_role', 'SET')::text, 'true'
  union all select 'public tables not owned by postgres', (select count(*)::text from pg_tables where schemaname = 'public' and tableowner <> 'postgres'), '0'
)
select check_name, value, expected, case when value = expected then 'OK' else 'CHECK' end as status from c order by status, check_name;
