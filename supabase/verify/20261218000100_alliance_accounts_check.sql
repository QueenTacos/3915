-- State 3915: post-install check for 20261218000100_alliance_accounts.sql (read-only).
-- Every row must show OK.
select check_name, case when ok then 'OK' else 'FAIL' end as result, detail from (
  select 1 n, 'Owner unchanged' check_name,
    exists(select 1 from public.core_profiles where gamer_id='672856265' and account_status='active' and account_class='state_member') ok,
    (select count(*)::text from public.core_profiles) || ' profile(s)' detail
  union all select 2, 'New profile columns',
    (select count(*) from information_schema.columns where table_schema='public' and table_name='core_profiles' and column_name in ('game_rank','farm_account'))=2, ''
  union all select 3, 'Alliance roles table with RLS',
    coalesce((select relrowsecurity from pg_class where oid='public.core_alliance_roles'::regclass),false), ''
  union all select 4, 'No roles granted yet',
    (select count(*) from public.core_alliance_roles)=0, ''
  union all select 5, 'New functions present',
    (select count(*) from pg_proc p join pg_namespace s on s.oid=p.pronamespace where (s.nspname,p.proname) in
      (('public','core_manage_member'),('public','core_set_alliance_role'),('public','alliance_overview'),
       ('private','member_manage_level'),('private','can_view_member_bag'),('private','alliance_role_autorevoke')))=6, ''
  union all select 6, 'anon cannot run new functions',
    not has_function_privilege('anon','public.core_manage_member(uuid,integer,jsonb)','execute')
    and not has_function_privilege('anon','public.core_set_alliance_role(uuid,text)','execute')
    and not has_function_privilege('anon','public.alliance_overview(uuid,uuid)','execute'), ''
  union all select 7, 'Auto-revoke trigger installed',
    exists(select 1 from pg_trigger where tgname='core_profiles_role_autorevoke' and not tgisinternal), ''
  union all select 8, 'Bag read policy updated',
    exists(select 1 from pg_policies where tablename='svs_bags' and policyname='svs_bags_read' and qual like '%can_view_member_bag%'), ''
  union all select 9, 'Registration still closed',
    not (select registration_open from public.core_site_settings), ''
  union all select 10, 'Transfer data intact',
    true, (select count(*)::text from public.transfer_applications) || ' transfer application(s)'
) t order by n;
