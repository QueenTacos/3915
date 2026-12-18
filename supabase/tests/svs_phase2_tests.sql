-- LOCAL TESTING ONLY. SVS Phase 2 (position appointments). Run after
-- security_tests.sql and svs_phase1_tests.sql.
\set ON_ERROR_STOP 1
\set QUIET 1

create function test.dayver(p_day text) returns int language sql security definer as $$
  select version from public.svs_schedule_days where event_id = test.id('svs') and day = p_day $$;
create function test.slots(variadic p text[]) returns jsonb language sql as $$
  select jsonb_agg(jsonb_build_object('slot', split_part(x, ':', 1)::int, 'user_id', test.uid(split_part(x, ':', 2)), 'manual', split_part(x, ':', 3) = 'm'))
    from unnest(p) x $$;
grant execute on all functions in schema test to anon, authenticated, service_role;

set role authenticated; select test.login('1000');
select test.runs($$select public.svs_save_schedule_day(test.id('svs'), 'Day 1 — Construction', test.slots('40:5001:', '41:5002:m'), null)$$, 'P2-1 Owner saves a draft day (optimizer result + manual pin)');
select test.login('2001');
select test.ok((select count(*) from public.svs_appointments where day = 'Day 1 — Construction') = 2, 'P2-2 Two appointments stored');
select test.ok((select manual from public.svs_appointments where slot_idx = 41), 'P2-3 Manual pin stored');
select test.ok(not (select published from public.svs_schedule_days where day = 'Day 1 — Construction'), 'P2-4 New day starts as draft');
select test.throws($$select public.svs_save_schedule_day(test.id('svs'), 'Day 1 — Construction', test.slots('1:5001:', '1:5002:'), test.dayver('Day 1 — Construction'))$$, '%share one time slot%', 'P2-5 Two members in one slot rejected');
select test.throws($$select public.svs_save_schedule_day(test.id('svs'), 'Day 1 — Construction', test.slots('1:5001:', '2:5001:'), test.dayver('Day 1 — Construction'))$$, '%one time slot per day%', 'P2-6 One member in two slots on the same day rejected');
select test.login('1000');
select test.runs($$select public.svs_save_schedule_day(test.id('svs'), 'Day 2 — Research', test.slots('1:5001:'), null)$$, 'P2-7 Same member may hold a slot on a different day');
select test.login('2001');
select test.throws($$select public.svs_save_schedule_day(test.id('svs'), 'Day 1 — Construction', test.slots('3:3001:'), test.dayver('Day 1 — Construction'))$$, '%approved State 3915 members%', 'P2-8 Non-members (transfer leaders) cannot be appointed');
select test.throws($$select public.svs_save_schedule_day(test.id('svs'), 'Day 1 — Construction', '[{"slot":48,"user_id":"00000000-0000-0000-0000-000000000000"}]', test.dayver('Day 1 — Construction'))$$, '%Invalid schedule entry%', 'P2-9 Slot outside 00:00–23:30 rejected');
select test.throws($$select public.svs_save_schedule_day(test.id('svs'), 'Day 3 — Beast', '[]', null)$$, '%Unknown schedule day%', 'P2-10 Unknown day rejected');
select test.throws($$select public.svs_save_schedule_day(test.id('svs'), 'Day 1 — Construction', '[]', 1)$$, 'conflict%', 'P2-11 Stale version rejected (two admins cannot overwrite each other)');
select test.throws($$select public.svs_save_schedule_day(test.id('svs'), 'Day 1 — Construction', '[]', null)$$, 'conflict%', 'P2-12 Second "first save" of a day rejected');
select test.runs($$select public.svs_set_schedule_published(test.id('svs'), 'Day 1 — Construction', true, test.dayver('Day 1 — Construction'))$$, 'P2-13 Admin publishes a day');
select test.throws($$select public.svs_set_schedule_published(test.id('svs'), 'Day 1 — Construction', false, null)$$, 'conflict%', 'P2-13a Null version cannot bypass concurrency on an existing day (publish/unpublish)');
select test.throws($$select public.svs_set_schedule_published(test.id('svs'), 'Day 1 — Construction', false, 1)$$, 'conflict%', 'P2-13b Stale version rejected for publish/unpublish');
select test.throws($$select public.svs_save_schedule_day(test.id('svs'), 'Day 1 — Construction', '[]', null)$$, 'conflict%', 'P2-13c Null version cannot bypass concurrency on an existing day (save)');
select test.login('1000');
select test.throws($$select public.svs_admin_save_bag(test.id('svs'), test.uid('5001'), '{"values":{}}', null, 'Null version bypass attempt')$$, 'conflict%', 'P2-13d Null version cannot overwrite an existing bag (Owner edit)');
select test.login('2001');
reset role;
select test.ok((select published and published_at is not null from public.svs_schedule_days where day = 'Day 1 — Construction'), 'P2-14 Day marked published');

-- Members
set role authenticated; select test.login('5002');
select test.ok(test.n($$select * from public.svs_published_schedule(test.id('svs'))$$) = 2, 'P2-15 Member sees the published day');
select test.ok(test.n($$select * from public.svs_published_schedule(test.id('svs')) where day = 'Day 2 — Research'$$) = 0, 'P2-16 Member cannot see a draft day');
select test.ok((select is_me from public.svs_published_schedule(test.id('svs')) where slot_idx = 41), 'P2-17 Own slot flagged');
select test.ok(test.n($$select * from public.svs_my_appointments(test.id('svs'))$$) = 1, 'P2-18 Own published appointments only');
select test.ok(test.n('select * from public.svs_appointments') = 0, 'P2-19 Members cannot read the appointment table directly (drafts hidden)');
select test.throws($$select public.svs_save_schedule_day(test.id('svs'), 'Day 4 — Troop', '[]', null)$$, '%Only administrators%', 'P2-20 Members cannot edit the schedule');
select test.throws($$select public.svs_set_schedule_published(test.id('svs'), 'Day 1 — Construction', false, null)$$, '%Only administrators%', 'P2-21 Members cannot publish');
select test.throws($$insert into public.svs_appointments (event_id, day, slot_idx, user_id) values (test.id('svs'), 'Day 1 — Construction', 5, auth.uid())$$, '%permission denied%', 'P2-22 No direct writes to appointments');
select test.login('3001');
select test.ok(test.n($$select * from public.svs_published_schedule(test.id('svs'))$$) = 0, 'P2-23 Non-members cannot see the schedule');
reset role;
set role anon;
select test.throws($$select * from public.svs_published_schedule(test.id('svs'))$$, '%permission denied%', 'P2-24 Visitors cannot see the schedule');
reset role;

-- Editing a published day returns it to draft (3929 behaviour), then republish
set role authenticated; select test.login('2001');
select test.runs($$select public.svs_save_schedule_day(test.id('svs'), 'Day 1 — Construction', test.slots('41:5002:m'), test.dayver('Day 1 — Construction'))$$, 'P2-25 Admin edits a published day');
select test.ok(not (select published from public.svs_schedule_days where day = 'Day 1 — Construction'), 'P2-26 Edited day returned to draft');
select test.login('5001');
select test.ok(test.n($$select * from public.svs_published_schedule(test.id('svs'))$$) = 0, 'P2-27 Members stop seeing it until republished');
select test.login('2001');
select test.runs($$select public.svs_set_schedule_published(test.id('svs'), 'Day 1 — Construction', true, test.dayver('Day 1 — Construction'))$$, 'P2-28 Admin republishes');
reset role;
select test.ok((select count(*) from public.core_audit_log where entity_type = 'schedule_day' and action = 'publish') = 2, 'P2-29 Publishing audited');
select test.ok((select count(*) from public.core_audit_log where entity_type = 'schedule_day' and action = 'unpublish' and reason = 'Edited after publishing') = 1, 'P2-30 Edit-unpublish audited');
select test.ok((select count(*) from public.core_audit_log where entity_type = 'schedule_day' and action = 'save' and old_value is not null and new_value is not null) >= 3, 'P2-31 Schedule saves audited with before/after');

-- Closed events
update public.svs_events set status = 'completed' where id = test.id('svs');
set role authenticated; select test.login('2001');
select test.throws($$select public.svs_save_schedule_day(test.id('svs'), 'Day 4 — Troop', '[]', null)$$, '%closed%', 'P2-32 Schedule locked after the event is completed');
select test.login('5002');
select test.ok(test.n($$select * from public.svs_published_schedule(test.id('svs'))$$) = 1, 'P2-33 Published schedule stays viewable after the event');
reset role;
update public.svs_events set status = 'active' where id = test.id('svs');

-- Concurrency: two administrators save the same day at the same moment (see concurrency_tests.sh P2-C1)
