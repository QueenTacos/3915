#!/bin/bash
# LOCAL TESTING ONLY. Run after security_tests.sql on the same throwaway database.
# Fires truly parallel sessions to check numbering, capacity and invitation limits.
P="psql -h /tmp -p 54329 -U postgres -d s3915 -qAt"
as_user() { echo "set role authenticated; select test.login('$1');"; }

# --- Setup (as Owner) --------------------------------------------------------
$P <<'SQL' >/dev/null
set role authenticated; select test.login('1000');
select public.transfer_update_settings(test.id('cycle'), (select version from public.transfer_settings where cycle_id = test.id('cycle')),
  '{"accepting_applications": true, "max_special_invites": 1, "public_limit_per_10min": 1000}');
reset role;
SQL

# --- Q1: 50 simultaneous submissions -----------------------------------------
before=$($P -c "select coalesce(max(application_number),0) from public.transfer_applications where cycle_id = test.id('cycle')")
for n in $(seq 0 49); do
  ( $P -c "set role service_role; select public.transfer_svc_submit_application('{\"ingame_name\":\"Racer$n\",\"player_id\":\"$((8000+n))\",\"origin_state\":2000,\"furnace_level\":\"FC3\",\"power_millions\":80,\"passes_owned\":2,\"passes_required\":2}', null, 'iphash-racer-$n-000000');" >/dev/null 2>/tmp/q1_$n.err ) &
done
wait
$P <<SQL
select test.ok(count(*) = 50, 'Q1 All 50 simultaneous public submissions accepted', count(*)::text)
  from public.transfer_applications where player_id between '8000' and '8049';
select test.ok(min(application_number) = $before + 1 and max(application_number) = $before + 50
               and count(distinct application_number) = 50, 'Q1 Numbers unique and gap-free',
               min(application_number) || '-' || max(application_number))
  from public.transfer_applications where player_id between '8000' and '8049';
select test.ok(bool_and(ok), 'Q1 Acceptance time order matches number order')
  from (select created_at >= lag(created_at) over (order by application_number) is not false as ok
          from public.transfer_applications where cycle_id = test.id('cycle')) t;
SQL

# --- C1: two admins race for the last 5 spaces (3 + 3) -------------------------
$P <<'SQL' >/dev/null
set role authenticated; select test.login('2001');
select public.transfer_save_alliance(test.id('cycle'), test.id('al1'), (select version from public.transfer_alliances where id = test.id('al1')),
  'Frost', 'FRZ', 95, 100, null, true);
reset role;
SQL
A=$($P -c "select test.items(test.app('8000'), test.app('8001'), test.app('8002'))")
B=$($P -c "select test.items(test.app('8003'), test.app('8004'), test.app('8005'))")
( $P -c "$(as_user 2001) select public.transfer_assign_alliance('$A', test.id('al1'), false);" >/dev/null 2>/tmp/c1_a.err ) &
( $P -c "$(as_user 1000) select public.transfer_assign_alliance('$B', test.id('al1'), false);" >/dev/null 2>/tmp/c1_b.err ) &
wait
$P <<'SQL'
select test.ok(count(*) = 3, 'C1 Concurrent batches: exactly one batch of 3 assigned (all-or-nothing)', count(*)::text)
  from public.transfer_applications where assigned_alliance_id = test.id('al1');
select test.ok(open_spaces >= 0, 'C1 Alliance never over capacity', open_spaces::text) from private.alliance_capacity(test.id('al1'));
SQL
echo "  C1 refused session said: $(cat /tmp/c1_a.err /tmp/c1_b.err | grep -o 'Alliance.*' | head -1)"

# --- W1: two admins race for the last special invitation -----------------------
$P <<'SQL' >/dev/null
set role authenticated; select test.login('2001');
select public.transfer_set_status(test.items(test.app('8010'), test.app('8011')), 'approved', false);
select public.transfer_invitation_action(jsonb_build_array(jsonb_build_object('id', test.app('8010')), jsonb_build_object('id', test.app('8011'))), 'request', 'special', false);
select public.transfer_invitation_action((select jsonb_agg(jsonb_build_object('id', id, 'version', version)) from public.transfer_invitation_allocations where application_id in (test.app('8010'), test.app('8011'))), 'approve', null, false);
reset role;
SQL
X=$($P -c "select jsonb_agg(jsonb_build_object('id', id, 'version', version)) from public.transfer_invitation_allocations where application_id = test.app('8010')")
Y=$($P -c "select jsonb_agg(jsonb_build_object('id', id, 'version', version)) from public.transfer_invitation_allocations where application_id = test.app('8011')")
( $P -c "$(as_user 2001) select public.transfer_invitation_action('$X', 'reserve', null, false);" >/dev/null 2>/tmp/w1_a.err ) &
( $P -c "$(as_user 1000) select public.transfer_invitation_action('$Y', 'reserve', null, false);" >/dev/null 2>/tmp/w1_b.err ) &
wait
$P <<'SQL'
select test.ok(count(*) = 1, 'W1 Concurrent reservations: only one special invitation reserved', count(*)::text)
  from public.transfer_invitation_allocations where cycle_id = test.id('cycle') and invite_type = 'special' and status = 'reserved';
SQL

$P -c "select count(*) filter (where passed)||' passed, '||count(*) filter (where not passed)||' failed (all tests)' from test.results" \
   -c "select '  FAIL: '||name||' -> '||coalesce(detail,'') from test.results where not passed order by id"
