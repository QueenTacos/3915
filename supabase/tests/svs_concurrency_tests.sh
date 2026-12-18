#!/bin/bash
# LOCAL TESTING ONLY. Parallel-session tests for SVS Phase 1 + 2.
# Run after svs_phase1_tests.sql and svs_phase2_tests.sql.
P="psql -h /tmp -p 54329 -U postgres -d s3915 -qAt"

# C1: 10 sessions create the same day's schedule at once -> exactly one wins.
for n in $(seq 1 10); do
  ( $P -c "set role authenticated; select test.login('2001'); select public.svs_save_schedule_day(test.id('svs'), 'Day 4 — Troop', test.slots('$n:5001:m'), null);" >/dev/null 2>&1 ) &
done; wait
$P -c "select test.ok(count(*) = 1, 'P2-C1 Parallel first saves: one wins, the rest get a conflict', count(*)::text) from public.svs_appointments where day = 'Day 4 — Troop'"

# C2: 10 sessions save the same version at once -> exactly one wins (no silent overwrite).
v=$($P -c "select version from public.svs_schedule_days where day = 'Day 4 — Troop'")
for n in $(seq 11 20); do
  ( $P -c "set role authenticated; select test.login('2001'); select public.svs_save_schedule_day(test.id('svs'), 'Day 4 — Troop', test.slots('$n:5002:m'), $v);" >/dev/null 2>&1 ) &
done; wait
$P -c "select test.ok(version = $v + 1, 'P2-C2 Parallel saves of one version: exactly one applied', version::text) from public.svs_schedule_days where day = 'Day 4 — Troop'"

# C3: 10 sessions of the same member autosave the same bag version at once -> exactly one applied.
v=$($P -c "select version from public.svs_bags where user_id = test.uid('5001')")
for n in $(seq 1 10); do
  ( $P -c "set role authenticated; select test.login('5001'); update public.svs_bags set draft = '{\"values\":{\"sp_general\":$n}}', draft_based_on = submitted_at, version = $v where user_id = auth.uid();" >/dev/null 2>&1 ) &
done; wait
$P -c "select test.ok(version = $v + 1, 'P1-C3 Parallel autosaves from several sessions: exactly one applied', version::text) from public.svs_bags where user_id = test.uid('5001')"
