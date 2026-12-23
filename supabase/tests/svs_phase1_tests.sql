-- LOCAL TESTING ONLY. SVS Phase 1 tests. Run after security_tests.sql
-- (reuses its accounts: 1000 Owner, 2001 admin, 5001/5002/5003 members,
-- 3001 transfer leader, alliances AAA/BBB, event test.id('svs')).
\set ON_ERROR_STOP 1
\set QUIET 1

create function test.bagver(p_gamer text) returns int language sql security definer as $$
  select version from public.svs_bags where user_id = test.uid(p_gamer) and event_id = test.id('svs') $$;
create function test.sigver(p_gamer text) returns int language sql security definer as $$
  select version from public.svs_battle_signups where user_id = test.uid(p_gamer) and event_id = test.id('svs') $$;
create function test.ssver() returns int language sql security definer as $$ select version from public.core_state_settings $$;
grant execute on all functions in schema test to anon, authenticated, service_role;

-- Baseline counts that must survive the migration untouched
select test.ok((select count(*) from public.core_owner) = 1 and private.is_owner_uid(test.uid('1000')), 'P1-0 Owner preserved');

-- State settings ------------------------------------------------------------
set role anon;
select test.ok((select state_number from public.core_state_settings) = 3915, 'P1-1 Visitors can read state settings');
select test.throws($$update public.core_state_settings set state_number = 1 where true$$, '%permission denied%', 'P1-2 Visitors cannot change state settings');
reset role;
set role authenticated; select test.login('5001');
select test.ok(test.n($$select 1 from public.core_state_settings$$) = 1, 'P1-3 Members can read state settings');
update public.core_state_settings set state_number = 1, version = test.ssver() where true;
select test.ok((select state_number from public.core_state_settings) = 3915, 'P1-4 Members cannot change state settings (no row updated)');
select test.login('2001');
select test.runs($$update public.core_state_settings set max_troop_building_level = 'FC4', max_furnace_level = 'FC5', version = test.ssver() where true$$, 'P1-5 Admin sets max troop building and furnace level');
select test.throws($$update public.core_state_settings set max_furnace_level = 'FC99', version = test.ssver() where true$$, '%check%', 'P1-6 Invalid furnace level rejected');
select test.throws($$update public.core_state_settings set state_number = 3916, version = 1 where true$$, 'conflict%', 'P1-7 Stale version rejected');
select test.throws($$delete from public.core_state_settings where true$$, '%permission denied%', 'P1-8 Settings row cannot be deleted');
select test.runs($$update public.svs_events set battle_alliance_id = test.cal('BBB'), version = (select version from public.svs_events where id = test.id('svs')) where id = test.id('svs')$$, 'P1-9 Admin designates the battle alliance');
reset role;
select test.ok(exists (select 1 from public.core_audit_log where entity_type = 'state_settings' and field = 'max_troop_building_level'), 'P1-10 Settings change audited');

-- My Bag --------------------------------------------------------------------
set role authenticated; select test.login('5001');
select test.runs($$insert into public.svs_bags (event_id, user_id, draft) values (test.id('svs'), auth.uid(),
  '{"values":{"sp_construction":100,"d1_furnace":"FC5","d1_war_academy_maxed":false},"availabilityType":"all","slots":{"all":[true,true,true,true,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false,false]},"notes":""}')$$,
  'P1-11 Member autosaves a draft');
select test.ok((select draft_saved_at is not null and submitted is null from public.svs_bags where user_id = auth.uid()), 'P1-12 Draft saved, nothing submitted yet');
select test.runs($$update public.svs_bags set submitted = draft, draft = null, version = test.bagver('5001') where user_id = auth.uid()$$, 'P1-13 Member submits the bag');
select test.ok((select submitted_at is not null and first_submitted_at is not null and draft is null from public.svs_bags where user_id = auth.uid()), 'P1-14 Submission time recorded');
select test.throws($$update public.svs_bags set draft = submitted, draft_based_on = null, version = test.bagver('5001') where user_id = auth.uid()$$, 'conflict%', 'P1-15a Draft not based on the latest submission is rejected');
select test.runs($$update public.svs_bags set draft = jsonb_set(submitted, '{values,sp_construction}', '250'), draft_based_on = submitted_at, version = test.bagver('5001') where user_id = auth.uid()$$, 'P1-15 Member edits (draft over submission)');
select test.throws($$update public.svs_bags set submitted = null, version = test.bagver('5001') where user_id = auth.uid()$$, '%cannot be withdrawn%', 'P1-16 Submitted bag cannot be erased');
select test.throws($$update public.svs_bags set draft = '{"values":{"x":-5}}', version = test.bagver('5001') where user_id = auth.uid()$$, '%Invalid bag field%', 'P1-17 Invalid field name rejected');
select test.throws($$update public.svs_bags set draft = '{"values":{"sp_general":-5}}', version = test.bagver('5001') where user_id = auth.uid()$$, '%between 0%', 'P1-18 Negative quantity rejected');
select test.throws($$update public.svs_bags set draft = '{"values":{},"slots":{"all":[true]}}', version = test.bagver('5001') where user_id = auth.uid()$$, '%48 half-hour%', 'P1-19 Wrong slot count rejected');
select test.throws($$update public.svs_bags set draft = '{"values":{},"slots":{"byDay":{"Day 9":[]}}}', version = test.bagver('5001') where user_id = auth.uid()$$, '%48 half-hour%', 'P1-20 Unknown slot day rejected');
select test.throws($$update public.svs_bags set draft = '{"evil":1}', version = test.bagver('5001') where user_id = auth.uid()$$, '%Invalid bag field%', 'P1-21 Arbitrary data rejected');
select test.throws($$update public.svs_bags set draft = '{}', version = 1 where user_id = auth.uid()$$, 'conflict%', 'P1-22 Stale autosave rejected (no lost update)');
select test.throws($$insert into public.svs_bags (event_id, user_id, draft) values (test.id('svs'), test.uid('5002'), '{}')$$, '%own SVS%', 'P1-23 Member cannot create a bag for someone else');
select test.throws($$delete from public.svs_bags where true$$, '%permission denied%', 'P1-24 Members cannot delete bags');
select test.login('5002');
select test.ok(test.n('select * from public.svs_bags') = 0, 'P1-25 Alliance-mate cannot see another member''s bag');
update public.svs_bags set draft = '{}' where user_id = test.uid('5001');
reset role;
select test.ok((select draft is not null and draft <> '{}'::jsonb from public.svs_bags where user_id = test.uid('5001')), 'P1-26 Alliance-mate cannot change another member''s bag');
set role authenticated; select test.login('3001');
select test.throws($$insert into public.svs_bags (event_id, user_id, draft) values (test.id('svs'), auth.uid(), '{}')$$, '%approved members%', 'P1-27 Transfer leaders (non-members) cannot save bags');
select test.ok(test.n('select * from public.svs_bags') = 0, 'P1-28 Transfer leaders cannot see bags');
reset role;
set role anon;
select test.throws($$select * from public.svs_bags$$, '%permission denied%', 'P1-29 Visitors cannot read bags');
select test.throws($$select * from public.svs_battle_signups$$, '%permission denied%', 'P1-30 Visitors cannot read signups');
reset role;

-- Administrators -------------------------------------------------------------
set role authenticated; select test.login('2001');
select test.ok(test.n('select * from public.svs_bags') = 0, 'P1-31 Site administrators cannot view other players'' bags (Migration 9)');
select test.throws($$select public.svs_admin_save_bag(test.id('svs'), test.uid('5001'), '{"values":{"sp_general":10}}', test.bagver('5001'), 'Corrected from screenshot')$$, '%Only the Owner%', 'P1-31a Site administrators cannot edit other players'' bags (Migration 9)');
select test.login('1000');
select test.ok(test.n('select * from public.svs_bags') = 1, 'P1-31b Owner can view every bag');
update public.svs_bags set submitted = '{"values":{}}', version = test.bagver('5001') where user_id = test.uid('5001');
select test.ok((select submitted <> '{"values":{}}'::jsonb from public.svs_bags where user_id = test.uid('5001')), 'P1-32 Owner cannot edit another bag directly (only via the reason-checked function)');
select test.throws($$select public.svs_admin_save_bag(test.id('svs'), test.uid('5001'), '{"values":{"sp_general":10}}', test.bagver('5001'), 'short')$$, '%reason%', 'P1-33 Owner bag edit requires a 10+ character reason');
select test.runs($$select public.svs_admin_save_bag(test.id('svs'), test.uid('5001'), '{"values":{"sp_general":10}}', test.bagver('5001'), 'Corrected from screenshot')$$, 'P1-34 Owner edits a bag with a reason');
reset role;
select test.ok((select count(*) from public.core_audit_log where entity_type = 'bag' and action = 'resubmit' and reason = 'Corrected from screenshot' and new_value is not null and old_value is not null and visibility = 'owner_only') = 1, 'P1-35 Owner bag edit audited with old/new values and reason, Owner-only');
select test.ok((select count(*) from public.core_audit_log where entity_type = 'bag' and action = 'submit' and new_value is null) = 1, 'P1-36 Member submission audited without exposing bag contents');

-- Stale-session protection: an admin correction makes the member's older draft stale
set role authenticated; select test.login('5001');
select test.throws($$update public.svs_bags set draft = '{"values":{"sp_general":1}}', version = test.bagver('5001') where user_id = auth.uid()$$, 'conflict%', 'P1-37a Older draft cannot overwrite a newer (admin-corrected) submission');
select test.throws($$update public.svs_bags set submitted = '{"values":{"sp_general":1}}', version = test.bagver('5001') where user_id = auth.uid()$$, 'conflict%', 'P1-37b Older session cannot submit over a newer submission');
select test.runs($$update public.svs_bags set draft = '{"values":{"sp_general":1}}', draft_based_on = submitted_at, version = test.bagver('5001') where user_id = auth.uid()$$, 'P1-37c Draft based on the latest submission is accepted');
reset role;

-- Battle signups -------------------------------------------------------------
set role authenticated; select test.login('5001');
select test.runs($$insert into public.svs_battle_signups (event_id, user_id, furnace_level, participation, troops, heroes, pets) values
  (test.id('svs'), auth.uid(), 'FC5', 'TRAVELING',
   '{"infantry":{"troopLevel":"T10","buildingLevel":"FC4"},"lancer":{"troopLevel":"T10","buildingLevel":"FC3"},"marksman":{"troopLevel":"T9","buildingLevel":"LVL 30"}}',
   '{"mia":{"stars":5,"starProgress":0,"skills":[5,5,4,null,null,null]}}', '{"mammoth":40}')$$, 'P1-37 Member signs up for SVS');
select test.ok((select alliance_id = test.cal('AAA') from public.svs_battle_signups where user_id = auth.uid()), 'P1-38 Signup alliance comes from the verified profile');
select test.throws($$update public.svs_battle_signups set troops = jsonb_set(troops, '{lancer,buildingLevel}', '"FC5"'), version = test.sigver('5001') where user_id = auth.uid()$$, '%above the state''s current maximum (FC4)%', 'P1-39 Training Camp level above state maximum rejected');
select test.throws($$update public.svs_battle_signups set troops = troops - 'marksman', version = test.sigver('5001') where user_id = auth.uid()$$, '%Marksman troop level%', 'P1-40 Missing troop type rejected');
select test.throws($$update public.svs_battle_signups set heroes = '{"nobody":{}}', version = test.sigver('5001') where user_id = auth.uid()$$, '%Invalid hero%', 'P1-41 Unknown hero rejected');
select test.throws($$update public.svs_battle_signups set heroes = '{"jessie":{"skills":[1,1,1,1,1,1]}}', version = test.sigver('5001') where user_id = auth.uid()$$, '%skills%', 'P1-42 SR hero cannot have 6 skills');
select test.throws($$update public.svs_battle_signups set pets = '{"mammoth":61}', version = test.sigver('5001') where user_id = auth.uid()$$, '%between 1 and 60%', 'P1-43 Pet level out of range rejected');
select test.throws($$update public.svs_battle_signups set furnace_level = 'FC11', version = test.sigver('5001') where user_id = auth.uid()$$, '%Furnace%', 'P1-44 Invalid furnace level rejected');
select test.runs($$update public.svs_battle_signups set participation = 'STAYING', version = test.sigver('5001') where user_id = auth.uid()$$, 'P1-45 Member edits own signup');
select test.throws($$update public.svs_battle_signups set alliance_id = test.cal('BBB'), version = test.sigver('5001') where user_id = auth.uid()$$, '%permission denied%', 'P1-46 Member cannot set signup alliance');
select test.login('5002');
select test.ok(test.n('select * from public.svs_battle_signups') = 0, 'P1-47 Members cannot see other members'' signups');
select test.login('2001');
select test.ok(test.n('select * from public.svs_battle_signups') = 1, 'P1-48 Admin sees all signups');
update public.svs_battle_signups set participation = 'TRAVELING', version = test.sigver('5001') where user_id = test.uid('5001');
select test.ok((select participation = 'STAYING' from public.svs_battle_signups where user_id = test.uid('5001')), 'P1-49 Admin cannot silently change a member''s signup');
reset role;

-- Closed events ----------------------------------------------------------------
update public.svs_events set status = 'completed' where id = test.id('svs');
set role authenticated; select test.login('5001');
select test.throws($$update public.svs_bags set draft = '{}', version = test.bagver('5001') where user_id = auth.uid()$$, '%closed%', 'P1-50 Bags locked after the event is completed');
select test.throws($$update public.svs_battle_signups set participation = 'TRAVELING', version = test.sigver('5001') where user_id = auth.uid()$$, '%closed%', 'P1-51 Signups locked after the event is completed');
select test.ok(test.n('select * from public.svs_bags') = 1, 'P1-52 Member can still view own bag after the event');
reset role;
update public.svs_events set status = 'active' where id = test.id('svs');

-- Separation of estimated and actual scores --------------------------------------
select test.ok(not exists (select 1 from information_schema.triggers where event_object_table = 'svs_bags' and action_statement ilike '%svs_scores%'), 'P1-53 Bag saves never write actual scores');
