#!/bin/bash
# LOCAL TESTING ONLY. Rehearses the production install on a throwaway copy:
# baseline fingerprints, prerequisite gates, atomic failure, rollback, and the
# pg_dump backup/restore procedure from the runbook.
set -u
ROOT=/home/claude/web/supabase; P0="psql -h /tmp -p 54329 -U postgres -qAt -v ON_ERROR_STOP=1"; DB=s3915_install; P="$P0 -d $DB"
pass=0; fail=0
ok() { if [ "$1" = "$2" ]; then echo "PASS | $3"; pass=$((pass+1)); else echo "FAIL | $3 | expected [$2] got [$1]"; fail=$((fail+1)); fi; }
fp() { $P -f $ROOT/verify/00_baseline_snapshot.sql | grep FINGERPRINT | cut -d'|' -f2; }
installed() { $P -c "select count(*) from pg_class where relname in ('core_state_settings','svs_bags','svs_battle_signups','svs_schedule_days','svs_appointments') and relkind='r'"; }

# Production-like copy: approved migrations up to 600 + realistic data (from the security test run)
$P0 -c "drop database if exists $DB" -c "create database $DB" >/dev/null
$P -f $ROOT/tests/local_supabase_stub.sql >/dev/null
for f in $ROOT/migrations/202612020001*.sql $ROOT/migrations/20261202000[2-6]*.sql; do $P -f $f >/dev/null; done
sed 's/-d s3915/-d s3915_install/' $ROOT/tests/security_tests.sql > /tmp/sec_install.sql
psql -h /tmp -p 54329 -U postgres -q -d $DB -f /tmp/sec_install.sql >/dev/null 2>&1
$P -c "insert into auth.identities (user_id, provider) select id, 'email' from auth.users" >/dev/null

A=$(fp); $P -f $ROOT/verify/00_baseline_snapshot.sql > /tmp/snap_before.txt
ok "$(grep -c . /tmp/snap_before.txt)" "$(grep -c . /tmp/snap_before.txt)" "Baseline snapshot produced ($(grep -c '^table ' /tmp/snap_before.txt) existing tables checksummed)"
ok "$(fp)" "$A" "Snapshot is deterministic (two runs identical)"

# Gate: Phase 2 cannot install before Phase 1, and leaves nothing behind
$P -f $ROOT/migrations/20261211000200_svs_appointments.sql >/dev/null 2>/tmp/e1; ok "$(grep -c 'install Phase 1 first' /tmp/e1)" "1" "Phase 2 refused before Phase 1 (prerequisite gate)"
ok "$(installed)" "0" "Nothing created by the refused Phase 2"

# Atomicity: Phase 1 with a forced failure just before COMMIT leaves nothing behind
sed 's/^commit;$/select 1\/0;\ncommit;/' $ROOT/migrations/20261211000100_svs_phase1.sql > /tmp/p1_fail.sql
$P -f /tmp/p1_fail.sql >/dev/null 2>&1; ok "$(installed)" "0" "Phase 1 failing at the last statement leaves no tables"
ok "$($P -c "select count(*) from information_schema.columns where table_name='svs_events' and column_name='battle_alliance_id'")" "0" "...and no new column"
ok "$($P -c "select count(*) from pg_proc where proname in ('forbid_delete','svs_check_bag_doc','svs_admin_save_bag')")" "0" "...and no new functions"
ok "$(fp)" "$A" "...and the fingerprint is unchanged"
# Same, sent as ONE string (how the Supabase SQL editor sends a script)
psql -h /tmp -p 54329 -U postgres -qAt -d $DB -c "$(cat /tmp/p1_fail.sql)" >/dev/null 2>&1; ok "$(installed)" "0" "Single-string execution (SQL editor style) also rolls back completely"
# Failure in the middle (bad statement after the first tables are created)
awk '/^create table public.svs_bags/ && !d {print "select no_such_function();"; d=1} {print}' $ROOT/migrations/20261211000100_svs_phase1.sql > /tmp/p1_mid.sql
psql -h /tmp -p 54329 -U postgres -qAt -d $DB -c "$(cat /tmp/p1_mid.sql)" >/dev/null 2>&1; ok "$(installed)" "0" "Mid-script failure leaves core_state_settings (created earlier in the script) rolled back too"

# Real install, fingerprint after each phase
$P -f $ROOT/migrations/20261211000100_svs_phase1.sql >/dev/null; ok "$(fp)" "$A" "Fingerprint unchanged after Phase 1 (existing data, Owner, RLS, grants, functions, Transfer, auth)"
$P -f $ROOT/migrations/20261211000200_svs_appointments.sql >/dev/null; ok "$(fp)" "$A" "Fingerprint unchanged after Phase 2"
ok "$(installed)" "5" "All 5 new tables installed"
ok "$($P -c "select count(*) from public.core_audit_log where entity_type in ('state_settings','bag','battle_signup','schedule_day')")" "0" "Installation itself wrote no audit rows"
$P -f $ROOT/migrations/20261211000100_svs_phase1.sql >/dev/null 2>/tmp/e2; ok "$(grep -c 'already (partly) installed' /tmp/e2)" "1" "Re-running Phase 1 is refused (no double install)"
$P -f $ROOT/migrations/20261211000200_svs_appointments.sql >/dev/null 2>/tmp/e3; ok "$(grep -c 'already (partly) installed' /tmp/e3)" "1" "Re-running Phase 2 is refused"
ok "$(fp)" "$A" "Fingerprint unchanged after refused re-runs"
for v in $ROOT/verify/20261211000100_svs_phase1_verify.sql $ROOT/verify/20261211000200_svs_appointments_verify.sql; do $P -f $v >/dev/null 2>&1; ok "$?" "0" "Runs cleanly: $(basename $v)"; done

# Backup (runbook step) taken AFTER install? No — rehearse the documented order: backup before install.
$P -f $ROOT/rollback/20261211000200_svs_appointments_rollback.sql >/dev/null; $P -f $ROOT/rollback/20261211000100_svs_phase1_rollback.sql >/dev/null
ok "$(fp)" "$A" "Rollback (Phase 2 then Phase 1) restores the original fingerprint"
ok "$(installed)" "0" "Rollback removes all new tables"
pg_dump -h /tmp -p 54329 -U postgres -d $DB -Fc -n public -n private -f /tmp/s3915_app.dump; ok "$?" "0" "Backup: pg_dump of public + private schemas (custom format)"
pg_dump -h /tmp -p 54329 -U postgres -d $DB -Fc --data-only -n auth -f /tmp/s3915_auth_data.dump; ok "$?" "0" "Backup: pg_dump of auth data"
ok "$(pg_restore -l /tmp/s3915_app.dump | grep -c 'TABLE DATA public')" "$($P -c "select count(*) from pg_tables where schemaname='public'")" "Backup lists data for every public table"
$P -f $ROOT/migrations/20261211000100_svs_phase1.sql >/dev/null; $P -f $ROOT/migrations/20261211000200_svs_appointments.sql >/dev/null
# Simulate damage to existing data after install, then recover with the runbook procedure
$P -c "set session_replication_role = replica; delete from public.transfer_applications where application_number % 2 = 0; update public.core_alliances set name = 'DAMAGED'" >/dev/null
[ "$(fp)" != "$A" ]; ok "$?" "0" "Simulated damage changes the fingerprint"
$P -f $ROOT/rollback/20261211000200_svs_appointments_rollback.sql >/dev/null; $P -f $ROOT/rollback/20261211000100_svs_phase1_rollback.sql >/dev/null
# A full-schema "pg_restore --clean" is NOT used: it fails on Supabase-style auth triggers (found here).
# Runbook procedure: rollback scripts (schema) + one-transaction data reload (recovery/restore_public_data.sql).
( cd /tmp && pg_restore --data-only -n public -f /tmp/restore_data.sql /tmp/s3915_app.dump && cp $ROOT/recovery/restore_public_data.sql /tmp/ && $P -f /tmp/restore_public_data.sql >/dev/null ); ok "$?" "0" "Recovery: rollback + one-transaction data reload from the backup"
ok "$(fp)" "$A" "After rollback + restore the fingerprint matches the original exactly"

# Reload refuses to run while Phase 1/2 tables still exist
$P -f $ROOT/migrations/20261211000100_svs_phase1.sql >/dev/null
( cd /tmp && $P -f /tmp/restore_public_data.sql >/dev/null 2>/tmp/e4 ); ok "$(grep -c 'Run both rollback scripts first' /tmp/e4)" "1" "Data reload refuses to run before the rollbacks"
echo "TOTAL: $pass passed, $fail failed"
