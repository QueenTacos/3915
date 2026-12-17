-- =============================================================================
-- State 3915 — Migration 8: SVS Phase 2, position appointments.
--
-- Additive only (new tables and functions). The State 3929 schedule model:
-- three preparation days, 48 half-hour UTC slots per day, one member per slot,
-- one slot per member per day, a "manual" pin per slot, and a draft/published
-- flag per day. Any edit to a day returns it to draft (3929 unpublishDayOnEdit).
-- The optimizer runs in the administrator's browser with the original 3929
-- code (src/lib/svsSchedule.ts); the database stores and enforces the result.
-- =============================================================================

-- Runs as ONE transaction: if any statement fails, nothing from this file
-- remains (verified locally by forcing failures; see tests/atomicity_tests.sh).
begin;
set local lock_timeout = '10s';
set local statement_timeout = '120s';

-- Prerequisite gate: Phase 1 must be fully installed and Phase 2 absent.
do $prereq$
declare v_missing text[] := '{}'; v_present text[] := '{}'; f text;
begin
  foreach f in array array['public.svs_bags', 'public.svs_battle_signups', 'public.core_state_settings', 'public.svs_events', 'public.core_profiles'] loop
    if to_regclass(f) is null then v_missing := v_missing || f; end if;
  end loop;
  foreach f in array array['private.svs_event_open(uuid)', 'private.svs_schedule_days()', 'private.fail(text,text)', 'private.audit(text,text,text,text,text,jsonb,jsonb,text,text,uuid,uuid,uuid,uuid)',
      'private.is_admin()', 'private.is_member()', 'auth.uid()'] loop
    if to_regprocedure(f) is null then v_missing := v_missing || f; end if;
  end loop;
  if cardinality(v_missing) > 0 then raise exception 'Prerequisite failed — install Phase 1 first. Missing: %', array_to_string(v_missing, ', '); end if;
  foreach f in array array['public.svs_schedule_days', 'public.svs_appointments'] loop
    if to_regclass(f) is not null then v_present := v_present || f; end if;
  end loop;
  foreach f in array array['public.svs_save_schedule_day(uuid,text,jsonb,integer)', 'public.svs_set_schedule_published(uuid,text,boolean,integer)',
      'public.svs_published_schedule(uuid)', 'public.svs_my_appointments(uuid)', 'public.svs_schedule_status(uuid)'] loop
    if to_regprocedure(f) is not null then v_present := v_present || f; end if;
  end loop;
  if cardinality(v_present) > 0 then raise exception 'Phase 2 appears to be already (partly) installed: %', array_to_string(v_present, ', '); end if;
end $prereq$;


create table public.svs_schedule_days (
  event_id     uuid not null references public.svs_events(id) on delete restrict,
  day          text not null check (day = any (private.svs_schedule_days())),
  published    boolean not null default false,
  published_at timestamptz,
  published_by uuid,
  updated_at   timestamptz not null default now(),
  updated_by   uuid,
  version      int not null default 1,
  primary key (event_id, day)
);

create table public.svs_appointments (
  event_id    uuid not null,
  day         text not null,
  slot_idx    smallint not null check (slot_idx between 0 and 47),
  user_id     uuid not null references public.core_profiles(user_id) on delete restrict,
  manual      boolean not null default false,
  assigned_at timestamptz not null default now(),
  assigned_by uuid,
  primary key (event_id, day, slot_idx),                 -- one member per slot
  unique (event_id, day, user_id),                       -- one slot per member per day
  foreign key (event_id, day) references public.svs_schedule_days(event_id, day) on delete restrict
);
create index svs_appointments_user_idx on public.svs_appointments (user_id);

-- -----------------------------------------------------------------------------
-- Save a whole day (optimizer result, manual assignment, unassign, reset).
-- p_slots: [{"slot": 0-47, "user_id": uuid, "manual": bool}, ...] — the full
-- list of filled slots for the day. Saving always returns the day to draft.
-- -----------------------------------------------------------------------------
create or replace function public.svs_save_schedule_day(p_event_id uuid, p_day text, p_slots jsonb, p_expected_version int)
returns int language plpgsql security definer set search_path = '' as $$
declare
  v_row public.svs_schedule_days; v_old jsonb; v_new jsonb; v_bad int; v_version int;
begin
  if not private.is_admin() then perform private.fail('Only administrators can manage the SVS schedule.', '42501'); end if;
  if p_day is null or p_day <> all (private.svs_schedule_days()) then perform private.fail('Unknown schedule day.'); end if;
  if not private.svs_event_open(p_event_id) then perform private.fail('This SVS event is closed.'); end if;
  if jsonb_typeof(p_slots) <> 'array' then perform private.fail('Invalid schedule.'); end if;

  select * into v_row from public.svs_schedule_days where event_id = p_event_id and day = p_day for update;
  if not found then
    if p_expected_version is not null then perform private.fail('conflict: this schedule was changed by someone else; reload and try again', 'PT409'); end if;
    insert into public.svs_schedule_days (event_id, day, updated_by) values (p_event_id, p_day, auth.uid())
      on conflict do nothing;
    if not found then perform private.fail('conflict: this schedule was changed by someone else; reload and try again', 'PT409'); end if;
    select * into v_row from public.svs_schedule_days where event_id = p_event_id and day = p_day for update;
  elsif p_expected_version is distinct from v_row.version then
    perform private.fail('conflict: this schedule was changed by someone else; reload and try again', 'PT409');
  end if;

  -- Validate: shape, slot range, no duplicate slot, no duplicate member, members only.
  select count(*) into v_bad from jsonb_array_elements(p_slots) e
   where jsonb_typeof(e) <> 'object' or (e ->> 'slot') !~ '^[0-9]{1,2}$' or (e ->> 'slot')::int > 47
      or (e ->> 'user_id') !~ '^[0-9a-f-]{36}$' or jsonb_typeof(coalesce(e -> 'manual', 'false')) <> 'boolean';
  if v_bad > 0 then perform private.fail('Invalid schedule entry.'); end if;
  if (select count(*) from jsonb_array_elements(p_slots)) <> (select count(distinct e ->> 'slot') from jsonb_array_elements(p_slots) e) then
    perform private.fail('Two members cannot share one time slot.');
  end if;
  if (select count(*) from jsonb_array_elements(p_slots)) <> (select count(distinct e ->> 'user_id') from jsonb_array_elements(p_slots) e) then
    perform private.fail('A member can only hold one time slot per day.');
  end if;
  if exists (select 1 from jsonb_array_elements(p_slots) e
              where not exists (select 1 from public.core_profiles p where p.user_id = (e ->> 'user_id')::uuid
                                   and p.account_status = 'active' and p.account_class = 'state_member')) then
    perform private.fail('Only approved State 3915 members can be appointed.');
  end if;

  select coalesce(jsonb_agg(jsonb_build_object('slot', slot_idx, 'user_id', user_id, 'manual', manual) order by slot_idx), '[]')
    into v_old from public.svs_appointments where event_id = p_event_id and day = p_day;
  select coalesce(jsonb_agg(jsonb_build_object('slot', (e ->> 'slot')::int, 'user_id', e ->> 'user_id', 'manual', coalesce((e ->> 'manual')::boolean, false)) order by (e ->> 'slot')::int), '[]')
    into v_new from jsonb_array_elements(p_slots) e;

  delete from public.svs_appointments where event_id = p_event_id and day = p_day;
  insert into public.svs_appointments (event_id, day, slot_idx, user_id, manual, assigned_by)
  select p_event_id, p_day, (e ->> 'slot')::int, (e ->> 'user_id')::uuid, coalesce((e ->> 'manual')::boolean, false), auth.uid()
    from jsonb_array_elements(p_slots) e;

  update public.svs_schedule_days
     set published = false, version = version + 1, updated_at = now(), updated_by = auth.uid()
   where event_id = p_event_id and day = p_day returning version into v_version;

  if v_old is distinct from v_new then
    perform private.audit('svs', 'schedule_day', p_event_id || ':' || p_day, 'save', 'appointments', v_old, v_new, null, 'admin');
  end if;
  if v_row.published then
    perform private.audit('svs', 'schedule_day', p_event_id || ':' || p_day, 'unpublish', 'published', 'true', 'false', 'Edited after publishing', 'admin');
  end if;
  return v_version;
end $$;

create or replace function public.svs_set_schedule_published(p_event_id uuid, p_day text, p_published boolean, p_expected_version int)
returns int language plpgsql security definer set search_path = '' as $$
declare v_row public.svs_schedule_days;
begin
  if not private.is_admin() then perform private.fail('Only administrators can publish the SVS schedule.', '42501'); end if;
  if not private.svs_event_open(p_event_id) then perform private.fail('This SVS event is closed.'); end if;
  if p_day is null or p_day <> all (private.svs_schedule_days()) then perform private.fail('Unknown schedule day.'); end if;
  -- Same rule as svs_save_schedule_day: an existing day always needs the
  -- current version; only a day that does not exist yet may be created with null.
  select * into v_row from public.svs_schedule_days where event_id = p_event_id and day = p_day for update;
  if not found then
    if p_expected_version is not null then perform private.fail('conflict: this schedule was changed by someone else; reload and try again', 'PT409'); end if;
    insert into public.svs_schedule_days (event_id, day, updated_by) values (p_event_id, p_day, auth.uid()) on conflict do nothing;
    if not found then perform private.fail('conflict: this schedule was changed by someone else; reload and try again', 'PT409'); end if;
    select * into v_row from public.svs_schedule_days where event_id = p_event_id and day = p_day for update;
  elsif p_expected_version is distinct from v_row.version then
    perform private.fail('conflict: this schedule was changed by someone else; reload and try again', 'PT409');
  end if;
  if v_row.published = coalesce(p_published, false) then return v_row.version; end if;
  update public.svs_schedule_days
     set published = p_published, published_at = case when p_published then now() else published_at end,
         published_by = case when p_published then auth.uid() else published_by end,
         version = version + 1, updated_at = now(), updated_by = auth.uid()
   where event_id = p_event_id and day = p_day returning * into v_row;
  perform private.audit('svs', 'schedule_day', p_event_id || ':' || p_day, case when p_published then 'publish' else 'unpublish' end,
    'published', to_jsonb(not p_published), to_jsonb(p_published), null, 'admin');
  return v_row.version;
end $$;

-- Published schedule for approved members (names and alliance tags only —
-- never other members' bag points). Draft days are never returned.
create or replace function public.svs_published_schedule(p_event_id uuid)
returns table (day text, slot_idx smallint, ingame_name text, alliance_tag text, is_me boolean)
language sql stable security definer set search_path = '' as $$
  select a.day, a.slot_idx, p.ingame_name, al.tag, a.user_id = auth.uid()
    from public.svs_appointments a
    join public.svs_schedule_days d on d.event_id = a.event_id and d.day = a.day and d.published
    join public.core_profiles p on p.user_id = a.user_id
    left join public.core_alliances al on al.id = p.alliance_id
   where a.event_id = p_event_id and (private.is_member() or private.is_admin())
   order by a.day, a.slot_idx
$$;

-- The caller's own appointments on published days (used for the bag warning).
create or replace function public.svs_my_appointments(p_event_id uuid)
returns table (day text, slot_idx smallint)
language sql stable security definer set search_path = '' as $$
  select a.day, a.slot_idx from public.svs_appointments a
    join public.svs_schedule_days d on d.event_id = a.event_id and d.day = a.day and d.published
   where a.event_id = p_event_id and a.user_id = auth.uid()
$$;

-- Which days are published (members see the status, administrators the version).
create or replace function public.svs_schedule_status(p_event_id uuid)
returns table (day text, published boolean, published_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select d.day, d.published, d.published_at from public.svs_schedule_days d
   where d.event_id = p_event_id and (private.is_member() or private.is_admin())
$$;

-- -----------------------------------------------------------------------------
-- RLS: administrators read directly; nobody writes directly (functions only).
-- -----------------------------------------------------------------------------
alter table public.svs_schedule_days enable row level security;
alter table public.svs_appointments  enable row level security;
revoke all on public.svs_schedule_days, public.svs_appointments from public, anon, authenticated, service_role;
grant select on public.svs_schedule_days, public.svs_appointments to authenticated;
create policy svs_schedule_days_admin_read on public.svs_schedule_days for select to authenticated using (private.is_admin());
create policy svs_appointments_admin_read on public.svs_appointments for select to authenticated using (private.is_admin());

revoke execute on function public.svs_save_schedule_day(uuid, text, jsonb, int), public.svs_set_schedule_published(uuid, text, boolean, int),
  public.svs_published_schedule(uuid), public.svs_my_appointments(uuid), public.svs_schedule_status(uuid) from public, anon;
grant execute on function public.svs_save_schedule_day(uuid, text, jsonb, int), public.svs_set_schedule_published(uuid, text, boolean, int),
  public.svs_published_schedule(uuid), public.svs_my_appointments(uuid), public.svs_schedule_status(uuid) to authenticated;

commit;
