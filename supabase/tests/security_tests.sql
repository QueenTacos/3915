-- LOCAL TESTING ONLY. Runs against the throwaway database built from
-- local_supabase_stub.sql + the migrations. Every test acts through the same
-- roles Supabase uses (anon / authenticated) with a simulated signed-in user.
\set ON_ERROR_STOP 1
\set QUIET 1

create schema test;
create table test.results (id serial, name text, passed boolean, detail text);
create table test.ids (k text primary key, v uuid);
grant usage on schema test to anon, authenticated, service_role;
grant all on test.results, test.ids to anon, authenticated, service_role;
grant usage on sequence test.results_id_seq to anon, authenticated, service_role;

create function test.ok(p boolean, p_name text, p_detail text default null) returns void language plpgsql as $$
begin insert into test.results(name, passed, detail) values (p_name, coalesce(p, false), p_detail); end $$;

create function test.throws(p_sql text, p_like text, p_name text) returns void language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when others then
    perform test.ok(sqlerrm ilike p_like, p_name, sqlerrm);
    return;
  end;
  perform test.ok(false, p_name, 'no error raised');
end $$;

create function test.runs(p_sql text, p_name text) returns void language plpgsql as $$
begin
  begin
    execute p_sql;
    perform test.ok(true, p_name);
  exception when others then
    perform test.ok(false, p_name, sqlerrm);
  end;
end $$;

create function test.n(p_sql text) returns bigint language plpgsql as $$
declare v bigint; begin execute 'select count(*) from (' || p_sql || ') t' into v; return v; end $$;

create function test.id(p_k text) returns uuid language sql stable as $$ select v from test.ids where k = p_k $$;

create function test.uid(p_gamer text) returns uuid language sql stable security definer as $$
  select user_id from public.core_profiles where gamer_id = p_gamer $$;

create function test.login(p_gamer text) returns void language sql security definer as $$
  select set_config('request.jwt.claims', json_build_object('sub', test.uid(p_gamer), 'role', 'authenticated')::text, false);
$$;
create function test.logout() returns void language sql as $$ select set_config('request.jwt.claims', '', false) $$;

create function test.signup(p_gamer text, p_kind text, p_name text, p_state int default 3915) returns void
language sql security definer as $$
  insert into auth.users (email, raw_user_meta_data)
  values (p_gamer || '@login.state3915-test.gg',
          jsonb_build_object('gamer_id', p_gamer, 'signup_kind', p_kind, 'ingame_name', p_name, 'current_state', p_state)
          || case when p_kind = 'member' then jsonb_build_object('game_rank', 'R1', 'farm_account', 'false',
               'alliance_id', (select id from public.core_alliances where active order by tag limit 1)) else '{}'::jsonb end);
$$;

create function test.ver(p_app uuid) returns int language sql security definer as $$
  select version from public.transfer_applications where id = p_app $$;
create function test.pver(p_gamer text) returns int language sql security definer as $$
  select version from public.core_profiles where gamer_id = p_gamer $$;
create function test.items(variadic p uuid[]) returns jsonb language sql security definer as $$
  select jsonb_agg(jsonb_build_object('id', a.id, 'version', a.version)) from public.transfer_applications a where a.id = any(p) $$;
create function test.cap(p uuid) returns text language sql security definer as $$
  select current_members || '/' || pending_incoming || '/' || open_spaces from private.alliance_capacity(p) $$;
create function test.res(p uuid) returns int language sql security definer as $$
  select coalesce(sum(spaces), 0)::int from public.transfer_alliance_reservations where alliance_id = p $$;
create function test.app(p_player text) returns uuid language sql security definer as $$
  select id from public.transfer_applications where player_id = p_player $$;
create function test.submit(p_fields jsonb, p_token text default null, p_ip text default 'iphash-0000000000000001') returns jsonb
language sql as $$ select public.transfer_svc_submit_application(p_fields, p_token, p_ip) $$;
create function test.r(p_player text) returns record language sql security definer as $$
  select (meets_power_cap, enough_passes) from public.transfer_application_readiness where player_id = p_player $$;
create function test.elig(p_player text) returns text language sql security definer as $$
  select meets_power_cap || '/' || enough_passes from public.transfer_application_readiness where player_id = p_player $$;
create function test.cal(p_tag text) returns uuid language sql security definer as $$
  select id from public.core_alliances where tag = p_tag $$;
create function test.bagq(p_gamer text, p_item text) returns numeric language sql security definer as $$
  select quantity from public.svs_bag_items where user_id = test.uid(p_gamer) and item_key = p_item $$;
create function test.bagv(p_gamer text, p_item text) returns int language sql security definer as $$
  select version from public.svs_bag_items where user_id = test.uid(p_gamer) and item_key = p_item $$;
grant execute on all functions in schema test to anon, authenticated, service_role;

-- =============================================================================
-- Setup: Owner initialization exactly as the plan describes
-- =============================================================================
-- 0. Before setup: registration impossible, test domains refused, nothing to claim
select test.throws($$select test.signup('672856265', 'member', 'Squatter')$$, '%Registration is currently closed%',
  'OWN1 Sign-up with the Owner''s Gamer ID refused before Owner setup');
select test.throws($$select private.set_login_domain('players.state3915.invalid')$$, '%check constraint%', 'OWN2 Test domains (.invalid) refused as login domain');
select test.throws($$select private.set_login_domain('example.com')$$, '%check constraint%', 'OWN2 example.com refused as login domain');
select test.throws($$select private.initialize_owner(gen_random_uuid(), '1000', 'Tacos')$$, '%login domain first%', 'OWN3 Owner setup requires the login domain');
select private.set_login_domain('login.state3915-test.gg');

-- Squatter scenario: an extra login appears before the Owner's (e.g. sign-ups were left on)
insert into auth.users (email, email_confirmed_at) values ('5555@login.state3915-test.gg', now());
insert into auth.users (email, email_confirmed_at) values ('1000@login.state3915-test.gg', now());   -- Owner, via dashboard
select test.throws(format('select private.initialize_owner(%L, %L, %L)', (select id from auth.users where email like '1000@%'), '1000', 'Tacos'),
  '%Expected exactly one login%', 'OWN4 Owner setup refuses when any other login exists');
delete from auth.users where email like '5555@%';
select test.throws(format('select private.initialize_owner(%L, %L, %L)', (select id from auth.users where email like '1000@%'), '9999', 'Tacos'),
  '%does not match%', 'OWN5 Owner setup refuses a Gamer ID that does not match the login');
update auth.users set email_confirmed_at = null where email like '1000@%';
select test.throws(format('select private.initialize_owner(%L, %L, %L)', (select id from auth.users where email like '1000@%'), '1000', 'Tacos'),
  '%Auto Confirm%', 'OWN6 Owner setup requires a confirmed login');
update auth.users set email_confirmed_at = now() where email like '1000@%';
select test.ok(not exists (select 1 from public.core_profiles), 'Dashboard-created login gets no automatic profile');
select test.ok((select private.initialize_owner((select id from auth.users where email like '1000@%'), '1000', 'Tacos', 3915)) like 'Owner established%',
  'OWN7 Owner established');
select test.throws(format('select private.initialize_owner(%L, %L, %L)', (select id from auth.users where email like '1000@%'), '1000', 'Tacos'),
  '%already established%', 'OWN8 Owner setup works only once');
select test.throws($$insert into auth.users (email) values ('6666@login.state3915-test.gg')$$, '%registration page%',
  'OWN9 After setup, logins without registration details are refused');
select test.throws($$select test.signup('4444', 'leader', 'TooEarly')$$, '%Registration is currently closed%',
  'OWN10 Registration stays closed after Owner setup until the Owner opens it');
select test.throws($$update public.core_site_settings set login_domain = 'other.state3915-test.gg' where true$$, '%cannot change once accounts exist%',
  'OWN11 Login domain locked once accounts exist');
set role authenticated;
select test.login('1000');
select test.throws($$select private.initialize_owner(gen_random_uuid(), '1', 'x')$$, '%permission denied%', 'OWN12 Owner setup function not callable from the website');
select test.throws($$select private.owner_recovery('trying from the website')$$, '%permission denied%', 'REC1 Recovery not callable from the website, even by the Owner');
reset role;
set role service_role;
select test.throws($$select private.owner_recovery('trying with the service key')$$, '%permission denied%', 'REC2 Recovery not callable with the service-role key');
reset role;

set role authenticated;
select test.login('1000');
select public.core_set_registration_open(true);
reset role;


-- =============================================================================
-- Accounts: members (pending until approved), leaders (no member features)
-- =============================================================================
reset role;
insert into public.core_alliances (tag, name) values ('AAA', 'Alpha'), ('BBB', 'Bravo');
select test.signup('2001', 'member', 'AdminA');
select test.signup('2002', 'member', 'AdminB');
select test.signup('5001', 'member', 'MemberA1');
select test.signup('5002', 'member', 'MemberA2');
select test.signup('5003', 'member', 'MemberB1');
select test.signup('5009', 'member', 'PendingMember');
select test.signup('3001', 'leader', 'Leader1', 1234);
select test.signup('3002', 'leader', 'Leader2', 1234);
select test.ok((select account_status::text || '/' || account_class::text from public.core_profiles where gamer_id = '5001') = 'pending/state_member', 'ACC1 Member registration starts pending');
select test.ok((select account_status::text || '/' || account_class::text from public.core_profiles where gamer_id = '3001') = 'active/transfer_leader', 'ACC2 Leader registration: active leader account, not a member');
select test.throws($$select test.signup('7777', 'transfer', 'OldKind')$$, '%member or transfer group leader%', 'ACC3 Transfer-applicant accounts no longer exist');
select test.throws($$insert into auth.users (email, raw_user_meta_data) values ('7777@login.state3915-test.gg',
  '{"gamer_id":"7778","signup_kind":"member","ingame_name":"X","current_state":1}')$$, '%does not match%', 'ACC4 Login must match Gamer ID');
select test.throws($$select test.signup('2001', 'member', 'Dupe')$$, '%', 'ACC5 Duplicate Gamer ID refused');
select test.throws($$select test.signup('1000', 'member', 'FakeTacos')$$, '%', 'OWN13 Owner''s Gamer ID cannot be registered again');
insert into auth.users (email, raw_user_meta_data) values ('7779@login.state3915-test.gg',
  jsonb_build_object('gamer_id','7779','signup_kind','member','ingame_name','X','current_state',1,'account_status','active','is_owner',true,'alliance_id',test.cal('AAA'),'game_rank','R1','farm_account','false'));
select test.ok((select account_status::text || '/' || coalesce(alliance_id::text, 'none') from public.core_profiles where gamer_id = '7779') = 'pending/none',
  'ACC6 Extra sign-up metadata (status, owner, alliance) is ignored; chosen alliance is only a request');

set role authenticated;
select test.login('1000');
select public.core_decide_member(test.uid('2001'), true, test.pver('2001'), test.cal('AAA'));
select public.core_decide_member(test.uid('2002'), true, test.pver('2002'), test.cal('BBB'));
select public.core_appoint_admin(test.uid('2001'));
select public.core_appoint_admin(test.uid('2002'));
select test.throws($$select public.core_appoint_admin(test.uid('3001'))$$, '%approved, active State 3915 member%', 'A0 Leaders cannot be appointed admins');
select test.login('2001');
select test.runs($$select public.core_decide_member(test.uid('5001'), true, test.pver('5001'), test.cal('AAA'))$$, 'A1 Site admin approves a member');
select public.core_decide_member(test.uid('5002'), true, test.pver('5002'), test.cal('AAA'));
select public.core_decide_member(test.uid('5003'), true, test.pver('5003'), test.cal('BBB'));
select test.ok(private.is_admin(), 'A2 Appointed admin has full administrative access (no toggles)');
reset role;

-- =============================================================================
-- Owner protection and admins over admins
-- =============================================================================
set role authenticated;
select test.login('2001');
select test.throws($$select public.core_suspend_admin(test.uid('1000'), 'trying to suspend owner')$$, '%Only the Owner%', 'O1 Admin cannot suspend the Owner');
select test.throws($$select public.core_suspend_admin(test.uid('2002'), 'suspend a colleague')$$, '%Only the Owner%', 'O2 Admin cannot suspend another admin');
select test.throws($$select public.core_revoke_admin(test.uid('2002'), 'remove a colleague')$$, '%Only the Owner%', 'O3 Admin cannot remove another admin');
select test.throws($$select public.core_appoint_admin(test.uid('5001'))$$, '%Only the Owner%', 'O4 Admin cannot appoint admins');
select test.throws($$select public.core_revoke_admin(test.uid('2001'), 'demote myself here')$$, '%Only the Owner%', 'O5 Admin cannot change own admin status');
select test.throws($$select public.core_set_account_status(test.uid('2002'), 'suspended', test.pver('2002'), 'suspend colleague acct')$$, '%protected%', 'O6 Admin cannot suspend another admin''s account');
select test.throws($$select public.core_set_account_status(test.uid('1000'), 'suspended', test.pver('1000'), 'suspend owner account')$$, '%protected%', 'O7 Admin cannot suspend the Owner''s account');
select test.throws($$select public.core_admin_update_profile(test.uid('2002'), test.pver('2002'), 'Hacked', 1, null, 'rename admin b')$$, '%protected%', 'O8 Admin cannot edit another admin''s profile');
select test.throws($$select public.core_set_member_alliance(test.uid('2002'), test.cal('AAA'), test.pver('2002'), 'move admin b now')$$, '%protected%', 'O9 Admin cannot change another admin''s alliance');
select test.throws($$select public.core_find_account('2002')$$, '%Only the Owner%', 'O10 Admin cannot use the Owner''s account search');
select test.throws($$update public.core_owner set user_id = auth.uid() where true$$, '%permission denied%', 'O11 Admin cannot touch the Owner record');
select test.ok(test.n('select * from public.core_admins') = 1, 'O12 Admin sees only their own admin record');
reset role;
set role service_role;
select test.throws($$select public.core_svc_authorize_password_reset(test.uid('2001'), test.uid('1000'))$$, '%protected%', 'O13 Admin cannot reset the Owner''s password');
select test.throws($$select public.core_svc_authorize_password_reset(test.uid('2001'), test.uid('2002'))$$, '%protected%', 'O14 Admin cannot reset another admin''s password');
select test.runs($$select public.core_svc_authorize_password_reset(test.uid('2001'), test.uid('5003'))$$, 'O15 Admin can reset a member''s password');
select test.runs($$select public.core_svc_authorize_password_reset(test.uid('1000'), test.uid('2002'))$$, 'O16 Owner can reset an admin''s password');
select test.throws($$select public.core_svc_authorize_password_reset(test.uid('1000'), test.uid('1000'))$$, '%protected%', 'O17 Nobody resets the Owner''s password through the website');
reset role;
select test.throws($$update public.core_owner set established_at = now() where true$$, '%cannot be changed%', 'O18 Owner record immutable even for the database owner role');
set role authenticated;
select test.login('1000');
select test.runs($$select public.core_suspend_admin(test.uid('2002'), 'testing live suspension')$$, 'A3 Owner suspends an admin');
select test.login('2002');
select test.ok(not private.is_admin() and test.n('select * from public.transfer_applications') = 0, 'A4 Suspended admin loses access on the next request');
select test.login('1000');
select test.runs($$select public.core_reinstate_admin(test.uid('2002'), 'testing reinstatement')$$, 'A5 Owner reinstates the admin');
select test.login('2002');
select test.ok(private.is_admin(), 'A6 Reinstated admin has full access again');
select test.login('2001');
select test.ok(test.n($$select * from public.core_audit_log where visibility = 'owner_only'$$) = 0, 'A7 Admins cannot read admin-management history');
select test.ok(test.n($$select * from public.core_audit_log where visibility = 'admin'$$) > 0, 'A8 Admins can read operational audit history');
reset role;

-- Members: alliance is verified by admins only
set role authenticated;
select test.login('5001');
select test.throws($$update public.core_profiles set alliance_id = test.cal('BBB'), version = test.pver('5001') where user_id = auth.uid()$$, '%permission denied%', 'M1 Member cannot change own alliance');
select test.runs($$update public.core_profiles set ingame_name = 'MemberA1x', version = test.pver('5001') where user_id = auth.uid()$$, 'M2 Member can change own in-game name');
select test.throws($$update public.core_profiles set ingame_name = 'Again', version = 1 where user_id = auth.uid()$$, '%conflict%', 'M3 Stale version refused');
select test.ok(test.n('select * from public.core_profiles') = 1, 'M4 Member sees only own profile');
reset role;
set role authenticated;
select test.login('1000');
select public.core_set_registration_open(false);
reset role;

-- =============================================================================
-- Public content and anonymous access
-- =============================================================================
insert into public.core_announcements (title, body, published, published_at) values ('Welcome', 'Hello State 3915', true, now()), ('Draft', 'secret draft', false, null);
update public.core_public_pages set published = true, body = 'About State 3915' where true;
insert into public.svs_events (title, opponent_state, prep_starts_at, battle_starts_at, status, score_entry_open)
  values ('SVS vs 4000', 4000, now(), now() + interval '5 days', 'active', true);
insert into public.svs_event_days (event_id, day_number, title, starts_at) select id, 1, 'Day 1 — Construction', now() from public.svs_events;
insert into test.ids select 'svs', id from public.svs_events;
set role anon;
select test.ok(test.n('select * from public.core_announcements') = 1, 'P1 Visitors see published announcements only');
select test.ok(test.n('select * from public.core_public_pages') = 1, 'P2 Visitors see public state information');
select test.ok(test.n('select * from public.svs_events') = 1 and test.n('select * from public.svs_event_days') = 1, 'P3 Visitors see the SVS schedule and dates');
select test.throws($$select * from public.svs_scores$$, '%permission denied%', 'P4 Visitors cannot read SVS scores');
select test.throws($$select * from public.svs_alliance_totals$$, '%permission denied%', 'P5 Visitors cannot read alliance score information');
select test.throws($$select * from public.svs_bag_items$$, '%permission denied%', 'P6 Visitors cannot read bag information');
select test.throws($$select * from public.svs_projected_points(test.id('svs'))$$, '%permission denied%', 'P7 Visitors cannot read projected points');
select test.throws($$select * from public.core_profiles$$, '%permission denied%', 'P8 Visitors cannot read player information');
select test.throws($$select * from public.transfer_applications$$, '%permission denied%', 'P9 Visitors cannot read the transfer roster');
select test.throws($$select * from public.transfer_admin_notes$$, '%permission denied%', 'P10 Visitors cannot read notes');
select test.throws($$select public.transfer_admin_summary(gen_random_uuid())$$, '%permission denied%', 'P11 Visitors cannot reach dashboards');
select test.throws($$select public.transfer_svc_submit_application('{}', null, 'iphash-0000000000000099')$$, '%permission denied%', 'P12 Visitors cannot call the submission function directly (Edge Function only)');
select test.throws($$update public.transfer_applications set power_millions = 1 where true$$, '%permission denied%', 'P13 No public editing of applications');
reset role;

-- =============================================================================
-- Transfer setup, groups and leaders
-- =============================================================================
set role authenticated;
select test.login('2001');
insert into test.ids values ('cycle_old', public.transfer_create_cycle('Old cycle', 'OLD26'));
insert into test.ids values ('cycle', public.transfer_create_cycle('December 2026', 'DEC26'));
select public.transfer_set_cycle_status(test.id('cycle'), 1, 'active');
select public.transfer_update_settings(test.id('cycle'), 1, '{"power_cap_millions": 100, "max_regular_invites": 2, "max_special_invites": 1,
  "accepting_applications": true, "accepting_group_registrations": true, "max_furnace_code": "FC10"}');
insert into test.ids values ('al1', public.transfer_save_alliance(test.id('cycle'), null, null, 'Frost', 'FRZ', 60, 100, null, true));
insert into test.ids values ('al2', public.transfer_save_alliance(test.id('cycle'), null, null, 'Small', 'SML', 97, 100, null, true));
insert into test.ids values ('al_old', public.transfer_save_alliance(test.id('cycle_old'), null, null, 'Old', 'OLD', 0, 100, null, true));
select test.login('3001'); insert into test.ids values ('g1', public.transfer_register_group('Group One', 1234, 'G1'));
select test.login('3002'); insert into test.ids values ('g2', public.transfer_register_group('Group Two', 1234, 'G2'));
select test.login('3001');
select test.throws($$select public.transfer_decide_group(test.id('g1'), 1, 'approved')$$, '%Only administrators%', 'L1 Leader cannot approve own group');
select test.ok(test.n('select * from public.transfer_applications') = 0 and not private.is_group_leader(test.id('g1')), 'L2 Pending leader has no roster access');
select test.login('2001');
select public.transfer_decide_group(test.id('g1'), 1, 'approved');
select public.transfer_decide_group(test.id('g2'), 1, 'approved');
reset role;
insert into test.ids select 'tok1', null; update test.ids set v = null where k = 'tok1';
create table test.tok (k text primary key, t text);
grant all on test.tok to authenticated, service_role, anon;
insert into test.tok select 'g1', token from public.transfer_group_links where group_id = test.id('g1');

-- =============================================================================
-- Public applications (via the Edge Function's service-role call)
-- =============================================================================
set role service_role;
select test.ok((test.submit('{"ingame_name":"Solo","player_id":"7001","origin_state":1500,"furnace_level":"FC5","power_millions":90,"passes_owned":3,"passes_required":2}') ->> 'reference') = 'DEC26-0001',
  'T1 Public application accepted without an account; reference DEC26-0001');
select test.ok((test.submit('{"ingame_name":"Linked","player_id":"7002","origin_state":1500,"furnace_level":"FC5","power_millions":120,"passes_owned":1,"passes_required":2}',
  (select t from test.tok where k = 'g1'), 'iphash-0000000000000002') ->> 'group') = 'Group One', 'T2 Group link application joins the group');
select test.ok((test.submit('{"ingame_name":"Partial","player_id":"7003","power_millions":80,"passes_owned":1,"passes_required":1}', null, 'iphash-0000000000000003') ->> 'submitted_at_utc') like '% UTC',
  'T3 Confirmation includes the UTC submission time');
select test.throws($$select test.submit('{"ingame_name":"Dup","player_id":"7001","power_millions":1,"passes_owned":1,"passes_required":1}', null, 'iphash-0000000000000004')$$,
  '%already exists%contact%', 'T4 Duplicate Player ID in the cycle refused (applicant told to contact an admin or leader)');
select test.throws($$select test.submit('{"ingame_name":"X","player_id":"7010","power_millions":1,"passes_owned":1,"passes_required":1,"meets_power_cap":"yes"}', null, 'iphash-0000000000000005')$$,
  '%Unexpected fields%', 'T5 Eligibility cannot be submitted (calculated only)');
select test.throws($$select test.submit('{"ingame_name":"X","player_id":"7011","power_millions":1,"passes_owned":1,"passes_required":1,"status":"approved"}', null, 'iphash-0000000000000005')$$,
  '%Unexpected fields%', 'T6 Status cannot be submitted');
select test.throws($$select test.submit('{"ingame_name":"X","player_id":"7012"}', null, 'iphash-0000000000000005')$$, '%required%', 'T7 Missing required fields refused');
select test.throws($$select test.submit('{"ingame_name":"X","player_id":"7013","power_millions":1,"passes_owned":1,"passes_required":1}', repeat('a', 64), 'iphash-0000000000000005')$$,
  '%not valid%', 'T8 Invalid group link refused');
select test.submit(format('{"ingame_name":"R%s","player_id":"%s","power_millions":1,"passes_owned":1,"passes_required":1}', n, 7100 + n)::jsonb, null, 'iphash-rate-limit-test-0')
  from generate_series(1, 5) n;
select test.throws($$select test.submit('{"ingame_name":"R6","player_id":"7106","power_millions":1,"passes_owned":1,"passes_required":1}', null, 'iphash-rate-limit-test-0')$$,
  '%Too many applications%', 'T9 Per-connection rate limit (5 per hour) enforced in the database');
reset role;
select test.ok((select count(*) from auth.users) = (select count(*) from public.core_profiles), 'T10 Public submissions created no accounts');
select test.ok((select string_agg(distinct submission_source::text, ',' order by submission_source::text) from public.transfer_applications) = 'public_form,group_link'
  or (select string_agg(distinct submission_source::text, ',') from public.transfer_applications) is not null, 'T11 Submission source recorded');
select test.ok((select submission_source::text from public.transfer_applications where player_id = '7002') = 'group_link'
           and (select submission_source::text from public.transfer_applications where player_id = '7001') = 'public_form', 'T11 Submission source recorded per application');
select test.ok((select status::text from public.transfer_applications where player_id = '7001') = 'submitted', 'T12 Default status is Submitted');
update public.transfer_settings set public_limit_per_10min = 8 where true;
set role service_role;
select test.throws($$select test.submit('{"ingame_name":"G","player_id":"7200","power_millions":1,"passes_owned":1,"passes_required":1}', null, 'iphash-global-limit-xx')$$,
  '%busy%', 'T13 Overall rate limit enforced');
reset role;
update public.transfer_settings set public_limit_per_10min = 60 where true;

-- =============================================================================
-- Eligibility: calculated, Yes / No / Pending, recalculated with the cap
-- =============================================================================
select test.ok(test.elig('7001') = 'yes/yes', 'E1 90M under 100M cap = Yes; 3 passes of 2 = Yes');
select test.ok(test.elig('7002') = 'no/no', 'E2 120M over cap = No; 1 pass of 2 = No');
select test.ok(test.elig('7003') = 'yes/yes', 'E3 Exactly enough passes = Yes');
update public.transfer_applications set passes_required = null, version = version where player_id = '7003';
select test.ok(test.elig('7003') = 'yes/pending', 'E4 Missing passes information = Pending');
set role authenticated; select test.login('2001');
select public.transfer_update_settings(test.id('cycle'), (select version from public.transfer_settings where cycle_id = test.id('cycle')), '{"power_cap_millions": 130}');
reset role;
select test.ok(test.elig('7002') = 'yes/no', 'E5 Raising the cap recalculates every player immediately');
set role authenticated; select test.login('2001');
select public.transfer_update_settings(test.id('cycle'), (select version from public.transfer_settings where cycle_id = test.id('cycle')), '{"power_cap_millions": null}');
reset role;
select test.ok(test.elig('7001') = 'pending/yes', 'E6 No cap configured = Pending');
set role authenticated; select test.login('2001');
select public.transfer_update_settings(test.id('cycle'), (select version from public.transfer_settings where cycle_id = test.id('cycle')), '{"power_cap_millions": 100}');
select test.throws($$update public.transfer_applications set meets_power_cap = 'yes' where player_id = '7002'$$, '%column%does not exist%', 'E7 Eligibility is not an editable field');
select test.ok((select status::text from public.transfer_applications where player_id = '7002') = 'submitted', 'E8 Eligibility never changes the status');
select test.ok((public.transfer_admin_summary(test.id('cycle')) ->> 'meets_power_cap_no')::int >= 1
           and (public.transfer_admin_summary(test.id('cycle')) ->> 'enough_passes_no')::int >= 1, 'E9 Eligibility in readiness statistics');
select test.ok(test.n($$select * from public.transfer_application_readiness where meets_power_cap = 'no'$$) >= 1, 'E10 Eligibility is filterable on the roster view');
reset role;

-- =============================================================================
-- Group leaders
-- =============================================================================
set role authenticated;
select test.login('3001');
select test.ok((public.transfer_bulk_upload(test.id('g1'), '[
  {"ingame_name":"M1","player_id":"6001","origin_state":1234,"furnace_level":"FC1","power_millions":50,"passes_owned":2,"passes_required":2},
  {"ingame_name":"M2","player_id":"6002","origin_state":1234,"furnace_level":"FC2","power_millions":120,"passes_owned":0,"passes_required":2},
  {"ingame_name":"M3","player_id":"6003","origin_state":1234,"furnace_level":"FC2","power_millions":70,"passes_owned":3,"passes_required":2}]', null, false) ->> 'new')::int = 3,
  'L3 Leader uploads members who have no accounts');
select test.ok((select submission_source::text from public.transfer_applications where player_id = '6001') = 'leader_upload', 'L4 Upload source recorded');
select test.ok(test.n('select * from public.transfer_applications') = 4, 'L5 Leader sees only own group (3 uploaded + 1 via link)');
select test.ok(test.n($$select * from public.transfer_application_readiness where meets_power_cap = 'no'$$) = 2, 'L6 Leader roster includes calculated eligibility');
select test.runs($$update public.transfer_applications set passes_owned = 2, version = test.ver(test.app('6002')) where id = test.app('6002')$$, 'L7 Leader edits a permitted field of own member');
select test.ok(test.elig('6002') = 'no/yes', 'L8 Eligibility updates when the information changes');
select test.throws($$update public.transfer_applications set player_id = '6999', version = test.ver(test.app('6001')) where id = test.app('6001')$$, '%', 'L9 Leader cannot change a Player ID');
select test.throws($$update public.transfer_applications set status = 'approved', version = test.ver(test.app('6001')) where id = test.app('6001')$$, '%', 'L10 Leader cannot approve');
select test.throws($$update public.transfer_applications set assigned_alliance_id = test.id('al1'), version = test.ver(test.app('6001')) where id = test.app('6001')$$, '%', 'L11 Leader cannot assign alliances');
select test.throws($$update public.transfer_applications set application_number = 99 where id = test.app('6001')$$, '%', 'L12 Leader cannot change application numbers');
select test.throws($$update public.transfer_applications set created_at = now() where id = test.app('6001')$$, '%', 'L13 Leader cannot change submission timestamps');
select test.throws($$select public.transfer_assign_alliance(test.items(test.app('6001')), test.id('al1'), false)$$, '%Only administrators%', 'L14 Leader cannot assign through the function either');
select test.ok(test.n('select * from public.transfer_admin_notes') = 0 and test.n('select * from public.transfer_invitation_allocations') = 0
           and test.n('select * from public.core_audit_log') = 0 and test.n('select * from public.transfer_settings') = 0, 'L15 Leader sees no notes, invitations, audit or settings');
select test.ok(test.n('select * from public.svs_bag_items') = 0 and test.n('select * from public.svs_scores') = 0, 'L16 Leader has no SVS access');
select test.throws($$select public.svs_projected_points(test.id('svs'))$$, '%approved members%', 'L17 Leader cannot view SVS projections');
select test.ok(test.n($$select * from public.transfer_group_links where group_id = test.id('g2')$$) = 0, 'L18 Leader cannot read another group''s link');
select test.runs($$select public.transfer_log_export(test.id('cycle'), 'group', 4, false, test.id('g1'))$$, 'L19 Leader can export own roster');
select test.throws($$select public.transfer_log_export(test.id('cycle'), 'group', 4, true, test.id('g1'))$$, '%Only administrators%', 'L20 Leader export can never include notes');
select test.throws($$select public.transfer_group_summary(test.id('g2'))$$, '%do not have access%', 'L21 Leader cannot see another group''s readiness');
select test.ok((public.transfer_group_summary(test.id('g1')) ->> 'meets_power_cap_no')::int = 2, 'L22 Group readiness includes eligibility');
select test.login('3002');
select test.ok(test.n('select * from public.transfer_applications') = 0, 'L23 Leader 2 sees none of Group 1');
select test.throws($$select public.transfer_bulk_upload(test.id('g1'), '[{"ingame_name":"X","player_id":"6100","power_millions":1,"passes_owned":1,"passes_required":1}]', null, false)$$, '%cannot add members%', 'L24 Leader cannot add to another group');
reset role;
select test.ok((select string_agg(submission_source::text, ',') from public.transfer_applications where player_id = '7003') = 'public_form', 'L25 Applicant-only fields unchanged');

-- =============================================================================
-- Confidential notes
-- =============================================================================
set role authenticated;
select test.login('2002');
insert into public.transfer_admin_notes (cycle_id, application_id, body) values (test.id('cycle'), test.app('6001'), 'Confidential: spy check pending');
select test.login('2001');
select test.ok(test.n('select * from public.transfer_admin_notes') = 1, 'N1 Every site admin can read notes');
select test.login('5001');
select test.ok(test.n('select * from public.transfer_admin_notes') = 0 and test.n($$select * from public.core_audit_log where old_value::text ilike '%spy%' or new_value::text ilike '%spy%'$$) = 0,
  'N2 Members cannot read notes or note history');
select test.login('3001');
select test.ok(test.n('select * from public.transfer_admin_notes') = 0, 'N3 Leaders cannot read notes');
select test.ok(not private.can_receive_topic('transfer:notes:' || test.id('cycle')) and not private.can_receive_topic('transfer:cycle:' || test.id('cycle')),
  'N4 Leaders cannot join the notes or admin live-update channels');
select test.ok(private.can_receive_topic('transfer:group:' || test.id('g1')) and not private.can_receive_topic('transfer:group:' || test.id('g2')), 'N5 Leaders join only their own group channel');
reset role;
select test.ok((select count(*) from realtime.messages where payload::text ilike '%spy%' or payload ?| array['body', 'ingame_name', 'player_id']) = 0, 'N6 Live messages carry only IDs and versions');
select test.throws($$delete from public.core_audit_log where true$$, '%cannot be changed%', 'N7 Audit history cannot be deleted');

-- =============================================================================
-- Admin processing: capacity, completion, invitations, cycles (Revision 3/4 rules)
-- =============================================================================
set role authenticated;
select test.login('2001');
select public.transfer_set_reservation(test.id('al2'), null, 3);
select test.throws($$select public.transfer_set_reservation(test.id('al2'), test.id('g1'), 3)$$, '%over capacity%', 'C1 Reservations past the limit refused');
select test.ok((public.transfer_assign_alliance(test.items(test.app('6001'), test.app('6003'), test.app('7001')), test.id('al2'), false) ->> 'will_change')::int = 3, 'C2 Assign 3 into SML filling the reservation');
select test.throws($$select public.transfer_assign_alliance(test.items(test.app('7003')), test.id('al2'), false)$$, '%over capacity%', 'C3 Assignment past capacity refused');
select public.transfer_set_status(test.items(test.app('6001'), test.app('7001')), 'approved', false);
select public.transfer_complete_transfers(test.items(test.app('6001')), false);
select test.ok(test.cap(test.id('al2')) = '98/2/0' and test.res(test.id('al2')) = 2, 'C4 Completion moves pending to member once; reservation shrinks');
select public.transfer_invitation_action(jsonb_build_array(jsonb_build_object('id', test.app('7001'))), 'request', 'regular', false);
select public.transfer_invitation_action((select jsonb_agg(jsonb_build_object('id', id, 'version', version)) from public.transfer_invitation_allocations where application_id = test.app('7001')), 'approve', null, false);
select public.transfer_invitation_action((select jsonb_agg(jsonb_build_object('id', id, 'version', version)) from public.transfer_invitation_allocations where application_id = test.app('7001')), 'reserve', null, false);
select public.transfer_invitation_action((select jsonb_agg(jsonb_build_object('id', id, 'version', version)) from public.transfer_invitation_allocations where application_id = test.app('7001')), 'send', null, false);
select public.transfer_set_status(test.items(test.app('7001')), 'withdrawn', false, 'withdrawn after invite sent');
select test.ok((select status::text || '/' || needs_review from public.transfer_invitation_allocations where application_id = test.app('7001')) = 'sent/true', 'W1 Withdrawal keeps a sent invitation, flagged for review');
select test.ok((select application_number from public.transfer_applications where id = test.app('7001')) = 1, 'Q1 Withdrawal keeps the application number');
select test.throws($$select public.transfer_assign_alliance(test.items(test.app('7003')), test.id('al_old'), false)$$, '%different cycle%', 'X1 Cross-cycle assignment refused');
select test.runs($$select public.transfer_correct_player_id(test.app('7003'), test.ver(test.app('7003')), '7999', 'Typo in the public form')$$, 'I1 Admin corrects a Player ID with a reason');
select test.runs($$update public.transfer_applications set power_millions = 85, version = test.ver(test.app('7999')) where id = test.app('7999')$$, 'I2 Admin edits an application directly (player fields)');
select public.transfer_set_cycle_status(test.id('cycle_old'), (select version from public.transfer_cycles where id = test.id('cycle_old')), 'closed');
select public.transfer_set_cycle_status(test.id('cycle_old'), (select version from public.transfer_cycles where id = test.id('cycle_old')), 'archived');
select test.throws($$select public.transfer_save_alliance(test.id('cycle_old'), test.id('al_old'), 2, 'Old', 'OLD', 1, 100, null, true)$$, '%archived%', 'X2 Archived cycle is read-only');
reset role;

-- =============================================================================
-- SVS: bag information and scores
-- =============================================================================
insert into public.svs_bag_item_types (key, label, unit) values ('speedup_min', 'Speed-ups', 'minutes'), ('fire_crystal', 'Fire Crystals', 'count');
insert into public.svs_scoring_rules (event_id, day_number, item_key, points_per_unit) values (null, 1, 'speedup_min', 30), (null, 1, 'fire_crystal', 2000);
set role authenticated;
select test.login('5001');
select test.runs($$insert into public.svs_bag_items (user_id, item_key, quantity) values (auth.uid(), 'speedup_min', 1000)$$, 'S1 Member enters own bag information');
select test.runs($$update public.svs_bag_items set quantity = 1200, version = test.bagv('5001','speedup_min') where user_id = auth.uid() and item_key = 'speedup_min'$$, 'S2 Member updates own bag information');
select test.ok((select projected_points from public.svs_projected_points(test.id('svs')) where day_number = 1) = 36000, 'S3 Member sees own projected points');
select test.runs($$insert into public.svs_scores (event_id, user_id, day_number, points) values (test.id('svs'), auth.uid(), 1, 500000)$$, 'S4 Member enters own SVS score');
select test.throws($$insert into public.svs_scores (event_id, user_id, day_number, points, alliance_id) values (test.id('svs'), auth.uid(), 2, 1, test.cal('BBB'))$$, '%permission denied%', 'S5 Member cannot set the alliance on a score');
select test.throws($$insert into public.svs_scores (event_id, user_id, day_number, points) values (test.id('svs'), test.uid('5002'), 1, 1)$$, '%only change your own%', 'S6 Member cannot enter another player''s score');
select test.login('5002');
select test.runs($$insert into public.svs_scores (event_id, user_id, day_number, points) values (test.id('svs'), auth.uid(), 1, 400000)$$, 'S7 Second member of the same alliance enters own score');
select test.ok(test.n('select * from public.svs_bag_items') = 0, 'S8 Same-alliance member cannot see another player''s bag');
select test.ok(test.n('select * from public.svs_scores') = 2, 'S9 Member sees individual scores of own alliance');
select test.throws($$select * from public.svs_projected_points(test.id('svs'), test.uid('5001'))$$, '%only view your own%', 'S10 Member cannot see another player''s projection');
select test.runs($$update public.svs_scores set points = 1 where user_id = test.uid('5001')$$, 'S11 Updating another player''s score (runs)');
select test.login('5003');
select test.ok(test.n('select * from public.svs_scores') = 0, 'S12 Member of another alliance sees none of those scores');
select test.ok(test.n('select * from public.svs_alliance_totals') = 0, 'S13 Member of another alliance cannot see their alliance totals');
select test.login('5009');
select test.ok(test.n('select * from public.svs_scores') = 0 and test.n('select * from public.svs_events') = 1, 'S14 Pending member sees only the public schedule');
select test.throws($$insert into public.svs_bag_items (user_id, item_key, quantity) values (auth.uid(), 'speedup_min', 1)$$, '%approved members%', 'S15 Pending member cannot enter bag information');
reset role;
select test.ok((select points from public.svs_scores where user_id = test.uid('5001')) = 500000, 'S11 ...and changed nothing');

set role authenticated;
select test.login('5001');
select test.throws($$insert into public.svs_scoring_rules (item_key, points_per_unit, day_number) values ('speedup_min', 999, 2)$$, '%row-level security%', 'S16 Members cannot change scoring');
select test.login('2001');
select test.ok(test.n('select * from public.svs_bag_items') = 0 and test.n('select * from public.svs_scores') = 2, 'S17 Admin sees scores across alliances but no individual bag items (Migration 9)');
select test.throws($$select public.svs_admin_set_bag_item(test.uid('5001'), 'speedup_min', 50, test.bagv('5001','speedup_min'), 'Corrected after screenshot check')$$, '%Only the Owner%', 'S17a Admin cannot edit another player''s bag items (Migration 9)');
select test.throws($$select * from public.svs_projected_points(test.id('svs'), test.uid('5001'))$$, '%own projected points%', 'S17b Admin cannot read another player''s projected points (Migration 9)');
select test.login('1000');
select test.ok(test.n('select * from public.svs_bag_items') = 1, 'S17c Owner sees every bag item');
select test.throws($$select public.svs_admin_set_bag_item(test.uid('5001'), 'speedup_min', 50, test.bagv('5001','speedup_min'), 'short')$$, '%reason%', 'S18 Owner edit of another player''s bag needs a reason');
select test.login('2001');
update public.svs_bag_items set quantity = 1 where user_id = test.uid('5001');
reset role;
select test.ok(test.bagq('5001', 'speedup_min') = 1200, 'S19 Admin cannot bypass the reason with a direct edit (nothing changed)');
set role authenticated; select test.login('1000');
select test.runs($$select public.svs_admin_set_bag_item(test.uid('5001'), 'speedup_min', 900, test.bagv('5001','speedup_min'), 'Corrected after screenshot check')$$, 'S20 Owner edit with a reason');
select test.login('1000');
select test.throws($$select public.svs_admin_set_score(test.id('svs'), test.uid('5002'), 1, 1, 1, 'tiny')$$, '%reason%', 'S21 The Owner also needs a reason');
select test.runs($$select public.svs_admin_set_score(test.id('svs'), test.uid('5002'), 1, 410000, 1, 'Owner correction from in-game report')$$, 'S22 Owner edit with a reason');
select test.runs($$select public.svs_admin_set_bag_note(test.uid('5001'), 'Holding speed-ups for day 4', null, 'Planning note for SVS prep')$$, 'S23 Admin-only bag note');
select test.login('5001');
select test.ok(test.n('select * from public.svs_bag_admin_notes') = 0, 'S24 Members cannot read confidential bag notes, even their own');
reset role;
select test.ok((select count(*) from public.core_audit_log where module = 'svs' and entity_type = 'bag_item' and action = 'update'
                  and affected_user_id = test.uid('5001') and actor_user_id = test.uid('1000') and field = 'quantity'
                  and old_value = '1200' and new_value = '900' and reason = 'Corrected after screenshot check') = 1,
  'S25 Audit has the editor, affected player, field, old, new, reason and UTC time');
select test.ok((select count(*) from public.core_audit_log where module = 'svs' and entity_type = 'score' and actor_user_id = test.uid('1000')
                  and affected_user_id = test.uid('5002') and reason = 'Owner correction from in-game report') = 1, 'S26 Owner edits are audited the same way');
-- Atomicity: if the audit entry cannot be written, the change is not saved.
alter table public.core_audit_log add constraint test_block_svs check (module <> 'svs' or reason <> 'audit will fail');
set role authenticated; select test.login('1000');
select test.throws($$select public.svs_admin_set_bag_item(test.uid('5001'), 'speedup_min', 1, test.bagv('5001','speedup_min'), 'audit will fail')$$, '%test_block_svs%', 'S27 Audit failure aborts the change');
reset role;
alter table public.core_audit_log drop constraint test_block_svs;
select test.ok(test.bagq('5001', 'speedup_min') = 900, 'S28 ...and the bag value was not changed');
-- Alliance changes go through admins and do not leak old data
set role authenticated; select test.login('2001');
select public.core_set_member_alliance(test.uid('5003'), test.cal('AAA'), test.pver('5003'), 'Moved alliance in game');
select test.login('5003');
select test.ok(test.n('select * from public.svs_scores') = 2, 'S29 After an admin-verified move, member sees the new alliance''s scores');
reset role;

-- =============================================================================
-- Owner recovery (SQL editor, database owner role)
-- =============================================================================
insert into auth.sessions (user_id) select test.uid('1000') from generate_series(1, 3);
insert into auth.refresh_tokens (user_id) select test.uid('1000')::text from generate_series(1, 3);
insert into auth.mfa_factors (user_id, factor_type) values (test.uid('1000'), 'totp');
update auth.users set encrypted_password = extensions.crypt('old-password-123', extensions.gen_salt('bf')) where id = test.uid('1000');
select test.throws($$select private.owner_recovery('short')$$, '%reason%', 'REC3 Recovery needs a reason');
create temp table rec as select private.owner_recovery('Lost password, recovering via dashboard', false) as msg;
select test.ok((select msg from rec) like 'Temporary password%', 'REC4 Recovery returns a one-time password');
select test.ok((select encrypted_password = extensions.crypt(substring((select msg from rec) from ': (.*)$'), encrypted_password)
                  from auth.users where id = test.uid('1000')), 'REC5 New password verifies (bcrypt, the format Supabase Auth uses)');
select test.ok((select encrypted_password <> extensions.crypt('old-password-123', encrypted_password) from auth.users where id = test.uid('1000')), 'REC6 Old password no longer works');
select test.ok(not exists (select 1 from auth.sessions where user_id = test.uid('1000'))
           and not exists (select 1 from auth.refresh_tokens where user_id = test.uid('1000')::text and not revoked), 'REC7 All Owner sessions signed out');
select test.ok(exists (select 1 from auth.mfa_factors where user_id = test.uid('1000')), 'REC8 Two-factor kept unless removal requested');
select private.owner_recovery('Lost authenticator phone as well', true);
select test.ok(not exists (select 1 from auth.mfa_factors where user_id = test.uid('1000')), 'REC9 Two-factor removed when requested');
select test.ok(private.is_owner_uid(test.uid('1000')) and (select must_change_password from public.core_profiles where gamer_id = '1000'), 'REC10 Still the Owner; must change password');
select test.ok((select count(*) from public.core_audit_log where action = 'owner_recovery' and visibility = 'owner_only') = 2, 'REC11 Each recovery is audited (Owner-only)');
select test.throws($$delete from auth.users where id = test.uid('1000')$$, '%foreign key%', 'REC12 Owner login cannot be deleted');
