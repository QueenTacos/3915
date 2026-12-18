-- State 3915 RUNTIME TEST CLEANUP. Run in the Supabase SQL Editor after testing.
-- Removes every disposable QA account (Gamer IDs 991591xx, including corrected
-- ones), their data, the QA alliances and the QA SVS event. Audit history is
-- append-only and keeps its record of the tests. Registration stays closed.
begin;
set local lock_timeout = '10s';
create temp table qa_u on commit drop as
  select user_id as id from public.core_profiles where gamer_id ~ '^991591[0-9]{2}$'
  union select id from auth.users where email ~ '^991591[0-9]{2}@';
create temp table qa_e on commit drop as
  select id from public.svs_events where title = 'QA TEST EVENT (temporary, removed after testing)';
do $g$ begin
  if exists (select 1 from qa_u where id = (select user_id from public.core_owner)) then raise exception 'Owner matched; aborting.'; end if;
end $g$;
delete from public.core_alliance_roles where user_id in (select id from qa_u);
delete from public.core_admins where user_id in (select id from qa_u);
delete from public.core_view_preferences where user_id in (select id from qa_u);
delete from public.transfer_group_leaders where user_id in (select id from qa_u);
delete from public.svs_appointments where user_id in (select id from qa_u) or event_id in (select id from qa_e);
delete from public.svs_schedule_days where event_id in (select id from qa_e);
delete from public.svs_scores where user_id in (select id from qa_u) or event_id in (select id from qa_e);
delete from public.svs_bag_items where user_id in (select id from qa_u);
delete from public.svs_bag_admin_notes where user_id in (select id from qa_u);
alter table public.svs_bags disable trigger svs_bags_no_delete;
delete from public.svs_bags where user_id in (select id from qa_u) or event_id in (select id from qa_e);
alter table public.svs_bags enable trigger svs_bags_no_delete;
alter table public.svs_battle_signups disable trigger svs_signups_no_delete;
delete from public.svs_battle_signups where user_id in (select id from qa_u) or event_id in (select id from qa_e);
alter table public.svs_battle_signups enable trigger svs_signups_no_delete;
delete from public.svs_event_days where event_id in (select id from qa_e);
delete from public.svs_events where id in (select id from qa_e);
delete from public.core_profiles where user_id in (select id from qa_u);
delete from auth.users where id in (select id from qa_u);
delete from public.core_alliances where tag in ('QA1', 'QA2');
do $v$ begin
  if exists (select 1 from public.core_profiles where gamer_id ~ '^991591') or exists (select 1 from auth.users where email ~ '^991591')
     or exists (select 1 from public.core_alliances where tag in ('QA1', 'QA2')) or exists (select 1 from public.core_alliance_roles r where r.user_id in (select id from qa_u))
     then raise exception 'Cleanup incomplete.'; end if;
  if (select registration_open from public.core_site_settings) then raise exception 'Registration is open; expected closed.'; end if;
end $v$;
commit;
select (select count(*) from public.core_profiles) profiles, (select count(*) from auth.users) logins,
       (select count(*) from public.core_alliances) alliances, (select count(*) from public.svs_events) svs_events,
       (select registration_open from public.core_site_settings) registration_open;
