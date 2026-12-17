-- =============================================================================
-- State 3915 — Migration 7: SVS Phase 1 (state settings, My Bag, time slots,
-- SVS battle signups).
--
-- Additive only. Existing tables, rows, the Owner, authentication, the
-- Transfer module and the earlier SVS tables (svs_bag_items,
-- svs_bag_item_types, svs_scoring_rules, svs_scores) are not changed.
-- The single change to an existing table is one new nullable column,
-- svs_events.battle_alliance_id (no default value, no rewrite of rows).
--
-- Estimated points are calculated from bags with the original State 3929
-- formulas (frontend: src/lib/svsBag.ts). They are never written into
-- svs_scores, which stays the record of actual, manually reported scores.
-- =============================================================================

-- Runs as ONE transaction: if any statement fails, nothing from this file
-- remains (verified locally by forcing failures; see tests/atomicity_tests.sh).
begin;
set local lock_timeout = '10s';
set local statement_timeout = '120s';

-- Prerequisite gate: stop (and roll back) unless the database is exactly the
-- approved State 3915 schema without Phase 1 installed.
do $prereq$
declare v_missing text[] := '{}'; v_present text[] := '{}'; f text; c text;
begin
  if current_setting('server_version_num')::int < 150000 then raise exception 'Prerequisite failed: Postgres 15 or newer required'; end if;
  foreach f in array array['private.fail(text,text)', 'private.bump_version()', 'private.audit_row_changes()', 'private.svs_audit()',
      'private.audit(text,text,text,text,text,jsonb,jsonb,text,text,uuid,uuid,uuid,uuid)', 'private.is_admin()', 'private.is_member()',
      'private.svs_require_reason_for_other(uuid)', 'private.require_reason(text)', 'private.set_context(text,uuid)', 'auth.uid()'] loop
    if to_regprocedure(f) is null then v_missing := v_missing || f; end if;
  end loop;
  foreach c in array array['svs_events.id', 'svs_events.status', 'svs_events.version', 'core_profiles.user_id', 'core_profiles.account_status',
      'core_profiles.account_class', 'core_profiles.alliance_id', 'core_alliances.id', 'core_alliances.tag', 'core_audit_log.id'] loop
    if not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = split_part(c, '.', 1) and column_name = split_part(c, '.', 2)) then
      v_missing := v_missing || c;
    end if;
  end loop;
  if not exists (select 1 from pg_roles where rolname = 'anon') or not exists (select 1 from pg_roles where rolname = 'authenticated') then v_missing := v_missing || 'roles anon/authenticated'::text; end if;
  if cardinality(v_missing) > 0 then raise exception 'Prerequisite failed — missing: %', array_to_string(v_missing, ', '); end if;
  foreach f in array array['public.core_state_settings', 'public.svs_bags', 'public.svs_battle_signups'] loop
    if to_regclass(f) is not null then v_present := v_present || f; end if;
  end loop;
  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'svs_events' and column_name = 'battle_alliance_id') then v_present := v_present || 'svs_events.battle_alliance_id'::text; end if;
  foreach f in array array['private.forbid_delete()', 'private.svs_event_open(uuid)', 'private.svs_check_bag_doc(jsonb)', 'public.svs_admin_save_bag(uuid,uuid,jsonb,integer,text)'] loop
    if to_regprocedure(f) is not null then v_present := v_present || f; end if;
  end loop;
  if cardinality(v_present) > 0 then raise exception 'Phase 1 appears to be already (partly) installed: %', array_to_string(v_present, ', '); end if;
end $prereq$;


-- -----------------------------------------------------------------------------
-- State settings (one row). Public read, administrators edit.
-- -----------------------------------------------------------------------------
create or replace function private.forbid_delete()
returns trigger language plpgsql as $$
begin
  perform private.fail('Records in this table cannot be deleted.');
  return null;
end $$;

create table public.core_state_settings (
  singleton                boolean primary key default true check (singleton),
  state_number             int  not null default 3915 check (state_number between 1 and 99999),
  max_furnace_level        text not null default 'FC10' check (max_furnace_level in
                             ('28','29','30','FC1','FC2','FC3','FC4','FC5','FC6','FC7','FC8','FC9','FC10')),
  max_troop_building_level text not null default 'FC10' check (max_troop_building_level in
                             ('LVL 30','FC1','FC2','FC3','FC4','FC5','FC6','FC7','FC8','FC9','FC10')),
  updated_at               timestamptz not null default now(),
  updated_by               uuid,
  version                  int not null default 1
);
insert into public.core_state_settings default values;   -- before the audit trigger: the migration itself writes no audit rows

create trigger core_state_settings_version before update on public.core_state_settings
  for each row execute function private.bump_version();
create trigger core_state_settings_audit after insert or update on public.core_state_settings
  for each row execute function private.audit_row_changes('core', 'state_settings', 'admin');
create trigger core_state_settings_no_delete before delete or truncate on public.core_state_settings
  for each statement execute function private.forbid_delete();

-- Level lists (same order as State 3929). Position = rank.
create or replace function private.svs_furnace_levels() returns text[] language sql immutable as $$
  select array['28','29','30','FC1','FC2','FC3','FC4','FC5','FC6','FC7','FC8','FC9','FC10'] $$;
create or replace function private.svs_building_levels() returns text[] language sql immutable as $$
  select array['LVL 30','FC1','FC2','FC3','FC4','FC5','FC6','FC7','FC8','FC9','FC10'] $$;
create or replace function private.svs_troop_levels() returns text[] language sql immutable as $$
  select array['T6','T7','T8','T9','T10','T11','T12'] $$;
create or replace function private.svs_schedule_days() returns text[] language sql immutable as $$
  select array['Day 1 — Construction','Day 2 — Research','Day 4 — Troop'] $$;

-- -----------------------------------------------------------------------------
-- SVS events: designated battle alliance (nullable, admin-set)
-- -----------------------------------------------------------------------------
alter table public.svs_events add column battle_alliance_id uuid references public.core_alliances(id) on delete restrict;
grant insert (battle_alliance_id), update (battle_alliance_id) on public.svs_events to authenticated;

-- Bags, time slots and signups can be saved for scheduled or active events only.
create or replace function private.svs_event_open(p_event uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.svs_events e where e.id = p_event and e.status in ('scheduled', 'active'))
$$;

-- -----------------------------------------------------------------------------
-- My Bag: one row per member per event. `draft` is the autosaved work in
-- progress; `submitted` is the last submitted version (both use the State 3929
-- submission shape: values, availabilityType, slots {all, byDay}, notes).
-- -----------------------------------------------------------------------------
create table public.svs_bags (
  event_id           uuid not null references public.svs_events(id) on delete restrict,
  user_id            uuid not null references public.core_profiles(user_id) on delete restrict,
  draft              jsonb,
  draft_saved_at     timestamptz,
  draft_based_on     timestamptz,   -- submitted_at of the submission the draft was started from
  submitted          jsonb,
  submitted_at       timestamptz,
  first_submitted_at timestamptz,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  updated_by         uuid,
  version            int not null default 1,
  primary key (event_id, user_id)
);
create index svs_bags_user_idx on public.svs_bags (user_id);

-- Shape check for a bag document. Rejects anything that is not the expected
-- structure, so the table cannot be used to store arbitrary data.
create or replace function private.svs_check_bag_doc(d jsonb)
returns void language plpgsql immutable as $$
declare k text; v jsonb; arr jsonb; e jsonb;
begin
  if d is null then return; end if;
  if jsonb_typeof(d) <> 'object' then perform private.fail('Invalid bag data.'); end if;
  if octet_length(d::text) > 20000 then perform private.fail('Bag data is too large.'); end if;
  for k in select jsonb_object_keys(d) loop
    if k not in ('values', 'availabilityType', 'slots', 'notes') then perform private.fail('Invalid bag field: ' || k); end if;
  end loop;
  if jsonb_typeof(coalesce(d -> 'values', '{}')) <> 'object' then perform private.fail('Invalid bag values.'); end if;
  for k, v in select * from jsonb_each(coalesce(d -> 'values', '{}')) loop
    if k !~ '^[a-z][a-z0-9_]{1,40}$' then perform private.fail('Invalid bag field: ' || k); end if;
    if jsonb_typeof(v) = 'number' then
      if (v::text)::numeric < 0 or (v::text)::numeric > 1e12 then perform private.fail('Bag quantities must be between 0 and 1,000,000,000,000.'); end if;
    elsif jsonb_typeof(v) = 'string' then
      if char_length(v #>> '{}') > 20 then perform private.fail('Invalid bag value for ' || k); end if;
    elsif jsonb_typeof(v) not in ('boolean', 'null') then
      perform private.fail('Invalid bag value for ' || k);
    end if;
  end loop;
  if coalesce(d ->> 'availabilityType', 'all') not in ('all', 'byday') then perform private.fail('Invalid availability type.'); end if;
  if d ? 'notes' and jsonb_typeof(d -> 'notes') not in ('string', 'null') then perform private.fail('Invalid notes.'); end if;
  if char_length(coalesce(d ->> 'notes', '')) > 1000 then perform private.fail('Notes are limited to 1,000 characters.'); end if;
  if d ? 'slots' then
    if jsonb_typeof(d -> 'slots') <> 'object' then perform private.fail('Invalid time slots.'); end if;
    for k in select jsonb_object_keys(d -> 'slots') loop
      if k not in ('all', 'byDay') then perform private.fail('Invalid time slots.'); end if;
    end loop;
    for arr in select d #> '{slots,all}' union all select value from jsonb_each(coalesce(d #> '{slots,byDay}', '{}')) loop
      continue when arr is null;
      if jsonb_typeof(arr) <> 'array' or jsonb_array_length(arr) <> 48 then perform private.fail('Time slots must be 48 half-hour UTC slots.'); end if;
      for e in select * from jsonb_array_elements(arr) loop
        if jsonb_typeof(e) <> 'boolean' then perform private.fail('Invalid time slot value.'); end if;
      end loop;
    end loop;
    if jsonb_typeof(coalesce(d #> '{slots,byDay}', '{}')) <> 'object' then perform private.fail('Invalid time slots.'); end if;
    for k in select jsonb_object_keys(coalesce(d #> '{slots,byDay}', '{}')) loop
      if k <> all (private.svs_schedule_days()) then perform private.fail('Invalid time slot day: ' || k); end if;
    end loop;
  end if;
end $$;

create or replace function private.svs_bags_guard()
returns trigger language plpgsql as $$
begin
  if tg_op = 'UPDATE' and (new.event_id <> old.event_id or new.user_id <> old.user_id or new.created_at <> old.created_at
     or new.first_submitted_at is distinct from old.first_submitted_at and old.first_submitted_at is not null) then
    perform private.fail('Event and player of a bag cannot be changed.');
  end if;
  perform private.svs_require_reason_for_other(new.user_id);
  if new.user_id = auth.uid() then
    if not private.is_member() then perform private.fail('Only approved members can save bag information.', '42501'); end if;
    if not private.svs_event_open(new.event_id) then perform private.fail('This SVS event is closed.'); end if;
  end if;
  -- A draft or submission must be based on the latest submission, so an
  -- older session can never overwrite a newer submission (stale-draft guard).
  if new.user_id = auth.uid() and (tg_op = 'INSERT' or new.draft is distinct from old.draft or new.submitted is distinct from old.submitted)
     and (new.draft is not null or new.submitted is not null)
     and new.draft_based_on is distinct from (case when tg_op = 'INSERT' then null else old.submitted_at end) then
    perform private.fail('conflict: a newer submission of this bag exists. Reload it before saving.', 'PT409');
  end if;
  perform private.svs_check_bag_doc(new.draft);
  perform private.svs_check_bag_doc(new.submitted);
  if tg_op = 'INSERT' then
    new.version := 1; new.created_at := clock_timestamp(); new.first_submitted_at := null; new.submitted_at := null;
  end if;
  if tg_op = 'INSERT' or new.draft is distinct from old.draft then
    new.draft_saved_at := case when new.draft is null then null else clock_timestamp() end;
  end if;
  if new.submitted is not null and (tg_op = 'INSERT' or new.submitted is distinct from old.submitted) then
    new.submitted_at := clock_timestamp();
    new.first_submitted_at := coalesce(new.first_submitted_at, new.submitted_at);
  elsif new.submitted is null and tg_op = 'UPDATE' and old.submitted is not null then
    perform private.fail('A submitted bag cannot be withdrawn; edit and resubmit it instead.');
  elsif tg_op = 'UPDATE' then
    new.submitted_at := old.submitted_at;
  end if;
  return new;
end $$;

-- Audit: every submission. Administrator edits of another player's bag also
-- record the old and new bag and the reason. Autosaved drafts are not audited.
create or replace function private.svs_bags_audit()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_other boolean := new.user_id is distinct from auth.uid();
begin
  if new.submitted is not null and (tg_op = 'INSERT' or new.submitted is distinct from old.submitted) then
    perform private.audit('svs', 'bag', new.event_id || ':' || new.user_id,
      case when tg_op = 'INSERT' or old.submitted is null then 'submit' else 'resubmit' end, 'submitted',
      case when v_other and tg_op = 'UPDATE' then old.submitted end, case when v_other then new.submitted end,
      null, 'admin', null, null, null, new.user_id);
  end if;
  return null;
end $$;

create trigger svs_bags_a_guard before insert or update on public.svs_bags
  for each row execute function private.svs_bags_guard();
create trigger svs_bags_b_version before update on public.svs_bags
  for each row execute function private.bump_version();
create trigger svs_bags_z_audit after insert or update on public.svs_bags
  for each row execute function private.svs_bags_audit();
create trigger svs_bags_no_delete before delete or truncate on public.svs_bags
  for each statement execute function private.forbid_delete();

-- Administrator edit of another player's submitted bag (reason required).
create or replace function public.svs_admin_save_bag(p_event_id uuid, p_user_id uuid, p_submitted jsonb,
  p_expected_version int, p_reason text)
returns int language plpgsql security definer set search_path = '' as $$
declare v_version int;
begin
  if not private.is_admin() then perform private.fail('Only administrators can do this.', '42501'); end if;
  perform private.require_reason(p_reason);
  perform private.set_context(p_reason);
  if p_expected_version is null then
    if exists (select 1 from public.svs_bags where event_id = p_event_id and user_id = p_user_id) then
      perform private.fail('conflict: this bag was changed by someone else; reload and try again', 'PT409');
    end if;
    insert into public.svs_bags (event_id, user_id, submitted) values (p_event_id, p_user_id, p_submitted)
      returning version into v_version;
  else
    update public.svs_bags set submitted = p_submitted, draft_based_on = submitted_at, version = p_expected_version
     where event_id = p_event_id and user_id = p_user_id returning version into v_version;
    if not found then perform private.fail('Bag not found.'); end if;
  end if;
  return v_version;
end $$;

-- -----------------------------------------------------------------------------
-- SVS battle signups (State 3929 signup form). One per member per event.
-- -----------------------------------------------------------------------------
create table public.svs_battle_signups (
  event_id      uuid not null references public.svs_events(id) on delete restrict,
  user_id       uuid not null references public.core_profiles(user_id) on delete restrict,
  alliance_id   uuid references public.core_alliances(id),   -- verified alliance, set by the database
  furnace_level text not null,
  participation text not null check (participation in ('STAYING', 'TRAVELING')),
  troops        jsonb not null,
  heroes        jsonb not null default '{}',
  pets          jsonb not null default '{}',
  submitted_at  timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  updated_by    uuid,
  version       int not null default 1,
  primary key (event_id, user_id)
);
create index svs_signups_alliance_idx on public.svs_battle_signups (event_id, alliance_id);

create or replace function private.svs_signup_guard()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_cap text; v_cap_rank int; t text; e jsonb; k text; v jsonb; n int; i int;
  v_heroes jsonb := '{"jessie":5,"patrick":5,"jasser":5,"seo_yoon":5,"lumak":5,"ling_xue":5,
                      "mia":6,"reina":6,"jeronimo":6,"hector":6,"norah":6,"philly":6,"lynn":6}';
  v_pets text[] := array['cave_hyena','musk_ox','arctic_wolf','titan_roc','giant_tapir','snow_leopard','giant_elk',
                         'frost_gorilla','frostscale_chameleon','mammoth','sabertooth_tiger','iron_rhino','snow_ape','cave_lion'];
begin
  if tg_op = 'UPDATE' and (new.event_id <> old.event_id or new.user_id <> old.user_id or new.submitted_at <> old.submitted_at) then
    perform private.fail('Event and player of a signup cannot be changed.');
  end if;
  if new.user_id is distinct from auth.uid() then
    perform private.fail('You can only change your own SVS signup.', '42501');
  end if;
  if not private.is_member() then perform private.fail('Only approved members can sign up for SVS.', '42501'); end if;
  if not private.svs_event_open(new.event_id) then perform private.fail('This SVS event is closed.'); end if;

  if new.furnace_level <> all (private.svs_furnace_levels()) then perform private.fail('Please select your Furnace / FC Level.'); end if;
  select max_troop_building_level into v_cap from public.core_state_settings;
  v_cap_rank := array_position(private.svs_building_levels(), v_cap);
  if jsonb_typeof(new.troops) <> 'object' then perform private.fail('Invalid troop information.'); end if;
  for k in select jsonb_object_keys(new.troops) loop
    if k not in ('infantry', 'lancer', 'marksman') then perform private.fail('Invalid troop type.'); end if;
  end loop;
  foreach t in array array['infantry', 'lancer', 'marksman'] loop
    e := new.troops -> t;
    if e is null or coalesce(e ->> 'troopLevel', '') <> all (private.svs_troop_levels()) then
      perform private.fail('Please select your ' || initcap(t) || ' troop level.');
    end if;
    if coalesce(e ->> 'buildingLevel', '') <> all (private.svs_building_levels()) then
      perform private.fail('Please select your ' || initcap(t) || ' Training Camp level.');
    end if;
    if array_position(private.svs_building_levels(), e ->> 'buildingLevel') > v_cap_rank then
      perform private.fail('Your ' || initcap(t) || ' Training Camp level is above the state''s current maximum (' || v_cap || ') — please choose a valid level.');
    end if;
    if (select count(*) from jsonb_object_keys(e)) <> 2 then perform private.fail('Invalid troop information.'); end if;
  end loop;

  if jsonb_typeof(new.heroes) <> 'object' then perform private.fail('Invalid hero information.'); end if;
  for k, v in select * from jsonb_each(new.heroes) loop
    n := (v_heroes ->> k)::int;
    if n is null or jsonb_typeof(v) <> 'object' then perform private.fail('Invalid hero: ' || k); end if;
    if (v ->> 'stars') is not null and (v ->> 'stars') !~ '^[1-5]$' then perform private.fail('Invalid hero stars.'); end if;
    if (v ->> 'starProgress') is not null and (v ->> 'starProgress') !~ '^[0-6]$' then perform private.fail('Invalid hero star progress.'); end if;
    if jsonb_typeof(coalesce(v -> 'skills', '[]')) <> 'array' or jsonb_array_length(coalesce(v -> 'skills', '[]')) > n then
      perform private.fail('Invalid hero skills.');
    end if;
    for i in 0 .. jsonb_array_length(coalesce(v -> 'skills', '[]')) - 1 loop
      if (v -> 'skills' ->> i) is not null and (v -> 'skills' ->> i) !~ '^[1-5]$' then perform private.fail('Invalid hero skill level.'); end if;
    end loop;
    if (select count(*) from jsonb_object_keys(v) x where x not in ('stars', 'starProgress', 'skills')) > 0 then
      perform private.fail('Invalid hero information.');
    end if;
  end loop;

  if jsonb_typeof(new.pets) <> 'object' then perform private.fail('Invalid pet information.'); end if;
  for k, v in select * from jsonb_each(new.pets) loop
    if k <> all (v_pets) then perform private.fail('Invalid pet: ' || k); end if;
    if (v #>> '{}') !~ '^[0-9]{1,2}$' or (v #>> '{}')::int not between 1 and 60 then
      perform private.fail('Pet levels must be between 1 and 60.');
    end if;
  end loop;

  -- Alliance always comes from the verified profile, never from the request.
  select p.alliance_id into new.alliance_id from public.core_profiles p where p.user_id = new.user_id;
  if tg_op = 'INSERT' then new.version := 1; new.submitted_at := clock_timestamp(); end if;
  return new;
end $$;

create trigger svs_signups_a_guard before insert or update on public.svs_battle_signups
  for each row execute function private.svs_signup_guard();
create trigger svs_signups_b_version before update on public.svs_battle_signups
  for each row execute function private.bump_version();
create trigger svs_signups_z_audit after insert or update on public.svs_battle_signups
  for each row execute function private.svs_audit('battle_signup');
create trigger svs_signups_no_delete before delete or truncate on public.svs_battle_signups
  for each statement execute function private.forbid_delete();

-- -----------------------------------------------------------------------------
-- Row Level Security and grants
-- -----------------------------------------------------------------------------
alter table public.core_state_settings enable row level security;
alter table public.svs_bags            enable row level security;
alter table public.svs_battle_signups  enable row level security;

revoke all on public.core_state_settings, public.svs_bags, public.svs_battle_signups
  from public, anon, authenticated, service_role;

grant select on public.core_state_settings to anon, authenticated;
grant update (state_number, max_furnace_level, max_troop_building_level, version) on public.core_state_settings to authenticated;
create policy state_settings_read on public.core_state_settings for select to anon, authenticated using (true);
create policy state_settings_admin_upd on public.core_state_settings for update to authenticated
  using (private.is_admin()) with check (private.is_admin());

-- Bags: the player and administrators only (never alliance-mates or the public).
grant select on public.svs_bags to authenticated;
grant insert (event_id, user_id, draft, submitted, draft_based_on), update (draft, submitted, draft_based_on, version) on public.svs_bags to authenticated;
create policy svs_bags_read on public.svs_bags for select to authenticated
  using ((user_id = auth.uid() and private.is_member()) or private.is_admin());
create policy svs_bags_ins on public.svs_bags for insert to authenticated
  with check (user_id = auth.uid() and private.is_member());
create policy svs_bags_upd on public.svs_bags for update to authenticated
  using (user_id = auth.uid() and private.is_member()) with check (user_id = auth.uid());

-- Signups: the player and administrators.
grant select on public.svs_battle_signups to authenticated;
grant insert (event_id, user_id, furnace_level, participation, troops, heroes, pets),
      update (furnace_level, participation, troops, heroes, pets, version) on public.svs_battle_signups to authenticated;
create policy svs_signups_read on public.svs_battle_signups for select to authenticated
  using ((user_id = auth.uid() and private.is_member()) or private.is_admin());
create policy svs_signups_ins on public.svs_battle_signups for insert to authenticated
  with check (user_id = auth.uid() and private.is_member());
create policy svs_signups_upd on public.svs_battle_signups for update to authenticated
  using (user_id = auth.uid() and private.is_member()) with check (user_id = auth.uid());

revoke execute on function public.svs_admin_save_bag(uuid, uuid, jsonb, int, text) from public, anon;
grant execute on function public.svs_admin_save_bag(uuid, uuid, jsonb, int, text) to authenticated;
revoke execute on function private.svs_event_open(uuid), private.svs_check_bag_doc(jsonb), private.svs_furnace_levels(),
  private.svs_building_levels(), private.svs_troop_levels(), private.svs_schedule_days() from public, anon, authenticated, service_role;
grant execute on function private.svs_event_open(uuid), private.svs_check_bag_doc(jsonb), private.svs_furnace_levels(),
  private.svs_building_levels(), private.svs_troop_levels(), private.svs_schedule_days() to authenticated;

commit;
