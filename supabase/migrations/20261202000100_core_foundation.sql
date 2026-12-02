-- =============================================================================
-- State 3915 — Migration 1: Core foundation
-- Accounts, profiles, Owner, global site administrators, public content, audit log.
-- Revision 5: administrators are global (no per-module toggles); transfer
-- applicants have no accounts; alliance membership is verified by admins.
-- DRAFT FOR APPROVAL. Not applied anywhere except a throwaway local test database.
-- =============================================================================

create extension if not exists pgcrypto with schema extensions;

-- Internal schema: not exposed through the Data API (only "public" is exposed).
create schema if not exists private;
revoke all on schema private from public;
grant usage on schema private to authenticated, service_role;

-- -----------------------------------------------------------------------------
-- Types
-- -----------------------------------------------------------------------------
create type public.core_account_class  as enum ('state_member', 'transfer_leader');
create type public.core_account_status as enum ('pending', 'active', 'suspended', 'rejected', 'deactivated');
create type public.core_admin_status   as enum ('active', 'suspended', 'revoked');

-- -----------------------------------------------------------------------------
-- Tables
-- -----------------------------------------------------------------------------
-- login_domain: a domain the Owner controls, used only to form login addresses
-- (<Gamer ID>@<login_domain>). No email is ever sent. Supabase Auth rejects
-- example/test domains, so it is set during Owner setup (see initialization).
create table public.core_site_settings (
  singleton          boolean primary key default true check (singleton),
  registration_open  boolean not null default false,
  login_domain       text check (
                       login_domain ~ '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$'
                       and login_domain !~ '\.(invalid|test|example|localhost|local)$'
                       and login_domain !~ '(^|\.)example\.(com|net|org)$'),
  installed_at       timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  updated_by         uuid
);
insert into public.core_site_settings default values;

create table public.core_modules (
  key         text primary key check (key ~ '^[a-z][a-z_]{1,39}$'),
  name        text not null,
  description text,
  sort_order  int  not null unique,
  enabled     boolean not null default true
);


create table public.core_owner (
  singleton      boolean primary key default true check (singleton),
  user_id        uuid not null unique references auth.users(id) on delete restrict,
  established_at timestamptz not null default now()
);

create table public.core_alliances (
  id          uuid primary key default gen_random_uuid(),
  tag         text not null check (char_length(tag) between 1 and 10),
  name        text not null check (char_length(name) between 1 and 40),
  active      boolean not null default true,
  created_at  timestamptz not null default now(),
  created_by  uuid default auth.uid(),
  updated_at  timestamptz not null default now(),
  updated_by  uuid,
  version     int not null default 1
);
create unique index core_alliances_tag_uq on public.core_alliances (lower(tag));

create table public.core_profiles (
  user_id              uuid primary key references auth.users(id) on delete restrict,
  gamer_id             text not null unique check (gamer_id ~ '^[0-9]{1,20}$'),
  ingame_name          text not null check (char_length(btrim(ingame_name)) between 1 and 40),
  current_state        int  check (current_state between 1 and 99999),
  alliance_id          uuid references public.core_alliances(id),            -- VERIFIED by an admin; used for SVS access
  requested_alliance_id uuid references public.core_alliances(id),           -- what the member chose at registration
  alliance_text        text check (alliance_text is null or char_length(alliance_text) <= 40),  -- leaders' own (other-state) alliance
  account_class        public.core_account_class  not null,
  account_status       public.core_account_status not null,
  must_change_password boolean not null default false,
  status_reason        text,
  status_changed_at    timestamptz,
  status_changed_by    uuid,
  approved_at          timestamptz,
  approved_by          uuid,
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now(),
  updated_by           uuid,
  version              int not null default 1
);
create index core_profiles_status_idx on public.core_profiles (account_class, account_status);

create table public.core_admins (
  user_id         uuid primary key references public.core_profiles(user_id) on delete restrict,
  status          public.core_admin_status not null default 'active',
  appointed_at    timestamptz not null default now(),
  appointed_by    uuid not null,
  suspended_at    timestamptz, suspended_by uuid,
  reinstated_at   timestamptz, reinstated_by uuid,
  revoked_at      timestamptz, revoked_by uuid,
  last_active_at  timestamptz,
  version         int not null default 1
);


create table public.core_audit_log (
  id             bigint generated always as identity primary key,
  occurred_at    timestamptz not null default clock_timestamp(),
  module         text not null references public.core_modules(key),
  actor_user_id  uuid,
  actor_role     text not null,
  entity_type    text not null,
  entity_id      text,
  cycle_id       uuid,
  application_id uuid,
  action         text not null,
  field          text,
  old_value      jsonb,
  new_value      jsonb,
  reason         text,
  batch_id       uuid,
  affected_user_id uuid,          -- the player whose data changed (SVS / bag / profile)
  visibility     text not null check (visibility in ('owner_only', 'admin'))
);
create index core_audit_affected_idx on public.core_audit_log (affected_user_id, occurred_at desc) where affected_user_id is not null;
create index core_audit_entity_idx on public.core_audit_log (entity_type, entity_id, occurred_at desc);
create index core_audit_actor_idx  on public.core_audit_log (actor_user_id, occurred_at desc);
create index core_audit_app_idx    on public.core_audit_log (application_id, occurred_at desc) where application_id is not null;

create table public.core_view_preferences (
  user_id    uuid not null references public.core_profiles(user_id) on delete restrict,
  view_key   text not null check (char_length(view_key) between 1 and 80),
  settings   jsonb not null default '{}'::jsonb check (pg_column_size(settings) < 32768),
  updated_at timestamptz not null default now(),
  primary key (user_id, view_key)
);

-- Public content (readable by visitors when published)
create table public.core_public_pages (
  slug       text primary key check (slug ~ '^[a-z0-9-]{1,40}$'),
  title      text not null check (char_length(title) between 1 and 120),
  body       text not null default '' check (char_length(body) <= 20000),
  published  boolean not null default false,
  updated_at timestamptz not null default now(),
  updated_by uuid,
  version    int not null default 1
);
insert into public.core_public_pages (slug, title) values ('state-info', 'State 3915');

create table public.core_announcements (
  id           uuid primary key default gen_random_uuid(),
  title        text not null check (char_length(title) between 1 and 120),
  body         text not null check (char_length(body) between 1 and 10000),
  published    boolean not null default false,
  published_at timestamptz,
  created_at   timestamptz not null default now(),
  created_by   uuid default auth.uid(),
  updated_at   timestamptz not null default now(),
  updated_by   uuid,
  version      int not null default 1
);

-- -----------------------------------------------------------------------------
-- Catalog seed: modules
-- -----------------------------------------------------------------------------
insert into public.core_modules (key, name, description, sort_order) values
  ('core',     'Website core',        'Accounts, members, alliances, public content, administration', 1),
  ('transfer', 'Transfer Management', 'Incoming transfer cycles, groups and applications', 2),
  ('svs',      'SVS Management',      'SVS schedule, bag information, scores and points', 3);

-- -----------------------------------------------------------------------------
-- Helper functions (private schema; SECURITY DEFINER; fixed search_path)
-- -----------------------------------------------------------------------------
create or replace function private.is_owner_uid(p_uid uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_uid is not null and exists (select 1 from public.core_owner o where o.user_id = p_uid)
$$;

create or replace function private.is_owner()
returns boolean language sql stable security definer set search_path = '' as $$
  select private.is_owner_uid(auth.uid())
$$;

create or replace function private.is_active_uid(p_uid uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_uid is not null and exists (
    select 1 from public.core_profiles p where p.user_id = p_uid and p.account_status = 'active')
$$;

create or replace function private.is_active_user()
returns boolean language sql stable security definer set search_path = '' as $$
  select private.is_active_uid(auth.uid())
$$;

-- The single administrative rule (Revision 5): the Owner, or an ACTIVE site
-- administrator whose account is ACTIVE. Read fresh on every call, so a
-- suspension or removal applies on the admin's next request.
create or replace function private.is_admin_uid(p_uid uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_uid is not null and (
    private.is_owner_uid(p_uid)
    or exists (
      select 1
      from public.core_admins a
      join public.core_profiles pr on pr.user_id = a.user_id and pr.account_status = 'active'
      where a.user_id = p_uid and a.status = 'active'))
$$;

create or replace function private.is_admin()
returns boolean language sql stable security definer set search_path = '' as $$
  select private.is_admin_uid(auth.uid())
$$;

-- Approved State 3915 member (private member features such as SVS).
create or replace function private.is_member()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.core_profiles p where p.user_id = auth.uid()
                  and p.account_status = 'active' and p.account_class = 'state_member')
$$;

-- The caller's VERIFIED alliance (set only by administrators).
create or replace function private.my_alliance()
returns uuid language sql stable security definer set search_path = '' as $$
  select p.alliance_id from public.core_profiles p where p.user_id = auth.uid()
     and p.account_status = 'active' and p.account_class = 'state_member'
$$;

-- Owner, or an admin who is active or suspended: protected from other admins.
create or replace function private.is_protected_account(p_target uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select private.is_owner_uid(p_target)
      or exists (select 1 from public.core_admins a where a.user_id = p_target and a.status in ('active', 'suspended'))
$$;

-- May p_actor perform an account action on p_target? Never on the Owner; never
-- on an admin unless the actor is the Owner; never on oneself.
create or replace function private.can_act_on_account(p_actor uuid, p_target uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_actor is not null and p_target is not null and p_actor <> p_target
     and not private.is_owner_uid(p_target)
     and (private.is_owner_uid(p_actor) or not private.is_protected_account(p_target))
$$;

create or replace function private.role_label_uid(p_uid uuid)
returns text language sql stable security definer set search_path = '' as $$
  select case
    when p_uid is null then 'system'
    when private.is_owner_uid(p_uid) then 'owner'
    when exists (select 1 from public.core_admins a where a.user_id = p_uid and a.status = 'active') then 'admin'
    else coalesce((select p.account_class::text from public.core_profiles p where p.user_id = p_uid), 'unknown')
  end
$$;

create or replace function private.fail(p_message text, p_code text default 'P0001')
returns void language plpgsql as $$
begin
  raise exception using message = p_message, errcode = p_code;
end $$;

-- Every audit write goes through here. Optional transaction-local context
-- (app.batch_id, app.reason) is set by the checked functions.
create or replace function private.audit(
  p_module text, p_entity_type text, p_entity_id text, p_action text,
  p_field text default null, p_old jsonb default null, p_new jsonb default null,
  p_reason text default null, p_visibility text default 'admin',
  p_cycle_id uuid default null, p_application_id uuid default null,
  p_actor uuid default null, p_affected_user uuid default null)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := coalesce(p_actor, auth.uid());
  v_batch text := nullif(current_setting('app.batch_id', true), '');
  v_reason text := coalesce(p_reason, nullif(current_setting('app.reason', true), ''));
begin
  insert into public.core_audit_log(module, actor_user_id, actor_role, entity_type, entity_id,
    cycle_id, application_id, action, field, old_value, new_value, reason, batch_id,
    affected_user_id, visibility)
  values (p_module, v_actor, private.role_label_uid(v_actor), p_entity_type, p_entity_id,
    p_cycle_id, p_application_id, p_action, p_field, p_old, p_new, v_reason,
    v_batch::uuid, p_affected_user, p_visibility);
end $$;

create or replace function private.set_context(p_reason text default null, p_batch uuid default null)
returns void language sql as $$
  select set_config('app.reason', coalesce(p_reason, ''), true),
         set_config('app.batch_id', coalesce(p_batch::text, ''), true);
$$;

create or replace function private.require_reason(p_reason text)
returns void language plpgsql as $$
begin
  if p_reason is null or char_length(btrim(p_reason)) < 10 then
    perform private.fail('A reason of at least 10 characters is required.', 'P0001');
  end if;
end $$;

-- -----------------------------------------------------------------------------
-- Guard triggers
-- -----------------------------------------------------------------------------

-- Owner row: immutable for every role, including service_role.
create or replace function private.core_owner_guard()
returns trigger language plpgsql as $$
begin
  if tg_op = 'INSERT' then
    if exists (select 1 from public.core_owner) then
      perform private.fail('The Owner is already established.');
    end if;
    return new;
  end if;
  perform private.fail('The Owner record cannot be changed or removed.');
  return null;
end $$;
create trigger core_owner_guard_row before insert or update or delete on public.core_owner
  for each row execute function private.core_owner_guard();
create trigger core_owner_guard_truncate before truncate on public.core_owner
  for each statement execute function private.core_owner_guard();

-- Site settings: the login domain is fixed once any account exists (changing it
-- would break every login); registration cannot open before the Owner exists.
create or replace function private.core_site_settings_guard()
returns trigger language plpgsql as $$
begin
  if new.login_domain is distinct from old.login_domain
     and exists (select 1 from public.core_profiles) then
    perform private.fail('The login domain cannot change once accounts exist.');
  end if;
  if new.installed_at <> old.installed_at then
    perform private.fail('installed_at is permanent.');
  end if;
  if new.registration_open and not old.registration_open
     and (not exists (select 1 from public.core_owner) or new.login_domain is null) then
    perform private.fail('Registration cannot open before the Owner and login domain are set.');
  end if;
  return new;
end $$;

-- Audit log: append-only for every application-level role.
create or replace function private.audit_log_guard()
returns trigger language plpgsql as $$
begin
  perform private.fail('Audit entries cannot be changed or removed.');
  return null;
end $$;
create trigger core_site_settings_guard before update on public.core_site_settings
  for each row execute function private.core_site_settings_guard();
create trigger core_site_settings_no_delete before delete or truncate on public.core_site_settings
  for each statement execute function private.audit_log_guard();

create trigger core_audit_no_update before update or delete on public.core_audit_log
  for each row execute function private.audit_log_guard();
create trigger core_audit_no_truncate before truncate on public.core_audit_log
  for each statement execute function private.audit_log_guard();

-- Generic optimistic-concurrency + bookkeeping trigger for tables with
-- "version", "updated_at", "updated_by". A writer must send the version it
-- loaded; a mismatch raises HTTP 409 (SQLSTATE PT409).
create or replace function private.bump_version()
returns trigger language plpgsql as $$
begin
  if new.version is distinct from old.version then
    perform private.fail('conflict: this record was changed by someone else; reload and try again', 'PT409');
  end if;
  new.version := old.version + 1;
  new.updated_at := clock_timestamp();
  new.updated_by := auth.uid();
  return new;
end $$;

-- Profiles: SECURITY INVOKER on purpose, so current_user tells us whether the
-- write came straight from the API (role "authenticated") or from a vetted
-- SECURITY DEFINER function (owner role).
create or replace function private.core_profiles_guard()
returns trigger language plpgsql as $$
declare
  v_direct boolean := current_user in ('authenticated', 'anon');
begin
  if new.user_id <> old.user_id or new.created_at <> old.created_at then
    perform private.fail('Account identity fields cannot be changed.');
  end if;

  -- The Owner's identity, class and status are fixed for every role.
  if private.is_owner_uid(old.user_id) and (
       new.gamer_id <> old.gamer_id or new.account_class <> old.account_class
    or new.account_status <> old.account_status) then
    perform private.fail('The Owner account cannot be modified this way.');
  end if;

  if v_direct then
    if old.user_id <> auth.uid() then
      perform private.fail('You can only edit your own profile.');
    end if;
    -- Members may change only their in-game name. Alliance affiliation is
    -- verified and set by administrators (it controls SVS visibility).
    if new.alliance_id is distinct from old.alliance_id
       or new.requested_alliance_id is distinct from old.requested_alliance_id
       or new.alliance_text is distinct from old.alliance_text
       or new.current_state is distinct from old.current_state then
      perform private.fail('Alliance and state are verified by administrators. Ask an administrator to change them.', '42501');
    end if;
    if new.gamer_id <> old.gamer_id
       or new.account_class <> old.account_class
       or new.account_status <> old.account_status
       or new.must_change_password <> old.must_change_password
       or new.status_reason is distinct from old.status_reason
       or new.status_changed_at is distinct from old.status_changed_at
       or new.status_changed_by is distinct from old.status_changed_by
       or new.approved_at is distinct from old.approved_at
       or new.approved_by is distinct from old.approved_by then
      perform private.fail('That field can only be changed by an administrator.');
    end if;
  end if;
  return new;
end $$;
create trigger core_profiles_guard before update on public.core_profiles
  for each row execute function private.core_profiles_guard();
create trigger core_profiles_version before update on public.core_profiles
  for each row execute function private.bump_version();

create trigger core_alliances_version before update on public.core_alliances
  for each row execute function private.bump_version();

-- Field-level audit. Args: module, entity type, visibility.
create or replace function private.audit_row_changes()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_module text := tg_argv[0];
  v_entity text := tg_argv[1];
  v_vis    text := coalesce(nullif(tg_argv[2], ''), 'admin');
  v_skip   text[] := array['version', 'updated_at', 'updated_by'];
  v_old    jsonb;
  v_new    jsonb := to_jsonb(new);
  v_key    text;
  v_id     text := coalesce(v_new ->> 'id', v_new ->> 'user_id', v_new ->> 'slug');
  v_aff    uuid := case when v_entity = 'profile' then (v_new ->> 'user_id')::uuid end;
begin
  if tg_op = 'INSERT' then
    perform private.audit(v_module, v_entity, v_id, 'create', null, null, v_new, null, v_vis, null, null, null, v_aff);
    return new;
  end if;
  v_old := to_jsonb(old);
  for v_key in select jsonb_object_keys(v_new) loop
    if v_key <> all (v_skip) and (v_new -> v_key) is distinct from (v_old -> v_key) then
      perform private.audit(v_module, v_entity, v_id, 'update', v_key, v_old -> v_key, v_new -> v_key,
                            null, v_vis, null, null, null, v_aff);
    end if;
  end loop;
  return new;
end $$;

create trigger core_profiles_audit after insert or update on public.core_profiles
  for each row execute function private.audit_row_changes('core', 'profile', 'admin');
create trigger core_alliances_audit after insert or update on public.core_alliances
  for each row execute function private.audit_row_changes('core', 'alliance', 'admin');
create trigger core_pages_audit after insert or update on public.core_public_pages
  for each row execute function private.audit_row_changes('core', 'public_page', 'admin');
create trigger core_announcements_audit after insert or update on public.core_announcements
  for each row execute function private.audit_row_changes('core', 'announcement', 'admin');
create trigger core_pages_version before update on public.core_public_pages
  for each row execute function private.bump_version();
create trigger core_announcements_version before update on public.core_announcements
  for each row execute function private.bump_version();

-- Administrators and their permissions: Owner-only history.
create trigger core_admins_audit after insert or update on public.core_admins
  for each row execute function private.audit_row_changes('core', 'admin', 'owner_only');

create or replace function private.core_admins_guard()
returns trigger language plpgsql as $$
begin
  if private.is_owner_uid(new.user_id) then
    perform private.fail('The Owner cannot be listed as an administrator.');
  end if;
  return new;
end $$;
create trigger core_admins_guard before insert or update on public.core_admins
  for each row execute function private.core_admins_guard();

-- -----------------------------------------------------------------------------
-- Registration: profile creation on sign-up (classification decided here)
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

create trigger on_auth_user_created after insert on auth.users
  for each row execute function private.handle_new_auth_user();

-- -----------------------------------------------------------------------------
-- Owner initialization (database-owner only; not callable from the API)
-- -----------------------------------------------------------------------------
-- Run once, by you, in the Supabase SQL editor, after creating the Owner login
-- in Authentication -> Users. Every condition below must hold or nothing happens.
create or replace function private.initialize_owner(p_user_id uuid, p_gamer_id text, p_ingame_name text,
  p_state int default 3915)
returns text language plpgsql security definer set search_path = '' as $$
declare
  v_set   public.core_site_settings%rowtype;
  v_user  record;
  v_users int;
begin
  if exists (select 1 from public.core_owner) then
    perform private.fail('The Owner is already established.');
  end if;
  select * into v_set from public.core_site_settings;
  if v_set.login_domain is null then
    perform private.fail('Set the login domain first: select private.set_login_domain(''your-domain'');');
  end if;
  if v_set.registration_open then
    perform private.fail('Registration must be closed during Owner setup.');
  end if;
  if p_gamer_id !~ '^[0-9]{1,20}$' then
    perform private.fail('Gamer ID must be digits only.');
  end if;
  if exists (select 1 from public.core_profiles) then
    perform private.fail('Other accounts already exist. Stop and investigate before continuing.');
  end if;

  select count(*) into v_users from auth.users;
  if v_users <> 1 then
    perform private.fail(format('Expected exactly one login (the Owner''s); found %s. Stop and investigate.', v_users));
  end if;
  select u.id, lower(u.email) as email, u.email_confirmed_at, u.created_at,
         coalesce(u.raw_user_meta_data, '{}'::jsonb) as meta
    into v_user from auth.users u where u.id = p_user_id;
  if v_user.id is null then
    perform private.fail('No login with that User UID.');
  end if;
  if v_user.email <> p_gamer_id || '@' || v_set.login_domain then
    perform private.fail('That login''s address does not match the Gamer ID and login domain.');
  end if;
  if v_user.email_confirmed_at is null then
    perform private.fail('Create the login with "Auto Confirm User" on.');
  end if;
  if v_user.created_at < v_set.installed_at then
    perform private.fail('That login was created before the database was set up. Stop and investigate.');
  end if;
  if v_user.meta ? 'gamer_id' then
    perform private.fail('That login came through the sign-up form, not the dashboard. Stop and investigate.');
  end if;

  insert into public.core_profiles (user_id, gamer_id, ingame_name, current_state,
    account_class, account_status, approved_at, status_changed_at)
  values (p_user_id, p_gamer_id, btrim(p_ingame_name), p_state, 'state_member', 'active', now(), now());
  insert into public.core_owner (user_id) values (p_user_id);
  perform private.audit('core', 'owner', p_user_id::text, 'owner_established', null, null,
    jsonb_build_object('gamer_id', p_gamer_id, 'ingame_name', p_ingame_name), 'Initial Owner setup',
    'owner_only', null, null, p_user_id, p_user_id);
  return format('Owner established: %s (%s). Registration remains closed.', btrim(p_ingame_name), p_gamer_id);
end $$;

create or replace function private.set_login_domain(p_domain text)
returns text language plpgsql security definer set search_path = '' as $$
begin
  update public.core_site_settings set login_domain = lower(btrim(p_domain)), updated_at = now();
  return 'Login domain set to ' || lower(btrim(p_domain));
end $$;

-- Owner recovery: only from the Supabase SQL editor (database owner role).
-- Sets a random one-time password (returned once), signs the Owner out
-- everywhere, optionally removes two-factor devices, and records it.
create or replace function private.owner_recovery(p_reason text, p_reset_two_factor boolean default false)
returns text language plpgsql security definer set search_path = '' as $$
declare
  v_uid  uuid;
  v_temp text;
  v_mfa  int := 0;
begin
  perform private.require_reason(p_reason);
  select user_id into v_uid from public.core_owner;
  if v_uid is null then perform private.fail('No Owner is established.'); end if;

  v_temp := translate(encode(extensions.gen_random_bytes(18), 'base64'), '+/=', 'xyz');
  update auth.users set encrypted_password = extensions.crypt(v_temp, extensions.gen_salt('bf', 10)),
         updated_at = now()
   where id = v_uid;
  delete from auth.sessions where user_id = v_uid;
  update auth.refresh_tokens set revoked = true where user_id = v_uid::text and not coalesce(revoked, false);
  if p_reset_two_factor then
    delete from auth.mfa_factors where user_id = v_uid;
    get diagnostics v_mfa = row_count;
  end if;
  update public.core_profiles set must_change_password = true, version = version where user_id = v_uid;
  perform private.audit('core', 'owner', v_uid::text, 'owner_recovery', null, null,
    jsonb_build_object('two_factor_removed', v_mfa), p_reason, 'owner_only', null, null, v_uid, v_uid);
  return 'Temporary password (shown once; change it at next sign-in): ' || v_temp;
end $$;

-- -----------------------------------------------------------------------------
-- Owner-only administration RPCs
-- -----------------------------------------------------------------------------
create or replace function private.require_owner()
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_owner() then
    perform private.fail('Only the Owner can do this.', '42501');
  end if;
end $$;

create or replace function public.core_find_account(p_gamer_id text)
returns table (user_id uuid, gamer_id text, ingame_name text, account_class public.core_account_class,
               account_status public.core_account_status, admin_status public.core_admin_status, is_owner boolean)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_owner();
  return query
    select p.user_id, p.gamer_id, p.ingame_name, p.account_class, p.account_status, a.status,
           private.is_owner_uid(p.user_id)
    from public.core_profiles p
    left join public.core_admins a on a.user_id = p.user_id
    where p.gamer_id = btrim(p_gamer_id);
end $$;

-- Appointing a site administrator grants full operational access (Revision 5).
create or replace function public.core_appoint_admin(p_user_id uuid, p_reason text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare v_existing public.core_admins%rowtype;
begin
  perform private.require_owner();
  perform private.set_context(p_reason);
  if private.is_owner_uid(p_user_id) then
    perform private.fail('The Owner cannot be appointed as an administrator.');
  end if;
  if not exists (select 1 from public.core_profiles p where p.user_id = p_user_id
                  and p.account_status = 'active' and p.account_class = 'state_member') then
    perform private.fail('Only an approved, active State 3915 member can be appointed.');
  end if;
  select * into v_existing from public.core_admins where user_id = p_user_id for update;
  if found and v_existing.status <> 'revoked' then
    perform private.fail('This account is already an administrator.');
  end if;
  if found then
    update public.core_admins set status = 'active', appointed_at = now(), appointed_by = auth.uid(),
           suspended_at = null, suspended_by = null, revoked_at = null, revoked_by = null
     where user_id = p_user_id;
  else
    insert into public.core_admins (user_id, appointed_by) values (p_user_id, auth.uid());
  end if;
end $$;

create or replace function private.change_admin_status(p_user_id uuid, p_from public.core_admin_status[],
  p_to public.core_admin_status, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_status public.core_admin_status;
begin
  perform private.require_owner();
  perform private.require_reason(p_reason);
  perform private.set_context(p_reason);
  select status into v_status from public.core_admins where user_id = p_user_id for update;
  if not found then
    perform private.fail('Not an administrator.');
  end if;
  if v_status <> all (p_from) then
    perform private.fail(format('Cannot change an administrator from %s to %s.', v_status, p_to));
  end if;
  update public.core_admins set
    status        = p_to,
    suspended_at  = case when p_to = 'suspended' then now() else suspended_at end,
    suspended_by  = case when p_to = 'suspended' then auth.uid() else suspended_by end,
    reinstated_at = case when p_to = 'active' then now() else reinstated_at end,
    reinstated_by = case when p_to = 'active' then auth.uid() else reinstated_by end,
    revoked_at    = case when p_to = 'revoked' then now() else revoked_at end,
    revoked_by    = case when p_to = 'revoked' then auth.uid() else revoked_by end
  where user_id = p_user_id;
end $$;

create or replace function public.core_suspend_admin(p_user_id uuid, p_reason text)
returns void language sql security definer set search_path = '' as $$
  select private.change_admin_status(p_user_id, array['active']::public.core_admin_status[], 'suspended', p_reason)
$$;
create or replace function public.core_reinstate_admin(p_user_id uuid, p_reason text)
returns void language sql security definer set search_path = '' as $$
  select private.change_admin_status(p_user_id, array['suspended']::public.core_admin_status[], 'active', p_reason)
$$;
create or replace function public.core_revoke_admin(p_user_id uuid, p_reason text)
returns void language sql security definer set search_path = '' as $$
  select private.change_admin_status(p_user_id, array['active', 'suspended']::public.core_admin_status[], 'revoked', p_reason)
$$;

create or replace function public.core_list_admins()
returns table (user_id uuid, gamer_id text, ingame_name text, status public.core_admin_status,
               appointed_at timestamptz, appointed_by_name text, last_active_at timestamptz)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_owner();
  return query
    select a.user_id, p.gamer_id, p.ingame_name, a.status, a.appointed_at, ap.ingame_name, a.last_active_at
    from public.core_admins a
    join public.core_profiles p on p.user_id = a.user_id
    left join public.core_profiles ap on ap.user_id = a.appointed_by
    order by a.status, p.ingame_name;
end $$;

create or replace function public.core_set_registration_open(p_open boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare v_old boolean;
begin
  perform private.require_owner();
  select registration_open into v_old from public.core_site_settings for update;
  update public.core_site_settings set registration_open = p_open, updated_at = now(), updated_by = auth.uid();
  perform private.audit('core', 'site_settings', 'site', 'settings_change', 'registration_open',
    to_jsonb(v_old), to_jsonb(p_open), null, 'admin');
end $$;

-- Called by the frontend on page load; throttled to one write per 5 minutes.
create or replace function public.core_touch_activity()
returns void language sql security definer set search_path = '' as $$
  update public.core_admins set last_active_at = now()
   where user_id = auth.uid() and status = 'active'
     and (last_active_at is null or last_active_at < now() - interval '5 minutes')
$$;

-- -----------------------------------------------------------------------------
-- Member management RPCs (permission-checked; admins protected from admins)
-- -----------------------------------------------------------------------------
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

-- Approve (with the verified alliance) or deny a pending member registration.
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

-- The only way a member's alliance (which controls SVS visibility) changes.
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

create or replace function public.core_reclassify_account(p_user_id uuid, p_class public.core_account_class,
  p_expected_version int, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_account_action(p_user_id);
  perform private.require_reason(p_reason);
  perform private.set_context(p_reason);
  update public.core_profiles set
    account_class  = p_class,
    -- A move into State 3915 membership always goes back through approval.
    account_status = case when p_class = 'state_member' and account_class <> 'state_member'
                          then 'pending'::public.core_account_status else account_status end,
    alliance_id    = case when p_class = 'state_member' then alliance_id else null end,
    status_reason = p_reason, status_changed_at = now(), status_changed_by = auth.uid(),
    version = p_expected_version
  where user_id = p_user_id;
  if not found then perform private.fail('Account not found.'); end if;
end $$;

create or replace function public.core_set_account_status(p_user_id uuid, p_status public.core_account_status,
  p_expected_version int, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_account_action(p_user_id);
  perform private.require_reason(p_reason);
  if p_status not in ('active', 'suspended', 'deactivated') then
    perform private.fail('Use member approval for pending or rejected accounts.');
  end if;
  perform private.set_context(p_reason);
  update public.core_profiles set account_status = p_status, status_reason = p_reason,
         status_changed_at = now(), status_changed_by = auth.uid(), version = p_expected_version
   where user_id = p_user_id and account_status in ('active', 'suspended', 'deactivated');
  if not found then perform private.fail('Account not found or not in a changeable status.'); end if;
end $$;

create or replace function public.core_admin_update_profile(p_user_id uuid, p_expected_version int,
  p_ingame_name text, p_current_state int, p_alliance_text text, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_account_action(p_user_id);
  perform private.require_reason(p_reason);
  perform private.set_context(p_reason);
  update public.core_profiles set ingame_name = btrim(p_ingame_name), current_state = p_current_state,
         alliance_text = nullif(btrim(p_alliance_text), ''), version = p_expected_version
   where user_id = p_user_id;
  if not found then perform private.fail('Account not found.'); end if;
end $$;

create or replace function public.core_clear_password_change_flag()
returns void language sql security definer set search_path = '' as $$
  update public.core_profiles set must_change_password = false, version = version
   where user_id = auth.uid() and must_change_password
$$;

-- --- Called ONLY by Edge Functions holding the service-role key --------------
-- The Edge Function verifies the caller's session, then passes the caller's id.
create or replace function public.core_svc_authorize_password_reset(p_actor uuid, p_target uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_admin_uid(p_actor) then
    perform private.fail('Only administrators can reset passwords.', '42501');
  end if;
  if not private.can_act_on_account(p_actor, p_target) then
    perform private.fail('This account is protected. Only the Owner can reset an administrator''s password.', '42501');
  end if;
  if not exists (select 1 from public.core_profiles where user_id = p_target) then
    perform private.fail('Account not found.');
  end if;
  update public.core_profiles set must_change_password = true, version = version where user_id = p_target;
  perform private.audit('core', 'profile', p_target::text, 'password_reset', null, null, null, null,
    case when private.is_protected_account(p_target) then 'owner_only' else 'admin' end,
    null, null, p_actor, p_target);
end $$;

create or replace function public.core_svc_authorize_gamer_id_correction(p_actor uuid, p_target uuid,
  p_new_gamer_id text, p_reason text)
returns text language plpgsql security definer set search_path = '' as $$
declare v_domain text;
begin
  if not private.is_admin_uid(p_actor) then
    perform private.fail('Only administrators can correct Gamer IDs.', '42501');
  end if;
  if not private.can_act_on_account(p_actor, p_target) then
    perform private.fail('This account is protected.', '42501');
  end if;
  perform private.require_reason(p_reason);
  if p_new_gamer_id !~ '^[0-9]{1,20}$' then perform private.fail('Gamer ID must be digits only.'); end if;
  if exists (select 1 from public.core_profiles where gamer_id = p_new_gamer_id) then
    perform private.fail('That Gamer ID is already registered.');
  end if;
  perform set_config('app.reason', p_reason, true);
  update public.core_profiles set gamer_id = p_new_gamer_id, version = version where user_id = p_target;
  select login_domain into v_domain from public.core_site_settings;
  return p_new_gamer_id || '@' || v_domain;   -- the Edge Function sets this as the new login
end $$;

-- -----------------------------------------------------------------------------
-- Row Level Security
-- -----------------------------------------------------------------------------
alter table public.core_site_settings     enable row level security;
alter table public.core_modules           enable row level security;
alter table public.core_owner             enable row level security;
alter table public.core_alliances         enable row level security;
alter table public.core_profiles          enable row level security;
alter table public.core_admins            enable row level security;
alter table public.core_audit_log         enable row level security;
alter table public.core_view_preferences  enable row level security;
alter table public.core_public_pages      enable row level security;
alter table public.core_announcements     enable row level security;

-- Start from nothing: Supabase grants broad defaults on public tables.
revoke all on public.core_site_settings, public.core_modules, public.core_owner,
  public.core_alliances, public.core_profiles, public.core_admins,
  public.core_audit_log, public.core_view_preferences, public.core_public_pages, public.core_announcements
  from public, anon, authenticated, service_role;

grant select on public.core_modules, public.core_alliances, public.core_profiles, public.core_admins,
  public.core_audit_log, public.core_site_settings, public.core_public_pages, public.core_announcements
  to authenticated;
grant select on public.core_public_pages, public.core_announcements to anon;
grant update (ingame_name, version) on public.core_profiles to authenticated;
grant insert (tag, name, active), update (tag, name, active, version) on public.core_alliances to authenticated;
grant select, insert, update (settings, updated_at) on public.core_view_preferences to authenticated;
grant insert (slug, title, body, published), update (title, body, published, version) on public.core_public_pages to authenticated;
grant insert (title, body, published, published_at), update (title, body, published, published_at, version) on public.core_announcements to authenticated;
-- core_owner: no grants to any API role.

create policy modules_read on public.core_modules for select to authenticated using (true);
create policy site_settings_read on public.core_site_settings for select to authenticated using (private.is_admin());

create policy alliances_read on public.core_alliances for select to authenticated
  using (private.is_active_user());
create policy alliances_insert on public.core_alliances for insert to authenticated
  with check (private.is_admin());
create policy alliances_update on public.core_alliances for update to authenticated
  using (private.is_admin()) with check (private.is_admin());

create policy profiles_read on public.core_profiles for select to authenticated
  using (user_id = auth.uid() or private.is_admin());
create policy profiles_update_self on public.core_profiles for update to authenticated
  using (user_id = auth.uid() and account_status in ('pending', 'active'))
  with check (user_id = auth.uid());

create policy admins_read on public.core_admins for select to authenticated
  using (user_id = auth.uid() or private.is_owner());

create policy audit_read on public.core_audit_log for select to authenticated
  using (private.is_owner() or (visibility = 'admin' and private.is_admin()));

create policy prefs_own on public.core_view_preferences for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid() and private.is_active_user());

create policy pages_anon_read on public.core_public_pages for select to anon using (published);
create policy pages_auth_read on public.core_public_pages for select to authenticated
  using (published or private.is_admin());
create policy pages_admin_insert on public.core_public_pages for insert to authenticated with check (private.is_admin());
create policy pages_admin_update on public.core_public_pages for update to authenticated
  using (private.is_admin()) with check (private.is_admin());
create policy ann_anon_read on public.core_announcements for select to anon using (published);
create policy ann_auth_read on public.core_announcements for select to authenticated
  using (published or private.is_admin());
create policy ann_admin_insert on public.core_announcements for insert to authenticated with check (private.is_admin());
create policy ann_admin_update on public.core_announcements for update to authenticated
  using (private.is_admin()) with check (private.is_admin());

-- What the registration page needs, without exposing the settings table.
create or replace function public.core_public_config()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('registration_open', s.registration_open, 'login_domain', s.login_domain,
           'alliances', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'tag', a.tag, 'name', a.name)
                                  order by a.tag) from public.core_alliances a where a.active), '[]'::jsonb))
  from public.core_site_settings s
$$;

-- -----------------------------------------------------------------------------
-- Function privileges: nothing is callable unless granted here.
-- (Final grants for every public function are restated in the last migration.)
-- -----------------------------------------------------------------------------
revoke execute on all functions in schema private from public, anon, authenticated, service_role;
grant execute on function private.is_owner(), private.is_active_user(), private.is_admin(),
  private.is_member(), private.my_alliance() to authenticated;
grant execute on function private.fail(text, text), private.is_owner_uid(uuid) to authenticated, service_role;
