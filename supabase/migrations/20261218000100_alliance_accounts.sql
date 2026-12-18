-- =============================================================================
-- State 3915 — Migration 9: account details and alliance management.
--
--   * Profile: self-reported in-game rank (R5–R1) and farm-account flag.
--   * Registration: rank and farm status are required for State members.
--   * Alliance privileges, stored SEPARATELY from the in-game rank:
--       leader  = verified R5 (granted only by the Owner)
--       officer = authorized R4 (granted by the Owner or the alliance's leader)
--     A self-reported rank never grants anything. Privileges are revoked
--     automatically when the player leaves the alliance, drops below the
--     required rank, or is no longer an active State member.
--   * Member management with a permission hierarchy (core_manage_member):
--     routine edits are audited automatically, no reason required.
--   * SVS bag privacy: individual bags are visible to the player, the Owner and
--     site administrators (state-wide SVS operations), and the verified leader
--     and authorized officers of the player's own alliance — enforced by RLS.
--   * Alliance dashboard data (alliance_overview): members of an alliance see
--     who has submitted and aggregate statistics; leaders/officers/admins see
--     the full roster.
--
-- Additive except: handle_new_auth_user (registration) is replaced with the
-- same rules plus rank/farm; the svs_bags read policy is replaced (adds the
-- alliance-leadership path); core_edit_member_details is recorded exactly as it
-- exists in production (it was created outside the migrations).
-- =============================================================================
begin;
set local lock_timeout = '10s';
set local statement_timeout = '120s';

do $prereq$
begin
  if to_regclass('public.svs_bags') is null or to_regclass('public.svs_appointments') is null then
    raise exception 'Prerequisite failed: SVS Phase 1 and 2 must be installed first.';
  end if;
  if to_regclass('public.core_alliance_roles') is not null
     or exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'core_profiles' and column_name in ('game_rank', 'farm_account')) then
    raise exception 'This migration appears to be already (partly) installed.';
  end if;
end $prereq$;

-- -----------------------------------------------------------------------------
-- 0. Record the production function core_edit_member_details (unchanged).
-- -----------------------------------------------------------------------------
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
revoke execute on function public.core_edit_member_details(uuid, integer, text, integer, uuid, text) from public, anon;
grant execute on function public.core_edit_member_details(uuid, integer, text, integer, uuid, text) to authenticated;

-- -----------------------------------------------------------------------------
-- 1. Profile fields
-- -----------------------------------------------------------------------------
alter table public.core_profiles
  add column game_rank text check (game_rank in ('R5', 'R4', 'R3', 'R2', 'R1')),
  add column farm_account boolean not null default false;
-- Players may change their own farm status (and in-game name, as before).
grant update (farm_account) on public.core_profiles to authenticated;

-- -----------------------------------------------------------------------------
-- 2. Registration: same rules as before, plus rank and farm status for members
-- -----------------------------------------------------------------------------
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
  v_rank   text;
  v_farm   boolean := false;
begin
  select * into v_set from public.core_site_settings;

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
    v_rank := m ->> 'game_rank';
    if v_rank is null or v_rank not in ('R5', 'R4', 'R3', 'R2', 'R1') then
      perform private.fail('Choose your in-game rank (R5 to R1).');
    end if;
    if coalesce(m ->> 'farm_account', '') not in ('true', 'false') then
      perform private.fail('Choose whether this is a farm account.');
    end if;
    v_farm := (m ->> 'farm_account')::boolean;
  else
    v_alltxt := nullif(left(btrim(m ->> 'alliance_text'), 40), '');
  end if;

  if exists (select 1 from public.core_profiles p where p.gamer_id = v_gid) then
    perform private.fail('This Gamer ID is already registered.');
  end if;

  -- Members start pending. The chosen alliance is only a request, and the rank
  -- is self-reported: neither grants any permission.
  insert into public.core_profiles (user_id, gamer_id, ingame_name, current_state, requested_alliance_id,
    alliance_text, account_class, account_status, game_rank, farm_account)
  values (new.id, v_gid, v_name, v_state, v_all, v_alltxt,
    case v_kind when 'member' then 'state_member' else 'transfer_leader' end::public.core_account_class,
    case v_kind when 'member' then 'pending'      else 'active'          end::public.core_account_status,
    v_rank, v_farm);

  return new;
end $$;

-- -----------------------------------------------------------------------------
-- 3. Alliance privileges (separate from the in-game rank)
-- -----------------------------------------------------------------------------
create table public.core_alliance_roles (
  user_id     uuid primary key references public.core_profiles(user_id) on delete restrict,
  alliance_id uuid not null references public.core_alliances(id) on delete restrict,
  role        text not null check (role in ('leader', 'officer')),
  granted_by  uuid,
  granted_at  timestamptz not null default now()
);
create unique index core_alliance_roles_one_leader on public.core_alliance_roles (alliance_id) where role = 'leader';
create index core_alliance_roles_alliance_idx on public.core_alliance_roles (alliance_id);

-- The caller's alliance privilege, valid only while they are an active State
-- member of that same alliance.
create or replace function private.my_alliance_role()
returns table (alliance_id uuid, role text)
language sql stable security definer set search_path = '' as $$
  select r.alliance_id, r.role
    from public.core_alliance_roles r
    join public.core_profiles p on p.user_id = r.user_id
   where r.user_id = auth.uid() and p.alliance_id = r.alliance_id
     and p.account_status = 'active' and p.account_class = 'state_member'
$$;

-- Leader/officer of this alliance (the Owner counts for every alliance).
create or replace function private.manages_alliance(p_alliance uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_alliance is not null and (private.is_owner()
     or exists (select 1 from private.my_alliance_role() r where r.alliance_id = p_alliance))
$$;

-- May the caller see this player's individual bag through alliance leadership?
create or replace function private.can_view_member_bag(p_target uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.core_profiles t join private.my_alliance_role() r on r.alliance_id = t.alliance_id
                  where t.user_id = p_target)
$$;

-- How may the caller manage this account? 'admin', 'leader', 'officer', 'self' or null.
create or replace function private.member_manage_level(p_target uuid)
returns text language plpgsql stable security definer set search_path = '' as $$
declare v_me uuid := auth.uid(); t public.core_profiles; r record; v_trole text;
begin
  if v_me is null or p_target is null then return null; end if;
  select * into t from public.core_profiles where user_id = p_target;
  if not found then return null; end if;
  if private.is_admin() and (v_me = p_target or private.can_act_on_account(v_me, p_target)) then return 'admin'; end if;
  if v_me = p_target then return 'self'; end if;
  if private.is_protected_account(p_target) or t.account_class <> 'state_member' then return null; end if;
  select * into r from private.my_alliance_role();
  if not found or t.alliance_id is distinct from r.alliance_id then return null; end if;
  select role into v_trole from public.core_alliance_roles where user_id = p_target;
  if r.role = 'leader' then return 'leader'; end if;
  -- Officers: only R3, R2 and R1 members without alliance privileges.
  if r.role = 'officer' and v_trole is null and coalesce(t.game_rank, 'R1') in ('R3', 'R2', 'R1') then return 'officer'; end if;
  return null;
end $$;

-- -----------------------------------------------------------------------------
-- 4. Member management (routine fields; audited automatically, no reason)
-- p_changes may contain: ingame_name, farm_account, game_rank, alliance_id,
-- current_state, alliance_text. Only the keys present are changed.
-- -----------------------------------------------------------------------------
create or replace function public.core_manage_member(p_user_id uuid, p_expected_version int, p_changes jsonb)
returns int language plpgsql security definer set search_path = '' as $$
declare
  v_level text := private.member_manage_level(p_user_id);
  t public.core_profiles; k text; v_rank text; v_all uuid; v_version int;
begin
  if v_level is null then perform private.fail('You do not have permission to manage this account.', '42501'); end if;
  if p_changes is null or jsonb_typeof(p_changes) <> 'object' then perform private.fail('Nothing to change.'); end if;
  select * into t from public.core_profiles where user_id = p_user_id for update;
  if p_expected_version is distinct from t.version then
    perform private.fail('conflict: this account was changed by someone else; reload and try again', 'PT409');
  end if;
  for k in select jsonb_object_keys(p_changes) loop
    if k not in ('ingame_name', 'farm_account', 'game_rank', 'alliance_id', 'current_state', 'alliance_text') then
      perform private.fail('Unknown field: ' || k);
    end if;
  end loop;

  if p_changes ? 'ingame_name' then
    if char_length(btrim(coalesce(p_changes ->> 'ingame_name', ''))) not between 1 and 40 then
      perform private.fail('In-game name must be 1 to 40 characters.');
    end if;
    t.ingame_name := btrim(p_changes ->> 'ingame_name');
  end if;
  if p_changes ? 'farm_account' then
    if jsonb_typeof(p_changes -> 'farm_account') <> 'boolean' then perform private.fail('Farm status must be Yes or No.'); end if;
    t.farm_account := (p_changes ->> 'farm_account')::boolean;
  end if;
  if p_changes ? 'game_rank' then
    v_rank := p_changes ->> 'game_rank';
    if v_level = 'self' then perform private.fail('Your rank is managed by your alliance leadership.', '42501'); end if;
    if v_rank is not null and v_rank not in ('R5', 'R4', 'R3', 'R2', 'R1') then perform private.fail('Rank must be R5 to R1.'); end if;
    if v_level = 'leader' and (v_rank is null or v_rank = 'R5' or p_user_id = auth.uid()) then
      perform private.fail('Alliance leaders can set ranks R4 to R1 for other members.', '42501');
    end if;
    if v_level = 'officer' and (v_rank is null or v_rank not in ('R3', 'R2', 'R1')) then
      perform private.fail('Officers can set ranks R3 to R1 only.', '42501');
    end if;
    if t.account_class <> 'state_member' and v_rank is not null then perform private.fail('Only State members have an alliance rank.'); end if;
    t.game_rank := v_rank;
  end if;
  if p_changes ? 'alliance_id' then
    v_all := nullif(p_changes ->> 'alliance_id', '')::uuid;
    if v_level in ('leader', 'officer') then
      if v_all is not null then perform private.fail('Alliance leadership can only remove members from the alliance.', '42501'); end if;
    elsif v_level <> 'admin' then
      perform private.fail('Alliance membership is verified by administrators.', '42501');
    end if;
    if v_all is not null and not exists (select 1 from public.core_alliances where id = v_all and active) then
      perform private.fail('Unknown or inactive alliance.');
    end if;
    if t.account_class <> 'state_member' then perform private.fail('Only State members belong to an alliance.'); end if;
    t.alliance_id := v_all;
  end if;
  if p_changes ? 'current_state' or p_changes ? 'alliance_text' then
    if v_level <> 'admin' then perform private.fail('Only administrators can change that field.', '42501'); end if;
    if p_changes ? 'current_state' then
      if (p_changes ->> 'current_state') !~ '^[0-9]{1,5}$' or (p_changes ->> 'current_state')::int < 1 then perform private.fail('State must be a number.'); end if;
      t.current_state := (p_changes ->> 'current_state')::int;
    end if;
    if p_changes ? 'alliance_text' then t.alliance_text := nullif(left(btrim(coalesce(p_changes ->> 'alliance_text', '')), 40), ''); end if;
  end if;

  perform private.set_context('Profile update (' || v_level || ')');
  update public.core_profiles
     set ingame_name = t.ingame_name, farm_account = t.farm_account, game_rank = t.game_rank, alliance_id = t.alliance_id,
         current_state = t.current_state, alliance_text = t.alliance_text, version = p_expected_version
   where user_id = p_user_id
  returning version into v_version;
  return v_version;
end $$;

-- -----------------------------------------------------------------------------
-- 5. Granting / revoking alliance privileges
--   p_role 'leader'  — Owner only; player must be an active member with rank R5.
--   p_role 'officer' — Owner or the alliance's verified leader; rank R4.
--   p_role null      — revoke (Owner: anyone; leader: officers of their alliance).
-- -----------------------------------------------------------------------------
create or replace function public.core_set_alliance_role(p_user_id uuid, p_role text)
returns void language plpgsql security definer set search_path = '' as $$
declare t public.core_profiles; v_old public.core_alliance_roles; v_owner boolean := private.is_owner();
  v_my_role text; v_my_alliance uuid;
begin
  select * into t from public.core_profiles where user_id = p_user_id for update;
  if not found then perform private.fail('Account not found.'); end if;
  select * into v_old from public.core_alliance_roles where user_id = p_user_id;
  select r.role, r.alliance_id into v_my_role, v_my_alliance from private.my_alliance_role() r;
  v_my_role := coalesce(v_my_role, '');   -- no privilege: never matches below (avoids NULL logic)

  if p_role is null then
    if v_old.user_id is null then return; end if;
    if not (v_owner or (v_my_role = 'leader' and v_my_alliance is not distinct from v_old.alliance_id and v_old.role = 'officer')) then
      perform private.fail('You cannot revoke this privilege.', '42501');
    end if;
    delete from public.core_alliance_roles where user_id = p_user_id;
    perform private.audit('core', 'alliance_role', p_user_id::text, 'revoke', 'role', to_jsonb(v_old.role), null, null, 'admin', null, null, null, p_user_id);
    return;
  end if;

  if p_role not in ('leader', 'officer') then perform private.fail('Unknown privilege.'); end if;
  if t.account_status <> 'active' or t.account_class <> 'state_member' or t.alliance_id is null then
    perform private.fail('Only active State members with a verified alliance can receive alliance privileges.');
  end if;
  if p_role = 'leader' then
    if not v_owner then perform private.fail('Only the Owner can verify an R5 alliance leader.', '42501'); end if;
    if t.game_rank is distinct from 'R5' then perform private.fail('Set the player''s rank to R5 first.'); end if;
    if exists (select 1 from public.core_alliance_roles where alliance_id = t.alliance_id and role = 'leader' and user_id <> p_user_id) then
      perform private.fail('This alliance already has a verified leader. Revoke it first.');
    end if;
  else
    if not (v_owner or (v_my_role = 'leader' and v_my_alliance is not distinct from t.alliance_id)) then
      perform private.fail('Only the Owner or this alliance''s verified R5 leader can authorize R4 administrators.', '42501');
    end if;
    if p_user_id = auth.uid() then perform private.fail('You cannot change your own privileges.', '42501'); end if;
    if t.game_rank is distinct from 'R4' then perform private.fail('Only R4 members can be authorized as R4 administrators.'); end if;
  end if;
  insert into public.core_alliance_roles (user_id, alliance_id, role, granted_by)
  values (p_user_id, t.alliance_id, p_role, auth.uid())
  on conflict (user_id) do update set alliance_id = excluded.alliance_id, role = excluded.role,
    granted_by = excluded.granted_by, granted_at = now();
  perform private.audit('core', 'alliance_role', p_user_id::text, 'grant', 'role', to_jsonb(v_old.role), to_jsonb(p_role), null, 'admin', null, null, null, p_user_id);
end $$;

-- Automatic revocation when the requirements stop being met.
create or replace function private.alliance_role_autorevoke()
returns trigger language plpgsql security definer set search_path = '' as $$
declare r public.core_alliance_roles; v_why text;
begin
  select * into r from public.core_alliance_roles where user_id = new.user_id;
  if not found then return null; end if;
  v_why := case
    when new.account_class <> 'state_member' or new.account_status <> 'active' then 'Account no longer active'
    when new.alliance_id is distinct from r.alliance_id then 'Left the alliance'
    when r.role = 'leader' and new.game_rank is distinct from 'R5' then 'No longer rank R5'
    when r.role = 'officer' and coalesce(new.game_rank, '') not in ('R4', 'R5') then 'Below rank R4'
  end;
  if v_why is not null then
    delete from public.core_alliance_roles where user_id = new.user_id;
    perform private.audit('core', 'alliance_role', new.user_id::text, 'auto_revoke', 'role', to_jsonb(r.role), null, v_why, 'admin', null, null, null, new.user_id);
  end if;
  return null;
end $$;
create trigger core_profiles_role_autorevoke after update on public.core_profiles
  for each row execute function private.alliance_role_autorevoke();

-- -----------------------------------------------------------------------------
-- 6. SVS bag privacy: add the alliance-leadership read path
-- -----------------------------------------------------------------------------
drop policy svs_bags_read on public.svs_bags;
create policy svs_bags_read on public.svs_bags for select to authenticated
  using ((user_id = auth.uid() and private.is_member()) or private.is_admin() or private.can_view_member_bag(user_id));

-- -----------------------------------------------------------------------------
-- 7. Alliance dashboard data. Leaders, officers, the Owner and administrators
-- get the full roster; other active members of the alliance get names, ranks
-- and bag submission status only (no Gamer IDs, statuses or bag contents).
-- -----------------------------------------------------------------------------
create or replace function public.alliance_overview(p_alliance_id uuid, p_event_id uuid)
returns table (user_id uuid, ingame_name text, gamer_id text, game_rank text, farm_account boolean,
               alliance_role text, account_status text, bag_status text, bag_submitted_at timestamptz, manage text, version int)
language plpgsql stable security definer set search_path = '' as $$
declare v_full boolean := private.is_admin() or private.manages_alliance(p_alliance_id);
begin
  if not v_full and not coalesce(private.is_member() and private.my_alliance() = p_alliance_id, false) then
    perform private.fail('You can only view your own alliance.', '42501');
  end if;
  return query
    select case when v_full then p.user_id end, p.ingame_name,
           case when v_full then p.gamer_id end, p.game_rank, p.farm_account, r.role,
           case when v_full then p.account_status::text end,
           case when b.submitted is not null then 'submitted' when b.draft is not null and v_full then 'draft' else 'missing' end,
           b.submitted_at,
           case when v_full then private.member_manage_level(p.user_id) end,
           case when v_full then p.version end
      from public.core_profiles p
      left join public.core_alliance_roles r on r.user_id = p.user_id and r.alliance_id = p_alliance_id
      left join public.svs_bags b on b.user_id = p.user_id and b.event_id = p_event_id
     where p.account_class = 'state_member'
       and (p.alliance_id = p_alliance_id
            or (v_full and p.account_status = 'pending' and p.requested_alliance_id = p_alliance_id))
       and (v_full or p.account_status = 'active')
     order by p.ingame_name;
end $$;

-- -----------------------------------------------------------------------------
-- 8. RLS and grants
-- -----------------------------------------------------------------------------
alter table public.core_alliance_roles enable row level security;
revoke all on public.core_alliance_roles from public, anon, authenticated, service_role;
grant select on public.core_alliance_roles to authenticated;
create policy alliance_roles_read on public.core_alliance_roles for select to authenticated
  using (user_id = auth.uid() or private.is_admin()
         or (private.is_member() and alliance_id = private.my_alliance()));

revoke execute on function private.my_alliance_role(), private.manages_alliance(uuid), private.can_view_member_bag(uuid),
  private.member_manage_level(uuid), private.alliance_role_autorevoke() from public, anon, authenticated, service_role;
grant execute on function private.my_alliance_role(), private.manages_alliance(uuid), private.can_view_member_bag(uuid),
  private.member_manage_level(uuid) to authenticated;
revoke execute on function public.core_manage_member(uuid, int, jsonb), public.core_set_alliance_role(uuid, text),
  public.alliance_overview(uuid, uuid) from public, anon;
grant execute on function public.core_manage_member(uuid, int, jsonb), public.core_set_alliance_role(uuid, text),
  public.alliance_overview(uuid, uuid) to authenticated;

commit;
