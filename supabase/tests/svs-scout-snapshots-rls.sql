begin;
do $$
declare
  owner_uid uuid; admin_uid uuid; member_uid uuid; test_uid uuid;
  sample jsonb := '{"format":"state3915.svs-scout.v1","homeState":3915,"enemyState":999999,"collectedAt":"2026-01-01T00:00:00Z","records":[{"board":"scout_overview","stateId":3915,"fetchedAt":"2026-01-01T00:00:00Z","data":{"power":1}}]}'::jsonb;
  fixture uuid; n integer; a record;
begin
  select o.user_id into owner_uid from public.core_owner o join public.core_profiles p using(user_id) where p.account_status='active' and not p.must_change_password limit 1;
  select c.user_id into admin_uid from public.core_admins c join public.core_profiles p using(user_id) where c.status='active' and p.account_status='active' and not p.must_change_password limit 1;
  select m.user_id into member_uid from public.state_analytics_access m join public.core_profiles p using(user_id) where p.account_status='active' and not p.must_change_password and not private.is_admin_uid(m.user_id) limit 1;
  if owner_uid is null or admin_uid is null or member_uid is null then raise exception 'Expected owner, active admin and granted non-admin fixtures'; end if;
  perform set_config('request.jwt.claim.sub', owner_uid::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',owner_uid,'role','authenticated')::text,true);
  execute 'set local role authenticated';
  insert into public.svs_scout_snapshots(enemy_state,label,dataset) values(999999,'__rollback_test__',sample) returning id into fixture;
  if not exists(select 1 from public.svs_scout_snapshots where id=fixture and created_by=owner_uid) then raise exception 'Owner cannot read own snapshot'; end if;
  begin
    update public.svs_scout_snapshots set label='changed' where id=fixture;
    raise exception 'Snapshot unexpectedly editable';
  exception when insufficient_privilege then null; end;
  begin
    delete from public.svs_scout_snapshots where id=fixture;
    raise exception 'Snapshot unexpectedly deletable';
  exception when insufficient_privilege then null; end;
  execute 'reset role';
  perform set_config('request.jwt.claim.sub', admin_uid::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',admin_uid,'role','authenticated')::text,true);
  execute 'set local role authenticated';
  if not exists(select 1 from public.svs_scout_snapshots where id=fixture) then raise exception 'Site admin cannot read owner snapshot'; end if;
  insert into public.svs_scout_snapshots(enemy_state,label,dataset) values(999999,'__rollback_admin_test__',sample);
  begin
    insert into public.svs_scout_snapshots(enemy_state,label,dataset,created_by) values(999999,'spoof',sample,owner_uid);
    raise exception 'Creator spoofing unexpectedly permitted';
  exception when insufficient_privilege then null; end;
  begin
    insert into public.svs_scout_snapshots(enemy_state,label,dataset) values(999998,'wrong enemy',sample);
    raise exception 'Mismatched opponent unexpectedly accepted';
  exception when check_violation then null; end;
  execute 'reset role';
  perform set_config('request.jwt.claim.sub', member_uid::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',member_uid,'role','authenticated')::text,true);
  execute 'set local role authenticated';
  if exists(select 1 from public.svs_scout_snapshots where id=fixture) then raise exception 'Granted analytics member can read private snapshot'; end if;
  begin
    insert into public.svs_scout_snapshots(enemy_state,label,dataset) values(999999,'blocked',sample);
    raise exception 'Granted analytics member can insert snapshot';
  exception when insufficient_privilege then null; end;
  execute 'reset role';
  perform set_config('request.jwt.claim.sub','',true);
  perform set_config('request.jwt.claims','{"role":"anon"}',true);
  execute 'set local role anon';
  begin
    select count(*) into n from public.svs_scout_snapshots;
    raise exception 'Anonymous can read snapshot table';
  exception when insufficient_privilege then null; end;
  execute 'reset role';
end $$;
select 'PASS: owner/admin shared read and save, no user spoofing, no unauthorized read/write, immutable, wrong state rejected; all fixture writes rolled back' as result;
rollback;