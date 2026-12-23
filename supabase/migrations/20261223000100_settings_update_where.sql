-- State 3915: fix "UPDATE requires a WHERE clause" on the Owner's
-- Open/Close registration button.
--
-- Supabase loads the safeupdate extension for API connections, which refuses
-- UPDATE/DELETE statements without a WHERE clause. core_site_settings has
-- exactly one row (primary key "singleton", always true); two functions updated
-- it without naming that row. Both now target it explicitly. Nothing else
-- changes: the Owner check, row lock, audit entry and grants stay as they are.
-- safeupdate itself stays enabled.
begin;
set local lock_timeout = '10s';

do $pre$ begin
  if to_regprocedure('public.core_set_registration_open(boolean)') is null
     or to_regprocedure('private.set_login_domain(text)') is null then
    raise exception 'Prerequisite functions missing; nothing changed.';
  end if;
  if (select count(*) from public.core_site_settings) <> 1 then
    raise exception 'Expected exactly one site settings row; nothing changed.';
  end if;
end $pre$;

create or replace function public.core_set_registration_open(p_open boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare v_old boolean;
begin
  perform private.require_owner();
  select registration_open into v_old from public.core_site_settings where singleton for update;
  update public.core_site_settings set registration_open = p_open, updated_at = now(), updated_by = auth.uid()
   where singleton;
  perform private.audit('core', 'site_settings', 'site', 'settings_change', 'registration_open',
    to_jsonb(v_old), to_jsonb(p_open), null, 'admin');
end $$;

create or replace function private.set_login_domain(p_domain text)
returns text language plpgsql security definer set search_path = '' as $$
begin
  update public.core_site_settings set login_domain = lower(btrim(p_domain)), updated_at = now()
   where singleton;
  return 'Login domain set to ' || lower(btrim(p_domain));
end $$;

commit;
