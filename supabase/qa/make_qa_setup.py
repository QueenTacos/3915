#!/usr/bin/env python3
"""Generates qa_setup.sql and qa_accounts.json (random passwords) for the
State 3915 runtime tests. Outputs go to the folder given (never to GitHub)."""
import json, secrets, string, sys, os
out = sys.argv[1]
A = [  # gamer id, name, kind, rank, farm, alliance, final state
 ("99159101", "QA-SiteAdmin",     "member", "R1", False, "QA2", "admin"),
 ("99159102", "QA-R5-Verified",   "member", "R5", False, "QA1", "leader"),
 ("99159103", "QA-R4-Authorized", "member", "R4", False, "QA1", "officer"),
 ("99159104", "QA-R4-Unauth",     "member", "R4", False, "QA1", "active"),
 ("99159105", "QA-R3",            "member", "R3", True,  "QA1", "active"),
 ("99159106", "QA-R2",            "member", "R2", False, "QA1", "active"),
 ("99159107", "QA-R1",            "member", "R1", False, "QA1", "active"),
 ("99159108", "QA-Pending",       "member", "R1", False, "QA1", "pending"),
 ("99159109", "QA-Suspended",     "member", "R1", False, "QA1", "suspended"),
 ("99159110", "QA-TransferLead",  "leader", None, False, None,  "leader_acct"),
 ("99159111", "QA-OtherAlliance", "member", "R3", False, "QA2", "active"),
 ("99159112", "QA-ToApprove",     "member", "R2", False, "QA1", "pending"),
 ("99159113", "QA-ToReject",      "member", "R1", False, "QA1", "pending"),
 ("99159114", "QA-GidFix",        "member", "R1", False, "QA1", "active"),
 ("99159115", "QA-GidInterrupt",  "member", "R1", False, "QA1", "active"),
]
alpha = string.ascii_letters + string.digits
pw = {g: "Qa!" + "".join(secrets.choice(alpha) for _ in range(22)) for g, *_ in A}
L = []
L.append("""-- State 3915 RUNTIME TEST SETUP — disposable QA accounts. Run once in the
-- Supabase SQL Editor AFTER the migration is installed and verified.
-- Everything happens in ONE transaction: registration is opened only inside it
-- (never visible to anyone else) and is closed again before it commits.
-- Contains test passwords: do not commit or share. Remove with qa_cleanup.sql.
begin;
set local lock_timeout = '10s';
do $g$ begin
  if exists (select 1 from public.core_profiles where gamer_id ~ '^991591[0-9]{2}$')
     or exists (select 1 from auth.users where email ~ '^991591[0-9]{2}@')
     or exists (select 1 from public.core_alliances where tag in ('QA1', 'QA2')) then
    raise exception 'QA accounts already exist. Run qa_cleanup.sql first.';
  end if;
  if (select registration_open from public.core_site_settings) then raise exception 'Registration is open; expected closed.'; end if;
end $g$;
select private.set_context('QA runtime test setup (disposable accounts)');
insert into public.core_alliances (tag, name, active) values ('QA1', 'QA Test One', true), ('QA2', 'QA Test Two', true);
update public.core_site_settings set registration_open = true;   -- inside this transaction only
""")
for g, name, kind, rank, farm, al, st in A:
    meta = {"gamer_id": g, "signup_kind": kind, "ingame_name": name, "current_state": 3915}
    if kind == "member":
        meta.update({"game_rank": rank, "farm_account": "true" if farm else "false"})
    mj = json.dumps(meta).replace("'", "''")
    altxt = f" || jsonb_build_object('alliance_id', (select id from public.core_alliances where tag = '{al}'))" if al else ""
    L.append(f"""with u as (
  insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data,
    raw_user_meta_data, created_at, updated_at, confirmation_token, recovery_token, email_change_token_new, email_change)
  select '00000000-0000-0000-0000-000000000000', gen_random_uuid(), 'authenticated', 'authenticated',
    '{g}@' || s.login_domain, extensions.crypt('{pw[g]}', extensions.gen_salt('bf')), now(),
    '{{"provider":"email","providers":["email"]}}', '{mj}'::jsonb{altxt}, now(), now(), '', '', '', ''
  from public.core_site_settings s returning id, email)
insert into auth.identities (provider_id, user_id, identity_data, provider, created_at, updated_at)
select u.id::text, u.id, jsonb_build_object('sub', u.id::text, 'email', u.email, 'email_verified', true, 'phone_verified', false), 'email', now(), now() from u;""")
L.append("""update public.core_site_settings set registration_open = false;   -- closed again before commit

-- Approvals, statuses, privileges (as the Owner would set them)
update public.core_profiles p set account_status = 'active', alliance_id = p.requested_alliance_id, approved_at = now(),
  approved_by = (select user_id from public.core_owner), version = p.version
 where p.gamer_id in ('99159101','99159102','99159103','99159104','99159105','99159106','99159107','99159109','99159111','99159114','99159115');
update public.core_profiles set account_status = 'suspended', status_reason = 'QA suspended account', version = version where gamer_id = '99159109';
insert into public.core_admins (user_id, appointed_by)
  select user_id, (select user_id from public.core_owner) from public.core_profiles where gamer_id = '99159101';
insert into public.core_alliance_roles (user_id, alliance_id, role, granted_by)
  select user_id, alliance_id, case gamer_id when '99159102' then 'leader' else 'officer' end, (select user_id from public.core_owner)
    from public.core_profiles where gamer_id in ('99159102', '99159103');
insert into public.svs_events (title, opponent_state, prep_starts_at, battle_starts_at, ends_at, status)
  values ('QA TEST EVENT (temporary, removed after testing)', 9999, now() + interval '30 days', now() + interval '35 days', now() + interval '36 days', 'scheduled');

-- Verify before committing
do $v$ begin
  if (select registration_open from public.core_site_settings) then raise exception 'Registration not closed.'; end if;
  if (select count(*) from public.core_profiles where gamer_id ~ '^991591[0-9]{2}$') <> 15 then raise exception 'Expected 15 QA profiles.'; end if;
  if (select count(*) from auth.identities i join auth.users u on u.id = i.user_id where u.email ~ '^991591') <> 15 then raise exception 'Expected 15 QA identities.'; end if;
end $v$;
commit;

select gamer_id, ingame_name, account_class, account_status, game_rank, (select tag from public.core_alliances a where a.id = coalesce(p.alliance_id, p.requested_alliance_id)) alliance,
       (select role from public.core_alliance_roles r where r.user_id = p.user_id) privilege,
       exists (select 1 from public.core_admins a where a.user_id = p.user_id) site_admin
  from public.core_profiles p where gamer_id ~ '^991591' order by gamer_id;
""")
open(os.path.join(out, "qa_setup.sql"), "w").write("\n".join(L))
json.dump({"accounts": {g: {"name": n, "password": pw[g]} for g, n, *_ in A}}, open(os.path.join(out, "qa_accounts.json"), "w"), indent=1)
print("written to", out)
