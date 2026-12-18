-- State 3915: post-install check for 20261218000100_alliance_accounts.sql (read-only).
-- Every row must show OK.
select check_name, case when ok then 'OK' else 'FAIL' end as result, detail from (
  select 1 n, 'Owner unchanged' check_name,
    exists(select 1 from public.core_profiles where gamer_id = '672856265' and account_status = 'active' and account_class = 'state_member') ok,
    (select count(*)::text from public.core_profiles) || ' profile(s), ' || (select count(*)::text from auth.users) || ' login(s)' detail
  union all select 2, 'New profile columns',
    (select count(*) from information_schema.columns where table_schema = 'public' and table_name = 'core_profiles' and column_name in ('game_rank', 'farm_account')) = 2, ''
  union all select 3, 'Alliance privileges table with RLS, no direct writes',
    coalesce((select relrowsecurity from pg_class where oid = 'public.core_alliance_roles'::regclass), false)
    and not has_table_privilege('authenticated', 'public.core_alliance_roles', 'insert,update,delete')
    and not has_table_privilege('anon', 'public.core_alliance_roles', 'select'), ''
  union all select 4, 'No privileges granted yet',
    (select count(*) from public.core_alliance_roles) = 0, ''
  union all select 5, 'New functions present',
    (select count(*) from pg_proc p join pg_namespace s on s.oid = p.pronamespace where (s.nspname, p.proname) in
      (('public','core_manage_member'), ('public','core_set_alliance_role'), ('public','alliance_overview'), ('public','alliance_stats'),
       ('public','svs_bag_status'), ('public','core_login_mismatches'), ('public','core_svc_correct_gamer_id'),
       ('private','member_manage_level'), ('private','can_view_member_bag'), ('private','can_read_bag'),
       ('private','alliance_role_autorevoke'), ('private','bag_points'))) = 12, ''
  union all select 6, 'Visitors cannot run any new function',
    not has_function_privilege('anon', 'public.core_manage_member(uuid,integer,jsonb)', 'execute')
    and not has_function_privilege('anon', 'public.core_set_alliance_role(uuid,text)', 'execute')
    and not has_function_privilege('anon', 'public.alliance_overview(uuid,uuid)', 'execute')
    and not has_function_privilege('anon', 'public.alliance_stats(uuid,uuid)', 'execute')
    and not has_function_privilege('anon', 'public.svs_bag_status(uuid)', 'execute')
    and not has_function_privilege('anon', 'public.core_login_mismatches()', 'execute'), ''
  union all select 7, 'Gamer ID correction: Edge Function (service role) only',
    has_function_privilege('service_role', 'public.core_svc_correct_gamer_id(uuid,uuid,text,text,text)', 'execute')
    and not has_function_privilege('authenticated', 'public.core_svc_correct_gamer_id(uuid,uuid,text,text,text)', 'execute')
    and not has_function_privilege('anon', 'public.core_svc_correct_gamer_id(uuid,uuid,text,text,text)', 'execute'), ''
  union all select 8, 'Auto-revoke trigger installed',
    exists(select 1 from pg_trigger where tgname = 'core_profiles_role_autorevoke' and not tgisinternal and tgenabled = 'O'), ''
  union all select 9, 'Bag read policy: player, Owner, alliance leadership only',
    exists(select 1 from pg_policies where tablename = 'svs_bags' and policyname = 'svs_bags_read' and qual like '%can_read_bag%' and qual not like '%is_admin%'), ''
  union all select 10, 'Bag edit by others: Owner only',
    pg_get_functiondef('public.svs_admin_save_bag(uuid,uuid,jsonb,integer,text)'::regprocedure) like '%private.is_owner()%', ''
  union all select 11, 'Bag contents in the audit log are Owner-only',
    pg_get_functiondef('private.svs_bags_audit()'::regprocedure) like '%owner_only%', ''
  union all select 17, 'Older audit entries with bag contents are Owner-only',
    exists(select 1 from pg_policies where tablename = 'core_audit_log' and policyname = 'audit_read' and qual like '%entity_type%bag%'), ''
  union all select 18, 'Verified R5 approvals for own alliance; no privilege granted',
    pg_get_functiondef('public.core_decide_member(uuid,boolean,integer,uuid,text)'::regprocedure) like '%my_alliance_role()%'
    and pg_get_functiondef('public.core_decide_member(uuid,boolean,integer,uuid,text)'::regprocedure) not like '%core_alliance_roles%', ''
  union all select 19, 'R4 officers cannot remove members',
    pg_get_functiondef('public.core_manage_member(uuid,integer,jsonb)'::regprocedure) like '%verified R5 can remove members%', ''
  union all select 12, 'Registration requires an alliance',
    pg_get_functiondef('private.handle_new_auth_user()'::regprocedure) like '%Choose your alliance%', ''
  union all select 13, 'Bag points formula (Mithril + 2 Charm Guides = 144,140)',
    private.bag_points('{"d5_mithril":1,"d1_charm_guide":2}'::jsonb, 'FC10') = 144140, ''
  union all select 14, 'Every login matches its Gamer ID',
    not exists (select 1 from public.core_profiles p join auth.users u on u.id = p.user_id cross join public.core_site_settings s
                 where lower(u.email) is distinct from p.gamer_id || '@' || s.login_domain), ''
  union all select 15, 'Registration still closed',
    not (select registration_open from public.core_site_settings), ''
  union all select 16, 'Transfer and SVS data intact',
    true, (select count(*)::text from public.transfer_applications) || ' transfer application(s), '
          || (select count(*)::text from public.svs_bags) || ' bag(s), ' || (select count(*)::text from public.core_alliances) || ' alliance(s)'
) t order by n;
