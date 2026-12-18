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
insert into public.core_alliances (tag, name, active) values ('ZZZ', 'Disbanded', false);
select test.throws($$select test.reg('6198', 'NoAlliance', 'R1', 'false', 'NONE')$$, '%Choose your alliance%', 'AC12 State member registration requires an alliance');
select test.throws($$select test.reg('6199', 'OldAlliance', 'R1', 'false', 'ZZZ')$$, '%active alliance%', 'AC13 Registration rejects an inactive alliance');
select test.throws($$insert into auth.users (email, raw_user_meta_data) values ('6197@login.state3915-test.gg',
  '{"gamer_id":"6197","signup_kind":"member","ingame_name":"X","current_state":1,"game_rank":"R1","farm_account":"false","alliance_id":"not-a-uuid"}')$$, '%active alliance%', 'AC14 Registration rejects a malformed alliance');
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
select test.throws($$select public.core_manage_member(test.uid('6103'), test.pver('6103'), '{"alliance_id":"00000000-0000-0000-0000-000000000000"}')$$, '%Only the Owner, administrators%', 'H6 Officer cannot move members to another alliance');
select test.throws($$select public.core_manage_member(test.uid('6103'), test.pver('6103'), '{"alliance_id":null}')$$, '%Only the Owner, administrators%', 'H6b Officer cannot remove members from the alliance');
select test.runs($$select public.core_manage_member(test.uid('6103'), test.pver('6103'), '{"farm_account":true}')$$, 'H6c Officer can still edit an R3 member''s details');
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
set role authenticated; select test.login('2001');
select test.ok(test.n($$select 1 from public.svs_bags where user_id = test.uid('6103')$$) = 0, 'B8 Site administrator cannot see a member''s bag');
select test.ok(test.n($$select 1 from public.svs_bags where user_id <> auth.uid()$$) = 0, 'B9 Site administrator sees no other player''s bag at all');
select test.ok((select bag_status from public.svs_bag_status(test.id('svs')) where user_id = test.uid('6103')) = 'submitted', 'B10 Administrators see submission status only (svs_bag_status)');
select test.ok((select can_view_bag from public.alliance_overview(test.cal('AAA'), test.id('svs')) where ingame_name like 'R3AAA%') is false, 'B11 Overview: administrator is not offered the bag');
select test.ok(test.n($$select 1 from public.core_audit_log where entity_type = 'bag' and (new_value is not null or old_value is not null)$$) = 0, 'B12 Administrators cannot read bag contents through the audit log');
select test.throws($$select public.svs_admin_save_bag(test.id('svs'), test.uid('6103'), '{"values":{}}', 1, 'Trying an admin edit here')$$, '%Only the Owner%', 'B13 Administrator cannot edit (and so reveal/replace) a bag');
select test.login('6101');
select test.ok((select can_view_bag from public.alliance_overview(test.cal('AAA'), test.id('svs')) where ingame_name like 'R3AAA%'), 'B14 Overview: verified R5 is offered the bag');
select test.throws($$select public.svs_admin_save_bag(test.id('svs'), test.uid('6103'), '{"values":{}}', 1, 'Trying a leader edit here')$$, '%Only the Owner%', 'B15 Leader cannot edit a member''s bag');
select test.throws($$select * from public.svs_bag_status(test.id('svs'))$$, '%Only administrators%', 'B16 Non-administrators cannot list state-wide bag status');
select test.login('1000');
select test.ok(test.n($$select 1 from public.svs_bags where user_id = test.uid('6103')$$) = 1, 'B17 Owner sees every bag');
reset role;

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

-- Alliance statistics (one definition for every view) ------------------------------------
create function test.expected_stats(p_tag text) returns text language sql security definer as $$
  select row(
    (select count(*) from public.core_profiles where account_class = 'state_member' and account_status = 'active' and alliance_id = test.cal(p_tag)),
    (select count(*) from public.core_profiles where account_class = 'state_member' and account_status = 'pending' and requested_alliance_id = test.cal(p_tag)),
    (select count(*) from public.core_profiles p join public.svs_bags b on b.user_id = p.user_id and b.event_id = test.id('svs') and b.submitted is not null
      where p.account_class = 'state_member' and p.account_status = 'active' and p.alliance_id = test.cal(p_tag)),
    (select count(*) from public.core_profiles where account_class = 'state_member' and account_status = 'active' and alliance_id = test.cal(p_tag) and farm_account),
    (select coalesce(sum(private.bag_points(b.submitted -> 'values', (select max_furnace_level from public.core_state_settings))), 0)
       from public.core_profiles p join public.svs_bags b on b.user_id = p.user_id and b.event_id = test.id('svs') and b.submitted is not null
      where p.account_class = 'state_member' and p.account_status = 'active' and p.alliance_id = test.cal(p_tag)))::text $$;
create function test.stats_text(p_tag text) returns text language sql as $$
  select row(active_members, pending_members, bags_submitted, farm_accounts, est_points)::text from public.alliance_stats(test.cal(p_tag), test.id('svs')) $$;
grant execute on all functions in schema test to anon, authenticated, service_role;
-- A bag with known points (Mithril 144,000 + 2 Charm Guides 140) for an AAA member
set role authenticated; select test.login('6102');
select test.runs($$insert into public.svs_bags (event_id, user_id, submitted) values (test.id('svs'), auth.uid(), '{"values":{"d5_mithril":1,"d1_charm_guide":2}}')$$, 'S0 R4 submits a bag with known points');
select test.login('5002');
select test.ok(test.stats_text('AAA') = test.expected_stats('AAA'), 'S1 Member stats match the definition (active only, pending separate)');
select test.ok((select est_points >= 144140 from public.alliance_stats(test.cal('AAA'), test.id('svs'))), 'S2 Members see estimated submitted bag points');
select test.ok((select pending_members >= 1 and active_members = (select count(*) from public.alliance_overview(test.cal('AAA'), test.id('svs')))
  from public.alliance_stats(test.cal('AAA'), test.id('svs'))), 'S3 Member view: roster and statistics agree; pending excluded');
select test.ok((select completion_pct = case when active_members = 0 then 0 else round(100.0 * bags_submitted / active_members) end
  from public.alliance_stats(test.cal('AAA'), test.id('svs'))), 'S4 Completion % = submitted / active members');
select test.login('6101'); select test.ok(test.stats_text('AAA') = test.expected_stats('AAA'), 'S5 Leader sees identical statistics');
select test.ok((select count(*) from public.alliance_overview(test.cal('AAA'), test.id('svs')) where account_status = 'active')
  = (select active_members from public.alliance_stats(test.cal('AAA'), test.id('svs'))), 'S6 Leader view: active roster rows = active members');
select test.login('1000'); select test.ok(test.stats_text('AAA') = test.expected_stats('AAA'), 'S7 Owner sees identical statistics');
select test.login('2001'); select test.ok(test.stats_text('AAA') = test.expected_stats('AAA'), 'S8 Administrator sees identical statistics (aggregates only)');
select test.login('6201'); select test.throws($$select * from public.alliance_stats(test.cal('AAA'), test.id('svs'))$$, '%own alliance%', 'S9 Other alliance cannot see statistics');
select test.login('6105'); select test.throws($$select * from public.alliance_stats(test.cal('AAA'), test.id('svs'))$$, '%own alliance%', 'S10 Pending member cannot see statistics');
reset role; set role anon;
select test.throws($$select * from public.alliance_stats(test.cal('AAA'), test.id('svs'))$$, '%permission denied%', 'S11 Visitors cannot see statistics');
reset role;

-- Pending members never appear in a regular member's roster --------------------------
set role authenticated; select test.login('5002');
select test.ok((select count(*) from public.alliance_overview(test.cal('AAA'), test.id('svs')) where ingame_name = 'PendingAAA') = 0, 'P1 Regular member roster excludes pending registrations');
select test.login('6101');
select test.ok((select count(*) from public.alliance_overview(test.cal('AAA'), test.id('svs')) where ingame_name = 'PendingAAA' and account_status = 'pending') = 1, 'P2 Leader roster lists the pending registration separately (status pending)');
reset role;

-- Registration approvals ----------------------------------------------------------------
set role authenticated; select test.login('1000'); select public.core_set_registration_open(true); reset role;
select test.reg('6301', 'ApplicantA', 'R3', 'false', 'AAA');
select test.reg('6302', 'ApplicantB', 'R2', 'false', 'AAA');
select test.reg('6303', 'ApplicantBBB', 'R2', 'false', 'BBB');
select test.reg('6304', 'ApplicantC', 'R1', 'true', 'AAA');
select test.reg('6305', 'NewOfficer', 'R4', 'false', 'AAA');
select test.reg('6306', 'UnverifiedR5', 'R5', 'false', 'AAA');
select test.reg('6307', 'ApplicantD', 'R1', 'false', 'AAA');
set role authenticated; select test.login('1000');
select public.core_set_registration_open(false);
select public.core_decide_member(test.uid(g), true, test.pver(g), test.cal('AAA')) from (values ('6305'), ('6306')) v(g);
select public.core_set_alliance_role(test.uid('6305'), 'officer');
select test.login('6305');
select test.throws($$select public.core_decide_member(test.uid('6301'), true, test.pver('6301'))$$, '%verified R5%', 'D1 Authorized R4 cannot approve registrations');
select test.throws($$select public.core_decide_member(test.uid('6301'), false, test.pver('6301'), null, 'Not in our alliance roster')$$, '%verified R5%', 'D2 Authorized R4 cannot reject registrations');
select test.login('6306');
select test.throws($$select public.core_decide_member(test.uid('6301'), true, test.pver('6301'))$$, '%verified R5%', 'D3 Unverified R5 cannot approve registrations');
select test.login('5002');
select test.throws($$select public.core_decide_member(test.uid('6301'), true, test.pver('6301'))$$, '%verified R5%', 'D4 Regular member cannot approve registrations');
select test.login('6101');
select test.throws($$select public.core_decide_member(test.uid('6303'), true, test.pver('6303'))$$, '%verified R5%', 'D5 Verified R5 cannot approve another alliance''s registration');
select test.throws($$select public.core_decide_member(test.uid('6301'), true, test.pver('6301'), test.cal('BBB'))$$, '%own alliance%', 'D6 Verified R5 cannot approve into another alliance');
select test.runs($$select public.core_decide_member(test.uid('6301'), true, test.pver('6301'))$$, 'D7 Verified R5 approves a registration for their alliance');
select test.throws($$select public.core_decide_member(test.uid('6302'), false, test.pver('6302'))$$, '%reason%', 'D8 Rejection requires a reason');
select test.runs($$select public.core_decide_member(test.uid('6302'), false, test.pver('6302'), null, 'Not a member of our alliance')$$, 'D9 Verified R5 rejects a registration for their alliance');
select test.throws($$select public.core_decide_member(test.uid('6301'), true, test.pver('6301'))$$, '%Only pending%', 'D10 Decided registrations cannot be decided again');
reset role;
select test.ok((select account_status = 'active' and alliance_id = test.cal('AAA') and approved_by = test.uid('6101') from public.core_profiles where gamer_id = '6301'), 'D11 Approved into the leader''s alliance, approver recorded');
select test.ok((select account_status = 'rejected' from public.core_profiles where gamer_id = '6302'), 'D12 Rejected registration recorded');
select test.ok(test.role('6301') is null and test.role('6306') is null, 'D13 Approval never grants leadership or R4 privileges');
select test.ok((select count(*) from public.core_audit_log where affected_user_id = test.uid('6301') and field = 'account_status' and reason = 'Registration approved (alliance R5)') = 1, 'D14 Leader approval audited automatically');
select test.ok((select count(*) from public.core_audit_log where affected_user_id = test.uid('6302') and field = 'account_status' and reason = 'Not a member of our alliance') = 1, 'D15 Leader rejection audited with its reason');
set role authenticated; select test.login('2001');
select test.runs($$select public.core_decide_member(test.uid('6303'), true, test.pver('6303'), test.cal('BBB'))$$, 'D16 Administrator approves for any alliance');
select test.login('1000');
select test.runs($$select public.core_decide_member(test.uid('6304'), true, test.pver('6304'), test.cal('AAA'))$$, 'D17 Owner approves for any alliance');
reset role; set role anon;
select test.throws($$select public.core_decide_member(test.uid('6307'), true, 1)$$, '%permission denied%', 'D18 Visitors cannot decide registrations');
reset role;
select test.ok((select count(*) from public.core_audit_log where affected_user_id in (test.uid('6303'), test.uid('6304')) and field = 'account_status' and reason = 'Registration approved') = 2, 'D19 Administrator and Owner approvals audited automatically');

-- Historical audit entries with bag contents are Owner-only ---------------------------
insert into public.core_audit_log (module, actor_role, entity_type, entity_id, action, field, old_value, new_value, reason, visibility)
values ('svs', 'admin', 'bag', 'historic', 'resubmit', 'submitted', '{"values":{"d5_mithril":3}}', '{"values":{"d5_mithril":4}}', 'Old entry before migration 9', 'admin');
set role authenticated; select test.login('2001');
select test.ok(test.n($$select 1 from public.core_audit_log where entity_id = 'historic'$$) = 0, 'A1 Administrators cannot read older audit entries with bag contents');
select test.ok(test.n($$select 1 from public.core_audit_log where visibility = 'admin'$$) > 0, 'A2 Administrators still read the rest of the audit log');
select test.login('1000');
select test.ok(test.n($$select 1 from public.core_audit_log where entity_id = 'historic'$$) = 1, 'A3 Owner reads every audit entry');
reset role;

-- The Owner has no unintended restrictions ---------------------------------------------
set role authenticated; select test.login('1000');
select test.ok((select bool_and(gamer_id is not null and manage = 'admin') from public.alliance_overview(test.cal('BBB'), test.id('svs'))), 'OW1 Owner sees and manages every alliance roster');
select test.ok(test.n($$select 1 from public.svs_bags$$) = (select count(*) from public.svs_bag_status(test.id('svs'))), 'OW2 Owner reads every bag');
select test.runs($$select public.core_manage_member(test.uid('6304'), test.pver('6304'), '{"game_rank":"R5","farm_account":false}')$$, 'OW3 Owner sets any rank, including R5');
select test.runs($$select public.core_manage_member(test.uid('6304'), test.pver('6304'), '{"alliance_id":null}')$$, 'OW4 Owner removes a member from an alliance');
select test.runs($$select public.core_manage_member(test.uid('6304'), test.pver('6304'), jsonb_build_object('alliance_id', test.cal('BBB')))$$, 'OW5 Owner moves a member to any alliance');
select test.runs($$select public.core_set_alliance_role(test.uid('6305'), null)$$, 'OW6 Owner revokes any R4 privilege');
select test.runs($$select * from public.core_login_mismatches()$$, 'OW7 Owner runs the login consistency check');
select test.runs($$select * from public.alliance_stats(test.cal('BBB'), test.id('svs'))$$, 'OW8 Owner sees any alliance''s statistics');
reset role;

-- Automatic revocation ------------------------------------------------------------------
set role authenticated; select test.login('6101');
select test.runs($$select public.core_manage_member(test.uid('6102'), test.pver('6102'), '{"game_rank":"R3"}')$$, 'R1 Leader demotes the authorized R4');
reset role;
select test.ok(test.role('6102') is null, 'R2 Demotion from R4 revoked the privilege automatically');
select test.ok((select count(*) from public.core_audit_log where entity_type = 'alliance_role' and action = 'auto_revoke' and reason = 'No longer rank R4') = 1, 'R3 Automatic revocation audited');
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
set role authenticated; select test.login('1000');
select public.core_manage_member(test.uid('6102'), test.pver('6102'), '{"game_rank":"R4"}');
select test.runs($$select public.core_set_alliance_role(test.uid('6102'), 'officer')$$, 'R10 Owner re-authorizes the R4');
select test.runs($$select public.core_manage_member(test.uid('6102'), test.pver('6102'), '{"game_rank":"R5"}')$$, 'R11 Owner promotes the R4 to R5');
reset role;
select test.ok(test.role('6102') is null, 'R12 Promotion to R5 revoked the R4 privilege (no automatic leadership)');
select test.ok((select count(*) from public.core_audit_log where entity_type = 'alliance_role' and action = 'auto_revoke' and reason = 'No longer rank R4') = 2, 'R13 Promotion revocation audited');
set role authenticated; select test.login('6102');
select test.ok(test.n($$select 1 from public.svs_bags where user_id = test.uid('6103')$$) = 0, 'R14 Promoted, unverified R5 has no bag access');
reset role;

-- Existing features unaffected --------------------------------------------------------
select test.ok((select count(*) from public.core_owner) = 1 and private.is_owner_uid(test.uid('1000')), 'X1 Owner preserved');
select test.ok(not (select registration_open from public.core_site_settings), 'X2 Registration closed again');
set role authenticated; select test.login('6104');
select test.throws($$select * from public.alliance_overview(test.cal('AAA'), test.id('svs'))$$, '%own alliance%', 'O9c Active member without an alliance cannot view an alliance');
reset role;

-- Optimizer results: Owner only, submitted bags only; admins keep manual assignments --------
create function test.nobag() returns uuid language sql security definer as $$
  select p.user_id from public.core_profiles p where p.account_class = 'state_member' and p.account_status = 'active'
     and not exists (select 1 from public.svs_bags b where b.user_id = p.user_id and b.event_id = test.id('svs') and b.submitted is not null)
     and not private.is_admin_uid(p.user_id) order by p.gamer_id limit 1 $$;
create function test.day2() returns jsonb language sql security definer as $$
  select coalesce(jsonb_agg(jsonb_build_object('slot', slot_idx, 'user_id', user_id, 'manual', manual) order by slot_idx), '[]')
    from public.svs_appointments where event_id = test.id('svs') and day = 'Day 2 — Research' $$;
grant execute on all functions in schema test to anon, authenticated, service_role;
set role authenticated; select test.login('2001');
select test.runs($$select public.svs_save_schedule_day(test.id('svs'), 'Day 2 — Research',
  test.day2() || jsonb_build_array(jsonb_build_object('slot', 7, 'user_id', test.uid('6103'), 'manual', true)), test.dayver('Day 2 — Research'))$$, 'OPT1 Administrator adds a manual assignment, keeping saved optimizer placements');
select test.throws($$select public.svs_save_schedule_day(test.id('svs'), 'Day 2 — Research',
  test.day2() || jsonb_build_array(jsonb_build_object('slot', 8, 'user_id', test.uid('6102'), 'manual', false)), test.dayver('Day 2 — Research'))$$, '%Only the Owner can save optimizer results%', 'OPT2 Administrator cannot save a new optimizer placement');
select test.throws($$select public.svs_save_schedule_day(test.id('svs'), 'Day 2 — Research',
  (select jsonb_agg(case when (e ->> 'manual')::boolean then e else jsonb_set(e, '{slot}', to_jsonb((e ->> 'slot')::int + 20)) end) from jsonb_array_elements(test.day2()) e), test.dayver('Day 2 — Research'))$$, '%Only the Owner can save optimizer results%', 'OPT3 Administrator cannot move an optimizer placement');
select test.runs($$select public.svs_save_schedule_day(test.id('svs'), 'Day 2 — Research',
  (select coalesce(jsonb_agg(e), '[]') from jsonb_array_elements(test.day2()) e where (e ->> 'manual')::boolean), test.dayver('Day 2 — Research'))$$, 'OPT4 Administrator can clear optimizer placements (reset)');
select test.login('1000');
select test.throws($$select public.svs_save_schedule_day(test.id('svs'), 'Day 2 — Research',
  test.day2() || jsonb_build_array(jsonb_build_object('slot', 9, 'user_id', test.nobag(), 'manual', false)), test.dayver('Day 2 — Research'))$$, '%bag is submitted%', 'OPT5 Owner cannot save an optimizer placement without a submitted bag');
select test.runs($$select public.svs_save_schedule_day(test.id('svs'), 'Day 2 — Research',
  test.day2() || jsonb_build_array(jsonb_build_object('slot', 9, 'user_id', test.uid('6102'), 'manual', false)), test.dayver('Day 2 — Research'))$$, 'OPT6 Owner saves an optimizer placement backed by a submitted bag');
select test.runs($$select public.svs_save_schedule_day(test.id('svs'), 'Day 2 — Research',
  test.day2() || jsonb_build_array(jsonb_build_object('slot', 10, 'user_id', test.nobag(), 'manual', true)), test.dayver('Day 2 — Research'))$$, 'OPT7 Owner may still assign anyone manually');
reset role;

-- Inactive alliances --------------------------------------------------------------------------
set role authenticated; select test.login('1000'); select public.core_set_registration_open(true); reset role;
select test.reg('6308', 'ApplicantE', 'R1', 'false', 'AAA');
select test.reg('6309', 'ApplicantF', 'R1', 'false', 'AAA');
set role authenticated; select test.login('1000'); select public.core_set_registration_open(false);
select public.core_manage_member(test.uid('6306'), test.pver('6306'), jsonb_build_object('alliance_id', test.cal('AAA')));
select public.core_set_alliance_role(test.uid('6306'), 'leader');
select public.core_manage_member(test.uid('6305'), test.pver('6305'), jsonb_build_object('alliance_id', test.cal('AAA')));
select public.core_set_alliance_role(test.uid('6305'), 'officer');
reset role;
create function test.alver(p_tag text) returns int language sql security definer as $$ select version from public.core_alliances where tag = p_tag $$;
grant execute on all functions in schema test to anon, authenticated, service_role;
select test.ok(test.role('6306') = 'leader' and test.role('6305') = 'officer', 'IA0 AAA has a verified R5 and an authorized R4');
-- Layer 1: even if privileges still existed, an inactive alliance gives them no power.
alter table public.core_alliances disable trigger core_alliances_role_revoke;
set role authenticated; select test.login('1000');
update public.core_alliances set active = false, version = test.alver('AAA') where tag = 'AAA';
select test.login('6306');
select test.throws($$select public.core_decide_member(test.uid('6308'), true, test.pver('6308'))$$, '%verified R5%', 'IA1 Leader of an inactive alliance cannot approve registrations');
select test.throws($$select public.core_manage_member(test.uid('6301'), test.pver('6301'), '{"farm_account":true}')$$, '%permission%', 'IA2 Leader of an inactive alliance cannot manage members');
select test.throws($$select public.core_set_alliance_role(test.uid('6305'), null)$$, '%cannot revoke%', 'IA3 Leader of an inactive alliance cannot change privileges');
select test.ok(test.n($$select 1 from public.svs_bags where user_id = test.uid('6103')$$) = 0, 'IA4 Leader of an inactive alliance cannot see members'' bags');
select test.ok((select bool_and(gamer_id is null) from public.alliance_overview(test.cal('AAA'), test.id('svs'))), 'IA5 Leader of an inactive alliance gets no leadership roster');
select test.login('6305');
select test.throws($$select public.core_manage_member(test.uid('6301'), test.pver('6301'), '{"farm_account":true}')$$, '%permission%', 'IA6 R4 of an inactive alliance cannot manage members');
select test.login('1000');
select test.throws($$select public.core_set_alliance_role(test.uid('6301'), 'leader')$$, '%inactive%', 'IA7 No privilege can be granted in an inactive alliance');
update public.core_alliances set active = true, version = test.alver('AAA') where tag = 'AAA';
reset role;
alter table public.core_alliances enable trigger core_alliances_role_revoke;
-- Layer 2: deactivation revokes every privilege of the alliance; reactivation restores none.
set role authenticated; select test.login('1000');
update public.core_alliances set active = false, version = test.alver('AAA') where tag = 'AAA';
reset role;
select test.ok(test.role('6306') is null and test.role('6305') is null, 'IA8 Deactivation revoked the R5 and R4 privileges');
select test.ok((select count(*) from public.core_audit_log where entity_type = 'alliance_role' and action = 'auto_revoke' and reason = 'Alliance deactivated') = 2, 'IA9 Revocations audited');
set role authenticated; select test.login('1000');
select test.throws($$select public.core_decide_member(test.uid('6308'), true, test.pver('6308'), test.cal('AAA'))$$, '%inactive%', 'IA10 Nobody can approve into an inactive alliance');
update public.core_alliances set active = true, version = test.alver('AAA') where tag = 'AAA';
reset role;
select test.ok(test.role('6306') is null and test.role('6305') is null, 'IA11 Reactivation does not restore revoked privileges');
set role authenticated; select test.login('6306');
select test.throws($$select public.core_decide_member(test.uid('6308'), true, test.pver('6308'))$$, '%verified R5%', 'IA12 Former leader cannot approve after reactivation');
select test.login('1000');
select test.runs($$select public.core_set_alliance_role(test.uid('6306'), 'leader')$$, 'IA13 Owner re-verifies the R5 explicitly');
select test.login('6306');
select test.runs($$select public.core_decide_member(test.uid('6308'), true, test.pver('6308'))$$, 'IA14 Re-verified leader approves again');
reset role;
select test.ok((select alliance_id = test.cal('AAA') from public.core_profiles where gamer_id = '6308'), 'IA15 Approved into the active alliance');

-- R5 / R4 cannot reach another alliance's bags through any endpoint -------------------------
set role authenticated; select test.login('1000');
select public.core_set_alliance_role(test.uid('6305'), 'officer');
select test.login('6201');
insert into public.svs_bags (event_id, user_id, submitted) select test.id('svs'), auth.uid(), '{"values":{"d5_mithril":2}}'
  where not exists (select 1 from public.svs_bags where user_id = auth.uid() and event_id = test.id('svs'));
insert into public.svs_bag_items (user_id, item_key, quantity) select auth.uid(), 'speedup_min', 77
  where not exists (select 1 from public.svs_bag_items where user_id = auth.uid());
reset role;
select test.ok(test.role('6306') = 'leader' and test.role('6305') = 'officer'
  and (select alliance_id from public.core_profiles where gamer_id = '6201') = test.cal('BBB'), 'BX0 Fixtures: AAA R5 and R4; BBB member with a bag');
set role authenticated; select test.login('6306');
select test.ok(test.n($$select 1 from public.svs_bags where user_id = test.uid('6201')$$) = 0, 'BX1 R5: no other-alliance bag via svs_bags');
select test.ok(test.n($$select 1 from public.svs_bag_items where user_id = test.uid('6201')$$) = 0, 'BX2 R5: no other-alliance bag via the older bag store');
select test.throws($$select * from public.svs_projected_points(test.id('svs'), test.uid('6201'))$$, '%own projected points%', 'BX3 R5: no other-alliance projected points');
select test.throws($$select * from public.alliance_overview(test.cal('BBB'), test.id('svs'))$$, '%own alliance%', 'BX4 R5: no other-alliance roster');
select test.throws($$select * from public.alliance_stats(test.cal('BBB'), test.id('svs'))$$, '%own alliance%', 'BX5 R5: no other-alliance statistics');
select test.throws($$select * from public.svs_bag_status(test.id('svs'))$$, '%Only administrators%', 'BX6 R5: no state-wide bag status');
select test.throws($$select public.svs_admin_save_bag(test.id('svs'), test.uid('6201'), '{"values":{}}', 1, 'Cross-alliance attempt')$$, '%Only the Owner%', 'BX7 R5: cannot edit another alliance''s bag');
select test.throws($$select public.svs_admin_set_bag_item(test.uid('6201'), 'speedup_min', 1, 1, 'Cross-alliance attempt')$$, '%Only the Owner%', 'BX8 R5: cannot edit the older bag store');
select test.ok(test.n($$select 1 from public.core_audit_log where affected_user_id = test.uid('6201')$$) = 0, 'BX9 R5: no audit entries about other players');
select test.ok(test.n($$select 1 from public.svs_battle_signups where user_id = test.uid('6201')$$) = 0, 'BX10 R5: no other-alliance battle sign-ups');
select test.ok(test.n($$select 1 from public.core_profiles where user_id = test.uid('6201')$$) = 0, 'BX11 R5: no other-alliance profile');
reset role;
set role authenticated; select test.login('6305');
select test.ok(test.n($$select 1 from public.svs_bags where user_id = test.uid('6201')$$) = 0, 'BX1 R4: no other-alliance bag via svs_bags');
select test.ok(test.n($$select 1 from public.svs_bag_items where user_id = test.uid('6201')$$) = 0, 'BX2 R4: no other-alliance bag via the older bag store');
select test.throws($$select * from public.svs_projected_points(test.id('svs'), test.uid('6201'))$$, '%own projected points%', 'BX3 R4: no other-alliance projected points');
select test.throws($$select * from public.alliance_overview(test.cal('BBB'), test.id('svs'))$$, '%own alliance%', 'BX4 R4: no other-alliance roster');
select test.throws($$select * from public.alliance_stats(test.cal('BBB'), test.id('svs'))$$, '%own alliance%', 'BX5 R4: no other-alliance statistics');
select test.throws($$select * from public.svs_bag_status(test.id('svs'))$$, '%Only administrators%', 'BX6 R4: no state-wide bag status');
select test.throws($$select public.svs_admin_save_bag(test.id('svs'), test.uid('6201'), '{"values":{}}', 1, 'Cross-alliance attempt')$$, '%Only the Owner%', 'BX7 R4: cannot edit another alliance''s bag');
select test.throws($$select public.svs_admin_set_bag_item(test.uid('6201'), 'speedup_min', 1, 1, 'Cross-alliance attempt')$$, '%Only the Owner%', 'BX8 R4: cannot edit the older bag store');
select test.ok(test.n($$select 1 from public.core_audit_log where affected_user_id = test.uid('6201')$$) = 0, 'BX9 R4: no audit entries about other players');
select test.ok(test.n($$select 1 from public.svs_battle_signups where user_id = test.uid('6201')$$) = 0, 'BX10 R4: no other-alliance battle sign-ups');
select test.ok(test.n($$select 1 from public.core_profiles where user_id = test.uid('6201')$$) = 0, 'BX11 R4: no other-alliance profile');
reset role;
set role authenticated; select test.login('6306');
select test.ok(test.n($$select 1 from public.svs_bags where user_id = test.uid('6102')$$) = 1, 'BX12 R5 still sees own-alliance bags');
reset role;
select test.ok((select bool_and(pg_get_function_result(p.oid) !~* 'submitted|draft|values|quantity|points')
                  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'public' and p.proname in ('svs_published_schedule', 'svs_my_appointments', 'svs_schedule_status')),
  'BX13 Schedule endpoints return no bag contents or points');

-- Unassigned rank is never treated as R1 --------------------------------------------------
set role authenticated; select test.login('1000');
select public.core_manage_member(test.uid('6301'), test.pver('6301'), '{"game_rank":null}');
select test.login('6305');
select test.throws($$select public.core_manage_member(test.uid('6301'), test.pver('6301'), '{"farm_account":true}')$$, '%permission%', 'NR1 R4 cannot manage a member whose rank is unassigned');
select test.ok((select coalesce(bool_and(manage is null), true) from public.alliance_overview(test.cal('AAA'), test.id('svs')) where gamer_id = '6301'), 'NR2 Roster offers the R4 no management of that member');
select test.login('6306');
select test.runs($$select public.core_manage_member(test.uid('6301'), test.pver('6301'), '{"game_rank":"R3"}')$$, 'NR3 The R5 confirms the rank');
select test.login('6305');
select test.runs($$select public.core_manage_member(test.uid('6301'), test.pver('6301'), '{"farm_account":false}')$$, 'NR4 Once confirmed as R3, the R4 can manage the member');
reset role;

-- Older bag system: its audit entries never expose contents to administrators ------------
set role authenticated; select test.login('2001');
select test.ok(test.n($$select 1 from public.core_audit_log where entity_type = 'bag_item' and (new_value is not null or old_value is not null)$$) = 0, 'AB1 Administrators cannot read older-bag-system audit contents');
select test.login('1000');
select test.ok(test.n($$select 1 from public.core_audit_log where entity_type = 'bag_item' and new_value is not null$$) > 0, 'AB2 The Owner can');
reset role;

-- An administrator who also holds alliance privileges cannot pull members into that alliance --
set role authenticated; select test.login('1000'); select public.core_set_registration_open(true); reset role;
select test.reg('6311', 'WantsBBB', 'R1', 'false', 'BBB');
set role authenticated; select test.login('1000'); select public.core_set_registration_open(false);
select public.core_appoint_admin(test.uid('6306'), 'Admin-leader overlap test');
select test.login('6306');
select test.throws($$select public.core_manage_member(test.uid('6201'), test.pver('6201'), jsonb_build_object('alliance_id', test.cal('AAA')))$$, '%Only the Owner can place%', 'NA1 Admin-leader cannot move a member into own alliance (member edit)');
select test.throws($$select public.core_set_member_alliance(test.uid('6201'), test.cal('AAA'), test.pver('6201'), 'Overlap test move')$$, '%Only the Owner can place%', 'NA2 ...nor through the alliance-change function');
select test.throws($$select public.core_edit_member_details(test.uid('6201'), test.pver('6201'), 'R2BBB', 3915, test.cal('AAA'), null)$$, '%Only the Owner can place%', 'NA3 ...nor through the member-details function');
select test.throws($$select public.core_decide_member(test.uid('6311'), true, test.pver('6311'), test.cal('AAA'))$$, '%Only the Owner can place%', 'NA4 ...nor by approving a registration for another alliance into own alliance');
select test.runs($$select public.core_decide_member(test.uid('6309'), true, test.pver('6309'), test.cal('AAA'))$$, 'NA5 Approving a registration that requested own alliance still works');
select test.runs($$select public.core_decide_member(test.uid('6311'), true, test.pver('6311'), test.cal('BBB'))$$, 'NA6 Approving into another alliance (as requested) still works');
select test.ok(test.n($$select 1 from public.svs_bags where user_id = test.uid('6201')$$) = 0, 'NA7 Admin-leader still cannot see the other-alliance bag');
select test.login('1000');
select public.core_revoke_admin(test.uid('6306'), 'Admin-leader overlap test finished');
reset role;

-- Gamer ID correction (Edge Function path, service role) --------------------------------
create table test.g as select test.uid('6103') as id;
create function test.g6103() returns uuid language sql stable security definer as $$ select id from test.g $$;
create table test.c (n int primary key, id bigint);
create function test.corr(p_n int) returns bigint language sql stable security definer as $$ select id from test.c where n = p_n $$;
create function test.cstatus(p_n int) returns text language sql stable security definer as $$
  select status from private.gamer_id_corrections where id = test.corr(p_n) $$;
create function test.gid() returns text language sql stable security definer as $$ select gamer_id from public.core_profiles where user_id = test.g6103() $$;
grant select on test.g to authenticated, service_role; grant all on test.c to service_role;
grant execute on all functions in schema test to anon, authenticated, service_role;
set role authenticated; select test.login('2001');
select test.throws($$select public.core_svc_correct_gamer_id(test.uid('2001'), test.g6103(), '6103', '6183', 'Typo in registration')$$, '%permission denied%', 'G1 Browsers cannot call the correction function');
select test.throws($$select public.core_svc_finish_gamer_id(1, 'completed')$$, '%permission denied%', 'G1b Browsers cannot call the finish function');
select test.throws($$select * from public.core_login_mismatches()$$, '%Only the Owner%', 'G2 Only the Owner can list login mismatches');
reset role; set role service_role;
select test.throws($$select public.core_svc_correct_gamer_id(test.uid('5001'), test.g6103(), '6103', '6183', 'Typo in registration')$$, '%Only administrators%', 'G3 Non-administrator actor refused');
select test.throws($$select public.core_svc_correct_gamer_id(test.uid('2001'), test.g6103(), '6103', '6183', 'short')$$, '%reason%', 'G4 Reason required');
select test.throws($$select public.core_svc_correct_gamer_id(test.uid('2001'), test.g6103(), '9999', '6183', 'Typo in registration')$$, 'conflict%', 'G5 Stale expected Gamer ID refused');
select test.throws($$select public.core_svc_correct_gamer_id(test.uid('2001'), test.g6103(), '6103', '6201', 'Typo in registration')$$, '%already registered%', 'G6 Duplicate Gamer ID refused');
select test.throws($$select public.core_svc_correct_gamer_id(test.uid('2001'), test.uid('1000'), '1000', '1001', 'Typo in registration')$$, '%protected%', 'G7 Owner account protected');
insert into test.c select 1, correction_id from public.core_svc_correct_gamer_id(test.uid('2001'), test.g6103(), '6103', '6183', 'Typo in registration');
reset role;
select test.ok(test.gid() = '6183' and test.cstatus(1) = 'pending', 'G8 Correction changes the profile and opens a correction record');
set role service_role;
select test.throws($$select public.core_svc_correct_gamer_id(test.uid('2001'), test.g6103(), '6183', '6190', 'Second correction')$$, '%in progress%', 'G9 A second correction is refused while one is open');
select test.throws($$select public.core_svc_finish_gamer_id(test.corr(1), 'completed')$$, '%not confirmed%', 'G10 Cannot mark completed before the login has changed');
select test.runs($$select public.core_svc_finish_gamer_id(test.corr(1), 'rollback')$$, 'G11 Rollback after a definite login refusal');
select test.throws($$select public.core_svc_finish_gamer_id(test.corr(1), 'rollback')$$, '%No open correction%', 'G12 A correction can be closed only once');
reset role;
select test.ok(test.gid() = '6103' and test.cstatus(1) = 'rolled_back', 'G13 Profile restored; correction recorded as rolled back');
select test.ok((select count(*) from public.core_audit_log where field = 'gamer_id' and reason = 'Typo in registration') >= 1
  and (select count(*) from public.core_audit_log where field = 'gamer_id' and reason like 'Automatic rollback%') >= 1, 'G14 Correction and rollback audited with reasons');
-- Delayed login change: a rollback must never undo a login change that applied late.
set role service_role;
insert into test.c select 2, correction_id from public.core_svc_correct_gamer_id(test.uid('2001'), test.g6103(), '6103', '6183', 'Typo in registration');
reset role;
update auth.users set email = '6183@login.state3915-test.gg' where id = test.g6103();   -- the delayed change lands
set role service_role;
select test.throws($$select public.core_svc_finish_gamer_id(test.corr(2), 'rollback')$$, '%expected state%', 'G15 Rollback refused once a delayed login change has applied');
select test.runs($$select public.core_svc_finish_gamer_id(test.corr(2), 'completed')$$, 'G16 Completed once profile and login agree');
reset role;
select test.ok(test.cstatus(2) = 'completed' and (select count(*) from private.login_mismatch_report()) = 0, 'G17 Nothing left to review');
-- Unknown outcome: marked for Owner review, account blocked, Owner resolves.
set role service_role;
insert into test.c select 3, correction_id from public.core_svc_correct_gamer_id(test.uid('2001'), test.g6103(), '6183', '6184', 'Typo in registration again');
select test.runs($$select public.core_svc_finish_gamer_id(test.corr(3), 'needs_review')$$, 'G18 Unknown outcome marked for Owner review (no rollback)');
select test.throws($$select public.core_svc_correct_gamer_id(test.uid('2001'), test.g6103(), '6184', '6185', 'Yet another correction')$$, '%awaiting Owner review%', 'G19 Account blocked from further corrections');
select test.ok(not (select consistent from public.core_svc_gamer_id_state(test.uid('2001'), test.g6103())), 'G20 Account state shows the mismatch');
reset role; set role authenticated; select test.login('1000');
select test.throws($$select private.owner_resolve_login_mismatch(test.g6103(), 'Recovery after interrupted correction')$$, '%permission denied%', 'G21 Recovery cannot be run from the website, even by the Owner''s session');
reset role; set role service_role;
select test.throws($$select private.owner_resolve_login_mismatch(test.g6103(), 'Recovery after interrupted correction')$$, '%permission denied%', 'G22 Recovery cannot be run through the API');
reset role;
select test.ok((select issue from private.login_mismatch_report() where user_id = test.g6103()) = 'login does not match Gamer ID', 'G23 SQL Editor report lists the account');
select test.throws($$select private.owner_resolve_login_mismatch(test.g6103(), 'short')$$, '%reason%', 'G24 Recovery requires a reason');
select test.throws($$select private.owner_resolve_login_mismatch(test.g6103(), 'Recovery after interrupted correction')$$, '%delayed login change may still arrive%', 'G24b Recovery waits 10 minutes after the attempt (a delayed Auth change may still land)');
select test.ok((select correction_started_at is not null from private.login_mismatch_report() where user_id = test.g6103()), 'G24c Report shows when the correction started');
update private.gamer_id_corrections set created_at = created_at - interval '11 minutes' where id = test.corr(3);   -- 10 minutes pass
select test.ok(private.owner_resolve_login_mismatch(test.g6103(), 'Recovery after interrupted correction') = '6183', 'G25 Recovery aligns the Gamer ID to the login');
select test.ok(test.cstatus(3) = 'resolved' and (select count(*) from private.login_mismatch_report()) = 0, 'G26 Correction resolved; nothing left to review');
select test.ok((select count(*) from public.core_audit_log where field = 'gamer_id' and reason = 'Owner login recovery: Recovery after interrupted correction') = 1, 'G27 Recovery audited');
-- A delayed Auth change that lands even after recovery is caught by the report and resolved again.
update auth.users set email = '6184@login.state3915-test.gg' where id = test.g6103();
select test.ok((select issue from private.login_mismatch_report() where user_id = test.g6103()) = 'login does not match Gamer ID', 'G27b Late Auth change after recovery reappears in the report');
select test.ok(private.owner_resolve_login_mismatch(test.g6103(), 'Late change after recovery') = '6184', 'G27c Running recovery again aligns to the final login');
select test.ok((select count(*) from private.login_mismatch_report()) = 0, 'G27d Nothing left to review');
-- Unknown outcome where the delayed change did apply: Owner closes it without changes.
set role service_role;
insert into test.c select 4, correction_id from public.core_svc_correct_gamer_id(test.uid('2001'), test.g6103(), '6184', '6185', 'Typo in registration third');
select public.core_svc_finish_gamer_id(test.corr(4), 'needs_review');
reset role;
update auth.users set email = '6185@login.state3915-test.gg' where id = test.g6103();
select test.ok((select issue from private.login_mismatch_report() where user_id = test.g6103()) like 'correction not confirmed%', 'G28 Report lists an unconfirmed correction even when login and Gamer ID agree');
update private.gamer_id_corrections set created_at = created_at - interval '11 minutes' where id = test.corr(4);
select test.ok(private.owner_resolve_login_mismatch(test.g6103(), 'Delayed change confirmed') = '6185', 'G29 Owner closes it; Gamer ID unchanged');
select test.ok(test.cstatus(4) = 'resolved' and (select count(*) from private.login_mismatch_report()) = 0, 'G29b Correction resolved; nothing left to review');
select test.throws($$select private.owner_resolve_login_mismatch(test.g6103(), 'Recovery after interrupted correction')$$, '%already match%', 'G30 Recovery refuses accounts with nothing to resolve');
-- Permission revoked between the profile change and the login change.
set role service_role;
insert into test.c select 5, correction_id from public.core_svc_correct_gamer_id(test.uid('2001'), test.g6103(), '6185', '6186', 'Typo in registration fourth');
reset role; set role authenticated; select test.login('1000');
select public.core_suspend_admin(test.uid('2001'), 'Suspended during a correction test');
reset role; set role service_role;
select test.throws($$select * from public.core_svc_gamer_id_state(test.uid('2001'), test.g6103())$$, 'Not allowed.', 'G31 Re-check before the login change detects the revoked permission');
select test.runs($$select public.core_svc_finish_gamer_id(test.corr(5), 'rollback')$$, 'G32 The pending change is rolled back');
reset role;
select test.ok(test.gid() = '6185' and test.cstatus(5) = 'rolled_back', 'G33 Nothing changed for the account');
set role authenticated; select test.login('1000'); select public.core_reinstate_admin(test.uid('2001'), 'Correction test finished'); reset role;

-- Gamer ID endpoint: authorization before any account information ----------------------
set role authenticated; select test.login('2001');
select test.throws($$select * from public.core_svc_gamer_id_state(test.uid('2001'), test.g6103())$$, '%permission denied%', 'G34 Browsers cannot call the account-state function');
reset role; set role service_role;
select test.throws($$select * from public.core_svc_gamer_id_state(test.uid('5001'), test.g6103())$$, 'Not allowed.', 'G35 Non-administrator learns nothing (Not allowed)');
select test.throws($$select * from public.core_svc_gamer_id_state(test.uid('5001'), '00000000-0000-0000-0000-000000000000')$$, 'Not allowed.', 'G36 Non-administrator: unknown account gives the same answer');
select test.throws($$select * from public.core_svc_gamer_id_state(test.uid('2001'), test.uid('1000'))$$, 'Not allowed.', 'G37 Administrator cannot read the Owner''s account');
select test.throws($$select * from public.core_svc_gamer_id_state(test.uid('2001'), '00000000-0000-0000-0000-000000000000')$$, 'Not allowed.', 'G38 Unknown account: same answer as a refusal');
select test.ok((select consistent and gamer_id = '6185' from public.core_svc_gamer_id_state(test.uid('2001'), test.g6103())), 'G39 Administrator reads a member''s Gamer ID and login state');
select test.throws($$select public.core_svc_authorize_gamer_id_correction(test.uid('2001'), test.g6103(), '6190', 'Old function attempt')$$, '%permission denied%', 'G40 The superseded Gamer ID function cannot be called by anyone');
reset role;
