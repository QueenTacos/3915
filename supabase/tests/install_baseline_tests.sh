#!/bin/bash
# LOCAL TESTING ONLY. Simulates the production install on a populated database
# and proves the post-install check detects changes to data it must protect.
# Rebuilds the throwaway database: run it on its own.
set -e
cd "$(dirname "$0")"
P="psql -h /tmp -p 54329 -U postgres -d s3915 -qAt"
M=../migrations/20261218000100_alliance_accounts.sql
mv $M /tmp/m9_hold.sql; bash /tmp/reset.sh >/dev/null 2>&1 || true; mv /tmp/m9_hold.sql $M
for f in security_tests.sql svs_phase1_tests.sql svs_phase2_tests.sql; do $P -f $f >/dev/null 2>&1 || true; done
$P >/dev/null <<'SQL'
alter table public.transfer_settings disable trigger user; update public.transfer_settings set accepting_applications = false where true; alter table public.transfer_settings enable trigger user;
alter table public.core_site_settings disable trigger user; update public.core_site_settings set registration_open = false where true; alter table public.core_site_settings enable trigger user;
SQL
$P -c "insert into auth.identities (user_id, provider) select id, 'email' from auth.users" >/dev/null   # the stub creates none
$P -v ON_ERROR_STOP=1 -f $M >/dev/null
sed "s/'672856265'/'1000'/" ../verify/20261218000100_alliance_accounts_check.sql > /tmp/check_local.sql
fails() { $P -f /tmp/check_local.sql | awk -F'|' '$2=="FAIL"{print $1" ["$3"]"}'; }
pass=0; fail=0
expect() { # expect <label> <grep pattern for FAIL output, or NONE>
  out=$(fails)
  if [ "$2" = "NONE" ]; then ok=$([ -z "$out" ] && echo y || echo n); else ok=$(echo "$out" | grep -q "$2" && echo y || echo n); fi
  if [ $ok = y ]; then pass=$((pass+1)); echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1 -> $out"; fi
}
expect "IB1 Clean install: every check OK" NONE
$P -c "create schema zz; create table zz.bak_users as select * from auth.users; create table zz.bak_ident as select * from auth.identities;" >/dev/null
restore_auth() { $P >/dev/null <<'SQL'
update auth.users u set raw_user_meta_data = b.raw_user_meta_data, encrypted_password = b.encrypted_password, email = b.email from zz.bak_users b where b.id = u.id;
update auth.identities i set provider = b.provider from zz.bak_ident b where b.id = i.id;
SQL
}
$P -c "update auth.users set raw_user_meta_data = raw_user_meta_data || '{\"x\":1}' where id = (select user_id from public.core_profiles where gamer_id = '5001')" >/dev/null
expect "IB2 Changed Auth user contents (metadata) detected" "auth users"
restore_auth; expect "IB3 Restored: every check OK again" NONE
$P -c "update auth.users set encrypted_password = 'changed-hash' where id = (select user_id from public.core_owner)" >/dev/null
expect "IB4 Owner password change detected in the baseline comparison" "auth users"
expect "IB5 Owner password change detected by the Owner row" "Owner login, password"
restore_auth; expect "IB6 Restored: every check OK again" NONE
$P -c "update auth.identities set provider = provider || '-x' where id = (select id from auth.identities order by id limit 1)" >/dev/null
expect "IB7 Changed Auth identity contents detected" "auth identities"
restore_auth
$P -c "alter table public.core_audit_log disable trigger core_audit_no_update; update public.core_audit_log set reason = coalesce(reason, '') || ' (edited)' where id = (select min(id) from public.core_audit_log); alter table public.core_audit_log enable trigger core_audit_no_update;" >/dev/null
expect "IB8 Edited historical audit entry detected" "audit history"
$P -c "alter table public.core_audit_log disable trigger core_audit_no_update; delete from public.core_audit_log where id = (select min(id) from public.core_audit_log); alter table public.core_audit_log enable trigger core_audit_no_update;" >/dev/null
expect "IB9 Deleted historical audit entry detected" "audit history"
$P -c "update public.transfer_applications set ingame_name = ingame_name where false; alter table public.svs_bags disable trigger user; update public.svs_bags set submitted = submitted || '{\"x\":1}' where submitted is not null and user_id = (select user_id from public.svs_bags limit 1); alter table public.svs_bags enable trigger user;" >/dev/null
expect "IB10 Changed SVS bag detected" "table svs_bags"
$P -c "drop schema zz cascade" >/dev/null
echo "INSTALL BASELINE: $pass passed, $fail failed"
