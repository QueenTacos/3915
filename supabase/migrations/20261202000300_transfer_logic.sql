-- =============================================================================
-- State 3915 — Migration 3: Transfer Management rules, functions, security
-- DRAFT FOR APPROVAL.
-- Lock order used everywhere: cycle settings row -> alliances (by id) -> applications (by id).
-- Batch operations are all-or-nothing. Every batch function has p_dry_run
-- (default TRUE): the preview runs the exact same logic, then rolls back.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- Helpers
-- -----------------------------------------------------------------------------
create or replace function private.cycle_status(p_cycle uuid)
returns public.transfer_cycle_status language sql stable security definer set search_path = '' as $$
  select status from public.transfer_cycles where id = p_cycle
$$;

create or replace function private.assert_cycle_writable(p_cycle uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if private.cycle_status(p_cycle) is null then
    perform private.fail('Transfer cycle not found.');
  end if;
  if private.cycle_status(p_cycle) = 'archived' then
    perform private.fail('This transfer cycle is archived and read-only.');
  end if;
end $$;

create or replace function private.group_cycle(p_group uuid)
returns uuid language sql stable security definer set search_path = '' as $$
  select cycle_id from public.transfer_groups where id = p_group
$$;

-- Active leader of an approved group in a non-archived cycle, with an active account.
create or replace function private.is_group_leader(p_group uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_group is not null and private.is_active_user() and exists (
    select 1
    from public.transfer_group_leaders l
    join public.transfer_groups g on g.id = l.group_id and g.approval_status = 'approved'
    join public.transfer_cycles c on c.id = g.cycle_id and c.status <> 'archived'
    where l.group_id = p_group and l.user_id = auth.uid() and l.status = 'active')
$$;

-- Any leader row (pending or active) — lets a registrant see their own pending group.
create or replace function private.has_leader_row(p_group uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.transfer_group_leaders l
                 where l.group_id = p_group and l.user_id = auth.uid() and l.status in ('pending', 'active'))
$$;

create or replace function private.processing_allowed(p_cycle uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select private.is_owner()
      or coalesce((select s.admin_processing_enabled from public.transfer_settings s where s.cycle_id = p_cycle), false)
$$;

-- Administrator + cycle checks for administrative processing.
create or replace function private.require_admin_action(p_cycle uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_admin() then
    perform private.fail('Only administrators can do this.', '42501');
  end if;
  perform private.assert_cycle_writable(p_cycle);
  if not private.processing_allowed(p_cycle) then
    perform private.fail('Administrative processing is paused for this cycle.');
  end if;
end $$;

create or replace function private.lock_settings(p_cycle uuid)
returns public.transfer_settings language plpgsql security definer set search_path = '' as $$
declare v public.transfer_settings%rowtype;
begin
  select * into v from public.transfer_settings where cycle_id = p_cycle for update;
  if not found then perform private.fail('Transfer cycle settings not found.'); end if;
  return v;
end $$;

-- Parse [{id, version}, ...] into a set.
create or replace function private.items(p_items jsonb)
returns table (id uuid, version int) language sql immutable as $$
  select (e ->> 'id')::uuid, (e ->> 'version')::int
  from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) e
$$;

-- Lock the selected applications (by id), verify they exist, share one cycle
-- and are still at the version the user loaded. Returns the cycle id.
create or replace function private.lock_applications(p_items jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_ids uuid[];
  v_cycle uuid;
  v_n int;
  v_stale text;
begin
  select array_agg(distinct i.id) into v_ids from private.items(p_items) i;
  if v_ids is null or cardinality(v_ids) = 0 then perform private.fail('No applications selected.'); end if;
  if cardinality(v_ids) > 1000 then perform private.fail('Select at most 1000 rows per action.'); end if;

  select count(distinct a.cycle_id), min(a.cycle_id::text)::uuid into v_n, v_cycle
    from public.transfer_applications a where a.id = any(v_ids);
  if v_n <> 1 then perform private.fail('Selected applications must belong to exactly one cycle.'); end if;

  perform private.lock_settings(v_cycle);
  perform 1 from public.transfer_alliances al
   where al.id in (select a.assigned_alliance_id from public.transfer_applications a where a.id = any(v_ids))
   order by al.id for update;
  perform 1 from public.transfer_applications a where a.id = any(v_ids) order by a.id for update;

  if (select count(*) from public.transfer_applications a where a.id = any(v_ids)) <> cardinality(v_ids) then
    perform private.fail('One or more applications were not found.');
  end if;
  select string_agg(a.application_number::text, ', ' order by a.application_number) into v_stale
    from public.transfer_applications a join private.items(p_items) i on i.id = a.id
   where a.version <> i.version;
  if v_stale is not null then
    perform private.fail('conflict: changed since you loaded them, refresh application(s) #' || v_stale, 'PT409');
  end if;
  return v_cycle;
end $$;

create or replace function private.new_batch(p_reason text)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  perform private.set_context(p_reason, v);
  return v;
end $$;

create or replace function private.dry_run_marker()
returns void language plpgsql as $$
begin
  raise exception using errcode = 'PXDRY', message = 'dry run';
end $$;

-- -----------------------------------------------------------------------------
-- Capacity (one formula, used by every path)
-- held = sum(group reservations) + max(general reservation, ungrouped pending + overflow)
-- invariant: current_members + held <= max_capacity (<= 100)
-- -----------------------------------------------------------------------------
create or replace function private.alliance_capacity(p_alliance uuid)
returns table (current_members int, max_capacity int, pending_incoming int, group_reserved int,
               general_reserved int, held_for_incoming int, open_spaces int)
language sql stable security definer set search_path = '' as $$
  with al as (
    select a.id, a.current_members, a.max_capacity from public.transfer_alliances a where a.id = p_alliance
  ), pend as (
    select ap.group_id, count(*)::int n
      from public.transfer_applications ap
     where ap.assigned_alliance_id = p_alliance
       and ap.status not in ('denied', 'withdrawn', 'transferred')
       and ap.members_counted_at is null
     group by ap.group_id
  ), res as (
    select r.group_id, r.spaces from public.transfer_alliance_reservations r where r.alliance_id = p_alliance
  ), calc as (
    select
      coalesce((select sum(n) from pend), 0)::int as pending,
      coalesce((select sum(spaces) from res where group_id is not null), 0)::int as grp_res,
      coalesce((select spaces from res where group_id is null), 0)::int as gen_res,
      coalesce((select sum(case when res.group_id is null then pend.n
                               else greatest(0, pend.n - res.spaces) end)
                  from pend left join res on res.group_id = pend.group_id and pend.group_id is not null), 0)::int as overflow
  )
  select al.current_members, al.max_capacity, c.pending, c.grp_res, c.gen_res,
         c.grp_res + greatest(c.gen_res, c.overflow),
         al.max_capacity - al.current_members - (c.grp_res + greatest(c.gen_res, c.overflow))
  from al, calc c
$$;

create or replace function private.check_alliance_capacity(p_alliance uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v record; v_tag text;
begin
  -- Lock (or re-confirm the lock), then count with a fresh snapshot.
  select tag into v_tag from public.transfer_alliances where id = p_alliance for update;
  select * into v from private.alliance_capacity(p_alliance);
  if v.open_spaces < 0 then
    perform private.fail(format('Alliance %s would be over capacity by %s (members %s + held for incoming %s > max %s).',
      v_tag, -v.open_spaces, v.current_members, v.held_for_incoming, v.max_capacity));
  end if;
end $$;

create or replace function private.check_cycle_incoming(p_cycle uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_max int; v_n int;
begin
  select max_incoming into v_max from public.transfer_settings where cycle_id = p_cycle;
  if v_max is null then return; end if;
  select count(*) into v_n from public.transfer_applications
   where cycle_id = p_cycle and assigned_alliance_id is not null and status not in ('denied', 'withdrawn');
  if v_n > v_max then
    perform private.fail(format('The cycle''s maximum incoming players (%s) would be exceeded by %s.', v_max, v_n - v_max));
  end if;
end $$;

create or replace function private.check_alliances(p_alliances uuid[])
returns void language plpgsql security definer set search_path = '' as $$
declare v uuid;
begin
  for v in select distinct x from unnest(p_alliances) x where x is not null order by 1 loop
    perform private.check_alliance_capacity(v);
  end loop;
end $$;

create or replace function private.capacity_snapshot(p_alliances uuid[])
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('alliance_id', a.id, 'tag', a.tag) || to_jsonb(c) order by a.tag), '[]')
  from public.transfer_alliances a, lateral private.alliance_capacity(a.id) c
  where a.id = any(p_alliances)
$$;

create or replace function private.invite_slots_check(p_cycle uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare s public.transfer_settings%rowtype; v_reg int; v_spe int;
begin
  select * into s from public.transfer_settings where cycle_id = p_cycle;
  select count(*) filter (where invite_type = 'regular'), count(*) filter (where invite_type = 'special')
    into v_reg, v_spe
    from public.transfer_invitation_allocations
   where cycle_id = p_cycle and status in ('reserved', 'sent', 'used', 'expired');
  if v_reg > s.max_regular_invites then
    perform private.fail(format('Regular invitation limit (%s) would be exceeded.', s.max_regular_invites));
  end if;
  if v_spe > s.max_special_invites then
    perform private.fail(format('Special invitation limit (%s) would be exceeded.', s.max_special_invites));
  end if;
end $$;

-- Stage shown on the roster/readiness view without exposing allocation rows.
create or replace function private.app_invitation_stage(p_app uuid)
returns text language sql stable security definer set search_path = '' as $$
  select coalesce((select i.status::text from public.transfer_invitation_allocations i
                    where i.application_id = p_app and i.status in ('requested', 'approved', 'reserved', 'sent', 'used')),
                  'none')
$$;

-- -----------------------------------------------------------------------------
-- Triggers: numbering, guards, versions, archive lock, audit, live updates
-- -----------------------------------------------------------------------------
create or replace function private.next_application_number(p_cycle uuid)
returns int language plpgsql security definer set search_path = '' as $$
declare v int;
begin
  update public.transfer_cycles set next_application_number = next_application_number + 1
   where id = p_cycle
   returning next_application_number - 1 into v;
  if v is null then perform private.fail('Transfer cycle not found.'); end if;
  return v;
end $$;

create or replace function private.transfer_app_before_insert()
returns trigger language plpgsql as $$
begin
  perform private.assert_cycle_writable(new.cycle_id);
  -- Number first (row lock on the cycle serializes concurrent inserts),
  -- then the acceptance time, so both always agree in order.
  new.application_number   := private.next_application_number(new.cycle_id);
  new.created_at           := clock_timestamp();
  new.created_by           := auth.uid();
  new.status               := 'submitted';
  new.assigned_alliance_id := null;
  new.player_id_corrected  := false;
  new.transferred_at       := null;
  new.members_counted_at   := null;
  new.withdrawn_at         := null;
  new.version              := 1;
  new.updated_at           := new.created_at;
  new.updated_by           := auth.uid();
  return new;
end $$;
create trigger transfer_apps_a_insert before insert on public.transfer_applications
  for each row execute function private.transfer_app_before_insert();

-- SECURITY INVOKER: current_user distinguishes direct API writes from vetted functions.
create or replace function private.transfer_app_guard()
returns trigger language plpgsql as $$
declare
  v_direct boolean := current_user in ('authenticated', 'anon');
  v_allowed text[] := array['ingame_name', 'origin_state', 'furnace_level', 'power_millions',
                            'passes_owned', 'passes_required', 'applied_alliance_id', 'contact_person', 'version'];
  v_changed text[];
  v_s record;
  v_cycle public.transfer_cycle_status;
begin
  if new.id <> old.id or new.cycle_id <> old.cycle_id or new.application_number <> old.application_number
     or new.created_at <> old.created_at or new.created_by is distinct from old.created_by then
    perform private.fail('Application number, creation time and cycle are permanent.');
  end if;
  perform private.assert_cycle_writable(old.cycle_id);

  if v_direct then
    select array_agg(k) into v_changed
      from jsonb_object_keys(to_jsonb(new)) k
     where (to_jsonb(new) -> k) is distinct from (to_jsonb(old) -> k);
    if exists (select 1 from unnest(v_changed) k where k <> all (v_allowed)) then
      perform private.fail('Those fields can only be changed through an authorized administrative action.', '42501');
    end if;

    select s.leader_edits_enabled, s.admin_processing_enabled into v_s
      from public.transfer_settings s where s.cycle_id = old.cycle_id;
    v_cycle := private.cycle_status(old.cycle_id);

    if private.is_admin() then
      if not private.processing_allowed(old.cycle_id) then
        perform private.fail('Administrative processing is paused for this cycle.');
      end if;
    elsif private.is_group_leader(old.group_id) then
      if not v_s.leader_edits_enabled or v_cycle <> 'active' then
        perform private.fail('Group leader editing is currently closed.');
      end if;
    else
      -- Applicants have no accounts and never edit (Revision 5).
      perform private.fail('You cannot edit this application.', '42501');
    end if;
  end if;
  return new;
end $$;
create trigger transfer_apps_a_guard before update on public.transfer_applications
  for each row execute function private.transfer_app_guard();
create trigger transfer_apps_b_version before update on public.transfer_applications
  for each row execute function private.bump_version();

-- Archive lock for every other cycle-owned table (Owner must reopen the cycle first).
create or replace function private.transfer_block_archived()
returns trigger language plpgsql as $$
declare v_cycle uuid;
begin
  if tg_argv[0] = 'via_group' then
    v_cycle := private.group_cycle(coalesce(new.group_id, old.group_id));
  else
    v_cycle := coalesce(new.cycle_id, old.cycle_id);
  end if;
  perform private.assert_cycle_writable(v_cycle);
  return coalesce(new, old);
end $$;

create trigger transfer_settings_archive    before insert or update on public.transfer_settings
  for each row execute function private.transfer_block_archived();
create trigger transfer_groups_archive      before insert or update on public.transfer_groups
  for each row execute function private.transfer_block_archived();
create trigger transfer_links_archive       before insert or update on public.transfer_group_links
  for each row execute function private.transfer_block_archived('via_group');
create trigger transfer_leaders_archive     before insert or update on public.transfer_group_leaders
  for each row execute function private.transfer_block_archived('via_group');
create trigger transfer_alliances_archive   before insert or update on public.transfer_alliances
  for each row execute function private.transfer_block_archived();
create trigger transfer_res_archive         before insert or update on public.transfer_alliance_reservations
  for each row execute function private.transfer_block_archived();
create trigger transfer_invites_archive     before insert or update on public.transfer_invitation_allocations
  for each row execute function private.transfer_block_archived();
create trigger transfer_notes_archive       before insert or update on public.transfer_admin_notes
  for each row execute function private.transfer_block_archived();

create trigger transfer_cycles_version   before update on public.transfer_cycles
  for each row execute function private.bump_version();
create trigger transfer_settings_version before update on public.transfer_settings
  for each row execute function private.bump_version();
create trigger transfer_groups_version   before update on public.transfer_groups
  for each row execute function private.bump_version();
create trigger transfer_alliances_version before update on public.transfer_alliances
  for each row execute function private.bump_version();
create trigger transfer_res_version      before update on public.transfer_alliance_reservations
  for each row execute function private.bump_version();
create trigger transfer_invites_version  before update on public.transfer_invitation_allocations
  for each row execute function private.bump_version();

-- Notes: authorship is set by the database; body is the only editable field.
create or replace function private.transfer_note_guard()
returns trigger language plpgsql as $$
begin
  if tg_op = 'INSERT' then
    new.created_at := clock_timestamp(); new.created_by := auth.uid();
    new.updated_at := new.created_at;   new.updated_by := auth.uid();
    new.version := 1;
    return new;
  end if;
  if new.id <> old.id or new.cycle_id <> old.cycle_id or new.application_id <> old.application_id
     or new.created_at <> old.created_at or new.created_by is distinct from old.created_by then
    perform private.fail('Only the note text can be edited.');
  end if;
  return new;
end $$;
create trigger transfer_notes_a_guard before insert or update on public.transfer_admin_notes
  for each row execute function private.transfer_note_guard();
create trigger transfer_notes_b_version before update on public.transfer_admin_notes
  for each row execute function private.bump_version();

-- Audit for transfer tables: one entry per changed field, with action names.
create or replace function private.transfer_audit()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_entity text := tg_argv[0];
  v_new    jsonb := to_jsonb(new);
  v_old    jsonb;
  v_key    text;
  v_action text;
  v_app    uuid;
  v_cycle  uuid;
begin
  v_cycle := coalesce((v_new ->> 'cycle_id')::uuid, private.group_cycle((v_new ->> 'group_id')::uuid));
  v_app := case when v_entity = 'application' then (v_new ->> 'id')::uuid else (v_new ->> 'application_id')::uuid end;
  if tg_op = 'INSERT' then
    perform private.audit('transfer', v_entity, coalesce(v_new ->> 'id', v_new ->> 'group_id'),
      case v_entity when 'note' then 'note_create' else 'create' end,
      null, null, case when v_entity = 'group_link' then null else v_new end,
      null, 'admin', v_cycle, v_app);
    return new;
  end if;
  v_old := to_jsonb(old);
  for v_key in select jsonb_object_keys(v_new) loop
    continue when v_key in ('version', 'updated_at', 'updated_by', 'next_application_number');
    continue when (v_new -> v_key) is not distinct from (v_old -> v_key);
    v_action := case
      when v_entity = 'note' then 'note_update'
      when v_entity = 'group_link' and v_key = 'token' then 'link_rotate'
      when v_key = 'status' and v_entity = 'application' then
        case v_new ->> 'status' when 'withdrawn' then 'withdraw' when 'transferred' then 'transfer_complete'
          else case when v_old ->> 'status' in ('withdrawn', 'denied') then 'reopen' else 'status_change' end end
      when v_key = 'assigned_alliance_id' then 'alliance_assign'
      when v_key = 'group_id' then 'group_change'
      when v_key = 'player_id' then 'player_id_correct'
      when v_key = 'current_members' then 'member_count_change'
      when v_entity = 'invitation' then 'invitation_change'
      when v_entity = 'reservation' then 'reservation_change'
      when v_entity in ('settings', 'cycle') then v_entity || '_change'
      when v_entity = 'leader' then 'leader_change'
      else 'update' end;
    perform private.audit('transfer', v_entity, coalesce(v_new ->> 'id', v_new ->> 'group_id'), v_action, v_key,
      case when v_key = 'token' then null else v_old -> v_key end,
      case when v_key = 'token' then null else v_new -> v_key end,
      null, 'admin', v_cycle, v_app);
  end loop;
  return new;
end $$;

create trigger transfer_apps_z_audit     after insert or update on public.transfer_applications
  for each row execute function private.transfer_audit('application');
create trigger transfer_notes_z_audit    after insert or update on public.transfer_admin_notes
  for each row execute function private.transfer_audit('note');
create trigger transfer_groups_z_audit   after insert or update on public.transfer_groups
  for each row execute function private.transfer_audit('group');
create trigger transfer_leaders_z_audit  after insert or update on public.transfer_group_leaders
  for each row execute function private.transfer_audit('leader');
create trigger transfer_links_z_audit    after insert or update on public.transfer_group_links
  for each row execute function private.transfer_audit('group_link');
create trigger transfer_alliances_z_audit after insert or update on public.transfer_alliances
  for each row execute function private.transfer_audit('alliance');
create trigger transfer_res_z_audit      after insert or update on public.transfer_alliance_reservations
  for each row execute function private.transfer_audit('reservation');
create trigger transfer_invites_z_audit  after insert or update on public.transfer_invitation_allocations
  for each row execute function private.transfer_audit('invitation');
create trigger transfer_settings_z_audit after insert or update on public.transfer_settings
  for each row execute function private.transfer_audit('settings');
create trigger transfer_cycles_z_audit   after insert or update on public.transfer_cycles
  for each row execute function private.transfer_audit('cycle');

-- Live updates: private broadcast of {table, id, version} only. Clients re-fetch
-- through RLS. Failures never block the write.
create or replace function private.transfer_broadcast()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_new jsonb := to_jsonb(new);
  v_msg jsonb := jsonb_build_object('table', tg_table_name, 'id', coalesce(v_new ->> 'id', v_new ->> 'cycle_id'),
                                    'version', v_new -> 'version');
  v_cycle text := v_new ->> 'cycle_id';
begin
  begin
    if tg_table_name = 'transfer_admin_notes' then
      perform realtime.send(v_msg, 'changed', 'transfer:notes:' || v_cycle, true);
    else
      perform realtime.send(v_msg, 'changed', 'transfer:cycle:' || v_cycle, true);
      if tg_table_name = 'transfer_applications' then
        if new.group_id is not null then
          perform realtime.send(v_msg, 'changed', 'transfer:group:' || new.group_id, true);
        end if;
        if tg_op = 'UPDATE' and old.group_id is not null and old.group_id is distinct from new.group_id then
          perform realtime.send(v_msg, 'changed', 'transfer:group:' || old.group_id, true);
        end if;
      end if;
    end if;
  exception when others then
    null;
  end;
  return null;
end $$;

create trigger transfer_apps_zz_rt      after insert or update on public.transfer_applications
  for each row execute function private.transfer_broadcast();
create trigger transfer_notes_zz_rt     after insert or update on public.transfer_admin_notes
  for each row execute function private.transfer_broadcast();
create trigger transfer_alliances_zz_rt after insert or update on public.transfer_alliances
  for each row execute function private.transfer_broadcast();
create trigger transfer_res_zz_rt       after insert or update on public.transfer_alliance_reservations
  for each row execute function private.transfer_broadcast();
create trigger transfer_invites_zz_rt   after insert or update on public.transfer_invitation_allocations
  for each row execute function private.transfer_broadcast();

create or replace function private.can_receive_topic(p_topic text)
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare v_kind text; v_id uuid;
begin
  if p_topic is null or p_topic !~ '^transfer:(cycle|group|notes):[0-9a-f-]{36}$' then return false; end if;
  v_kind := split_part(p_topic, ':', 2);
  v_id := split_part(p_topic, ':', 3)::uuid;
  return case v_kind
    when 'cycle' then private.is_admin()
    when 'group' then private.is_group_leader(v_id) or private.is_admin()
    when 'notes' then private.is_admin()   -- notes never reach leaders, members or visitors
    else false end;
end $$;

-- -----------------------------------------------------------------------------
-- Public (anonymous) information
-- -----------------------------------------------------------------------------
create or replace function public.transfer_public_info()
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce((
    select jsonb_build_object(
      'cycle_id', c.id, 'cycle_name', c.name, 'destination_state', c.destination_state,
      'power_cap_millions', s.power_cap_millions, 'opens_at', s.opens_at, 'closes_at', s.closes_at,
      'application_deadline', s.application_deadline,
      'applications_open', s.accepting_applications
          and (s.opens_at is null or now() >= s.opens_at)
          and (s.closes_at is null or now() < s.closes_at)
          and (s.application_deadline is null or now() < s.application_deadline),
      'group_registrations_open', s.accepting_group_registrations,
      'max_furnace_code', s.max_furnace_code,
      'furnace_levels', (select jsonb_agg(jsonb_build_object('code', f.code, 'label', f.label) order by f.sort_order)
                           from public.transfer_furnace_levels f
                          where s.max_furnace_code is null
                             or f.sort_order <= (select m.sort_order from public.transfer_furnace_levels m where m.code = s.max_furnace_code)),
      'receiving_alliances', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'name', a.name, 'tag', a.tag,
                                          'accepting', a.accepting) order by a.tag)
                                         from public.transfer_alliances a where a.cycle_id = c.id), '[]'::jsonb))
    from public.transfer_cycles c join public.transfer_settings s on s.cycle_id = c.id
    where c.status = 'active'), jsonb_build_object('cycle_id', null))
$$;

-- -----------------------------------------------------------------------------
-- Applicants
-- -----------------------------------------------------------------------------
-- Shows a visitor which group a link belongs to (name only). Never the roster.
create or replace function public.transfer_resolve_group_link(p_token text)
returns table (group_id uuid, group_name text, cycle_name text)
language sql stable security definer set search_path = '' as $$
  select g.id, g.name, c.name
  from public.transfer_group_links l
  join public.transfer_groups g on g.id = l.group_id and g.approval_status = 'approved'
  join public.transfer_cycles c on c.id = g.cycle_id and c.status = 'active'
  where p_token ~ '^[0-9a-f]{64}$' and l.token = p_token
$$;

create or replace function private.validate_player_fields(p jsonb, p_cycle uuid)
returns text[] language plpgsql stable security definer set search_path = '' as $$
declare
  e text[] := '{}';
  v_max int;
begin
  if coalesce(char_length(btrim(p ->> 'ingame_name')), 0) not between 1 and 40 then e := e || 'In-Game Name is required (1-40 characters)'::text; end if;
  if coalesce(p ->> 'player_id', '') !~ '^[0-9]{1,20}$' then e := e || 'Player ID must be digits only'::text; end if;
  if (p ->> 'origin_state') is not null and (p ->> 'origin_state') !~ '^[0-9]{1,5}$' then e := e || 'State must be a number'::text; end if;
  if (p ->> 'power_millions') is not null and (p ->> 'power_millions') !~ '^[0-9]{1,6}(\.[0-9]{1,2})?$' then e := e || 'Power must be a number in millions (e.g. 123.4)'::text; end if;
  if (p ->> 'passes_owned') is not null and (p ->> 'passes_owned') !~ '^[0-9]{1,6}$' then e := e || 'Transfer passes owned must be a whole number'::text; end if;
  if (p ->> 'passes_required') is not null and (p ->> 'passes_required') !~ '^[0-9]{1,6}$' then e := e || 'Transfer passes required must be a whole number'::text; end if;
  if p ? 'power_cap_choice' or p ? 'passes' or p ? 'meets_power_cap' or p ? 'enough_passes' then
    e := e || 'Power cap and pass eligibility are calculated automatically and cannot be entered'::text;
  end if;
  if (p ->> 'furnace_level') is not null then
    select f.sort_order into v_max from public.transfer_settings s join public.transfer_furnace_levels f on f.code = s.max_furnace_code where s.cycle_id = p_cycle;
    if not exists (select 1 from public.transfer_furnace_levels f where f.code = p ->> 'furnace_level' and (v_max is null or f.sort_order <= v_max)) then
      e := e || 'Unknown or not allowed furnace level'::text;
    end if;
  end if;
  if (p ->> 'applied_alliance_id') is not null and not exists (
       select 1 from public.transfer_alliances a where a.id::text = p ->> 'applied_alliance_id' and a.cycle_id = p_cycle) then
    e := e || 'Unknown receiving alliance'::text;
  end if;
  if char_length(p ->> 'contact_person') > 60 then e := e || 'Contact Person is too long'::text; end if;
  return e;
end $$;

-- Public submission (Revision 5): no account, no password, no email.
-- Callable ONLY by the submit-transfer-application Edge Function (service role),
-- which has already verified the CAPTCHA and honeypot and hashed the client
-- address. The database validates everything again and enforces rate limits.
create or replace function public.transfer_svc_submit_application(p_fields jsonb, p_group_token text, p_ip_hash text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_info   jsonb := public.transfer_public_info();
  v_cycle  uuid;
  v_s      public.transfer_settings%rowtype;
  v_group  uuid;
  v_errors text[];
  v_app    public.transfer_applications%rowtype;
  v_n      int;
  v_allowed text[] := array['ingame_name', 'player_id', 'origin_state', 'furnace_level', 'power_millions',
                            'passes_owned', 'passes_required', 'applied_alliance_id', 'contact_person'];
begin
  v_cycle := (v_info ->> 'cycle_id')::uuid;
  if v_cycle is null or not (v_info ->> 'applications_open')::boolean then
    perform private.fail('Transfer applications are not open.');
  end if;
  if p_ip_hash is null or char_length(p_ip_hash) not between 16 and 128 then
    perform private.fail('Invalid request.');
  end if;
  if jsonb_typeof(p_fields) <> 'object'
     or exists (select 1 from jsonb_object_keys(p_fields) k where k <> all (v_allowed)) then
    perform private.fail('Unexpected fields in the application.');
  end if;

  -- Rate limits (row lock on settings serializes the count-then-insert).
  select * into v_s from public.transfer_settings where cycle_id = v_cycle for update;
  select count(*) into v_n from public.transfer_submission_log
   where ip_hash = p_ip_hash and created_at > now() - interval '1 hour';
  if v_n >= v_s.public_limit_per_ip_hour then
    perform private.fail('Too many applications from this connection. Please try again later.', 'PT429');
  end if;
  select count(*) into v_n from public.transfer_submission_log where created_at > now() - interval '10 minutes';
  if v_n >= v_s.public_limit_per_10min then
    perform private.fail('The application form is busy. Please try again in a few minutes.', 'PT429');
  end if;
  insert into public.transfer_submission_log (cycle_id, ip_hash) values (v_cycle, p_ip_hash);

  if p_group_token is not null then
    select r.group_id into v_group from public.transfer_resolve_group_link(p_group_token) r;
    if v_group is null then perform private.fail('This group application link is not valid or has been replaced.'); end if;
  end if;

  v_errors := private.validate_player_fields(p_fields, v_cycle);
  if p_fields ->> 'ingame_name' is null or p_fields ->> 'player_id' is null or p_fields ->> 'power_millions' is null
     or p_fields ->> 'passes_owned' is null or p_fields ->> 'passes_required' is null then
    v_errors := v_errors || 'In-Game Name, Player ID, Power, passes owned and passes required are required'::text;
  end if;
  if cardinality(v_errors) > 0 then perform private.fail(array_to_string(v_errors, '; ')); end if;
  if exists (select 1 from public.transfer_applications a where a.cycle_id = v_cycle and a.player_id = p_fields ->> 'player_id') then
    perform private.fail('An application for this Player ID already exists in this transfer cycle. To change it, contact a State 3915 administrator or your group leader.');
  end if;

  insert into public.transfer_applications (cycle_id, application_number, created_at, ingame_name, player_id, origin_state,
    furnace_level, power_millions, passes_owned, passes_required, applied_alliance_id, contact_person, group_id, submission_source)
  values (v_cycle, 0, now(), btrim(p_fields ->> 'ingame_name'), p_fields ->> 'player_id', (p_fields ->> 'origin_state')::int,
    p_fields ->> 'furnace_level', (p_fields ->> 'power_millions')::numeric, (p_fields ->> 'passes_owned')::int,
    (p_fields ->> 'passes_required')::int, (p_fields ->> 'applied_alliance_id')::uuid, p_fields ->> 'contact_person', v_group,
    case when v_group is null then 'public_form' else 'group_link' end::public.transfer_submission_source)
  returning * into v_app;

  -- The confirmation shown to the applicant. Nothing here allows later editing.
  return jsonb_build_object(
    'reference', (select c.code from public.transfer_cycles c where c.id = v_cycle) || '-' || lpad(v_app.application_number::text, 4, '0'),
    'application_number', v_app.application_number,
    'submitted_at_utc', to_char(v_app.created_at at time zone 'UTC', 'YYYY-MM-DD HH24:MI:SS') || ' UTC',
    'group', (select g.name from public.transfer_groups g where g.id = v_group),
    'status', 'Submitted');
end $$;

-- -----------------------------------------------------------------------------
-- Groups and leaders
-- -----------------------------------------------------------------------------
create or replace function public.transfer_register_group(p_name text, p_original_state int,
  p_original_alliance_tag text default null, p_contact_info text default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_cycle uuid; v_open boolean; v_id uuid;
begin
  if not private.is_active_user() then perform private.fail('Your account is not active.', '42501'); end if;
  select c.id, s.accepting_group_registrations into v_cycle, v_open
    from public.transfer_cycles c join public.transfer_settings s on s.cycle_id = c.id where c.status = 'active';
  if v_cycle is null or not v_open then perform private.fail('Group registrations are not open.'); end if;
  if exists (select 1 from public.transfer_group_leaders l join public.transfer_groups g on g.id = l.group_id
              where l.user_id = auth.uid() and g.cycle_id = v_cycle and g.approval_status in ('pending', 'approved')
                and l.leader_type = 'primary') then
    perform private.fail('You already lead a group in this cycle.');
  end if;
  insert into public.transfer_groups (cycle_id, name, original_state, original_alliance_tag, contact_info, registered_by)
  values (v_cycle, btrim(p_name), p_original_state, nullif(btrim(p_original_alliance_tag), ''), nullif(btrim(p_contact_info), ''), auth.uid())
  returning id into v_id;
  insert into public.transfer_group_leaders (group_id, user_id, leader_type, status, requested_by)
  values (v_id, auth.uid(), 'primary', 'pending', auth.uid());
  insert into public.transfer_group_links (group_id, rotated_by) values (v_id, auth.uid());
  return v_id;
end $$;

create or replace function public.transfer_decide_group(p_group_id uuid, p_expected_version int,
  p_status public.transfer_group_status, p_reason text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare v_cycle uuid := private.group_cycle(p_group_id);
begin
  perform private.require_admin_action(v_cycle);
  if p_status = 'pending' then perform private.fail('Choose approved, rejected or closed.'); end if;
  if p_status <> 'approved' then perform private.require_reason(p_reason); end if;
  perform private.set_context(p_reason);
  update public.transfer_groups set approval_status = p_status, decided_at = now(), decided_by = auth.uid(),
         version = p_expected_version where id = p_group_id;
  -- Approving a group activates its pending primary leader.
  if p_status = 'approved' then
    update public.transfer_group_leaders set status = 'active', decided_at = now(), decided_by = auth.uid()
     where group_id = p_group_id and leader_type = 'primary' and status = 'pending';
  end if;
end $$;

create or replace function public.transfer_request_leader(p_group_id uuid, p_gamer_id text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_uid uuid;
begin
  if not private.is_group_leader(p_group_id) then perform private.fail('Only an active leader of this group can request a leader.', '42501'); end if;
  select user_id into v_uid from public.core_profiles where gamer_id = btrim(p_gamer_id) and account_status = 'active';
  if v_uid is null then perform private.fail('No active account with that Gamer ID.'); end if;
  insert into public.transfer_group_leaders (group_id, user_id, leader_type, status, requested_by)
  values (p_group_id, v_uid, 'additional', 'pending', auth.uid())
  on conflict (group_id, user_id) do nothing;
end $$;

create or replace function public.transfer_decide_leader(p_group_id uuid, p_user_id uuid, p_action text, p_reason text default null)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_admin_action(private.group_cycle(p_group_id));
  if p_action not in ('approve', 'reject', 'revoke') then perform private.fail('Action must be approve, reject or revoke.'); end if;
  if p_action <> 'approve' then perform private.require_reason(p_reason); end if;
  perform private.set_context(p_reason);
  update public.transfer_group_leaders set
    status     = case p_action when 'approve' then 'active' else 'revoked' end::public.transfer_leader_status,
    decided_at = case when p_action <> 'revoke' then now() else decided_at end,
    decided_by = case when p_action <> 'revoke' then auth.uid() else decided_by end,
    revoked_at = case when p_action = 'revoke' then now() else revoked_at end,
    revoked_by = case when p_action = 'revoke' then auth.uid() else revoked_by end
  where group_id = p_group_id and user_id = p_user_id
    and status = case p_action when 'revoke' then 'active' else 'pending' end::public.transfer_leader_status;
  if not found then perform private.fail('Leader request not found in a state that allows this action.'); end if;
end $$;

create or replace function public.transfer_rotate_group_link(p_group_id uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare v_token text;
begin
  if not (private.is_group_leader(p_group_id) or private.is_admin()) then
    perform private.fail('Only this group''s leaders or an administrator can rotate the link.', '42501');
  end if;
  update public.transfer_group_links set token = encode(extensions.gen_random_bytes(32), 'hex'),
         rotated_at = now(), rotated_by = auth.uid()
   where group_id = p_group_id returning token into v_token;
  return v_token;
end $$;

-- -----------------------------------------------------------------------------
-- Bulk upload / add members (leaders: own group; administrators: any)
-- p_rows: [{ingame_name, player_id, origin_state, furnace_level, power_millions,
--           passes_owned, passes_required, applied_alliance_id, contact_person, update_existing}]
-- -----------------------------------------------------------------------------
create or replace function public.transfer_bulk_upload(p_group_id uuid, p_rows jsonb, p_cycle_id uuid default null,
  p_dry_run boolean default true)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_cycle uuid;
  v_is_admin boolean;
  v_report jsonb;
  v_rows jsonb := '[]'::jsonb;
  r record;
  v_errs text[];
  v_existing public.transfer_applications%rowtype;
  v_new int := 0; v_upd int := 0; v_skip int := 0; v_bad int := 0; v_dup int := 0; v_missing int := 0;
  v_first int; v_last int;
  v_id uuid;
begin
  v_cycle := coalesce(private.group_cycle(p_group_id), p_cycle_id,
                      (select id from public.transfer_cycles where status = 'active'));
  if v_cycle is null then perform private.fail('No active transfer cycle.'); end if;
  if p_group_id is not null and private.group_cycle(p_group_id) is distinct from v_cycle then
    perform private.fail('That group belongs to a different cycle.');
  end if;
  v_is_admin := private.is_admin();
  if v_is_admin then
    perform private.require_admin_action(v_cycle);
  elsif private.is_group_leader(p_group_id) then
    if not (select s.leader_edits_enabled from public.transfer_settings s where s.cycle_id = v_cycle)
       or private.cycle_status(v_cycle) <> 'active' then
      perform private.fail('Group leader uploads are currently closed.');
    end if;
  else
    perform private.fail('You cannot add members to this group.', '42501');
  end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then perform private.fail('No rows to upload.'); end if;
  if jsonb_array_length(p_rows) > 500 then perform private.fail('Upload at most 500 rows at a time.'); end if;

  begin
    perform private.set_context('Bulk upload', gen_random_uuid());
    perform private.lock_settings(v_cycle);   -- serializes uploads; keeps each batch's numbers consecutive

    for r in select e.value as j, e.ordinality as n from jsonb_array_elements(p_rows) with ordinality e order by e.ordinality loop
      v_errs := private.validate_player_fields(r.j, v_cycle);
      if exists (select 1 from jsonb_array_elements(p_rows) with ordinality o
                  where o.ordinality < r.n and o.value ->> 'player_id' = r.j ->> 'player_id') then
        v_errs := v_errs || 'Duplicate Player ID in this file'::text; v_dup := v_dup + 1;
      end if;
      if r.j ->> 'ingame_name' is null or r.j ->> 'player_id' is null then v_missing := v_missing + 1; end if;
      if cardinality(v_errs) > 0 then
        v_bad := v_bad + 1;
        v_rows := v_rows || jsonb_build_object('row', r.n, 'player_id', r.j ->> 'player_id', 'result', 'invalid', 'errors', to_jsonb(v_errs));
        continue;
      end if;

      select * into v_existing from public.transfer_applications a where a.cycle_id = v_cycle and a.player_id = r.j ->> 'player_id' for update;
      if found then
        if coalesce((r.j ->> 'update_existing')::boolean, false)
           and (v_is_admin or v_existing.group_id = p_group_id)
           and v_existing.status not in ('transferred', 'denied', 'withdrawn') then
          update public.transfer_applications set
            ingame_name = btrim(r.j ->> 'ingame_name'), origin_state = (r.j ->> 'origin_state')::int,
            furnace_level = r.j ->> 'furnace_level', power_millions = (r.j ->> 'power_millions')::numeric,
            passes_owned = (r.j ->> 'passes_owned')::int, passes_required = (r.j ->> 'passes_required')::int,
            applied_alliance_id = (r.j ->> 'applied_alliance_id')::uuid, contact_person = r.j ->> 'contact_person',
            version = version
          where id = v_existing.id;
          v_upd := v_upd + 1;
          v_rows := v_rows || jsonb_build_object('row', r.n, 'player_id', r.j ->> 'player_id', 'result', 'updated_existing',
                                                 'application_number', v_existing.application_number);
        else
          v_skip := v_skip + 1;
          v_rows := v_rows || jsonb_build_object('row', r.n, 'player_id', r.j ->> 'player_id', 'result', 'existing_skipped',
             'application_number', v_existing.application_number,
             'existing_group', (select g.name from public.transfer_groups g where g.id = v_existing.group_id),
             'note', case when v_existing.group_id is distinct from p_group_id and not v_is_admin
                          then 'Belongs to another group or is individual; not changed' else 'Already exists; not changed' end);
        end if;
        continue;
      end if;

      insert into public.transfer_applications (cycle_id, application_number, created_at, ingame_name, player_id, origin_state,
        furnace_level, power_millions, passes_owned, passes_required, applied_alliance_id, contact_person, group_id, submission_source)
      values (v_cycle, 0, now(), btrim(r.j ->> 'ingame_name'), r.j ->> 'player_id', (r.j ->> 'origin_state')::int,
        r.j ->> 'furnace_level', (r.j ->> 'power_millions')::numeric, (r.j ->> 'passes_owned')::int,
        (r.j ->> 'passes_required')::int, (r.j ->> 'applied_alliance_id')::uuid, r.j ->> 'contact_person', p_group_id,
        case when v_is_admin then case when jsonb_array_length(p_rows) = 1 then 'admin_add' else 'admin_upload' end
             else case when jsonb_array_length(p_rows) = 1 then 'leader_add' else 'leader_upload' end
        end::public.transfer_submission_source)
      returning id into v_id;
      v_new := v_new + 1;
      select application_number into v_last from public.transfer_applications where id = v_id;
      v_first := coalesce(v_first, v_last);
      v_rows := v_rows || jsonb_build_object('row', r.n, 'player_id', r.j ->> 'player_id', 'result', 'new', 'application_number', v_last);
    end loop;

    v_report := jsonb_build_object('ok', v_bad = 0, 'total_rows', jsonb_array_length(p_rows), 'valid_rows', jsonb_array_length(p_rows) - v_bad,
      'invalid_rows', v_bad, 'duplicate_player_ids', v_dup, 'missing_required', v_missing, 'new', v_new,
      'existing_skipped', v_skip, 'existing_updated', v_upd,
      'group', (select g.name from public.transfer_groups g where g.id = p_group_id),
      'numbers', case when v_new > 0 then jsonb_build_object('first', v_first, 'last', v_last) end,
      'rows', v_rows);

    if p_dry_run or v_bad > 0 then
      perform private.dry_run_marker();
    end if;
  exception when sqlstate 'PXDRY' then
    if v_bad > 0 and not p_dry_run then
      perform private.fail('Upload refused: ' || v_bad || ' invalid row(s). Nothing was saved. Run the preview to see them.');
    end if;
    return v_report || jsonb_build_object('dry_run', true);
  end;
  return v_report || jsonb_build_object('dry_run', false);
end $$;

-- -----------------------------------------------------------------------------
-- Administrative batch actions (preview with p_dry_run = true, then confirm)
-- -----------------------------------------------------------------------------
create or replace function public.transfer_assign_alliance(p_items jsonb, p_alliance_id uuid, p_dry_run boolean default true,
  p_reason text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_cycle uuid; v_report jsonb; v_affected uuid[]; v_before jsonb; v_changed int;
begin
  begin
    v_cycle := private.lock_applications(p_items);
    perform private.require_admin_action(v_cycle);
    if p_alliance_id is not null then
      if not exists (select 1 from public.transfer_alliances a where a.id = p_alliance_id and a.cycle_id = v_cycle) then
        perform private.fail('That alliance belongs to a different cycle.');
      end if;
      perform 1 from public.transfer_alliances where id = p_alliance_id for update;
    end if;
    if exists (select 1 from public.transfer_applications a join private.items(p_items) i on i.id = a.id
                where a.members_counted_at is not null) then
      perform private.fail('Completed transfers cannot be reassigned.');
    end if;
    perform private.new_batch(p_reason);
    select array_agg(distinct x) into v_affected from (
      select a.assigned_alliance_id x from public.transfer_applications a join private.items(p_items) i on i.id = a.id
      union select p_alliance_id) t where x is not null;
    v_before := private.capacity_snapshot(v_affected);

    update public.transfer_applications a set assigned_alliance_id = p_alliance_id, version = a.version
      from private.items(p_items) i
     where a.id = i.id and a.assigned_alliance_id is distinct from p_alliance_id;
    get diagnostics v_changed = row_count;

    perform private.check_alliances(v_affected);
    perform private.check_cycle_incoming(v_cycle);
    v_report := jsonb_build_object('ok', true, 'selected', jsonb_array_length(p_items), 'will_change', v_changed,
      'unchanged', jsonb_array_length(p_items) - v_changed,
      'capacity_before', v_before, 'capacity_after', private.capacity_snapshot(v_affected));
    if p_dry_run then perform private.dry_run_marker(); end if;
  exception
    when sqlstate 'PXDRY' then return v_report || '{"dry_run": true}';
    when others then
      if p_dry_run then return jsonb_build_object('ok', false, 'dry_run', true, 'error', sqlerrm); end if;
      raise;
  end;
  return v_report || '{"dry_run": false}';
end $$;

create or replace function private.reconcile_invitations(p_app_ids uuid[])
returns void language plpgsql security definer set search_path = '' as $$
begin
  -- Not yet issued: release automatically. Issued in-game: keep, flag for review.
  update public.transfer_invitation_allocations i set status = 'revoked', status_changed_at = now(),
         status_changed_by = auth.uid(), reason = 'Application withdrawn or denied', version = i.version
   where i.application_id = any(p_app_ids) and i.status in ('requested', 'approved', 'reserved');
  update public.transfer_invitation_allocations i set needs_review = true, version = i.version
   where i.application_id = any(p_app_ids) and i.status = 'sent' and not i.needs_review;
end $$;

create or replace function public.transfer_set_status(p_items jsonb, p_status public.transfer_app_status,
  p_dry_run boolean default true, p_reason text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_cycle uuid; v_report jsonb; v_affected uuid[]; v_changed int; v_ids uuid[];
begin
  begin
    if p_status = 'transferred' then perform private.fail('Use "Complete transfers" to mark players transferred.'); end if;
    v_cycle := private.lock_applications(p_items);
    perform private.require_admin_action(v_cycle);
    if p_status in ('denied', 'withdrawn') then perform private.require_reason(p_reason); end if;
    if exists (select 1 from public.transfer_applications a join private.items(p_items) i on i.id = a.id where a.status = 'transferred') then
      perform private.fail('Completed transfers cannot change status.');
    end if;
    perform private.new_batch(p_reason);
    select array_agg(a.id), array_agg(distinct a.assigned_alliance_id) filter (where a.assigned_alliance_id is not null)
      into v_ids, v_affected
      from public.transfer_applications a join private.items(p_items) i on i.id = a.id;

    update public.transfer_applications a set status = p_status,
           withdrawn_at = case when p_status = 'withdrawn' then now() when a.status = 'withdrawn' then null else a.withdrawn_at end,
           version = a.version
      from private.items(p_items) i where a.id = i.id and a.status <> p_status;
    get diagnostics v_changed = row_count;

    if p_status in ('denied', 'withdrawn') then perform private.reconcile_invitations(v_ids); end if;
    -- Reopening puts players back into pending capacity: re-check.
    perform private.check_alliances(v_affected);
    perform private.check_cycle_incoming(v_cycle);
    v_report := jsonb_build_object('ok', true, 'selected', jsonb_array_length(p_items), 'will_change', v_changed,
      'unchanged', jsonb_array_length(p_items) - v_changed, 'capacity_after', private.capacity_snapshot(v_affected),
      'invitations_needing_review', (select count(*) from public.transfer_invitation_allocations
                                       where application_id = any(v_ids) and needs_review));
    if p_dry_run then perform private.dry_run_marker(); end if;
  exception
    when sqlstate 'PXDRY' then return v_report || '{"dry_run": true}';
    when others then
      if p_dry_run then return jsonb_build_object('ok', false, 'dry_run', true, 'error', sqlerrm); end if;
      raise;
  end;
  return v_report || '{"dry_run": false}';
end $$;

create or replace function public.transfer_complete_transfers(p_items jsonb, p_dry_run boolean default true,
  p_reason text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_cycle uuid; v_report jsonb; r record; v_ids uuid[]; v_affected uuid[];
begin
  begin
    v_cycle := private.lock_applications(p_items);
    perform private.require_admin_action(v_cycle);
    if exists (select 1 from public.transfer_applications a join private.items(p_items) i on i.id = a.id
                where a.assigned_alliance_id is null or a.members_counted_at is not null
                   or a.status in ('denied', 'withdrawn', 'transferred')) then
      perform private.fail('Every selected player must have an alliance assigned and not already be completed, denied or withdrawn.');
    end if;
    perform private.new_batch(p_reason);
    select array_agg(a.id), array_agg(distinct a.assigned_alliance_id) into v_ids, v_affected
      from public.transfer_applications a join private.items(p_items) i on i.id = a.id;

    -- Pending -> member, exactly once, in one transaction.
    update public.transfer_applications a set status = 'transferred', transferred_at = now(),
           members_counted_at = now(), version = a.version
      from private.items(p_items) i where a.id = i.id;
    for r in select assigned_alliance_id al, count(*) n from public.transfer_applications
              where id = any(v_ids) group by 1 order by 1 loop
      update public.transfer_alliances set current_members = current_members + r.n, version = version where id = r.al;
    end loop;
    -- A completed player stops occupying a reserved space: shrink the reservation
    -- they were filling (their group's first, then the general one) so the space
    -- is counted once, as a member. Keeps members + held constant.
    for r in select a.id, a.assigned_alliance_id al, a.group_id from public.transfer_applications a
              where a.id = any(v_ids) order by a.application_number loop
      update public.transfer_alliance_reservations x set spaces = x.spaces - 1, version = x.version
       where x.id = coalesce(
         (select g.id from public.transfer_alliance_reservations g
           where g.alliance_id = r.al and g.group_id = r.group_id and g.spaces > 0),
         (select g.id from public.transfer_alliance_reservations g
           where g.alliance_id = r.al and g.group_id is null and g.spaces > 0));
    end loop;
    update public.transfer_invitation_allocations i set status = 'used', status_changed_at = now(),
           status_changed_by = auth.uid(), version = i.version
     where i.application_id = any(v_ids) and i.status in ('reserved', 'sent');

    perform private.check_alliances(v_affected);
    v_report := jsonb_build_object('ok', true, 'completed', cardinality(v_ids), 'capacity_after', private.capacity_snapshot(v_affected));
    if p_dry_run then perform private.dry_run_marker(); end if;
  exception
    when sqlstate 'PXDRY' then return v_report || '{"dry_run": true}';
    when others then
      if p_dry_run then return jsonb_build_object('ok', false, 'dry_run', true, 'error', sqlerrm); end if;
      raise;
  end;
  return v_report || '{"dry_run": false}';
end $$;

create or replace function public.transfer_move_group(p_items jsonb, p_group_id uuid, p_dry_run boolean default true,
  p_reason text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_cycle uuid; v_report jsonb; v_affected uuid[]; v_changed int;
begin
  begin
    v_cycle := private.lock_applications(p_items);
    perform private.require_admin_action(v_cycle);
    perform private.require_reason(p_reason);
    if p_group_id is not null and private.group_cycle(p_group_id) is distinct from v_cycle then
      perform private.fail('That group belongs to a different cycle.');
    end if;
    perform private.new_batch(p_reason);
    select array_agg(distinct a.assigned_alliance_id) filter (where a.assigned_alliance_id is not null) into v_affected
      from public.transfer_applications a join private.items(p_items) i on i.id = a.id;
    update public.transfer_applications a set group_id = p_group_id, version = a.version
      from private.items(p_items) i where a.id = i.id and a.group_id is distinct from p_group_id;
    get diagnostics v_changed = row_count;
    perform private.check_alliances(v_affected);   -- group reservations may now apply differently
    v_report := jsonb_build_object('ok', true, 'selected', jsonb_array_length(p_items), 'will_change', v_changed);
    if p_dry_run then perform private.dry_run_marker(); end if;
  exception
    when sqlstate 'PXDRY' then return v_report || '{"dry_run": true}';
    when others then
      if p_dry_run then return jsonb_build_object('ok', false, 'dry_run', true, 'error', sqlerrm); end if;
      raise;
  end;
  return v_report || '{"dry_run": false}';
end $$;

create or replace function public.transfer_correct_player_id(p_application_id uuid, p_expected_version int,
  p_new_player_id text, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_app public.transfer_applications%rowtype;
begin
  select * into v_app from public.transfer_applications where id = p_application_id for update;
  if not found then perform private.fail('Application not found.'); end if;
  perform private.require_admin_action(v_app.cycle_id);
  perform private.require_reason(p_reason);
  if p_new_player_id !~ '^[0-9]{1,20}$' then perform private.fail('Player ID must be digits only.'); end if;
  if exists (select 1 from public.transfer_applications where cycle_id = v_app.cycle_id and player_id = p_new_player_id) then
    perform private.fail('That Player ID already has an application in this cycle.');
  end if;
  perform private.set_context(p_reason);
  update public.transfer_applications set player_id = p_new_player_id, player_id_corrected = true,
         version = p_expected_version
   where id = p_application_id;
end $$;

-- -----------------------------------------------------------------------------
-- Alliances, member counts, reservations
-- -----------------------------------------------------------------------------
create or replace function public.transfer_save_alliance(p_cycle_id uuid, p_alliance_id uuid, p_expected_version int,
  p_name text, p_tag text, p_current_members int, p_max_capacity int, p_contact_person text, p_accepting boolean,
  p_reason text default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid := p_alliance_id;
begin
  perform private.require_admin_action(p_cycle_id);
  perform private.lock_settings(p_cycle_id);
  perform private.set_context(p_reason);
  if v_id is null then
    insert into public.transfer_alliances (cycle_id, name, tag, current_members, max_capacity, contact_person, accepting)
    values (p_cycle_id, btrim(p_name), btrim(p_tag), coalesce(p_current_members, 0), coalesce(p_max_capacity, 100),
            p_contact_person, coalesce(p_accepting, true))
    returning id into v_id;
  else
    perform 1 from public.transfer_alliances where id = v_id and cycle_id = p_cycle_id for update;
    if not found then perform private.fail('Alliance not found in this cycle.'); end if;
    update public.transfer_alliances set name = btrim(p_name), tag = btrim(p_tag), current_members = p_current_members,
           max_capacity = p_max_capacity, contact_person = p_contact_person, accepting = p_accepting,
           version = p_expected_version
     where id = v_id;
  end if;
  perform private.check_alliance_capacity(v_id);
  return v_id;
end $$;

create or replace function public.transfer_set_reservation(p_alliance_id uuid, p_group_id uuid, p_spaces int,
  p_reason text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare v_cycle uuid;
begin
  select cycle_id into v_cycle from public.transfer_alliances where id = p_alliance_id;
  perform private.require_admin_action(v_cycle);
  perform private.lock_settings(v_cycle);
  perform 1 from public.transfer_alliances where id = p_alliance_id for update;
  perform private.set_context(p_reason);
  insert into public.transfer_alliance_reservations (cycle_id, alliance_id, group_id, spaces)
  values (v_cycle, p_alliance_id, p_group_id, p_spaces)
  on conflict (alliance_id, group_id) do update set spaces = excluded.spaces,
     version = public.transfer_alliance_reservations.version;
  perform private.check_alliance_capacity(p_alliance_id);
end $$;

create or replace function public.transfer_alliance_overview(p_cycle_id uuid)
returns table (alliance_id uuid, name text, tag text, accepting boolean, contact_person text, version int,
               current_members int, max_capacity int, pending_incoming int, group_reserved int,
               general_reserved int, held_for_incoming int, open_spaces int)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.is_admin() then
    perform private.fail('You do not have permission to view alliance capacity.', '42501');
  end if;
  return query select a.id, a.name, a.tag, a.accepting, a.contact_person, a.version,
                      c.current_members, c.max_capacity, c.pending_incoming, c.group_reserved,
                      c.general_reserved, c.held_for_incoming, c.open_spaces
    from public.transfer_alliances a, lateral private.alliance_capacity(a.id) c
   where a.cycle_id = p_cycle_id order by a.tag;
end $$;

-- -----------------------------------------------------------------------------
-- Invitations
-- p_items: for 'request' [{id: application_id}], otherwise [{id: allocation_id, version}]
-- -----------------------------------------------------------------------------
create or replace function public.transfer_invitation_action(p_items jsonb, p_action text,
  p_invite_type public.transfer_invite_type default null, p_dry_run boolean default true, p_reason text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_cycle uuid; v_n int; v_report jsonb; v_changed int := 0;
  v_from public.transfer_invite_status[]; v_to public.transfer_invite_status;
begin
  begin
    if p_action = 'request' then
      select count(distinct a.cycle_id), min(a.cycle_id::text)::uuid into v_n, v_cycle
        from public.transfer_applications a join private.items(p_items) i on i.id = a.id;
    else
      select count(distinct x.cycle_id), min(x.cycle_id::text)::uuid into v_n, v_cycle
        from public.transfer_invitation_allocations x join private.items(p_items) i on i.id = x.id;
    end if;
    if v_n <> 1 then perform private.fail('Selected rows must exist and belong to one cycle.'); end if;
    perform private.require_admin_action(v_cycle);
    perform private.lock_settings(v_cycle);
    perform private.new_batch(p_reason);

    if p_action = 'request' then
      if p_invite_type is null then perform private.fail('Choose regular or special.'); end if;
      if exists (select 1 from public.transfer_applications a join private.items(p_items) i on i.id = a.id
                  where a.status in ('denied', 'withdrawn', 'transferred')) then
        perform private.fail('Invitations cannot be requested for denied, withdrawn or completed applications.');
      end if;
      insert into public.transfer_invitation_allocations (cycle_id, application_id, invite_type, created_by, status_changed_by)
      select v_cycle, i.id, p_invite_type, auth.uid(), auth.uid() from private.items(p_items) i;
      get diagnostics v_changed = row_count;
    else
      case p_action
        when 'approve' then v_from := '{requested}'; v_to := 'approved';
        when 'reserve' then v_from := '{approved}';  v_to := 'reserved';
        when 'send'    then v_from := '{reserved}';  v_to := 'sent';
        when 'use'     then v_from := '{sent}';      v_to := 'used';
        when 'revoke'  then v_from := '{requested,approved,reserved}'; v_to := 'revoked';
        when 'expire'  then v_from := '{sent}';      v_to := 'expired';
        when 'release' then v_from := '{sent,expired}'; v_to := 'released';
        else perform private.fail('Unknown invitation action.');
      end case;
      if p_action in ('revoke', 'expire', 'release') then perform private.require_reason(p_reason); end if;
      perform 1 from public.transfer_invitation_allocations x join private.items(p_items) i on i.id = x.id order by x.id for update of x;
      if exists (select 1 from public.transfer_invitation_allocations x join private.items(p_items) i on i.id = x.id
                  where x.version <> i.version) then
        perform private.fail('conflict: an invitation changed since you loaded it; refresh and try again', 'PT409');
      end if;
      if exists (select 1 from public.transfer_invitation_allocations x join private.items(p_items) i on i.id = x.id
                  where x.status <> all (v_from)) then
        perform private.fail(format('Only invitations in status %s can be moved to %s.', array_to_string(v_from, '/'), v_to));
      end if;
      if p_action = 'reserve' and exists (
           select 1 from public.transfer_invitation_allocations x join private.items(p_items) i on i.id = x.id
             join public.transfer_applications a on a.id = x.application_id
            where a.status not in ('approved', 'invitation_sent')) then
        perform private.fail('Only approved applications can have an invitation reserved.');
      end if;
      update public.transfer_invitation_allocations x set status = v_to, status_changed_at = now(),
             status_changed_by = auth.uid(), reason = coalesce(p_reason, x.reason),
             needs_review = case when v_to in ('used', 'expired', 'released') then false else x.needs_review end,
             version = i.version
        from private.items(p_items) i where x.id = i.id;
      get diagnostics v_changed = row_count;
    end if;

    perform private.invite_slots_check(v_cycle);
    v_report := jsonb_build_object('ok', true, 'action', p_action, 'will_change', v_changed,
      'slots', (select jsonb_build_object(
          'regular_used', count(*) filter (where invite_type = 'regular' and status in ('reserved', 'sent', 'used', 'expired')),
          'special_used', count(*) filter (where invite_type = 'special' and status in ('reserved', 'sent', 'used', 'expired')),
          'regular_max', (select max_regular_invites from public.transfer_settings where cycle_id = v_cycle),
          'special_max', (select max_special_invites from public.transfer_settings where cycle_id = v_cycle))
        from public.transfer_invitation_allocations where cycle_id = v_cycle));
    if p_dry_run then perform private.dry_run_marker(); end if;
  exception
    when sqlstate 'PXDRY' then return v_report || '{"dry_run": true}';
    when others then
      if p_dry_run then return jsonb_build_object('ok', false, 'dry_run', true, 'error', sqlerrm); end if;
      raise;
  end;
  return v_report || '{"dry_run": false}';
end $$;

-- -----------------------------------------------------------------------------
-- Cycles and settings
-- -----------------------------------------------------------------------------
create or replace function public.transfer_create_cycle(p_name text, p_code text, p_destination_state int default 3915,
  p_copy_alliances_from uuid default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  if not private.is_admin() then perform private.fail('You do not have permission to do this.', '42501'); end if;
  insert into public.transfer_cycles (name, code, destination_state, created_by)
  values (btrim(p_name), upper(btrim(p_code)), p_destination_state, auth.uid())
  returning id into v_id;
  insert into public.transfer_settings (cycle_id) values (v_id);
  if p_copy_alliances_from is not null then
    -- Copies as new rows; the old cycle is not referenced or changed.
    insert into public.transfer_alliances (cycle_id, name, tag, current_members, max_capacity, contact_person, accepting)
    select v_id, a.name, a.tag, a.current_members, a.max_capacity, a.contact_person, a.accepting
      from public.transfer_alliances a where a.cycle_id = p_copy_alliances_from;
  end if;
  return v_id;
end $$;

create or replace function public.transfer_update_settings(p_cycle_id uuid, p_expected_version int, p jsonb,
  p_reason text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare s public.transfer_settings%rowtype;
begin
  if not private.is_admin() then perform private.fail('You do not have permission to do this.', '42501'); end if;
  perform private.assert_cycle_writable(p_cycle_id);
  s := private.lock_settings(p_cycle_id);
  perform private.set_context(p_reason);
  update public.transfer_settings set
    power_cap_millions            = case when p ? 'power_cap_millions' then (p ->> 'power_cap_millions')::numeric else s.power_cap_millions end,
    max_incoming                  = case when p ? 'max_incoming' then (p ->> 'max_incoming')::int else s.max_incoming end,
    max_regular_invites           = case when p ? 'max_regular_invites' then (p ->> 'max_regular_invites')::int else s.max_regular_invites end,
    max_special_invites           = case when p ? 'max_special_invites' then (p ->> 'max_special_invites')::int else s.max_special_invites end,
    opens_at                      = case when p ? 'opens_at' then (p ->> 'opens_at')::timestamptz else s.opens_at end,
    closes_at                     = case when p ? 'closes_at' then (p ->> 'closes_at')::timestamptz else s.closes_at end,
    application_deadline          = case when p ? 'application_deadline' then (p ->> 'application_deadline')::timestamptz else s.application_deadline end,
    max_furnace_code              = case when p ? 'max_furnace_code' then p ->> 'max_furnace_code' else s.max_furnace_code end,
    accepting_applications        = case when p ? 'accepting_applications' then (p ->> 'accepting_applications')::boolean else s.accepting_applications end,
    accepting_group_registrations = case when p ? 'accepting_group_registrations' then (p ->> 'accepting_group_registrations')::boolean else s.accepting_group_registrations end,
    leader_edits_enabled          = case when p ? 'leader_edits_enabled' then (p ->> 'leader_edits_enabled')::boolean else s.leader_edits_enabled end,
    admin_processing_enabled      = case when p ? 'admin_processing_enabled' then (p ->> 'admin_processing_enabled')::boolean else s.admin_processing_enabled end,
    version = p_expected_version
  where cycle_id = p_cycle_id;
  -- Lowered limits must still hold.
  perform private.invite_slots_check(p_cycle_id);
  perform private.check_cycle_incoming(p_cycle_id);
end $$;

create or replace function public.transfer_set_cycle_status(p_cycle_id uuid, p_expected_version int,
  p_status public.transfer_cycle_status, p_reason text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare v_old public.transfer_cycle_status;
begin
  if not private.is_admin() then perform private.fail('You do not have permission to do this.', '42501'); end if;
  select status into v_old from public.transfer_cycles where id = p_cycle_id for update;
  if v_old is null then perform private.fail('Transfer cycle not found.'); end if;
  if v_old = 'archived' then
    -- The only way to correct an archived cycle: the Owner reopens it to "closed", with a reason.
    if not private.is_owner() or p_status <> 'closed' then
      perform private.fail('Archived cycles are read-only. Only the Owner can reopen one, to Closed, with a reason.', '42501');
    end if;
    perform private.require_reason(p_reason);
  end if;
  if p_status = 'archived' and v_old <> 'closed' then perform private.fail('Close the cycle before archiving it.'); end if;
  if p_status = 'draft' then perform private.fail('A cycle cannot go back to draft.'); end if;
  perform private.set_context(p_reason);
  update public.transfer_cycles set status = p_status,
         closed_at = case when p_status = 'closed' and v_old = 'active' then now() else closed_at end,
         archived_at = case when p_status = 'archived' then now() else archived_at end,
         version = p_expected_version
   where id = p_cycle_id;
end $$;

-- -----------------------------------------------------------------------------
-- Eligibility (calculated, never stored or editable), readiness, dashboards
-- meets_power_cap: 'yes' if power <= cycle cap, 'no' if above, 'pending' if
--                  power or cap is missing. Recalculated on every read, so a
--                  new cap applies to every player immediately.
-- enough_passes:   'yes' if owned >= required, 'no' if fewer, 'pending' if
--                  either is missing.
-- Neither ever changes the admin-controlled status.
-- -----------------------------------------------------------------------------
-- The cap is read through this function so that group leaders (who cannot read
-- the settings table) still get correct Yes/No results. Returns the cap only.
create or replace function private.cycle_power_cap(p_cycle uuid)
returns numeric language sql stable security definer set search_path = '' as $$
  select s.power_cap_millions from public.transfer_settings s where s.cycle_id = p_cycle
$$;

create or replace view public.transfer_application_readiness
with (security_invoker = true) as
with base as (
  select a.*,
    s.power_cap_millions,
    case when a.power_millions is null or s.power_cap_millions is null then 'pending'
         when a.power_millions <= s.power_cap_millions then 'yes' else 'no' end as meets_power_cap,
    case when a.passes_owned is null or a.passes_required is null then 'pending'
         when a.passes_owned >= a.passes_required then 'yes' else 'no' end as enough_passes,
    private.app_invitation_stage(a.id) as invitation_stage,
    array_remove(array[
      case when nullif(btrim(a.ingame_name), '') is null then 'In-Game Name' end,
      case when a.origin_state is null then 'State' end,
      case when a.furnace_level is null then 'Furnace Level' end,
      case when a.power_millions is null then 'Power' end,
      case when a.passes_owned is null then 'Passes owned' end,
      case when a.passes_required is null then 'Passes required' end], null) as missing_fields
  from public.transfer_applications a
  cross join lateral (select private.cycle_power_cap(a.cycle_id) as power_cap_millions) s
)
select b.*,
  (select c.code from public.transfer_cycles c where c.id = b.cycle_id) || '-' || lpad(b.application_number::text, 4, '0') as reference,
  case
    when b.status = 'transferred' then 'done'
    when cardinality(b.missing_fields) > 0 then 'blocked'
    when b.enough_passes = 'no' then 'blocked'
    when b.meets_power_cap = 'no' and b.status not in ('special_invite_required', 'power_reduction_required')
         and b.invitation_stage not in ('reserved', 'sent', 'used') then 'blocked'
    when (case when b.meets_power_cap = 'yes' or b.invitation_stage in ('reserved', 'sent', 'used') then 0 else 1 end
        + case when b.enough_passes = 'yes' then 0 else 1 end
        + case when b.assigned_alliance_id is not null then 0 else 1 end
        + case when b.invitation_stage in ('reserved', 'sent', 'used') then 0 else 1 end) = 0 then 'ready'
    when (case when b.meets_power_cap = 'yes' or b.invitation_stage in ('reserved', 'sent', 'used') then 0 else 1 end
        + case when b.enough_passes = 'yes' then 0 else 1 end
        + case when b.assigned_alliance_id is not null then 0 else 1 end
        + case when b.invitation_stage in ('reserved', 'sent', 'used') then 0 else 1 end) = 1 then 'nearly_ready'
    else 'in_progress' end as readiness
from base b;

create or replace function private.readiness_counts(p_cycle uuid, p_group uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'total', count(*),
    'individual', count(*) filter (where r.group_id is null),
    'meets_power_cap_yes', count(*) filter (where r.meets_power_cap = 'yes'),
    'meets_power_cap_no', count(*) filter (where r.meets_power_cap = 'no'),
    'meets_power_cap_pending', count(*) filter (where r.meets_power_cap = 'pending'),
    'enough_passes_yes', count(*) filter (where r.enough_passes = 'yes'),
    'enough_passes_no', count(*) filter (where r.enough_passes = 'no'),
    'enough_passes_pending', count(*) filter (where r.enough_passes = 'pending'),
    'power_reduction_required', count(*) filter (where r.status = 'power_reduction_required'),
    'special_invite_required', count(*) filter (where r.status = 'special_invite_required'),
    'approved', count(*) filter (where r.status = 'approved'),
    'pending_review', count(*) filter (where r.status in ('submitted', 'under_review', 'action_required',
                                         'power_reduction_required', 'passes_required', 'special_invite_required')),
    'waitlisted', count(*) filter (where r.status = 'waitlisted'),
    'invitation_sent', count(*) filter (where r.status = 'invitation_sent'),
    'completed', count(*) filter (where r.status = 'transferred'),
    'assigned', count(*) filter (where r.assigned_alliance_id is not null),
    'unassigned', count(*) filter (where r.assigned_alliance_id is null and r.status not in ('denied', 'withdrawn')),
    'incomplete', count(*) filter (where cardinality(r.missing_fields) > 0),
    'ready', count(*) filter (where r.readiness = 'ready'))
  from public.transfer_application_readiness r
  where r.cycle_id = p_cycle and (p_group is null or r.group_id = p_group)
$$;

create or replace function public.transfer_admin_summary(p_cycle_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s public.transfer_settings%rowtype;
begin
  if not private.is_admin() then perform private.fail('Only administrators can do this.', '42501'); end if;
  select * into s from public.transfer_settings where cycle_id = p_cycle_id;
  return private.readiness_counts(p_cycle_id, null) || jsonb_build_object(
    'groups', (select count(*) from public.transfer_groups g where g.cycle_id = p_cycle_id and g.approval_status = 'approved'),
    'remaining_capacity', (select sum(c.open_spaces) from public.transfer_alliances al, lateral private.alliance_capacity(al.id) c where al.cycle_id = p_cycle_id),
    'remaining_incoming', s.max_incoming - (select count(*) from public.transfer_applications a where a.cycle_id = p_cycle_id
                                              and a.assigned_alliance_id is not null and a.status not in ('denied', 'withdrawn')),
    'regular_invites_remaining', s.max_regular_invites - (select count(*) from public.transfer_invitation_allocations i where i.cycle_id = p_cycle_id and i.invite_type = 'regular' and i.status in ('reserved', 'sent', 'used', 'expired')),
    'special_invites_remaining', s.max_special_invites - (select count(*) from public.transfer_invitation_allocations i where i.cycle_id = p_cycle_id and i.invite_type = 'special' and i.status in ('reserved', 'sent', 'used', 'expired')));
end $$;

create or replace function public.transfer_group_summary(p_group_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not (private.is_group_leader(p_group_id) or private.is_admin()) then
    perform private.fail('You do not have access to this group.', '42501');
  end if;
  return private.readiness_counts(private.group_cycle(p_group_id), p_group_id);
end $$;

-- Records every export (who, scope, rows, whether notes were included).
create or replace function public.transfer_log_export(p_cycle_id uuid, p_scope text, p_row_count int,
  p_include_notes boolean default false, p_group_id uuid default null)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_scope = 'group' and private.is_group_leader(p_group_id) and not p_include_notes then
    null;   -- a leader exporting their own roster (no notes, ever)
  elsif not private.is_admin() then
    perform private.fail('Only administrators can export this.', '42501');
  end if;
  perform private.audit('transfer', 'export', coalesce(p_group_id::text, p_scope), 'export', null, null,
    jsonb_build_object('scope', p_scope, 'rows', p_row_count, 'include_notes', p_include_notes), null, 'admin', p_cycle_id, null);
end $$;

-- -----------------------------------------------------------------------------
-- Row Level Security
-- -----------------------------------------------------------------------------
alter table public.transfer_furnace_levels         enable row level security;
alter table public.transfer_cycles                 enable row level security;
alter table public.transfer_settings               enable row level security;
alter table public.transfer_groups                 enable row level security;
alter table public.transfer_group_links            enable row level security;
alter table public.transfer_group_leaders          enable row level security;
alter table public.transfer_alliances              enable row level security;
alter table public.transfer_alliance_reservations  enable row level security;
alter table public.transfer_applications           enable row level security;
alter table public.transfer_submission_log         enable row level security;
alter table public.transfer_invitation_allocations enable row level security;
alter table public.transfer_admin_notes            enable row level security;

revoke all on public.transfer_furnace_levels, public.transfer_cycles, public.transfer_settings, public.transfer_groups,
  public.transfer_group_links, public.transfer_group_leaders, public.transfer_alliances,
  public.transfer_alliance_reservations, public.transfer_applications, public.transfer_submission_log,
  public.transfer_invitation_allocations, public.transfer_admin_notes, public.transfer_application_readiness
  from public, anon, authenticated, service_role;

grant select on public.transfer_furnace_levels, public.transfer_cycles, public.transfer_settings, public.transfer_groups,
  public.transfer_group_links, public.transfer_group_leaders, public.transfer_alliances,
  public.transfer_alliance_reservations, public.transfer_applications,
  public.transfer_invitation_allocations, public.transfer_admin_notes, public.transfer_application_readiness
  to authenticated;
-- transfer_submission_log: no API access at all.
-- Direct edits: permitted player fields only (the guard trigger enforces who and when).
grant update (ingame_name, origin_state, furnace_level, power_millions, passes_owned, passes_required,
              applied_alliance_id, contact_person, version) on public.transfer_applications to authenticated;
grant insert (cycle_id, application_id, body), update (body, version) on public.transfer_admin_notes to authenticated;

create policy furnace_read on public.transfer_furnace_levels for select to authenticated using (true);
create policy cycles_read on public.transfer_cycles for select to authenticated using (private.is_active_user());
create policy settings_read on public.transfer_settings for select to authenticated using (private.is_admin());

create policy apps_read on public.transfer_applications for select to authenticated
  using (private.is_admin() or private.is_group_leader(group_id));
create policy apps_update on public.transfer_applications for update to authenticated
  using (private.is_admin() or private.is_group_leader(group_id))
  with check (true);   -- field and timing rules: transfer_app_guard

create policy groups_read on public.transfer_groups for select to authenticated
  using (private.is_admin() or private.has_leader_row(id));
create policy links_read on public.transfer_group_links for select to authenticated
  using (private.is_group_leader(group_id) or private.is_admin());
create policy leaders_read on public.transfer_group_leaders for select to authenticated
  using (user_id = auth.uid() or private.is_group_leader(group_id) or private.is_admin());
create policy alliances_read on public.transfer_alliances for select to authenticated
  using (private.is_admin()
         or exists (select 1 from public.transfer_groups g
                     where g.cycle_id = transfer_alliances.cycle_id and private.is_group_leader(g.id)));
create policy reservations_read on public.transfer_alliance_reservations for select to authenticated
  using (private.is_admin());
create policy invites_read on public.transfer_invitation_allocations for select to authenticated
  using (private.is_admin());

create policy notes_read on public.transfer_admin_notes for select to authenticated using (private.is_admin());
create policy notes_insert on public.transfer_admin_notes for insert to authenticated
  with check (private.is_admin() and private.processing_allowed(cycle_id));
create policy notes_update on public.transfer_admin_notes for update to authenticated
  using (private.is_admin()) with check (private.is_admin());

-- Realtime: private channels authorized by the same checks.
create policy transfer_realtime_read on realtime.messages for select to authenticated
  using (private.can_receive_topic(realtime.topic()));

revoke execute on all functions in schema private from public, anon, authenticated, service_role;
grant execute on function private.is_owner(), private.is_active_user(), private.is_admin(), private.is_member(),
  private.my_alliance(), private.fail(text, text), private.is_owner_uid(uuid),
  private.is_group_leader(uuid), private.has_leader_row(uuid), private.processing_allowed(uuid),
  private.can_receive_topic(text), private.app_invitation_stage(uuid), private.cycle_power_cap(uuid),
  private.assert_cycle_writable(uuid), private.cycle_status(uuid), private.group_cycle(uuid)
  to authenticated;
grant execute on function private.fail(text, text), private.is_owner_uid(uuid) to service_role;
