-- =============================================================================
-- State 3915 — PRE-FLIGHT schema check (READ-ONLY). Run first, before any
-- backup or migration. Every row must show OK. The "expected" values are the
-- schema produced by the six approved, already-installed migrations
-- (20261202000100–600), computed from those exact files. Any DIFFERS row is
-- investigated before going further — nothing is installed until all rows are OK.
-- (Each migration also re-checks its own prerequisites and stops, changing
-- nothing, if they are not met.)
--
-- Line endings: the production functions were installed from files with
-- Windows line endings (CR LF); 00_function_diagnostic.sql showed all 111 are
-- identical apart from that (2026-12-13). The function fingerprint therefore
-- ignores CR characters only. Names, arguments, SECURITY DEFINER flags and
-- every other character of every function body are still compared.
-- =============================================================================
with expected(check_name, value) as (values
  ('public tables', '29 / 0c59fc207e38c205deb07c12b1c734f0'),
  ('public columns', '321 / c3618e6dd77d64b86eea03bdab120407'),
  ('functions public+private', '111 / 6983d58257b5b860f9c369e4eb3f02cb'),
  ('rls policies', '51 / 2bcc768e3f0367f6fe95e0fcd974ddc2'),
  ('triggers', '66 / 513232db7cb9f1fbf4e31a12621a87f9')),
actual(check_name, value) as (
select 'public tables', count(*) || ' / ' || md5(string_agg(tablename, ',' order by tablename)) from pg_tables where schemaname='public'
union all select 'public columns', count(*) || ' / ' || md5(string_agg(table_name||'.'||column_name||':'||data_type||':'||is_nullable, ',' order by table_name, column_name)) from information_schema.columns where table_schema='public'
union all select 'functions public+private', count(*) || ' / ' || md5(string_agg(concat_ws('|', n.nspname, p.proname, pg_get_function_identity_arguments(p.oid), p.prosecdef, md5(replace(p.prosrc, chr(13), ''))), ',' order by n.nspname, p.proname, pg_get_function_identity_arguments(p.oid))) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('public','private')
union all select 'rls policies', count(*) || ' / ' || md5(string_agg(concat_ws('|', tablename, policyname, permissive, roles::text, cmd, qual, with_check), ',' order by tablename, policyname)) from pg_policies where schemaname='public'
union all select 'triggers', count(*) || ' / ' || md5(string_agg(c.relname||':'||tg.tgname||':'||pg_get_triggerdef(tg.oid), ',' order by c.relname, tg.tgname)) from pg_trigger tg join pg_class c on c.oid=tg.tgrelid join pg_namespace n on n.oid=c.relnamespace where not tg.tgisinternal and n.nspname='public'
  union all select 'postgres version >= 15', (current_setting('server_version_num')::int >= 150000)::text
  union all select 'pgcrypto installed', exists (select 1 from pg_extension where extname = 'pgcrypto')::text
  union all select 'roles anon/authenticated/service_role', ((select count(*) from pg_roles where rolname in ('anon','authenticated','service_role')) = 3)::text
  union all select 'owner present', (select count(*) = 1 from public.core_owner)::text
  union all select 'phase 1/2 not installed', (not exists (select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'public'
        and c.relname in ('core_state_settings','svs_bags','svs_battle_signups','svs_schedule_days','svs_appointments'))
      and not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'svs_events' and column_name = 'battle_alliance_id'))::text)
select a.check_name, a.value, coalesce(e.value, 'true') as expected,
       case when a.value = coalesce(e.value, 'true') then 'OK' else 'DIFFERS' end as status
  from actual a left join expected e using (check_name)
 order by status desc, a.check_name;
