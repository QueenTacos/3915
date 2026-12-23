-- State 3915: check after 20261223000100_settings_update_where.sql (read-only).
-- Every row must show OK.
select check_name, case when ok then 'OK' else 'FAIL' end as result from (
  select 1 n, 'Registration switch targets the settings row explicitly' check_name,
    pg_get_functiondef('public.core_set_registration_open(boolean)'::regprocedure) like '%where singleton for update%'
    and pg_get_functiondef('public.core_set_registration_open(boolean)'::regprocedure) ~ 'updated_by = auth\.uid\(\)\s+where singleton' ok
  union all select 2, 'Owner check and audit entry kept',
    pg_get_functiondef('public.core_set_registration_open(boolean)'::regprocedure) like '%private.require_owner()%'
    and pg_get_functiondef('public.core_set_registration_open(boolean)'::regprocedure) like '%private.audit(%'
  union all select 3, 'Login domain function targets the settings row explicitly',
    pg_get_functiondef('private.set_login_domain(text)'::regprocedure) ~ 'updated_at = now\(\)\s+where singleton'
  union all select 4, 'Website can call the switch; visitors cannot',
    has_function_privilege('authenticated', 'public.core_set_registration_open(boolean)', 'execute')
    and not has_function_privilege('anon', 'public.core_set_registration_open(boolean)', 'execute')
  union all select 5, 'Login domain function not callable from the website or API',
    not has_function_privilege('authenticated', 'private.set_login_domain(text)', 'execute')
    and not has_function_privilege('anon', 'private.set_login_domain(text)', 'execute')
  union all select 6, 'safeupdate still enabled for API connections',
    exists (select 1 from pg_roles where rolname = 'authenticator' and array_to_string(rolconfig, ',') like '%safeupdate%')
  union all select 7, 'Registration still closed',
    not (select registration_open from public.core_site_settings)
  union all select 8, 'Transfer applications still closed',
    not exists (select 1 from public.transfer_settings where accepting_applications)
) t order by n;
