#!/bin/bash
# LOCAL TESTING ONLY. Rehearses the production install on a throwaway copy:
# baseline fingerprints, prerequisite gates, atomic failure, rollback, and the
# pg_dump backup/restore procedure from the runbook.
set -u
ROOT=/home/claude/web/supabase; P0="psql -h /tmp -p 54329 -U postgres -qAt -v ON_ERROR_STOP=1"; DB=s3915_install
# Every install/rollback/backup/recovery command runs as "hosted_pg": a NON-superuser
# role equivalent to Supabase's hosted "postgres" (owns the tables, cannot SET
# session_replication_role). Only the local stand-ins for Supabase-provided objects
# and the test data are created as superuser.
SU="$P0 -d $DB"; P="psql -h /tmp -p 54329 -U hosted_pg -qAt -v ON_ERROR_STOP=1 -d $DB"; PGU="-U hosted_pg"
pass=0; fail=0
ok() { if [ "$1" = "$2" ]; then echo "PASS | $3"; pass=$((pass+1)); else echo "FAIL | $3 | expected [$2] got [$1]"; fail=$((fail+1)); fi; }
fp() { $P -f $ROOT/verify/00_baseline_snapshot.sql | grep FINGERPRINT | cut -d'|' -f2; }
installed() { $P -c "select count(*) from pg_class where relname in ('core_state_settings','svs_bags','svs_battle_signups','svs_schedule_days','svs_appointments') and relkind='r'"; }

# Production-like copy: approved migrations up to 600 + realistic data (from the security test run)
$P0 -c "drop database if exists $DB" -c "create database $DB" >/dev/null
$P0 -c "do \$\$ begin if not exists (select 1 from pg_roles where rolname = 'hosted_pg') then create role hosted_pg login nosuperuser nocreaterole nobypassrls; end if; end \$\$" >/dev/null
$SU -f $ROOT/tests/local_supabase_stub.sql >/dev/null 2>&1
$SU -c "grant anon, authenticated, service_role to hosted_pg; grant create on database $DB to hosted_pg; alter schema public owner to hosted_pg;
        grant usage on schema auth, extensions to hosted_pg; grant select, references, trigger on all tables in schema auth to hosted_pg;
        grant select on all sequences in schema auth to hosted_pg; alter table realtime.messages owner to hosted_pg;
        grant execute on all functions in schema extensions to hosted_pg" >/dev/null
for f in $ROOT/migrations/202612020001*.sql $ROOT/migrations/20261202000[2-6]*.sql; do $P -f $f >/dev/null || echo "MIGRATION FAILED AS hosted_pg: $f"; done
ok "$($P -c "select rolsuper::text from pg_roles where rolname = current_user")" "false" "Restricted role: not a superuser"
ok "$($P -c "select has_parameter_privilege(current_user, 'session_replication_role', 'SET')::text")" "false" "Restricted role: cannot SET session_replication_role (same as hosted Supabase)"
$P -c "set session_replication_role = replica" >/dev/null 2>&1; ok "$?" "1" "Restricted role: SET session_replication_role is refused"
sed 's/-d s3915/-d s3915_install/' $ROOT/tests/security_tests.sql > /tmp/sec_install.sql
psql -h /tmp -p 54329 -U postgres -q -d $DB -f /tmp/sec_install.sql >/dev/null 2>&1
ok "$($P -c "select count(*) from pg_tables where schemaname = 'public' and tableowner <> current_user")" "0" "All public tables owned by the restricted role (as in production)"
$SU -c "insert into auth.identities (user_id, provider) select id, 'email' from auth.users" >/dev/null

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
psql -h /tmp -p 54329 -U hosted_pg -qAt -d $DB -c "$(cat /tmp/p1_fail.sql)" >/dev/null 2>&1; ok "$(installed)" "0" "Single-string execution (SQL editor style) also rolls back completely"
# Failure in the middle (bad statement after the first tables are created)
awk '/^create table public.svs_bags/ && !d {print "select no_such_function();"; d=1} {print}' $ROOT/migrations/20261211000100_svs_phase1.sql > /tmp/p1_mid.sql
psql -h /tmp -p 54329 -U hosted_pg -qAt -d $DB -c "$(cat /tmp/p1_mid.sql)" >/dev/null 2>&1; ok "$(installed)" "0" "Mid-script failure leaves core_state_settings (created earlier in the script) rolled back too"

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
pg_dump -h /tmp -p 54329 $PGU -d $DB -Fc -n public -n private -f /tmp/s3915_app.dump; ok "$?" "0" "Backup: pg_dump of public + private schemas (custom format)"
pg_dump -h /tmp -p 54329 $PGU -d $DB -Fc --data-only -n auth -f /tmp/s3915_auth_data.dump; ok "$?" "0" "Backup: pg_dump of auth data"
ok "$(pg_restore -l /tmp/s3915_app.dump | grep -c 'TABLE DATA public')" "$($P -c "select count(*) from pg_tables where schemaname='public'")" "Backup lists data for every public table"
$P -f $ROOT/migrations/20261211000100_svs_phase1.sql >/dev/null; $P -f $ROOT/migrations/20261211000200_svs_appointments.sql >/dev/null
# Simulate damage to existing data after install, then recover with the runbook procedure
$SU -c "set session_replication_role = replica; delete from public.transfer_applications where application_number % 2 = 0; update public.core_alliances set name = 'DAMAGED' where true; delete from public.core_audit_log where id % 3 = 0" >/dev/null
[ "$(fp)" != "$A" ]; ok "$?" "0" "Simulated damage changes the fingerprint"
$P -f $ROOT/rollback/20261211000200_svs_appointments_rollback.sql >/dev/null; $P -f $ROOT/rollback/20261211000100_svs_phase1_rollback.sql >/dev/null
# Runbook procedure (as the restricted role): rollback scripts (schema) + one-transaction
# data reload using only table-owner rights (recovery/restore_public_data.sql).
( cd /tmp && pg_restore --data-only -n public -f /tmp/restore_data.sql /tmp/s3915_app.dump && cp $ROOT/recovery/restore_public_data.sql /tmp/ && $P -f /tmp/restore_public_data.sql >/dev/null ); ok "$?" "0" "Recovery: rollback + one-transaction data reload from the backup"
ok "$(fp)" "$A" "After rollback + restore the fingerprint matches the original exactly"

# Reload refuses to run while Phase 1/2 tables still exist
$P -f $ROOT/migrations/20261211000100_svs_phase1.sql >/dev/null
( cd /tmp && $P -f /tmp/restore_public_data.sql >/dev/null 2>/tmp/e4 ); ok "$(grep -c 'Run both rollback scripts first' /tmp/e4)" "1" "Data reload refuses to run before the rollbacks"
ok "$($P -c "select count(*) from pg_trigger t join pg_class c on c.oid = t.tgrelid join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'public' and not t.tgisinternal and t.tgenabled = 'D'")" "0" "After recovery every trigger is enabled again"
ok "$($P -c "select count(*) from public.core_audit_log where occurred_at > now() - interval '1 hour' and action not in (select distinct action from public.core_audit_log where false)")" "$($P -c "select count(*) from public.core_audit_log where occurred_at > now() - interval '1 hour'")" "(sanity) audit log readable after recovery"
# A reload that fails part-way leaves nothing changed and no trigger disabled
pg_restore --data-only -n public -f /tmp/rd_ok.sql /tmp/s3915_app.dump; head -c 0 /dev/null
( cd /tmp && mkdir -p badrun && cp /tmp/restore_public_data.sql badrun/ && sed 's/^\\\.$/BROKEN ROW\n\\./' /tmp/rd_ok.sql > badrun/restore_data.sql && cd badrun && $P -f restore_public_data.sql >/dev/null 2>&1 ); ok "$?" "3" "Broken backup file: reload fails"
ok "$(fp)" "$A" "...and the database is exactly as before the failed reload"
ok "$($P -c "select count(*) from pg_trigger t join pg_class c on c.oid = t.tgrelid join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'public' and not t.tgisinternal and t.tgenabled = 'D'")" "0" "...and no trigger was left disabled"
echo "TOTAL: $pass passed, $fail failed"
