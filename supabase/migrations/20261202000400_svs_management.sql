-- =============================================================================
-- State 3915 — Migration 4: SVS Management (Revision 5)
-- Public: schedule and event dates/times only.
-- Approved members: own bag information; own scores; scores of their own
--   VERIFIED alliance (view only); scoring rules (view only).
-- Administrators and Owner: everything; editing another player's bag or SVS
--   data requires a reason, and the change and its audit entry are saved in
--   the same transaction (if the audit entry fails, nothing is saved).
-- DRAFT FOR APPROVAL.
-- =============================================================================

create type public.svs_event_status as enum ('scheduled', 'active', 'completed', 'cancelled');

create table public.svs_events (
  id                uuid primary key default gen_random_uuid(),
  title             text not null check (char_length(title) between 1 and 120),
  opponent_state    int  check (opponent_state between 1 and 99999),
  prep_starts_at    timestamptz,
  battle_starts_at  timestamptz,
  ends_at           timestamptz,
  status            public.svs_event_status not null default 'scheduled',
  public_notes      text check (char_length(public_notes) <= 4000),
  score_entry_open  boolean not null default false,
  created_at        timestamptz not null default now(),
  created_by        uuid default auth.uid(),
  updated_at        timestamptz not null default now(),
  updated_by        uuid,
  version           int not null default 1
);

create table public.svs_event_days (
  id          uuid primary key default gen_random_uuid(),
  event_id    uuid not null references public.svs_events(id) on delete restrict,
  day_number  int  not null check (day_number between 0 and 14),   -- 0 = battle day
  title       text not null check (char_length(title) between 1 and 120),
  starts_at   timestamptz,
  ends_at     timestamptz,
  updated_at  timestamptz not null default now(),
  updated_by  uuid,
  version     int not null default 1,
  unique (event_id, day_number)
);

-- What can be in a bag (speed-ups, Fire Crystals, ...). Admin-maintained.
create table public.svs_bag_item_types (
  key        text primary key check (key ~ '^[a-z][a-z0-9_]{1,39}$'),
  label      text not null check (char_length(label) between 1 and 60),
  unit       text not null default 'count' check (char_length(unit) between 1 and 20),
  category   text not null default 'general' check (char_length(category) between 1 and 40),
  sort_order int  not null default 100,
  active     boolean not null default true
);

-- Scoring settings: points per unit of a bag item, by default or per event/day.
create table public.svs_scoring_rules (
  id              uuid primary key default gen_random_uuid(),
  event_id        uuid references public.svs_events(id) on delete restrict,   -- null = default rule
  day_number      int  check (day_number between 0 and 14),
  item_key        text not null references public.svs_bag_item_types(key) on delete restrict,
  points_per_unit numeric(14,4) not null check (points_per_unit >= 0),
  updated_at      timestamptz not null default now(),
  updated_by      uuid,
  version         int not null default 1,
  unique nulls not distinct (event_id, day_number, item_key)
);

create table public.svs_bag_items (
  user_id    uuid not null references public.core_profiles(user_id) on delete restrict,
  item_key   text not null references public.svs_bag_item_types(key) on delete restrict,
  quantity   numeric(16,2) not null check (quantity >= 0),
  updated_at timestamptz not null default now(),
  updated_by uuid,
  version    int not null default 1,
  primary key (user_id, item_key)
);

-- Confidential administrative bag information (administrators only).
create table public.svs_bag_admin_notes (
  user_id    uuid primary key references public.core_profiles(user_id) on delete restrict,
  note       text not null check (char_length(note) between 1 and 4000),
  updated_at timestamptz not null default now(),
  updated_by uuid,
  version    int not null default 1
);

create table public.svs_scores (
  id          uuid primary key default gen_random_uuid(),
  event_id    uuid not null references public.svs_events(id) on delete restrict,
  user_id     uuid not null references public.core_profiles(user_id) on delete restrict,
  day_number  int  not null check (day_number between 0 and 14),
  points      bigint not null check (points >= 0),
  -- Alliance at the time of entry, copied from the VERIFIED profile by the
  -- database. Members can never set it. Controls who may view the row.
  alliance_id uuid references public.core_alliances(id),
  created_at  timestamptz not null default now(),
  entered_by  uuid,
  updated_at  timestamptz not null default now(),
  updated_by  uuid,
  version     int not null default 1,
  unique (event_id, user_id, day_number)
);
create index svs_scores_alliance_idx on public.svs_scores (event_id, alliance_id);
create index svs_scores_user_idx on public.svs_scores (user_id);

-- -----------------------------------------------------------------------------
-- Guards: own data vs. someone else's data
-- -----------------------------------------------------------------------------
create or replace function private.svs_require_reason_for_other(p_owner uuid)
returns void language plpgsql as $$
begin
  if p_owner is distinct from auth.uid() then
    if not private.is_admin() then
      perform private.fail('You can only change your own SVS and bag information.', '42501');
    end if;
    if coalesce(char_length(btrim(current_setting('app.reason', true))), 0) < 10 then
      perform private.fail('A reason (at least 10 characters) is required to change another player''s SVS or bag information.', '42501');
    end if;
  end if;
end $$;

create or replace function private.svs_score_guard()
returns trigger language plpgsql as $$
declare v_open boolean; v_alliance uuid;
begin
  if tg_op = 'UPDATE' and (new.id <> old.id or new.event_id <> old.event_id or new.user_id <> old.user_id
     or new.day_number <> old.day_number or new.created_at <> old.created_at) then
    perform private.fail('Event, player and day of a score cannot be changed.');
  end if;
  perform private.svs_require_reason_for_other(new.user_id);

  if new.user_id = auth.uid() and not private.is_admin() then
    -- A member entering their own score.
    if not private.is_member() then perform private.fail('Only approved members can enter SVS scores.', '42501'); end if;
    select score_entry_open into v_open from public.svs_events where id = new.event_id;
    if not coalesce(v_open, false) then perform private.fail('Score entry is closed for this event.'); end if;
  end if;

  if tg_op = 'INSERT' then
    select p.alliance_id into v_alliance from public.core_profiles p where p.user_id = new.user_id;
    if v_alliance is null then
      perform private.fail('This player''s alliance has not been verified by an administrator yet.');
    end if;
    new.alliance_id := v_alliance;        -- never taken from the request
    new.created_at := clock_timestamp();
    new.entered_by := auth.uid();
    new.version := 1;
  elsif new.alliance_id is distinct from old.alliance_id then
    perform private.fail('The alliance on a score is set by the system.', '42501');
  end if;
  return new;
end $$;

create or replace function private.svs_bag_guard()
returns trigger language plpgsql as $$
begin
  if tg_op = 'UPDATE' and new.user_id <> old.user_id then
    perform private.fail('The player of bag information cannot be changed.');
  end if;
  perform private.svs_require_reason_for_other(new.user_id);
  if new.user_id = auth.uid() and not private.is_admin() and not private.is_member() then
    perform private.fail('Only approved members can enter bag information.', '42501');
  end if;
  if tg_op = 'INSERT' then new.version := 1; end if;
  return new;
end $$;

create or replace function private.svs_bag_note_guard()
returns trigger language plpgsql as $$
begin
  if not private.is_admin() then perform private.fail('Administrators only.', '42501'); end if;
  -- The note is about another player: always needs a reason.
  if coalesce(char_length(btrim(current_setting('app.reason', true))), 0) < 10 then
    perform private.fail('A reason (at least 10 characters) is required.', '42501');
  end if;
  if tg_op = 'INSERT' then new.version := 1; end if;
  return new;
end $$;

create trigger svs_scores_a_guard before insert or update on public.svs_scores
  for each row execute function private.svs_score_guard();
create trigger svs_scores_b_version before update on public.svs_scores
  for each row execute function private.bump_version();
create trigger svs_bag_a_guard before insert or update on public.svs_bag_items
  for each row execute function private.svs_bag_guard();
create trigger svs_bag_b_version before update on public.svs_bag_items
  for each row execute function private.bump_version();
create trigger svs_bag_note_a_guard before insert or update on public.svs_bag_admin_notes
  for each row execute function private.svs_bag_note_guard();
create trigger svs_bag_note_b_version before update on public.svs_bag_admin_notes
  for each row execute function private.bump_version();
create trigger svs_events_version before update on public.svs_events
  for each row execute function private.bump_version();
create trigger svs_days_version before update on public.svs_event_days
  for each row execute function private.bump_version();
create trigger svs_rules_version before update on public.svs_scoring_rules
  for each row execute function private.bump_version();

-- Audit: actor, affected player, field, old value, new value, reason, UTC time.
-- Runs inside the same transaction as the change.
create or replace function private.svs_audit()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_entity text := tg_argv[0];
  v_new jsonb := to_jsonb(new);
  v_old jsonb := case when tg_op = 'UPDATE' then to_jsonb(old) else '{}'::jsonb end;
  v_key text;
  v_aff uuid := (v_new ->> 'user_id')::uuid;
  v_id text := coalesce(v_new ->> 'id', (v_new ->> 'user_id') || coalesce(':' || (v_new ->> 'item_key'), ''));
begin
  for v_key in select jsonb_object_keys(v_new) loop
    continue when v_key in ('version', 'updated_at', 'updated_by', 'created_at', 'entered_by', 'id');
    continue when tg_op = 'UPDATE' and (v_new -> v_key) is not distinct from (v_old -> v_key);
    perform private.audit('svs', v_entity, v_id, case when tg_op = 'INSERT' then 'create' else 'update' end,
      v_key, v_old -> v_key, v_new -> v_key, null, 'admin', null, null, null, v_aff);
  end loop;
  return null;
end $$;

create trigger svs_scores_z_audit after insert or update on public.svs_scores
  for each row execute function private.svs_audit('score');
create trigger svs_bag_z_audit after insert or update on public.svs_bag_items
  for each row execute function private.svs_audit('bag_item');
create trigger svs_bag_note_z_audit after insert or update on public.svs_bag_admin_notes
  for each row execute function private.svs_audit('bag_admin_note');
create trigger svs_events_z_audit after insert or update on public.svs_events
  for each row execute function private.audit_row_changes('svs', 'event', 'admin');
create trigger svs_days_z_audit after insert or update on public.svs_event_days
  for each row execute function private.audit_row_changes('svs', 'event_day', 'admin');
create trigger svs_rules_z_audit after insert or update on public.svs_scoring_rules
  for each row execute function private.audit_row_changes('svs', 'scoring_rule', 'admin');

-- -----------------------------------------------------------------------------
-- Administrator edits of another player's data (reason mandatory)
-- -----------------------------------------------------------------------------
create or replace function public.svs_admin_set_score(p_event_id uuid, p_user_id uuid, p_day_number int,
  p_points bigint, p_expected_version int, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_admin() then perform private.fail('Only administrators can do this.', '42501'); end if;
  perform private.require_reason(p_reason);
  perform private.set_context(p_reason);
  if p_expected_version is null then
    insert into public.svs_scores (event_id, user_id, day_number, points) values (p_event_id, p_user_id, p_day_number, p_points);
  else
    update public.svs_scores set points = p_points, version = p_expected_version
     where event_id = p_event_id and user_id = p_user_id and day_number = p_day_number;
    if not found then perform private.fail('Score not found.'); end if;
  end if;
end $$;

create or replace function public.svs_admin_set_bag_item(p_user_id uuid, p_item_key text, p_quantity numeric,
  p_expected_version int, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_admin() then perform private.fail('Only administrators can do this.', '42501'); end if;
  perform private.require_reason(p_reason);
  perform private.set_context(p_reason);
  if p_expected_version is null then
    insert into public.svs_bag_items (user_id, item_key, quantity) values (p_user_id, p_item_key, p_quantity);
  else
    update public.svs_bag_items set quantity = p_quantity, version = p_expected_version
     where user_id = p_user_id and item_key = p_item_key;
    if not found then perform private.fail('Bag item not found.'); end if;
  end if;
end $$;

create or replace function public.svs_admin_set_bag_note(p_user_id uuid, p_note text, p_expected_version int, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_admin() then perform private.fail('Only administrators can do this.', '42501'); end if;
  perform private.require_reason(p_reason);
  perform private.set_context(p_reason);
  if p_expected_version is null then
    insert into public.svs_bag_admin_notes (user_id, note) values (p_user_id, p_note);
  else
    update public.svs_bag_admin_notes set note = p_note, version = p_expected_version where user_id = p_user_id;
    if not found then perform private.fail('Note not found.'); end if;
  end if;
end $$;

-- Projected points from bag x scoring rules. Members: own only. Admins: anyone.
create or replace function public.svs_projected_points(p_event_id uuid, p_user_id uuid default null)
returns table (day_number int, projected_points numeric)
language plpgsql stable security definer set search_path = '' as $$
declare v_user uuid := coalesce(p_user_id, auth.uid());
begin
  if v_user = auth.uid() then
    if not (private.is_member() or private.is_admin()) then
      perform private.fail('Only approved members can view projections.', '42501');
    end if;
  elsif not private.is_admin() then
    perform private.fail('You can only view your own projected points.', '42501');
  end if;
  return query
    select coalesce(r.day_number, -1), sum(b.quantity * r.points_per_unit)
    from public.svs_bag_items b
    join lateral (
      select x.* from public.svs_scoring_rules x
       where x.item_key = b.item_key and (x.event_id = p_event_id or x.event_id is null)
       order by (x.event_id is null)   -- event-specific rule wins over the default
       limit 1) r on true
    where b.user_id = v_user
    group by 1 order by 1;
end $$;

-- Alliance totals: computed through the caller's own row access, so members
-- see only their own alliance's totals; admins see every alliance.
create or replace view public.svs_alliance_totals
with (security_invoker = true) as
select s.event_id, s.alliance_id, s.day_number, count(distinct s.user_id) as players, sum(s.points) as points
from public.svs_scores s
group by s.event_id, s.alliance_id, s.day_number;

-- -----------------------------------------------------------------------------
-- Row Level Security
-- -----------------------------------------------------------------------------
alter table public.svs_events          enable row level security;
alter table public.svs_event_days      enable row level security;
alter table public.svs_bag_item_types  enable row level security;
alter table public.svs_scoring_rules   enable row level security;
alter table public.svs_bag_items       enable row level security;
alter table public.svs_bag_admin_notes enable row level security;
alter table public.svs_scores          enable row level security;

revoke all on public.svs_events, public.svs_event_days, public.svs_bag_item_types, public.svs_scoring_rules,
  public.svs_bag_items, public.svs_bag_admin_notes, public.svs_scores, public.svs_alliance_totals
  from public, anon, authenticated, service_role;

-- Public schedule
grant select on public.svs_events, public.svs_event_days to anon, authenticated;
create policy svs_events_read on public.svs_events for select to anon, authenticated using (true);
create policy svs_days_read on public.svs_event_days for select to anon, authenticated using (true);
grant insert (title, opponent_state, prep_starts_at, battle_starts_at, ends_at, status, public_notes, score_entry_open),
      update (title, opponent_state, prep_starts_at, battle_starts_at, ends_at, status, public_notes, score_entry_open, version)
      on public.svs_events to authenticated;
grant insert (event_id, day_number, title, starts_at, ends_at), update (title, starts_at, ends_at, version)
      on public.svs_event_days to authenticated;
create policy svs_events_admin_ins on public.svs_events for insert to authenticated with check (private.is_admin());
create policy svs_events_admin_upd on public.svs_events for update to authenticated using (private.is_admin()) with check (private.is_admin());
create policy svs_days_admin_ins on public.svs_event_days for insert to authenticated with check (private.is_admin());
create policy svs_days_admin_upd on public.svs_event_days for update to authenticated using (private.is_admin()) with check (private.is_admin());

-- Item catalog and scoring rules: members view, admins edit
grant select on public.svs_bag_item_types, public.svs_scoring_rules to authenticated;
grant insert (key, label, unit, category, sort_order, active), update (label, unit, category, sort_order, active)
      on public.svs_bag_item_types to authenticated;
grant insert (event_id, day_number, item_key, points_per_unit), update (points_per_unit, version)
      on public.svs_scoring_rules to authenticated;
create policy svs_types_read on public.svs_bag_item_types for select to authenticated using (private.is_member() or private.is_admin());
create policy svs_types_ins on public.svs_bag_item_types for insert to authenticated with check (private.is_admin());
create policy svs_types_upd on public.svs_bag_item_types for update to authenticated using (private.is_admin()) with check (private.is_admin());
create policy svs_rules_read on public.svs_scoring_rules for select to authenticated using (private.is_member() or private.is_admin());
create policy svs_rules_ins on public.svs_scoring_rules for insert to authenticated with check (private.is_admin());
create policy svs_rules_upd on public.svs_scoring_rules for update to authenticated using (private.is_admin()) with check (private.is_admin());

-- Bag information: the player and administrators only — never alliance-mates
grant select on public.svs_bag_items to authenticated;
grant insert (user_id, item_key, quantity), update (quantity, version) on public.svs_bag_items to authenticated;
create policy svs_bag_read on public.svs_bag_items for select to authenticated
  using ((user_id = auth.uid() and private.is_member()) or private.is_admin());
create policy svs_bag_ins on public.svs_bag_items for insert to authenticated
  with check (user_id = auth.uid() and private.is_member());
create policy svs_bag_upd on public.svs_bag_items for update to authenticated
  using (user_id = auth.uid() and private.is_member()) with check (user_id = auth.uid());

grant select on public.svs_bag_admin_notes to authenticated;
create policy svs_bag_notes_read on public.svs_bag_admin_notes for select to authenticated using (private.is_admin());

-- Scores: own; same VERIFIED alliance (view only); administrators all
grant select on public.svs_scores, public.svs_alliance_totals to authenticated;
grant insert (event_id, user_id, day_number, points), update (points, version) on public.svs_scores to authenticated;
create policy svs_scores_read on public.svs_scores for select to authenticated
  using (private.is_admin()
         or (private.is_member() and (user_id = auth.uid()
             or (alliance_id is not null and alliance_id = private.my_alliance()))));
create policy svs_scores_ins on public.svs_scores for insert to authenticated
  with check (user_id = auth.uid() and private.is_member());
create policy svs_scores_upd on public.svs_scores for update to authenticated
  using (user_id = auth.uid() and private.is_member()) with check (user_id = auth.uid());

revoke execute on all functions in schema private from public, anon, authenticated, service_role;
grant execute on function private.is_owner(), private.is_active_user(), private.is_admin(), private.is_member(),
  private.my_alliance(), private.fail(text, text), private.is_owner_uid(uuid),
  private.is_group_leader(uuid), private.has_leader_row(uuid), private.processing_allowed(uuid),
  private.can_receive_topic(text), private.app_invitation_stage(uuid), private.cycle_power_cap(uuid),
  private.assert_cycle_writable(uuid), private.cycle_status(uuid), private.group_cycle(uuid),
  private.svs_require_reason_for_other(uuid)
  to authenticated;
grant execute on function private.fail(text, text), private.is_owner_uid(uuid) to service_role;
