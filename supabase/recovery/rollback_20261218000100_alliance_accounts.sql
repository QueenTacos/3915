-- State 3915: ROLLBACK for 20261218000100_alliance_accounts.sql.
-- Run only if the post-install check fails or the release must be undone.
-- Removes alliance roles, game rank and farm status (that data is lost) and the
-- new functions; restores the previous registration, approval and schedule-save functions,
-- SVS bag read and audit read policies, administrator bag edit and bag audit
-- exactly as before.
-- Restores core_edit_member_details to its pre-migration production text (it is kept).
begin;
set local lock_timeout = '10s';
drop trigger if exists core_profiles_role_autorevoke on public.core_profiles;
drop trigger if exists core_alliances_role_revoke on public.core_alliances;
drop function if exists private.alliance_deactivation_revoke();
drop function if exists public.core_svc_gamer_id_state(uuid, uuid);
drop function if exists private.login_mismatch_report();
drop function if exists private.owner_resolve_login_mismatch(uuid, text);
drop table if exists private.install_baseline_20261218;
drop function if exists private.install_fingerprint_20261218();
drop function if exists public.alliance_overview(uuid, uuid);
drop function if exists public.alliance_stats(uuid, uuid);
drop function if exists public.svs_bag_status(uuid);
drop function if exists public.core_login_mismatches();
drop function if exists public.core_svc_correct_gamer_id(uuid, uuid, text, text, text);
drop function if exists public.core_svc_finish_gamer_id(bigint, text);
drop table if exists private.gamer_id_corrections;
drop function if exists private.require_neutral_assignment(uuid, uuid, boolean);
drop function if exists public.core_manage_member(uuid, int, jsonb);
drop function if exists public.core_set_alliance_role(uuid, text);
drop function if exists private.alliance_role_autorevoke();
drop policy if exists audit_read on public.core_audit_log;
create policy audit_read on public.core_audit_log for select to authenticated
  using (private.is_owner() or (visibility = 'admin' and private.is_admin()));
drop policy if exists svs_bags_read on public.svs_bags;
create policy svs_bags_read on public.svs_bags for select to authenticated
  using ((user_id = auth.uid() and private.is_member()) or private.is_admin());
drop policy if exists svs_bag_read on public.svs_bag_items;
create policy svs_bag_read on public.svs_bag_items for select to authenticated
  using ((user_id = auth.uid() and private.is_member()) or private.is_admin());
drop function if exists private.can_read_bag(uuid);
drop function if exists private.bag_points(jsonb, text);
drop function if exists private.bag_num(jsonb);
drop function if exists private.bag_truthy(jsonb);
drop function if exists private.member_manage_level(uuid);
drop function if exists private.can_view_member_bag(uuid);
drop function if exists private.manages_alliance(uuid);
drop function if exists private.my_alliance_role();
drop table if exists public.core_alliance_roles;
drop function if exists private.lock_authority();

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

create or replace function private.handle_new_auth_user()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  m        jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
  v_set    public.core_site_settings%rowtype;
  v_gid    text;
  v_kind   text;
  v_name   text;
  v_state  int;
  v_all    uuid;
  v_alltxt text;
begin
  select * into v_set from public.core_site_settings;

  -- A login without registration details is only accepted while no Owner
  -- exists (the Owner's own login, created in the Supabase dashboard).
  -- Afterwards every account must come through the registration page.
  if not (m ? 'gamer_id') then
    if exists (select 1 from public.core_owner) then
      perform private.fail('Accounts must be created through the State 3915 registration page.');
    end if;
    return new;
  end if;

  if not v_set.registration_open or v_set.login_domain is null
     or not exists (select 1 from public.core_owner) then
    perform private.fail('Registration is currently closed.');
  end if;

  v_gid  := btrim(m ->> 'gamer_id');
  v_kind := m ->> 'signup_kind';
  v_name := btrim(m ->> 'ingame_name');

  if v_gid !~ '^[0-9]{1,20}$' then
    perform private.fail('Gamer ID must be digits only.');
  end if;
  if lower(new.email) <> v_gid || '@' || v_set.login_domain then
    perform private.fail('Login does not match the Gamer ID.');
  end if;
  if v_kind not in ('member', 'leader') or v_kind is null then
    perform private.fail('Choose State 3915 member or transfer group leader.');
  end if;
  if v_name is null or char_length(v_name) not between 1 and 40 then
    perform private.fail('In-game name must be 1 to 40 characters.');
  end if;
  begin
    v_state := (m ->> 'current_state')::int;
  exception when others then
    perform private.fail('Current state must be a number.');
  end;
  if v_state is null or v_state not between 1 and 99999 then
    perform private.fail('Current state must be a number.');
  end if;

  if v_kind = 'member' then
    if nullif(m ->> 'alliance_id', '') is not null then
      begin
        v_all := (m ->> 'alliance_id')::uuid;
      exception when others then
        perform private.fail('Unknown alliance.');
      end;
      if not exists (select 1 from public.core_alliances a where a.id = v_all and a.active) then
        perform private.fail('Unknown alliance.');
      end if;
    end if;
  else
    v_alltxt := nullif(left(btrim(m ->> 'alliance_text'), 40), '');
  end if;

  if exists (select 1 from public.core_profiles p where p.gamer_id = v_gid) then
    perform private.fail('This Gamer ID is already registered.');
  end if;

  -- Members start pending (no private features until approved). Leaders are
  -- active accounts with no member features; their group access is approved
  -- separately. The chosen alliance is only a request until an admin verifies it.
  insert into public.core_profiles (user_id, gamer_id, ingame_name, current_state, requested_alliance_id,
    alliance_text, account_class, account_status)
  values (new.id, v_gid, v_name, v_state, v_all, v_alltxt,
    case v_kind when 'member' then 'state_member' else 'transfer_leader' end::public.core_account_class,
    case v_kind when 'member' then 'pending'      else 'active'          end::public.core_account_status);

  return new;
end $$;

create or replace function public.core_decide_member(p_user_id uuid, p_approve boolean, p_expected_version int,
  p_alliance_id uuid default null, p_reason text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare v_p public.core_profiles%rowtype;
begin
  perform private.require_account_action(p_user_id);
  if not p_approve then perform private.require_reason(p_reason); end if;
  perform private.set_context(p_reason);
  select * into v_p from public.core_profiles where user_id = p_user_id for update;
  if v_p.account_class <> 'state_member' or v_p.account_status <> 'pending' then
    perform private.fail('Only pending State 3915 member registrations can be decided.');
  end if;
  if p_approve and p_alliance_id is not null
     and not exists (select 1 from public.core_alliances a where a.id = p_alliance_id and a.active) then
    perform private.fail('Unknown or inactive alliance.');
  end if;
  update public.core_profiles set
    account_status = case when p_approve then 'active' else 'rejected' end::public.core_account_status,
    alliance_id = case when p_approve then p_alliance_id else alliance_id end,
    approved_at = case when p_approve then now() end,
    approved_by = case when p_approve then auth.uid() end,
    status_reason = p_reason, status_changed_at = now(), status_changed_by = auth.uid(),
    version = p_expected_version
  where user_id = p_user_id;
end $$;

-- Older administrative paths and the older bag store, exactly as before.
create or replace function private.require_account_action(p_target uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_admin() then
    perform private.fail('Only administrators can do this.', '42501');
  end if;
  if not private.can_act_on_account(auth.uid(), p_target) then
    perform private.fail('This account is protected. Only the Owner can act on administrators.', '42501');
  end if;
end $$;

create or replace function public.core_set_member_alliance(p_user_id uuid, p_alliance_id uuid,
  p_expected_version int, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_admin() then perform private.fail('Only administrators can do this.', '42501'); end if;
  -- The Owner may set any alliance; admins may set their own and members' but not other admins'.
  if p_user_id <> auth.uid() and not private.can_act_on_account(auth.uid(), p_user_id) then
    perform private.fail('This account is protected. Only the Owner can act on administrators.', '42501');
  end if;
  perform private.require_reason(p_reason);
  perform private.set_context(p_reason);
  if p_alliance_id is not null and not exists (select 1 from public.core_alliances a where a.id = p_alliance_id and a.active) then
    perform private.fail('Unknown or inactive alliance.');
  end if;
  update public.core_profiles set alliance_id = p_alliance_id, version = p_expected_version
   where user_id = p_user_id and account_class = 'state_member';
  if not found then perform private.fail('State 3915 member account not found.'); end if;
end $$;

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

create or replace function public.core_edit_member_details(p_user_id uuid, p_expected_version integer, p_ingame_name text, p_current_state integer, p_alliance_id uuid, p_alliance_text text)
 returns void
 language plpgsql
 security definer
 set search_path to ''
as $function$
begin
 if not private.is_admin() or (p_user_id is distinct from auth.uid() and not private.can_act_on_account(auth.uid(),p_user_id)) then raise exception 'Account protected' using errcode='42501'; end if;
 if p_ingame_name is null or char_length(btrim(p_ingame_name)) not between 1 and 40 or p_current_state is null or p_current_state not between 1 and 99999 then raise exception 'Invalid name or state'; end if;
 if p_alliance_id is not null and not exists(select 1 from public.core_alliances where id=p_alliance_id and active) then raise exception 'Unknown or inactive alliance'; end if;
 perform private.set_context('Administrative profile correction');
 update public.core_profiles set ingame_name=btrim(p_ingame_name),current_state=p_current_state,alliance_id=case when account_class='state_member' then p_alliance_id else alliance_id end,alliance_text=case when account_class='transfer_leader' then nullif(left(btrim(p_alliance_text),40),'') else alliance_text end,version=p_expected_version where user_id=p_user_id;
 if not found then raise exception 'Account not found'; end if;
end $function$;

grant execute on function public.core_svc_authorize_gamer_id_correction(uuid, uuid, text, text) to service_role;

revoke update (farm_account) on public.core_profiles from authenticated;
alter table public.core_profiles drop column if exists game_rank, drop column if exists farm_account;
commit;
