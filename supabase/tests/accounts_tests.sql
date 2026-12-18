-- LOCAL TESTING ONLY. Account details, alliance privileges, member management
-- and bag privacy (migration 20261218000100). Run after security_tests.sql,
-- svs_phase1_tests.sql and svs_phase2_tests.sql.
--   Owner 1000 · site admin 2001 · AAA: 5001, 5002, 5003 · new below.
\set ON_ERROR_STOP 1
\set QUIET 1

create function test.reg(p_gamer text, p_name text, p_rank text, p_farm text, p_tag text) returns void language sql security definer as $$
  insert into auth.users (email, raw_user_meta_data) values (p_gamer || '@login.state3915-test.gg',
    jsonb_strip_nulls(jsonb_build_object('gamer_id', p_gamer, 'signup_kind', 'member', 'ingame_name', p_name, 'current_state', 3915,
      'game_rank', p_rank, 'farm_account', p_farm, 'alliance_id', test.cal(p_tag)))) $$;
create function test.role(p_gamer text) returns text language sql security definer as $$
  select role from public.core_alliance_roles where user_id = test.uid(p_gamer) $$;
create function test.rank(p_gamer text) returns text language sql security definer as $$
  select game_rank from public.core_profiles where gamer_id = p_gamer $$;
grant execute on all functions in schema test to anon, authenticated, service_role;

-- Registration -----------------------------------------------------------------
set role authenticated; select test.login('1000'); select public.core_set_registration_open(true); reset role;
select test.throws($$select test.reg('6101', 'NoRank', null, 'false', 'AAA')$$, '%in-game rank%', 'AC1 Registration requires a rank');
select test.throws($$select test.reg('6101', 'BadRank', 'R9', 'false', 'AAA')$$, '%in-game rank%', 'AC2 Registration rejects an invalid rank');
select test.throws($$select test.reg('6101', 'NoFarm', 'R1', null, 'AAA')$$, '%farm account%', 'AC3 Registration requires farm Yes/No');
select test.runs($$select test.reg('6101', 'LeaderAAA', 'R5', 'false', 'AAA')$$, 'AC4 R5 registers');
select test.runs($$select test.reg('6102', 'OfficerAAA', 'R4', 'false', 'AAA')$$, 'AC5 R4 registers');
select test.runs($$select test.reg('6103', 'R3AAA', 'R3', 'true', 'AAA')$$, 'AC6 R3 farm account registers');
select test.runs($$select test.reg('6104', 'R4bAAA', 'R4', 'false', 'AAA')$$, 'AC7 second R4 registers');
select test.runs($$select test.reg('6201', 'MemberBBB', 'R2', 'false', 'BBB')$$, 'AC8 BBB member registers');
select test.runs($$select test.reg('6105', 'PendingAAA', 'R1', 'false', 'AAA')$$, 'AC9 pending member registers');
select test.ok((select game_rank || '/' || farm_account || '/' || account_status from public.core_profiles where gamer_id = '6103') = 'R3/true/pending', 'AC10 Rank and farm stored; account pending');
select test.ok(test.role('6101') is null, 'AC11 Self-reported R5 grants no privilege');
set role authenticated; select test.login('2001');
select public.core_decide_member(test.uid(g), true, test.pver(g), test.cal(t)) from (values ('6101','AAA'),('6102','AAA'),('6103','AAA'),('6104','AAA'),('6201','BBB')) v(g, t);
select test.login('1000'); select public.core_set_registration_open(false); reset role;

-- Granting privileges ----------------------------------------------------------
set role authenticated; select test.login('2001');
select test.throws($$select public.core_set_alliance_role(test.uid('6101'), 'leader')$$, '%Only the Owner%', 'AP1 Site admin cannot verify an R5 leader');
select test.login('6101');
select test.throws($$select public.core_set_alliance_role(test.uid('6101'), 'leader')$$, '%Only the Owner%', 'AP2 Player cannot verify themselves as leader');
select test.throws($$select public.core_set_alliance_role(test.uid('6102'), 'officer')$$, '%Only the Owner or%', 'AP3 Unverified R5 cannot authorize R4s');
select test.login('1000');
select test.throws($$select public.core_set_alliance_role(test.uid('6102'), 'leader')$$, '%rank to R5%', 'AP4 Leader privilege requires rank R5');
select test.runs($$select public.core_set_alliance_role(test.uid('6101'), 'leader')$$, 'AP5 Owner verifies the R5 leader');
select test.throws($$select public.core_set_alliance_role(test.uid('6105'), 'officer')$$, '%active State members%', 'AP6 Pending member cannot receive privileges');
select test.login('6101');
select test.throws($$select public.core_set_alliance_role(test.uid('6103'), 'officer')$$, '%Only R4 members%', 'AP7 Officer privilege requires rank R4');
select test.throws($$select public.core_set_alliance_role(test.uid('6201'), 'officer')$$, '%Only the Owner or%', 'AP8 Leader cannot authorize another alliance''s member');
select test.runs($$select public.core_set_alliance_role(test.uid('6102'), 'officer')$$, 'AP9 Verified leader authorizes an R4 administrator');
select test.throws($$select public.core_set_alliance_role(test.uid('6101'), null)$$, '%cannot revoke%', 'AP10 Leader cannot revoke own leadership');
select test.login('6102');
select test.throws($$select public.core_set_alliance_role(test.uid('6104'), 'officer')$$, '%Only the Owner or%', 'AP11 Officer cannot assign administrative privileges');
select test.throws($$select public.core_set_alliance_role(test.uid('6102'), null)$$, '%cannot revoke%', 'AP12 Officer cannot revoke privileges');
select test.throws($$insert into public.core_alliance_roles (user_id, alliance_id, role) values (test.uid('6103'), test.cal('AAA'), 'officer')$$, '%permission denied%', 'AP13 No direct writes to privileges');
select test.login('6103');
select test.throws($$update public.core_profiles set game_rank = 'R5', version = test.pver('6103') where user_id = auth.uid()$$, '%permission denied%', 'AP14 Player cannot change own rank directly');
select test.throws($$select public.core_manage_member(auth.uid(), test.pver('6103'), '{"game_rank":"R5"}')$$, '%managed by your alliance leadership%', 'AP15 Player cannot change own rank via the function');
select test.runs($$update public.core_profiles set farm_account = false, version = test.pver('6103') where user_id = auth.uid()$$, 'AP16 Player can change own farm status');
select test.runs($$select public.core_manage_member(auth.uid(), test.pver('6103'), '{"ingame_name":"R3AAAx"}')$$, 'AP17 Player can change own in-game name');
select test.throws($$select public.core_manage_member(test.uid('6201'), test.pver('6201'), '{"ingame_name":"x"}')$$, '%permission%', 'AP18 Regular member cannot manage others');
reset role;

-- Hierarchy -------------------------------------------------------------------------
set role authenticated; select test.login('6102');   -- authorized R4 (officer)
select test.runs($$select public.core_manage_member(test.uid('6103'), test.pver('6103'), '{"game_rank":"R2","farm_account":true}')$$, 'H1 Officer manages an R3 (rank + farm)');
select test.throws($$select public.core_manage_member(test.uid('6103'), test.pver('6103'), '{"game_rank":"R4"}')$$, '%R3 to R1%', 'H2 Officer cannot promote to R4');
select test.throws($$select public.core_manage_member(test.uid('6104'), test.pver('6104'), '{"ingame_name":"x"}')$$, '%permission%', 'H3 Officer cannot manage another R4');
select test.throws($$select public.core_manage_member(test.uid('6101'), test.pver('6101'), '{"ingame_name":"x"}')$$, '%permission%', 'H4 Officer cannot manage the R5');
select test.throws($$select public.core_manage_member(test.uid('6201'), test.pver('6201'), '{"ingame_name":"x"}')$$, '%permission%', 'H5 Officer cannot manage another alliance');
select test.throws($$select public.core_manage_member(test.uid('6103'), test.pver('6103'), '{"alliance_id":"00000000-0000-0000-0000-000000000000"}')$$, '%only remove%', 'H6 Officer cannot move members to another alliance');
select test.throws($$select public.core_manage_member(test.uid('6103'), test.pver('6103'), '{"current_state":1}')$$, '%Only administrators%', 'H7 Officer cannot change state');
select test.throws($$select public.core_manage_member(test.uid('6103'), 1, '{"ingame_name":"x"}')$$, 'conflict%', 'H8 Stale version rejected');
select test.login('6101');   -- verified R5
select test.runs($$select public.core_manage_member(test.uid('6104'), test.pver('6104'), '{"ingame_name":"R4bRenamed"}')$$, 'H9 Leader manages an R4');
select test.throws($$select public.core_manage_member(test.uid('6104'), test.pver('6104'), '{"game_rank":"R5"}')$$, '%R4 to R1%', 'H10 Leader cannot create another R5');
select test.throws($$select public.core_manage_member(test.uid('2001'), test.pver('2001'), '{"ingame_name":"x"}')$$, '%permission%', 'H11 Leader cannot manage a site administrator');
select test.throws($$select public.core_manage_member(test.uid('1000'), test.pver('1000'), '{"ingame_name":"x"}')$$, '%permission%', 'H12 Leader cannot manage the Owner');
select test.login('2001');
select test.runs($$select public.core_manage_member(test.uid('6201'), test.pver('6201'), '{"current_state":3915,"game_rank":"R3"}')$$, 'H13 Site admin manages any member without a reason');
select test.throws($$select public.core_manage_member(test.uid('1000'), test.pver('1000'), '{"ingame_name":"x"}')$$, '%permission%', 'H14 Site admin cannot manage the Owner');
select test.login('1000');
select test.runs($$select public.core_manage_member(test.uid('6201'), test.pver('6201'), '{"farm_account":true}')$$, 'H15 Owner manages any member');
reset role;
select test.ok((select count(*) from public.core_audit_log where entity_type = 'profile' and field = 'game_rank' and reason like 'Profile update (officer)%') = 1, 'H16 Routine officer change audited automatically (no reason entered)');
select test.ok((select count(*) from public.core_audit_log where entity_type = 'alliance_role' and action = 'grant') = 2, 'H17 Privilege grants audited');

-- Bag privacy -----------------------------------------------------------------------
set role authenticated;
select test.login('6103'); select test.runs($$insert into public.svs_bags (event_id, user_id, submitted) values (test.id('svs'), auth.uid(), '{"values":{"sp_general":5}}')$$, 'B0 R3 submits a bag');
select test.login('6201'); select test.runs($$insert into public.svs_bags (event_id, user_id, submitted) values (test.id('svs'), auth.uid(), '{"values":{"sp_general":9}}')$$, 'B0b BBB member submits a bag');
select test.login('6101');
select test.ok(test.n($$select 1 from public.svs_bags where user_id = test.uid('6103')$$) = 1, 'B1 Verified R5 sees their member''s bag');
select test.ok(test.n($$select 1 from public.svs_bags where user_id = test.uid('6201')$$) = 0, 'B2 R5 cannot see another alliance''s bags');
select test.login('6102');
select test.ok(test.n($$select 1 from public.svs_bags where user_id = test.uid('6103')$$) = 1, 'B3 Authorized R4 sees their alliance''s bags');
select test.login('6104');
select test.ok(test.n($$select 1 from public.svs_bags where user_id = test.uid('6103')$$) = 0, 'B4 R4 without privileges cannot see others'' bags');
select test.login('5001');
select test.ok(test.n($$select 1 from public.svs_bags where user_id = test.uid('6103')$$) = 0, 'B5 Regular member cannot see another member''s bag');
select test.ok(test.n($$select 1 from public.svs_bags where user_id = auth.uid()$$) = 1, 'B6 Member still sees own bag');
select test.login('6101');
update public.svs_bags set submitted = '{"values":{}}', version = 99 where user_id = test.uid('6103');
reset role;
select test.ok((select submitted ->> 'values' <> '{}' from public.svs_bags where user_id = test.uid('6103')), 'B7 Leaders can view, not change, members'' bags');

-- Alliance overview -----------------------------------------------------------------
set role authenticated; select test.login('5001');
select test.ok((select count(*) from public.alliance_overview(test.cal('AAA'), test.id('svs')) where gamer_id is not null or account_status is not null or user_id is not null) = 0, 'O1 Regular member sees no Gamer IDs, statuses or account ids');
select test.ok((select bag_status from public.alliance_overview(test.cal('AAA'), test.id('svs')) where ingame_name = 'R3AAAx') = 'submitted', 'O2 Members see who submitted');
select test.ok((select count(*) from public.alliance_overview(test.cal('AAA'), test.id('svs')) where ingame_name = 'PendingAAA') = 0, 'O3 Members do not see pending registrations');
select test.throws($$select * from public.alliance_overview(test.cal('BBB'), test.id('svs'))$$, '%own alliance%', 'O4 Member cannot view another alliance');
select test.login('6101');
select test.ok((select count(*) from public.alliance_overview(test.cal('AAA'), test.id('svs')) where gamer_id is not null) >= 6, 'O5 Leader sees the full roster with Gamer IDs');
select test.ok((select alliance_role from public.alliance_overview(test.cal('AAA'), test.id('svs')) where ingame_name = 'OfficerAAA') = 'officer', 'O6 R4 administrative privilege shown');
select test.ok((select account_status from public.alliance_overview(test.cal('AAA'), test.id('svs')) where ingame_name = 'PendingAAA') = 'pending', 'O7 Leader sees pending registrations for the alliance');
select test.throws($$select * from public.alliance_overview(test.cal('BBB'), test.id('svs'))$$, '%own alliance%', 'O8 Leader cannot view another alliance');
select test.login('6105');
select test.throws($$select * from public.alliance_overview(test.cal('AAA'), test.id('svs'))$$, '%own alliance%', 'O9 Pending member cannot view the alliance');
select test.login('5009');
select test.throws($$select * from public.alliance_overview(test.cal('AAA'), test.id('svs'))$$, '%own alliance%', 'O9b Member without a verified alliance cannot view an alliance');
select test.login('1000');
select test.ok(test.n($$select * from public.alliance_overview(test.cal('BBB'), test.id('svs')) where ingame_name = 'MemberBBB' and gamer_id = '6201'$$) = 1, 'O10 Owner views any alliance (full roster)');
reset role;
set role anon;
select test.throws($$select * from public.alliance_overview(test.id('svs'), test.id('svs'))$$, '%permission denied%', 'O11 Visitors cannot call the overview');
select test.throws($$select * from public.core_alliance_roles$$, '%permission denied%', 'O12 Visitors cannot read privileges');
reset role;

-- Automatic revocation ------------------------------------------------------------------
set role authenticated; select test.login('6101');
select test.runs($$select public.core_manage_member(test.uid('6102'), test.pver('6102'), '{"game_rank":"R3"}')$$, 'R1 Leader demotes the authorized R4');
reset role;
select test.ok(test.role('6102') is null, 'R2 Demotion below R4 revoked the privilege automatically');
select test.ok((select count(*) from public.core_audit_log where entity_type = 'alliance_role' and action = 'auto_revoke' and reason = 'Below rank R4') = 1, 'R3 Automatic revocation audited');
set role authenticated; select test.login('6102');
select test.ok(test.n($$select 1 from public.svs_bags where user_id = test.uid('6103')$$) = 0, 'R4 Revoked officer loses bag access immediately');
select test.login('1000');
select public.core_manage_member(test.uid('6104'), test.pver('6104'), '{"game_rank":"R4"}');
select public.core_set_alliance_role(test.uid('6104'), 'officer');
select test.runs($$select public.core_manage_member(test.uid('6104'), test.pver('6104'), '{"alliance_id":null}')$$, 'R5 Owner removes an officer from the alliance');
reset role;
select test.ok(test.role('6104') is null, 'R6 Leaving the alliance revoked the privilege');
set role authenticated; select test.login('2001');
select test.runs($$select public.core_set_account_status(test.uid('6101'), 'suspended', test.pver('6101'), 'Suspension test for privileges')$$, 'R7 Admin suspends the leader');
reset role;
select test.ok(test.role('6101') is null, 'R8 Suspension revoked leadership');
set role authenticated; select test.login('6101');
select test.ok(test.n($$select 1 from public.svs_bags where user_id = test.uid('6103')$$) = 0, 'R9 Suspended leader has no bag access');
reset role;

-- Existing features unaffected --------------------------------------------------------
select test.ok((select count(*) from public.core_owner) = 1 and private.is_owner_uid(test.uid('1000')), 'X1 Owner preserved');
select test.ok(not (select registration_open from public.core_site_settings), 'X2 Registration closed again');
set role authenticated; select test.login('6104');
select test.throws($$select * from public.alliance_overview(test.cal('AAA'), test.id('svs'))$$, '%own alliance%', 'O9c Active member without an alliance cannot view an alliance');
reset role;
