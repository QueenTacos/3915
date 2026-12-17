-- SVS Phase 2 — rollback. Removes only what migration 20261211000200 added.
-- WARNING: schedules entered after the migration are deleted. Export first:
--   select * from public.svs_schedule_days; select * from public.svs_appointments;
-- Run this BEFORE the Phase 1 rollback if both are being rolled back.
begin;
drop function if exists public.svs_save_schedule_day(uuid, text, jsonb, int);
drop function if exists public.svs_set_schedule_published(uuid, text, boolean, int);
drop function if exists public.svs_published_schedule(uuid);
drop function if exists public.svs_my_appointments(uuid);
drop function if exists public.svs_schedule_status(uuid);
drop table if exists public.svs_appointments;
drop table if exists public.svs_schedule_days;
commit;
