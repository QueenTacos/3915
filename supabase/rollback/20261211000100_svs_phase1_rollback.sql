-- SVS Phase 1 — rollback. Removes ONLY what migration 20261211000100 added.
-- Existing tables and data (profiles, Owner, admins, Transfer, events, scores,
-- audit log) are not touched.
--
-- WARNING: bags, time slots, signups and state settings entered after the
-- migration are deleted by this rollback. Export them first if needed:
--   select * from public.svs_bags;  select * from public.svs_battle_signups;
--   select * from public.core_state_settings;
-- Audit entries written by these features stay in core_audit_log (append-only).

begin;
drop table if exists public.svs_battle_signups;
drop table if exists public.svs_bags;
drop table if exists public.core_state_settings;
drop function if exists public.svs_admin_save_bag(uuid, uuid, jsonb, int, text);
drop function if exists private.svs_signup_guard();
drop function if exists private.svs_bags_guard();
drop function if exists private.svs_bags_audit();
drop function if exists private.svs_check_bag_doc(jsonb);
drop function if exists private.svs_event_open(uuid);
drop function if exists private.svs_furnace_levels();
drop function if exists private.svs_building_levels();
drop function if exists private.svs_troop_levels();
drop function if exists private.svs_schedule_days();
drop function if exists private.forbid_delete();
alter table public.svs_events drop column if exists battle_alliance_id;
commit;
-- Then redeploy the previous website version (Vercel → Deployments → previous → Promote).
