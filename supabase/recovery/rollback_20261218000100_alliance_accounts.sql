-- State 3915: ROLLBACK for 20261218000100_alliance_accounts.sql.
-- Run only if the post-install check fails or the release must be undone.
-- Removes alliance roles, game rank and farm status (that data is lost) and the
-- new functions; restores the previous registration and approval functions,
-- SVS bag read and audit read policies, administrator bag edit and bag audit
-- exactly as before.
-- Keeps core_edit_member_details (it existed before this migration).
begin;
set local lock_timeout = '10s';
drop trigger if exists core_profiles_role_autorevoke on public.core_profiles;
drop function if exists public.alliance_overview(uuid, uuid);
drop function if exists public.alliance_stats(uuid, uuid);
drop function if exists public.svs_bag_status(uuid);
drop function if exists public.core_login_mismatches();
drop function if exists public.core_svc_correct_gamer_id(uuid, uuid, text, text, text);
drop function if exists public.core_manage_member(uuid, int, jsonb);
drop function if exists public.core_set_alliance_role(uuid, text);
drop function if exists private.alliance_role_autorevoke();
drop policy if exists audit_read on public.core_audit_log;
create policy audit_read on public.core_audit_log for select to authenticated
  using (private.is_owner() or (visibility = 'admin' and private.is_admin()));
drop policy if exists svs_bags_read on public.svs_bags;
create policy svs_bags_read on public.svs_bags for select to authenticated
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

revoke update (farm_account) on public.core_profiles from authenticated;
alter table public.core_profiles drop column if exists game_rank, drop column if exists farm_account;
commit;
