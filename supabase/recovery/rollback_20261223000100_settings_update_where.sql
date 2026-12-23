-- State 3915: ROLLBACK for 20261223000100_settings_update_where.sql
-- Restores both functions exactly as before (the registration button will then
-- fail again through the API with "UPDATE requires a WHERE clause").
begin;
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

create or replace function private.set_login_domain(p_domain text)
returns text language plpgsql security definer set search_path = '' as $$
begin
  update public.core_site_settings set login_domain = lower(btrim(p_domain)), updated_at = now();
  return 'Login domain set to ' || lower(btrim(p_domain));
end $$;
commit;
