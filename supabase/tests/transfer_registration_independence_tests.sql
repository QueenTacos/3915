-- LOCAL TESTING ONLY. Run after accounts_tests.sql on the same throwaway database.
-- Public Transfer applications (no website account) and member registration are
-- separate switches: each works only when its own switch is open, and changing
-- one never changes the other. Submissions go through the same database function
-- the submit-transfer-application Edge Function calls (service role).
create function test.tset(p_open boolean) returns void language plpgsql security definer as $$
begin perform set_config('request.jwt.claims', json_build_object('sub', test.uid('1000'), 'role', 'authenticated')::text, true);
  perform public.transfer_update_settings(test.id('cycle'), (select version from public.transfer_settings where cycle_id = test.id('cycle')),
    jsonb_build_object('accepting_applications', p_open)); end $$;
create function test.rset(p_open boolean) returns void language plpgsql security definer as $$
begin perform set_config('request.jwt.claims', json_build_object('sub', test.uid('1000'), 'role', 'authenticated')::text, true);
  perform public.core_set_registration_open(p_open); end $$;
create function test.topen() returns boolean language sql security definer as $$ select accepting_applications from public.transfer_settings where cycle_id = test.id('cycle') $$;
create function test.ropen() returns boolean language sql security definer as $$ select registration_open from public.core_site_settings $$;
create function test.logins() returns bigint language sql security definer as $$ select count(*) from auth.users $$;
grant execute on all functions in schema test to anon, authenticated, service_role;

select test.tset(false); select test.rset(false);
select test.ok(not test.topen() and not test.ropen(), 'TR0 Both closed');
set role service_role;
select test.throws($$select test.submit('{"ingame_name":"Closed","player_id":"8801","power_millions":50,"passes_owned":1,"passes_required":1}', null, 'iphash-trtest-000000001')$$, '%not open%', 'TR1 Both closed: Transfer application refused');
reset role;
select test.throws($$select test.reg('6801', 'ClosedReg', 'R1', 'false', 'AAA')$$, '%closed%', 'TR2 Both closed: registration refused');

-- Transfer open, registration closed
select test.tset(true);
select test.ok(test.topen() and not test.ropen(), 'TR3 Opening Transfer does not open registration');
create temp table tr_before as select test.logins() n; grant select on tr_before to service_role;
set role service_role;
select test.ok((test.submit('{"ingame_name":"NoAccount","player_id":"8802","origin_state":1500,"furnace_level":"FC5","power_millions":60,"passes_owned":1,"passes_required":1}', null, 'iphash-trtest-000000002') ->> 'reference') is not null,
  'TR4 Transfer open: a person without any website account submits an application');
reset role;
select test.ok(test.app('8802') is not null and test.logins() = (select n from tr_before)
  and not exists (select 1 from public.core_profiles where gamer_id = '8802'), 'TR5 The application creates no login and no profile');
select test.throws($$select test.reg('6802', 'StillClosed', 'R1', 'false', 'AAA')$$, '%closed%', 'TR6 Transfer open: registration still refused');

-- Registration open, Transfer closed
select test.tset(false); select test.rset(true);
select test.ok(not test.topen() and test.ropen(), 'TR7 Opening registration does not open Transfer; closing Transfer does not close registration');
select test.runs($$select test.reg('6803', 'RegOpen', 'R1', 'false', 'AAA')$$, 'TR8 Registration open: sign-up works');
set role service_role;
select test.throws($$select test.submit('{"ingame_name":"TransferClosed","player_id":"8803","power_millions":50,"passes_owned":1,"passes_required":1}', null, 'iphash-trtest-000000003')$$, '%not open%', 'TR9 Registration open: Transfer application still refused');
reset role;

-- Both open, then close each separately
select test.tset(true);
select test.ok(test.topen() and test.ropen(), 'TR10 Both can be open together');
select test.rset(false);
select test.ok(test.topen() and not test.ropen(), 'TR11 Closing registration leaves Transfer open');
select test.tset(false);
select test.ok(not test.topen() and not test.ropen(), 'TR12 Both closed again');
set role anon;
select test.throws($$select public.transfer_svc_submit_application('{}', null, 'iphash-trtest-000000004')$$, '%permission denied%', 'TR13 Visitors cannot bypass the Edge Function (CAPTCHA, rate limits)');
reset role;
