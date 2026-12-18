-- =============================================================================
-- State 3915 — Migration 9: account details and alliance management.
--
--   * Profile: self-reported in-game rank (R5–R1) and farm-account flag.
--   * Registration: alliance, rank and farm status are required for State members.
--   * Alliance privileges, stored SEPARATELY from the in-game rank:
--       leader  = verified R5 (granted only by the Owner)
--       officer = authorized R4 (granted by the Owner or the alliance's leader)
--     A self-reported rank never grants anything. Privileges are revoked
--     automatically when the player leaves the alliance, when the rank is no
--     longer exactly R5 (leader) / R4 (officer), or when the account is no
--     longer an active State member. Promotion to R5 never carries an officer
--     privilege over: the Owner must verify the new leader separately.
--   * Member management with a permission hierarchy (core_manage_member):
--     routine edits are audited automatically, no reason required.
--   * SVS bag privacy: an individual bag is visible ONLY to the submitting
--     player, the Owner, and the verified R5 leader and authorized R4 officers
--     of the player's current alliance. Site administrators no longer get
--     automatic access. Every path is closed: the svs_bags read policy,
--     administrator bag edits (now Owner only) and the audit log (bag contents
--     are recorded as Owner-only entries).
--   * Registration approvals: the Owner and administrators for any alliance;
--     the verified R5 leader for registrations requesting their own alliance.
--     R4 officers and unverified R5s cannot. Approval never grants privileges.
--   * Removing a member from an alliance: Owner, administrators and the
--     verified R5 only (R4 officers may edit R3–R1 details but not remove).
--   * Alliance dashboard: alliance_stats gives every active member of the
--     alliance the same aggregate statistics (one definition for every view);
--     alliance_overview gives the roster (full details for leadership).
--   * Gamer ID correction with compare-and-swap and login consistency checks
--     (core_svc_correct_gamer_id), plus an Owner check for login mismatches.
--
-- Replaced (restored by the rollback script): handle_new_auth_user,
-- core_decide_member, require_account_action, core_set_member_alliance,
-- core_edit_member_details, svs_save_schedule_day, svs_projected_points,
-- svs_admin_set_bag_item, svs_admin_save_bag, svs_bags_audit; the svs_bags_read,
-- svs_bag_read and audit_read policies; the old Gamer ID function's grant.
-- core_edit_member_details is recorded exactly as it exists in production (it
-- was created outside the migrations).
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

-- Pre-install data baseline (compared by the post-install check). Fingerprints
-- every existing table's data (profiles: their existing columns), the logins
-- and the Owner, taken inside this transaction before anything changes.
create or replace function private.install_fingerprint_20261218()
returns table (item text, value text) language plpgsql security definer set search_path = '' as $$
declare t text; v text; cols text;
begin
  for t in select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
            where n.nspname = 'public' and c.relkind = 'r'
              and c.relname not in ('core_audit_log', 'core_alliance_roles', 'core_profiles')
            order by 1 loop
    execute format('select count(*) || '':'' || md5(coalesce(string_agg(x::text, E''\n'' order by x::text), '''')) from public.%I x', t) into v;
    item := 'table ' || t; value := v; return next;
  end loop;
  select string_agg(quote_ident(column_name), ', ' order by ordinal_position) into cols
    from information_schema.columns where table_schema = 'public' and table_name = 'core_profiles'
     and column_name not in ('game_rank', 'farm_account');
  execute format('select count(*) || '':'' || md5(coalesce(string_agg(r::text, E''\n'' order by r::text), '''')) from (select %s from public.core_profiles) r', cols) into v;
  item := 'table core_profiles (existing columns)'; value := v; return next;
  -- Auth users and identities: full contents of every column that holds a
  -- credential, identity or account state (sign-in timestamps excluded, so a
  -- normal sign-in between install and check is not reported as a change).
  select string_agg(format('x.%I', column_name), ', ' order by column_name) into cols
    from information_schema.columns where table_schema = 'auth' and table_name = 'users'
     and column_name in ('id', 'aud', 'role', 'email', 'encrypted_password', 'email_confirmed_at', 'raw_app_meta_data',
                         'raw_user_meta_data', 'is_super_admin', 'phone', 'phone_confirmed_at', 'banned_until',
                         'deleted_at', 'is_sso_user', 'is_anonymous', 'instance_id', 'created_at');
  execute format('select count(*) || '':'' || md5(coalesce(string_agg(row(%s)::text, E''\n'' order by x.id), '''')) from auth.users x', cols) into v;
  item := 'auth users (credentials and account state)'; value := v; return next;
  execute format('select md5(coalesce(string_agg(row(%s)::text, E''\n'' order by x.id), '''')) from auth.users x
                   where x.id = (select user_id from public.core_owner)', cols) into v;
  item := 'Owner login, password and account state'; value := v; return next;
  select string_agg(format('x.%I', column_name), ', ' order by column_name) into cols
    from information_schema.columns where table_schema = 'auth' and table_name = 'identities'
     and column_name in ('id', 'provider_id', 'user_id', 'identity_data', 'provider', 'created_at');
  execute format('select count(*) || '':'' || md5(coalesce(string_agg(row(%s)::text, E''\n'' order by x.id::text), '''')) from auth.identities x', cols) into v;
  item := 'auth identities (contents)'; value := v; return next;
  item := 'owner'; value := (select user_id::text from public.core_owner); return next;
  -- Audit history: every entry that existed before the install, in full.
  item := 'audit history (entries up to install)';
  value := (select count(*) || ':' || md5(coalesce(string_agg(a::text, E'\n' order by a.id), ''))
              from public.core_audit_log a
             where a.id <= coalesce((select b.value::bigint from private.install_baseline_20261218 b where b.item = 'audit last entry id'),
                                    (select max(id) from public.core_audit_log), 0));
  return next;
  item := 'audit last entry id';
  value := coalesce((select b.value from private.install_baseline_20261218 b where b.item = 'audit last entry id'),
                    (select coalesce(max(id), 0)::text from public.core_audit_log));
  return next;
end $$;
revoke execute on function private.install_fingerprint_20261218() from public, anon, authenticated, service_role;
create table private.install_baseline_20261218 (item text primary key, value text, taken_at timestamptz not null default now());
revoke all on private.install_baseline_20261218 from public, anon, authenticated, service_role;
insert into private.install_baseline_20261218 (item, value) select item, value from private.install_fingerprint_20261218();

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
    if nullif(m ->> 'alliance_id', '') is null then
      perform private.fail('Choose your alliance.');
    end if;
    begin
      v_all := (m ->> 'alliance_id')::uuid;
    exception when others then
      perform private.fail('Choose an active alliance.');
    end;
    if not exists (select 1 from public.core_alliances a where a.id = v_all and a.active) then
      perform private.fail('Choose an active alliance.');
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
    join public.core_alliances a on a.id = r.alliance_id and a.active
   where r.user_id = auth.uid() and p.alliance_id = r.alliance_id
     and p.account_status = 'active' and p.account_class = 'state_member'
$$;

-- Serialize authorization with concurrent authority changes. Locks (FOR SHARE)
-- the caller's profile, administrator row, alliance privilege and that
-- alliance, so a concurrent revocation, demotion, suspension or alliance
-- deactivation either commits first (and the permission checks that follow,
-- which always run AFTER this call, see it) or waits until this action ends.
-- Never authorizes anything by itself.
create or replace function private.lock_authority()
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform 1 from public.core_profiles where user_id = auth.uid() for share;
  perform 1 from public.core_admins where user_id = auth.uid() for share;
  perform 1 from public.core_alliances a
    where a.id = (select r.alliance_id from public.core_alliance_roles r where r.user_id = auth.uid())
    for share;
  perform 1 from public.core_alliance_roles where user_id = auth.uid() for share;
end $$;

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
  -- An unassigned rank is not R1: it must be confirmed by the R5 or an administrator first.
  if r.role = 'officer' and v_trole is null and t.game_rank in ('R3', 'R2', 'R1') then return 'officer'; end if;
  return null;
end $$;

-- An administrator who also holds an alliance privilege cannot place another
-- member into that alliance (which would open the member's bag to them).
-- Only the Owner may do that; approvals of registrations that requested that
-- alliance are unaffected. Never authorizes anything by itself.
create or replace function private.require_neutral_assignment(p_target uuid, p_new_alliance uuid, p_requested_ok boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare t public.core_profiles;
begin
  if p_new_alliance is null or private.is_owner() then return; end if;
  if not exists (select 1 from public.core_alliance_roles r where r.user_id = auth.uid() and r.alliance_id = p_new_alliance) then return; end if;
  select * into t from public.core_profiles where user_id = p_target;
  if t.alliance_id is not distinct from p_new_alliance then return; end if;
  if p_requested_ok and t.requested_alliance_id is not distinct from p_new_alliance then return; end if;
  perform private.fail('You hold privileges in that alliance. Only the Owner can place this member in it.', '42501');
end $$;

-- -----------------------------------------------------------------------------
-- 4. Member management (routine fields; audited automatically, no reason)
-- p_changes may contain: ingame_name, farm_account, game_rank, alliance_id,
-- current_state, alliance_text. Only the keys present are changed.
-- -----------------------------------------------------------------------------
create or replace function public.core_manage_member(p_user_id uuid, p_expected_version int, p_changes jsonb)
returns int language plpgsql security definer set search_path = '' as $$
declare
  v_level text; t public.core_profiles; k text; v_rank text; v_all uuid; v_version int;
begin
  perform private.lock_authority();
  select * into t from public.core_profiles where user_id = p_user_id for update;
  v_level := private.member_manage_level(p_user_id);   -- checked after the locks
  if v_level is null then perform private.fail('You do not have permission to manage this account.', '42501'); end if;
  if p_changes is null or jsonb_typeof(p_changes) <> 'object' then perform private.fail('Nothing to change.'); end if;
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
    if v_level = 'officer' then
      perform private.fail('Only the Owner, administrators and the alliance''s verified R5 can remove members.', '42501');
    elsif v_level = 'leader' then
      if v_all is not null then perform private.fail('Alliance leadership can only remove members from the alliance.', '42501'); end if;
    elsif v_level <> 'admin' then
      perform private.fail('Alliance membership is verified by administrators.', '42501');
    end if;
    if v_all is not null and not exists (select 1 from public.core_alliances where id = v_all and active) then
      perform private.fail('Unknown or inactive alliance.');
    end if;
    perform private.require_neutral_assignment(p_user_id, v_all, false);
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
  perform private.lock_authority();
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
  perform 1 from public.core_alliances where id = t.alliance_id and active for share;
  if not found then perform private.fail('This alliance is inactive. Reactivate it before granting privileges.'); end if;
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
    when r.role = 'officer' and new.game_rank is distinct from 'R4' then 'No longer rank R4'
  end;
  if v_why is not null then
    delete from public.core_alliance_roles where user_id = new.user_id;
    perform private.audit('core', 'alliance_role', new.user_id::text, 'auto_revoke', 'role', to_jsonb(r.role), null, v_why, 'admin', null, null, null, new.user_id);
  end if;
  return null;
end $$;
create trigger core_profiles_role_autorevoke after update on public.core_profiles
  for each row execute function private.alliance_role_autorevoke();

-- Deactivating an alliance revokes all of its privileges (audited). Reactivation
-- restores nothing: the Owner must verify the R5 again, who re-authorizes R4s.
-- my_alliance_role() also ignores inactive alliances, so nothing functions in between.
create or replace function private.alliance_deactivation_revoke()
returns trigger language plpgsql security definer set search_path = '' as $$
declare r public.core_alliance_roles;
begin
  if old.active and not new.active then
    for r in delete from public.core_alliance_roles where alliance_id = new.id returning * loop
      perform private.audit('core', 'alliance_role', r.user_id::text, 'auto_revoke', 'role', to_jsonb(r.role), null,
        'Alliance deactivated', 'admin', null, null, null, r.user_id);
    end loop;
  end if;
  return null;
end $$;
create trigger core_alliances_role_revoke after update of active on public.core_alliances
  for each row execute function private.alliance_deactivation_revoke();

-- -----------------------------------------------------------------------------
-- 5b. State-wide optimizer: Owner only, submitted bags only (see function).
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

  -- Optimizer results (automatic, non-manual placements) are Owner-only and must
  -- come from submitted bags. Administrators keep manual assignments: they may
  -- add/remove manual placements, clear automatic ones, and keep automatic
  -- placements exactly as already saved, but never introduce new ones.
  if not private.is_owner() then
    if exists (select 1 from jsonb_array_elements(p_slots) e
                where not coalesce((e ->> 'manual')::boolean, false)
                  and not exists (select 1 from public.svs_appointments a
                                   where a.event_id = p_event_id and a.day = p_day and not a.manual
                                     and a.slot_idx = (e ->> 'slot')::int and a.user_id = (e ->> 'user_id')::uuid)) then
      perform private.fail('Only the Owner can save optimizer results. Assign members manually instead.', '42501');
    end if;
  elsif exists (select 1 from jsonb_array_elements(p_slots) e
                 where not coalesce((e ->> 'manual')::boolean, false)
                   and not exists (select 1 from public.svs_appointments a
                                    where a.event_id = p_event_id and a.day = p_day and not a.manual
                                      and a.slot_idx = (e ->> 'slot')::int and a.user_id = (e ->> 'user_id')::uuid)
                   and not exists (select 1 from public.svs_bags b where b.event_id = p_event_id
                                      and b.user_id = (e ->> 'user_id')::uuid and b.submitted is not null)) then
    perform private.fail('Optimizer results can only place members whose bag is submitted. Reload and run it again.');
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

-- -----------------------------------------------------------------------------
-- 6. SVS bag privacy: the player, the Owner, and the alliance's verified R5
-- leader and authorized R4 officers. Nobody else, administrators included.
-- -----------------------------------------------------------------------------
create or replace function private.can_read_bag(p_target uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select (p_target = auth.uid() and private.is_member()) or private.is_owner() or private.can_view_member_bag(p_target)
$$;
drop policy svs_bags_read on public.svs_bags;
create policy svs_bags_read on public.svs_bags for select to authenticated
  using (private.can_read_bag(user_id));

-- Editing another player's bag reveals and replaces it: Owner only.
create or replace function public.svs_admin_save_bag(p_event_id uuid, p_user_id uuid, p_submitted jsonb,
  p_expected_version int, p_reason text)
returns int language plpgsql security definer set search_path = '' as $$
declare v_version int;
begin
  if not private.is_owner() then perform private.fail('Only the Owner can edit another player''s bag.', '42501'); end if;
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

-- Audit: entries that contain bag contents are Owner-only (administrators can
-- read 'admin' audit entries). Plain submit events stay visible to admins.
create or replace function private.svs_bags_audit()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_other boolean := new.user_id is distinct from auth.uid();
begin
  if new.submitted is not null and (tg_op = 'INSERT' or new.submitted is distinct from old.submitted) then
    perform private.audit('svs', 'bag', new.event_id || ':' || new.user_id,
      case when tg_op = 'INSERT' or old.submitted is null then 'submit' else 'resubmit' end, 'submitted',
      case when v_other and tg_op = 'UPDATE' then old.submitted end, case when v_other then new.submitted end,
      null, case when v_other then 'owner_only' else 'admin' end, null, null, null, new.user_id);
  end if;
  return null;
end $$;

-- Audit log: entries that contain bag contents are Owner-only, including any
-- written before this migration (the audit log itself is append-only, so the
-- read policy enforces it rather than rewriting history).
drop policy audit_read on public.core_audit_log;
create policy audit_read on public.core_audit_log for select to authenticated
  using (private.is_owner()
         or (visibility = 'admin' and private.is_admin()
             and not (entity_type in ('bag', 'bag_item') and (old_value is not null or new_value is not null))));

-- Bag submission status for state-wide SVS administration (no contents).
create or replace function public.svs_bag_status(p_event_id uuid)
returns table (user_id uuid, bag_status text, submitted_at timestamptz)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.is_admin() then perform private.fail('Only administrators can do this.', '42501'); end if;
  return query select b.user_id, case when b.submitted is not null then 'submitted' else 'draft' end, b.submitted_at
                 from public.svs_bags b where b.event_id = p_event_id;
end $$;

-- Estimated bag points: exact port of computeBagPoints (src/lib/svsBag.ts,
-- State 3929 formulas). Checked against the TypeScript by the equivalence test.
create or replace function private.bag_num(v jsonb)
returns numeric language sql immutable set search_path = '' as $$
  select case jsonb_typeof(v)
    when 'number'  then (v #>> '{}')::numeric
    when 'boolean' then case when (v #>> '{}')::boolean then 1 else 0 end
    when 'string'  then case when btrim(v #>> '{}') = '' then 0
                             when btrim(v #>> '{}') ~ '^[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][+-]?[0-9]+)?$' then btrim(v #>> '{}')::numeric
                             else 0 end
    else 0 end
$$;
create or replace function private.bag_truthy(v jsonb)
returns boolean language sql immutable set search_path = '' as $$
  select case jsonb_typeof(v)
    when 'boolean' then (v #>> '{}')::boolean
    when 'number'  then (v #>> '{}')::numeric <> 0
    when 'string'  then (v #>> '{}') <> ''
    when 'object'  then true
    when 'array'   then true
    else false end
$$;
create or replace function private.bag_points(p_values jsonb, p_furnace_cap text)
returns numeric language plpgsql immutable set search_path = '' as $$
declare
  v jsonb := coalesce(p_values, '{}'::jsonb);
  total numeric := private.bag_num(v -> 'sp_general');
  sel text[] := array[]::text[]; d text; base numeric; extra numeric;
  raw_d1 numeric := 0; raw_d2 numeric := 0; raw_d3 numeric := 0; budget numeric; e1 numeric; e2 numeric; e3 numeric;
  c_open boolean; r_open boolean; g numeric; bundles numeric; spins numeric; pts numeric := 0;
begin
  if jsonb_typeof(v) <> 'object' then v := '{}'::jsonb; end if;
  foreach d in array array['d1', 'd2', 'd3'] loop
    if private.bag_truthy(v -> ('sp_general_use_' || d)) then sel := sel || d; end if;
  end loop;
  if total > 0 and cardinality(sel) > 0 then
    if (v -> 'sp_general_split_even') is distinct from 'false'::jsonb then
      base := floor(total / cardinality(sel)); extra := total - base * cardinality(sel);
      foreach d in array sel loop
        if d = 'd1' then raw_d1 := base + case when extra > 0 then 1 else 0 end;
        elsif d = 'd2' then raw_d2 := base + case when extra > 0 then 1 else 0 end;
        else raw_d3 := base + case when extra > 0 then 1 else 0 end; end if;
        if extra > 0 then extra := extra - 1; end if;
      end loop;
    else
      if 'd1' = any(sel) then raw_d1 := greatest(0, private.bag_num(v -> 'sp_general_alloc_d1')); end if;
      if 'd2' = any(sel) then raw_d2 := greatest(0, private.bag_num(v -> 'sp_general_alloc_d2')); end if;
      if 'd3' = any(sel) then raw_d3 := greatest(0, private.bag_num(v -> 'sp_general_alloc_d3')); end if;
    end if;
  end if;
  budget := total;
  e1 := least(raw_d1, budget); budget := budget - e1;
  e2 := least(raw_d2, budget); budget := budget - e2;
  e3 := least(raw_d3, budget);

  c_open := not (private.bag_truthy(v -> 'd1_furnace') and (v -> 'd1_furnace') = to_jsonb(p_furnace_cap)
                 and private.bag_truthy(v -> 'd1_war_academy_maxed'));
  r_open := not (private.bag_truthy(v -> 'd2_war_academy_research_maxed') and private.bag_truthy(v -> 'd2_tech_research_maxed'));
  if c_open then
    pts := pts + (private.bag_num(v -> 'd1_construction') + e1) * 30 + private.bag_num(v -> 'd1_fire_crystals') * 2000;
  end if;
  pts := pts + private.bag_num(v -> 'd1_charm_guide') * 70 + private.bag_num(v -> 'd1_charm_design') * 70;
  if r_open then pts := pts + (private.bag_num(v -> 'd2_research') + e2) * 30; end if;
  pts := pts + private.bag_num(v -> 'd2_fire_crystal_shards') * 1000 + private.bag_num(v -> 'd2_expert_sigils') * 6000
             + private.bag_num(v -> 'd2_books_of_knowledge') * 60 + private.bag_num(v -> 'd2_hero_rare_shards') * 350
             + private.bag_num(v -> 'd2_hero_epic_shards') * 1220 + private.bag_num(v -> 'd2_hero_mythic_shards') * 3040
             + private.bag_num(v -> 'd3_stamina_cans') * 12000;
  g := private.bag_num(v -> 'd3_lucky_wheels');
  if g > 0 then
    bundles := floor(g / 13500);
    spins := least(bundles * 10 + floor((g - bundles * 13500) / 1500), 150);
    pts := pts + spins * 8000;
  end if;
  pts := pts + (private.bag_num(v -> 'sp_troop_train') + e3) * 30
             + private.bag_num(v -> 'd4_t1') * 72 + private.bag_num(v -> 'd4_t2') * 71 + private.bag_num(v -> 'd4_t3') * 70
             + private.bag_num(v -> 'd4_t4') * 67 + private.bag_num(v -> 'd4_t5') * 63 + private.bag_num(v -> 'd4_t6') * 57
             + private.bag_num(v -> 'd4_t7') * 50 + private.bag_num(v -> 'd4_t8') * 40 + private.bag_num(v -> 'd4_t9') * 30
             + private.bag_num(v -> 'd5_adv_wild_marks') * 15000 + private.bag_num(v -> 'd5_common_wild_marks') * 1150
             + private.bag_num(v -> 'd5_mithril') * 144000 + private.bag_num(v -> 'd5_essence_stones') * 4000
             + private.bag_num(v -> 'd5_widgets') * 8000;
  return pts;
end $$;

-- -----------------------------------------------------------------------------
-- 7. Alliance dashboard data. Leaders, officers, the Owner and administrators
-- get the full roster; other active members of the alliance get names, ranks
-- and bag submission status only (no Gamer IDs, statuses or bag contents).
-- -----------------------------------------------------------------------------
create or replace function public.alliance_overview(p_alliance_id uuid, p_event_id uuid)
returns table (user_id uuid, ingame_name text, gamer_id text, game_rank text, farm_account boolean,
               alliance_role text, account_status text, bag_status text, bag_submitted_at timestamptz, manage text, version int,
               can_view_bag boolean)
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
           case when v_full then p.version end,
           b.submitted is not null and v_full and private.can_read_bag(p.user_id)
      from public.core_profiles p
      left join public.core_alliance_roles r on r.user_id = p.user_id and r.alliance_id = p_alliance_id
      left join public.svs_bags b on b.user_id = p.user_id and b.event_id = p_event_id
     where p.account_class = 'state_member'
       and (p.alliance_id = p_alliance_id
            or (v_full and p.account_status = 'pending' and p.requested_alliance_id = p_alliance_id))
       and (v_full or p.account_status = 'active')
     order by p.ingame_name;
end $$;

-- Registration approvals. Owner/administrators: any alliance (as before).
-- Verified R5 leader: registrations requesting their own alliance; approval
-- places the member in that alliance only. R4 officers and unverified R5s
-- cannot decide. No privilege is ever granted by approval. Every decision is
-- audited by the profile audit trigger (status, alliance, approver, reason).
create or replace function public.core_decide_member(p_user_id uuid, p_approve boolean, p_expected_version int,
  p_alliance_id uuid default null, p_reason text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare v_p public.core_profiles%rowtype; v_leader boolean := false; v_my uuid; v_dest uuid;
begin
  perform private.lock_authority();
  perform 1 from public.core_profiles where user_id = p_user_id for update;
  if private.is_admin() then
    perform private.require_account_action(p_user_id);
  else
    select m.alliance_id into v_my from private.my_alliance_role() m where m.role = 'leader';
    if v_my is null or not exists (select 1 from public.core_profiles where user_id = p_user_id and requested_alliance_id = v_my) then
      perform private.fail('Only administrators or the verified R5 of the requested alliance can decide this registration.', '42501');
    end if;
    if p_approve and p_alliance_id is not null and p_alliance_id <> v_my then
      perform private.fail('You can only approve members into your own alliance.', '42501');
    end if;
    v_leader := true;
  end if;
  if not p_approve then perform private.require_reason(p_reason); end if;
  perform private.set_context(coalesce(nullif(btrim(coalesce(p_reason, '')), ''),
    case when p_approve then 'Registration approved' else 'Registration rejected' end
    || case when v_leader then ' (alliance R5)' else '' end));
  select * into v_p from public.core_profiles where user_id = p_user_id for update;
  if v_p.account_class <> 'state_member' or v_p.account_status <> 'pending' then
    perform private.fail('Only pending State 3915 member registrations can be decided.');
  end if;
  -- The effective destination (the leader's own alliance, or the alliance an
  -- administrator chose) must be active; locked so it cannot be deactivated
  -- before this approval commits.
  v_dest := case when v_leader then v_my else p_alliance_id end;
  if p_approve and v_dest is not null then
    perform 1 from public.core_alliances a where a.id = v_dest and a.active for share;
    if not found then perform private.fail('Unknown or inactive alliance.'); end if;
    perform private.require_neutral_assignment(p_user_id, v_dest, true);
  end if;
  update public.core_profiles set
    account_status = case when p_approve then 'active' else 'rejected' end::public.core_account_status,
    alliance_id = case when p_approve then v_dest else alliance_id end,
    approved_at = case when p_approve then now() end,
    approved_by = case when p_approve then auth.uid() end,
    status_reason = p_reason, status_changed_at = now(), status_changed_by = auth.uid(),
    version = p_expected_version
  where user_id = p_user_id;
end $$;

-- Aggregate statistics: one definition used by every dashboard view.
--   active_members  = active State members whose verified alliance is this one
--   pending_members = pending registrations that requested this alliance
--   submitted / farm_accounts / est_points count active members only.
-- Visible to every active member of the alliance, its leadership, the Owner
-- and administrators (aggregates only, never individual bags).
create or replace function public.alliance_stats(p_alliance_id uuid, p_event_id uuid)
returns table (active_members int, pending_members int, bags_submitted int, completion_pct int,
               farm_accounts int, r4_admins int, est_points numeric)
language plpgsql stable security definer set search_path = '' as $$
declare v_cap text;
begin
  if not (private.is_admin() or private.manages_alliance(p_alliance_id)
          or coalesce(private.is_member() and private.my_alliance() = p_alliance_id, false)) then
    perform private.fail('You can only view your own alliance.', '42501');
  end if;
  select max_furnace_level into v_cap from public.core_state_settings;
  return query
    with act as (
      select p.user_id, p.farm_account, b.submitted
        from public.core_profiles p
        left join public.svs_bags b on b.user_id = p.user_id and b.event_id = p_event_id
       where p.account_class = 'state_member' and p.account_status = 'active' and p.alliance_id = p_alliance_id)
    select (select count(*) from act)::int,
           (select count(*) from public.core_profiles p where p.account_class = 'state_member'
              and p.account_status = 'pending' and p.requested_alliance_id = p_alliance_id)::int,
           (select count(*) from act where submitted is not null)::int,
           (select case when count(*) = 0 then 0 else round(100.0 * count(*) filter (where submitted is not null) / count(*)) end from act)::int,
           (select count(*) from act where farm_account)::int,
           (select count(*) from public.core_alliance_roles r join act on act.user_id = r.user_id
             where r.role = 'officer' and r.alliance_id = p_alliance_id)::int,
           coalesce((select sum(private.bag_points(submitted -> 'values', coalesce(v_cap, 'FC10'))) from act where submitted is not null), 0);
end $$;

-- -----------------------------------------------------------------------------
-- 7b. Gamer ID correction (Edge Function admin-correct-gamer-id, service role).
-- Compare-and-swap: the profile must still have p_expected_gamer_id, and the
-- login must currently match either the expected or the new Gamer ID (so a
-- correction can never start while another one has left the login and the
-- profile out of step; the same call also performs the automatic rollback).
-- -----------------------------------------------------------------------------
-- Every correction is tracked until its login change is confirmed. At most one
-- open correction per account (concurrent requests get a conflict).
create table private.gamer_id_corrections (
  id            bigserial primary key,
  target        uuid not null references public.core_profiles(user_id) on delete cascade,
  old_gamer_id  text not null,
  new_gamer_id  text not null,
  actor         uuid not null,
  status        text not null default 'pending' check (status in ('pending', 'completed', 'rolled_back', 'needs_review', 'resolved')),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);
create unique index gamer_id_corrections_one_open on private.gamer_id_corrections (target) where status in ('pending', 'needs_review');
revoke all on private.gamer_id_corrections from public, anon, authenticated, service_role;
revoke all on sequence private.gamer_id_corrections_id_seq from public, anon, authenticated, service_role;

create or replace function public.core_svc_correct_gamer_id(p_actor uuid, p_target uuid,
  p_expected_gamer_id text, p_new_gamer_id text, p_reason text)
returns table (correction_id bigint, new_login text) language plpgsql security definer set search_path = '' as $$
declare v_domain text; v_cur text; v_email text; v_id bigint;
begin
  perform 1 from public.core_admins where user_id = p_actor for share;   -- authorization checked after the lock
  if not private.is_admin_uid(p_actor) then perform private.fail('Only administrators can correct Gamer IDs.', '42501'); end if;
  if not private.can_act_on_account(p_actor, p_target) then perform private.fail('This account is protected.', '42501'); end if;
  perform private.require_reason(p_reason);
  if coalesce(p_new_gamer_id, '') !~ '^[0-9]{1,20}$' then perform private.fail('Gamer ID must be digits only.'); end if;
  select login_domain into v_domain from public.core_site_settings;
  select gamer_id into v_cur from public.core_profiles where user_id = p_target for update;
  if not found then perform private.fail('Account not found.'); end if;
  if exists (select 1 from private.gamer_id_corrections c where c.target = p_target and c.status in ('pending', 'needs_review')) then
    perform private.fail('conflict: another Gamer ID correction of this account is in progress or awaiting Owner review', 'PT409');
  end if;
  if v_cur is distinct from p_expected_gamer_id then
    perform private.fail('conflict: this Gamer ID was changed by someone else; reload and try again', 'PT409');
  end if;
  if p_new_gamer_id = v_cur then perform private.fail('That is already the Gamer ID.'); end if;
  select lower(email) into v_email from auth.users where id = p_target for update;
  if v_email is distinct from v_cur || '@' || v_domain then
    perform private.fail('The login and Gamer ID of this account do not match; the Owner must review it first.', 'PT409');
  end if;
  if exists (select 1 from public.core_profiles where gamer_id = p_new_gamer_id)
     or exists (select 1 from auth.users where lower(email) = p_new_gamer_id || '@' || v_domain) then
    perform private.fail('That Gamer ID is already registered.');
  end if;
  perform private.set_context(p_reason);
  update public.core_profiles set gamer_id = p_new_gamer_id, version = version where user_id = p_target;
  insert into private.gamer_id_corrections (target, old_gamer_id, new_gamer_id, actor)
    values (p_target, v_cur, p_new_gamer_id, p_actor) returning id into v_id;
  correction_id := v_id; new_login := p_new_gamer_id || '@' || v_domain; return next;
end $$;

-- Closes an open correction after the login change (Edge Function, service role):
--   'completed'    only if profile and login both carry the new Gamer ID;
--   'rollback'     only if the login is confirmed still on the old Gamer ID: the
--                  profile returns to it (no actor permission needed — it only
--                  undoes this exact pending change; audited);
--   'needs_review' when the outcome is unknown: nothing is changed and the
--                  account stays blocked until the Owner resolves it.
create or replace function public.core_svc_finish_gamer_id(p_correction bigint, p_outcome text)
returns text language plpgsql security definer set search_path = '' as $$
declare c private.gamer_id_corrections; v_domain text; v_cur text; v_email text;
begin
  select * into c from private.gamer_id_corrections where id = p_correction for update;
  if not found or c.status <> 'pending' then perform private.fail('No open correction with that number.'); end if;
  select login_domain into v_domain from public.core_site_settings;
  select gamer_id into v_cur from public.core_profiles where user_id = c.target for update;
  select lower(email) into v_email from auth.users where id = c.target for update;
  if p_outcome = 'completed' then
    if v_cur is distinct from c.new_gamer_id or v_email is distinct from c.new_gamer_id || '@' || v_domain then
      perform private.fail('The login change is not confirmed.');
    end if;
    update private.gamer_id_corrections set status = 'completed', updated_at = now() where id = c.id;
  elsif p_outcome = 'rollback' then
    if v_cur is distinct from c.new_gamer_id or v_email is distinct from c.old_gamer_id || '@' || v_domain then
      perform private.fail('Rollback refused: the account is not in the expected state.');
    end if;
    perform private.set_context('Automatic rollback: the login could not be updated');
    update public.core_profiles set gamer_id = c.old_gamer_id, version = version where user_id = c.target;
    update private.gamer_id_corrections set status = 'rolled_back', updated_at = now() where id = c.id;
  elsif p_outcome = 'needs_review' then
    update private.gamer_id_corrections set status = 'needs_review', updated_at = now() where id = c.id;
  else
    perform private.fail('Unknown outcome.');
  end if;
  return p_outcome;
end $$;

-- Current Gamer ID and login of an account, for the correction Edge Function.
-- Authorization is checked BEFORE anything is read; every refusal (not an
-- administrator, protected account, unknown account) gives the same answer,
-- so the endpoint cannot be used to discover accounts.
create or replace function public.core_svc_gamer_id_state(p_actor uuid, p_target uuid)
returns table (gamer_id text, login text, consistent boolean)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not coalesce(private.is_admin_uid(p_actor) and private.can_act_on_account(p_actor, p_target)
                  and exists (select 1 from public.core_profiles p where p.user_id = p_target), false) then
    perform private.fail('Not allowed.', '42501');
  end if;
  return query
    select p.gamer_id, lower(u.email)::text, lower(u.email) is not distinct from p.gamer_id || '@' || s.login_domain
      from public.core_profiles p left join auth.users u on u.id = p.user_id cross join public.core_site_settings s
     where p.user_id = p_target;
end $$;

-- Owner recovery for an account left with a login that differs from its Gamer
-- ID (interrupted or failed correction). Run in the Supabase SQL Editor (only
-- the Owner has dashboard access); not callable from the website or the API.
-- Aligns the profile to the login, which is the credential the player signs in
-- with; nothing in Auth is changed. Audited with the reason.
--   select * from private.login_mismatch_report();
--   select private.owner_resolve_login_mismatch('<user id>', '<reason>');
create or replace function private.login_mismatch_report()
returns table (user_id uuid, ingame_name text, gamer_id text, login text, issue text, correction_started_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select p.user_id, p.ingame_name, p.gamer_id, u.email::text,
         case when lower(u.email) is distinct from p.gamer_id || '@' || s.login_domain then 'login does not match Gamer ID'
              else 'correction not confirmed (' || c.status || ')' end,
         c.created_at
    from public.core_profiles p left join auth.users u on u.id = p.user_id cross join public.core_site_settings s
    left join private.gamer_id_corrections c on c.target = p.user_id and c.status in ('pending', 'needs_review')
   where lower(u.email) is distinct from p.gamer_id || '@' || s.login_domain
      or c.status = 'needs_review' or (c.status = 'pending' and c.created_at < now() - interval '2 minutes')
$$;
create or replace function private.owner_resolve_login_mismatch(p_target uuid, p_reason text)
returns text language plpgsql security definer set search_path = '' as $$
declare v_email text; v_domain text; v_local text; v_cur text; v_open timestamptz;
begin
  perform private.require_reason(p_reason);
  select login_domain into v_domain from public.core_site_settings;
  select gamer_id into v_cur from public.core_profiles where user_id = p_target for update;
  if not found then perform private.fail('Account not found.'); end if;
  select lower(email) into v_email from auth.users where id = p_target for update;
  if v_email is null then perform private.fail('This account has no login.'); end if;
  -- A login change requested shortly before may still be applied late by Auth.
  -- Resolve only once that window has passed, so the outcome is final.
  select max(created_at) into v_open from private.gamer_id_corrections
   where target = p_target and status in ('pending', 'needs_review');
  if v_open is not null and v_open > now() - interval '10 minutes' then
    perform private.fail('A delayed login change may still arrive for this account. Wait until '
      || to_char((v_open + interval '10 minutes') at time zone 'UTC', 'HH24:MI') || ' UTC, then run the report and this step again.');
  end if;
  if v_email = v_cur || '@' || v_domain then
    -- Already consistent (e.g. a delayed login change completed): just close open corrections.
    if exists (select 1 from private.gamer_id_corrections where target = p_target and status in ('pending', 'needs_review')) then
      perform private.set_context('Owner login recovery: ' || btrim(p_reason));
      update private.gamer_id_corrections set status = 'resolved', updated_at = now()
       where target = p_target and status in ('pending', 'needs_review');
      return v_cur;
    end if;
    perform private.fail('Login and Gamer ID already match.');
  end if;
  if right(v_email, char_length(v_domain) + 1) <> '@' || v_domain then perform private.fail('The login is not a website login address.'); end if;
  v_local := left(v_email, char_length(v_email) - char_length(v_domain) - 1);
  if v_local !~ '^[0-9]{1,20}$' then perform private.fail('The login does not contain a valid Gamer ID.'); end if;
  if exists (select 1 from public.core_profiles where gamer_id = v_local and user_id <> p_target) then
    perform private.fail('Another account already uses that Gamer ID.');
  end if;
  perform private.set_context('Owner login recovery: ' || btrim(p_reason));
  update public.core_profiles set gamer_id = v_local, version = version where user_id = p_target;
  update private.gamer_id_corrections set status = 'resolved', updated_at = now()
   where target = p_target and status in ('pending', 'needs_review');
  return v_local;
end $$;

-- Owner check: accounts whose login does not match their Gamer ID.
create or replace function public.core_login_mismatches()
returns table (user_id uuid, gamer_id text, login text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.is_owner() then perform private.fail('Only the Owner can do this.', '42501'); end if;
  return query select p.user_id, p.gamer_id, u.email::text
    from public.core_profiles p join auth.users u on u.id = p.user_id
    cross join public.core_site_settings s
   where lower(u.email) is distinct from p.gamer_id || '@' || s.login_domain;
end $$;


-- -----------------------------------------------------------------------------
-- 9. Existing administrative paths brought under the same protections
--    * require_account_action (used by account status, reclassification,
--      profile and approval functions), core_set_member_alliance and
--      core_edit_member_details: caller's authority and the target are locked
--      first; every permission check runs after the locks.
--    * Older SVS bag store (svs_bag_items; unused by the website): same privacy
--      as svs_bags. Read: player, Owner, alliance leadership. Edit by others:
--      Owner only. Projected points of another player: same rule.
--    * core_svc_authorize_gamer_id_correction (superseded by
--      core_svc_correct_gamer_id) can no longer be called by anyone.
-- -----------------------------------------------------------------------------
create or replace function private.require_account_action(p_target uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  -- Lock the caller's authority and the target first; check only after the locks.
  perform private.lock_authority();
  perform 1 from public.core_profiles where user_id = p_target for update;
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
  perform private.lock_authority();
  perform 1 from public.core_profiles where user_id = p_user_id for update;
  if not private.is_admin() then perform private.fail('Only administrators can do this.', '42501'); end if;
  -- The Owner may set any alliance; admins may set their own and members' but not other admins'.
  if p_user_id <> auth.uid() and not private.can_act_on_account(auth.uid(), p_user_id) then
    perform private.fail('This account is protected. Only the Owner can act on administrators.', '42501');
  end if;
  perform private.require_reason(p_reason);
  perform private.set_context(p_reason);
  if p_alliance_id is not null then
    perform 1 from public.core_alliances a where a.id = p_alliance_id and a.active for share;
    if not found then perform private.fail('Unknown or inactive alliance.'); end if;
    perform private.require_neutral_assignment(p_user_id, p_alliance_id, false);
  end if;
  update public.core_profiles set alliance_id = p_alliance_id, version = p_expected_version
   where user_id = p_user_id and account_class = 'state_member';
  if not found then perform private.fail('State 3915 member account not found.'); end if;
end $$;

create or replace function public.core_edit_member_details(p_user_id uuid, p_expected_version integer, p_ingame_name text, p_current_state integer, p_alliance_id uuid, p_alliance_text text)
 returns void
 language plpgsql
 security definer
 set search_path to ''
as $function$
begin
 -- Hardened by migration 20261218000100: lock the caller's authority and the
 -- target first, then check; destination alliance locked while active.
 perform private.lock_authority();
 perform 1 from public.core_profiles where user_id = p_user_id for update;
 if p_alliance_id is not null then perform 1 from public.core_alliances where id = p_alliance_id and active for share; end if;
 perform private.require_neutral_assignment(p_user_id, p_alliance_id, false);
 if not private.is_admin() or (p_user_id is distinct from auth.uid() and not private.can_act_on_account(auth.uid(),p_user_id)) then raise exception 'Account protected' using errcode='42501'; end if;
 if p_ingame_name is null or char_length(btrim(p_ingame_name)) not between 1 and 40 or p_current_state is null or p_current_state not between 1 and 99999 then raise exception 'Invalid name or state'; end if;
 if p_alliance_id is not null and not exists(select 1 from public.core_alliances where id=p_alliance_id and active) then raise exception 'Unknown or inactive alliance'; end if;
 perform private.set_context('Administrative profile correction');
 update public.core_profiles set ingame_name=btrim(p_ingame_name),current_state=p_current_state,alliance_id=case when account_class='state_member' then p_alliance_id else alliance_id end,alliance_text=case when account_class='transfer_leader' then nullif(left(btrim(p_alliance_text),40),'') else alliance_text end,version=p_expected_version where user_id=p_user_id;
 if not found then raise exception 'Account not found'; end if;
end $function$;

create or replace function public.svs_projected_points(p_event_id uuid, p_user_id uuid default null)
returns table (day_number int, projected_points numeric)
language plpgsql stable security definer set search_path = '' as $$
declare v_user uuid := coalesce(p_user_id, auth.uid());
begin
  if v_user = auth.uid() then
    if not (private.is_member() or private.is_admin()) then
      perform private.fail('Only approved members can view projections.', '42501');
    end if;
  elsif not private.can_read_bag(v_user) then
    -- Another player's bag: the Owner and that player's alliance leadership only.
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
  if not private.is_owner() then perform private.fail('Only the Owner can edit another player''s bag.', '42501'); end if;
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

drop policy svs_bag_read on public.svs_bag_items;
create policy svs_bag_read on public.svs_bag_items for select to authenticated
  using (private.can_read_bag(user_id));

revoke execute on function public.core_svc_authorize_gamer_id_correction(uuid, uuid, text, text) from public, anon, authenticated, service_role;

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
  private.can_read_bag(uuid), private.member_manage_level(uuid), private.alliance_role_autorevoke(),
  private.bag_num(jsonb), private.bag_truthy(jsonb), private.bag_points(jsonb, text)
  from public, anon, authenticated, service_role;
grant execute on function private.my_alliance_role(), private.manages_alliance(uuid), private.can_view_member_bag(uuid),
  private.can_read_bag(uuid), private.member_manage_level(uuid) to authenticated;
revoke execute on function public.core_manage_member(uuid, int, jsonb), public.core_set_alliance_role(uuid, text),
  public.alliance_overview(uuid, uuid), public.alliance_stats(uuid, uuid), public.svs_bag_status(uuid),
  public.core_login_mismatches(), public.core_svc_correct_gamer_id(uuid, uuid, text, text, text)
  from public, anon, authenticated, service_role;
grant execute on function public.core_manage_member(uuid, int, jsonb), public.core_set_alliance_role(uuid, text),
  public.alliance_overview(uuid, uuid), public.alliance_stats(uuid, uuid), public.svs_bag_status(uuid),
  public.core_login_mismatches() to authenticated;
grant execute on function public.core_svc_correct_gamer_id(uuid, uuid, text, text, text) to service_role;
revoke execute on function public.core_svc_finish_gamer_id(bigint, text) from public, anon, authenticated, service_role;
grant execute on function public.core_svc_finish_gamer_id(bigint, text) to service_role;
revoke execute on function public.core_svc_gamer_id_state(uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function public.core_svc_gamer_id_state(uuid, uuid) to service_role;
revoke execute on function private.require_neutral_assignment(uuid, uuid, boolean) from public, anon, authenticated, service_role;
revoke execute on function private.lock_authority(), private.alliance_deactivation_revoke(),
  private.login_mismatch_report(), private.owner_resolve_login_mismatch(uuid, text)
  from public, anon, authenticated, service_role;
grant execute on function private.lock_authority() to authenticated;

commit;
