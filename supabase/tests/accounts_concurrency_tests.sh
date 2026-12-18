#!/bin/bash
# LOCAL TESTING ONLY. Run after accounts_tests.sql on the same throwaway database.
# Authority changes racing administrative actions. Session A changes authority
# (revoke, demote, deactivate, suspend) and holds its transaction open; session
# B starts the action meanwhile. B must wait for A (authorization re-checked
# after the locks) and then be refused — a stale authorization never completes.
P="psql -h /tmp -p 54329 -U postgres -d s3915 -qAt"
as_user() { echo "set role authenticated; select test.login('$1');"; }
ms() { date +%s%3N; }

# hold <gamer> <sql>: run <sql> as <gamer> inside a transaction held open for 2 s
hold() { ( printf "begin;\n%s\n%s\nselect pg_sleep(2);\ncommit;\n" "$(as_user $1)" "$2" | $P >/dev/null 2>/tmp/k_hold.err ) & }
# race <name> <gamer> <sql>: start <sql> as <gamer> 0.6 s after the hold; record wait time and outcome
race() {
  sleep 0.6; local t0=$(ms)
  if $P -c "$(as_user $2) $3" >/dev/null 2>/tmp/k_$1.err; then R=ok; else R=refused; fi
  W=$(( $(ms) - t0 )); wait
}
check() { $P -c "select test.ok($1, '$2', '$3')"; }
leader_on() { $P >/dev/null <<SQL
$(as_user 1000)
select public.core_manage_member(test.uid('6306'), test.pver('6306'), '{"game_rank":"R5"}') where test.rank('6306') <> 'R5';
select public.core_set_alliance_role(test.uid('6306'), 'leader') where test.role('6306') is distinct from 'leader';
select public.core_set_alliance_role(test.uid('6305'), 'officer') where test.role('6305') is distinct from 'officer';
SQL
}

# --- Setup ----------------------------------------------------------------------
$P >/dev/null <<SQL
$(as_user 1000) select public.core_set_registration_open(true); reset role;
select test.reg(g, 'Racer' || g, case when g = '6410' then 'R4' else 'R1' end, 'false', 'AAA')
  from unnest(array['6401','6402','6403','6404','6405','6410']) g;
$(as_user 1000) select public.core_set_registration_open(false);
select public.core_decide_member(test.uid('6410'), true, test.pver('6410'), test.cal('AAA'));
SQL
leader_on
check "test.role('6306') = 'leader' and test.role('6305') = 'officer'" "K0 Setup: verified R5 and authorized R4" ""

# K1 Revocation vs approval
hold 1000 "select public.core_set_alliance_role(test.uid('6306'), null);"
race k1 6306 "select public.core_decide_member(test.uid('6401'), true, test.pver('6401'));"
check "'$R' = 'refused' and $W >= 900 and (select account_status = 'pending' from public.core_profiles where gamer_id = '6401')" \
  "K1 Leader revoked while approving: waits, then refused; registration stays pending" "$R after ${W} ms"
leader_on

# K2 Demotion vs privilege change
hold 1000 "select public.core_manage_member(test.uid('6306'), test.pver('6306'), '{\"game_rank\":\"R4\"}');"
race k2 6306 "select public.core_set_alliance_role(test.uid('6305'), null);"
check "'$R' = 'refused' and $W >= 900 and test.role('6305') = 'officer' and test.role('6306') is null" \
  "K2 Leader demoted while revoking an R4: waits, then refused" "$R after ${W} ms"
leader_on

# K3 Alliance deactivation vs member edit
hold 1000 "update public.core_alliances set active = false, version = test.alver('AAA') where tag = 'AAA';"
race k3 6306 "select public.core_manage_member(test.uid('6301'), test.pver('6301'), '{\"farm_account\":true}');"
check "'$R' = 'refused' and $W >= 900 and not (select farm_account from public.core_profiles where gamer_id = '6301')" \
  "K3 Alliance deactivated while leader edits a member: waits, then refused" "$R after ${W} ms"
$P -c "$(as_user 1000) update public.core_alliances set active = true, version = test.alver('AAA') where tag = 'AAA';" >/dev/null
leader_on

# K4 R4 revocation vs member edit
hold 1000 "select public.core_set_alliance_role(test.uid('6305'), null);"
race k4 6305 "select public.core_manage_member(test.uid('6301'), test.pver('6301'), '{\"farm_account\":true}');"
check "'$R' = 'refused' and $W >= 900 and not (select farm_account from public.core_profiles where gamer_id = '6301')" \
  "K4 R4 revoked while editing a member: waits, then refused" "$R after ${W} ms"
leader_on

# K5 Administrator suspension vs approval
hold 1000 "select public.core_suspend_admin(test.uid('2001'), 'Concurrency test suspension');"
race k5 2001 "select public.core_decide_member(test.uid('6402'), true, test.pver('6402'), test.cal('AAA'));"
check "'$R' = 'refused' and $W >= 900 and (select account_status = 'pending' from public.core_profiles where gamer_id = '6402')" \
  "K5 Administrator suspended while approving: waits, then refused" "$R after ${W} ms"
$P -c "$(as_user 1000) select public.core_reinstate_admin(test.uid('2001'), 'Concurrency test finished');" >/dev/null

# K6 Leader suspended vs privilege grant
hold 1000 "select public.core_set_account_status(test.uid('6306'), 'suspended', test.pver('6306'), 'Concurrency test suspension');"
race k6 6306 "select public.core_set_alliance_role(test.uid('6410'), 'officer');"
check "'$R' = 'refused' and $W >= 900 and test.role('6410') is null and test.role('6306') is null" \
  "K6 Leader suspended while authorizing an R4: waits, then refused" "$R after ${W} ms"
$P -c "$(as_user 1000) select public.core_set_account_status(test.uid('6306'), 'active', test.pver('6306'), 'Concurrency test finished');" >/dev/null
leader_on

# K7 Reverse order: action first, revocation second -> serialized, never interleaved
( printf "begin;\n%s\nselect public.core_decide_member(test.uid('6403'), true, test.pver('6403'));\nselect pg_sleep(2);\ncommit;\n" "$(as_user 6306)" \
  | $P >/dev/null 2>/tmp/k7_a.err ) &
sleep 0.6; t0=$(ms)
$P -c "$(as_user 1000) select public.core_set_alliance_role(test.uid('6306'), null);" >/dev/null 2>/tmp/k7_b.err; W=$(( $(ms) - t0 )); wait
check "$W >= 900 and (select account_status = 'active' from public.core_profiles where gamer_id = '6403') and test.role('6306') is null
       and (select max(occurred_at) from public.core_audit_log where affected_user_id = test.uid('6403') and field = 'account_status')
         < (select max(occurred_at) from public.core_audit_log where affected_user_id = test.uid('6306') and entity_type = 'alliance_role' and action = 'revoke')" \
  "K7 Approval already under way completes first; the revocation waits and then applies" "revocation waited ${W} ms"
leader_on

# K8 Owner deactivates while leader approves: destination alliance must be active at commit
hold 1000 "update public.core_alliances set active = false, version = test.alver('AAA') where tag = 'AAA';"
race k8 6306 "select public.core_decide_member(test.uid('6404'), true, test.pver('6404'));"
check "'$R' = 'refused' and (select account_status = 'pending' from public.core_profiles where gamer_id = '6404')" \
  "K8 Alliance deactivated during an R5 approval: refused, nobody approved into an inactive alliance" "$R after ${W} ms"
$P -c "$(as_user 1000) update public.core_alliances set active = true, version = test.alver('AAA') where tag = 'AAA';" >/dev/null

# K9-K11 Older administrative paths: administrator suspended mid-action
for case in \
  "k9|select public.core_set_account_status(test.uid('6301'), 'suspended', test.pver('6301'), 'Concurrency test action');|(select account_status = 'active' from public.core_profiles where gamer_id = '6301')|K9 Admin suspended during an account-status change: waits, then refused" \
  "k10|select public.core_set_member_alliance(test.uid('6301'), test.cal('BBB'), test.pver('6301'), 'Concurrency test action');|(select alliance_id = test.cal('AAA') from public.core_profiles where gamer_id = '6301')|K10 Admin suspended during an alliance change: waits, then refused" \
  "k11|select public.core_edit_member_details(test.uid('6301'), test.pver('6301'), 'Renamed', 3915, test.cal('BBB'), null);|(select ingame_name <> 'Renamed' from public.core_profiles where gamer_id = '6301')|K11 Admin suspended during a member-details edit: waits, then refused"; do
  IFS='|' read -r name sql cond label <<<"$case"
  hold 1000 "select public.core_suspend_admin(test.uid('2001'), 'Concurrency test suspension');"
  race $name 2001 "$sql"
  check "'$R' = 'refused' and $W >= 900 and $cond" "$label" "$R after ${W} ms"
  $P -c "$(as_user 1000) select public.core_reinstate_admin(test.uid('2001'), 'Concurrency test finished');" >/dev/null
done

# K12 Ten simultaneous corrections of one account: exactly one opens
cur=$($P -c "select gamer_id from public.core_profiles where user_id = test.g6103()")
for n in $(seq 1 10); do
  ( $P -c "set role service_role; select public.core_svc_correct_gamer_id(test.uid('2001'), test.g6103(), '$cur', '$((7700+n))', 'Concurrent correction test');" >/dev/null 2>&1 ) &
done; wait
check "(select count(*) from private.gamer_id_corrections where target = test.g6103() and status = 'pending') = 1
       and (select gamer_id from public.core_profiles where user_id = test.g6103()) between '7701' and '7710'" \
  "K12 Ten simultaneous corrections: exactly one applied, one open record" ""
$P -c "set role service_role; select public.core_svc_finish_gamer_id((select id from private.gamer_id_corrections where target = test.g6103() and status = 'pending'), 'rollback');" >/dev/null 2>&1 \
  || $P -c "select public.core_svc_finish_gamer_id((select id from private.gamer_id_corrections where target = test.g6103() and status = 'pending'), 'rollback');" >/dev/null
check "(select gamer_id from public.core_profiles where user_id = test.g6103()) = '$cur'" "K12 Rolled back cleanly" ""

$P -c "select count(*) filter (where passed) || ' passed, ' || count(*) filter (where not passed) || ' failed (all tests)' from test.results"
$P -c "select 'FAIL ' || name || ' | ' || coalesce(detail, '') from test.results where not passed"
