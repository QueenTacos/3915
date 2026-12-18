# Production runbook — Alliance accounts (migration 20261218000100)

Registration and Transfer submissions stay **closed** for the whole procedure.
Stop at any step whose result differs from what is written here.

| Item | Value before install |
|---|---|
| Frontend in production (rollback target) | `dpl_GTcUY9mM49jrusu3vBZKxVp9Xfyo` — commit `134dfe1` |
| Edge Functions | `admin-reset-password`, `submit-transfer-application` (unchanged) |
| Database | 1 profile (Owner 672856265), 1 login, 1 identity, 8 alliances, 0 SVS events, 0 bags, 17 audit entries, registration closed, no Transfer cycle open |

## 1. Backup (your Windows laptop, same tools as the Dec 16 backup)

Use the same connection string as on Dec 16 (session pooler, port 5432).

```
pg_dump --dbname="<connection string>" --schema=public --schema=private --format=custom --file=state3915_pre_accounts_20261218.dump
pg_dump --dbname="<connection string>" --schema=auth --data-only --format=custom --file=state3915_auth_pre_accounts_20261218.dump
pg_restore --list state3915_pre_accounts_20261218.dump | find /c /v ""
pg_restore --list state3915_auth_pre_accounts_20261218.dump | find /c /v ""
```

Both list commands must print a number above 0. Then prove each file can be
fully read back (this decodes the whole backup without touching any database):

```
pg_restore --file=restore_check_app.sql state3915_pre_accounts_20261218.dump
pg_restore --file=restore_check_auth.sql state3915_auth_pre_accounts_20261218.dump
findstr /C:"COPY public.core_profiles" /C:"COPY public.core_alliances" /C:"COPY public.core_audit_log" restore_check_app.sql
findstr /C:"COPY auth.users" /C:"COPY auth.identities" restore_check_auth.sql
```

Expected: no errors, 3 lines from the first findstr and 2 from the second.
Keep both .dump files; the restore_check files can be deleted afterwards.

## 2. Install the database migration (SQL Editor)

1. Paste and run `migrations/20261218000100_alliance_accounts.sql` → **Success**.
2. **Immediately** paste and run `verify/20261218000100_alliance_accounts_check.sql` → **26 rows, all OK**.
   Row 16 compares all data with the baseline taken inside the migration; any
   activity on the site in between would show up as a difference.

If any row shows FAIL: stop, do not continue, send the result.

## 3. Deploy the Edge Function

Dashboard → Edge Functions → Deploy new function → name `admin-correct-gamer-id`,
paste `functions/admin-correct-gamer-id/index.ts`, keep **Verify JWT on**.
No new secrets (uses the platform-provided URL and service-role key).
Then Edge Functions → Secrets: confirm `SITE_ORIGIN` = `https://state3915.online`
(exactly, no trailing slash). The existing password-reset function uses it too.

## 4. Frontend

Claude pushes the four local commits to `main`; Vercel deploys automatically.
Claude verifies the deployment is READY and the site loads.

## 5. Runtime tests with disposable accounts

1. SQL Editor: run `qa_setup.sql` (sent separately; contains test passwords —
   never commit it). Creates 15 QA accounts (Gamer IDs 991591xx), alliances
   QA1/QA2 and a temporary SVS event, in one transaction. Registration is
   opened and closed again inside that transaction only.
2. `node qa_runner.mjs phase1 qa_accounts.json` → all passed.
   (Optional Owner read-only checks: set `OWNER_GAMER_ID` and `OWNER_PASSWORD`
   first. The runner never changes the Owner's credentials.)
3. SQL Editor: run `qa/qa_interrupt.sql` → 6 rows, all OK.
4. `node qa_runner.mjs phase2 qa_accounts.json` → all passed.
5. Browser spot check (Owner): Admin → Members, Alliance Dashboard on phone and desktop.
6. SQL Editor: run `qa/qa_cleanup.sql` → profiles 1, logins 1, alliances 8, svs_events 0, registration_open false.
7. SQL Editor: run the install check again → **26 rows, all OK** (proves the
   database is back to the verified state; audit history keeps the test record).

## 6. Open registration

Only after steps 1–5 pass and you approve.

---

## Coordinated rollback (reverse order: frontend → Edge Function → database)

Use if a check fails after step 2, or the release must be undone.

1. **Remove QA accounts first** if `qa_setup.sql` was run: run `qa/qa_cleanup.sql`.
2. **Frontend:** Vercel → Project 3915 → Deployments → `dpl_GTcUY9mM49jrusu3vBZKxVp9Xfyo`
   → *Instant Rollback* (or ask Claude to roll back). The old frontend does not
   use any new database function.
3. **Edge Function:** Dashboard → Edge Functions → `admin-correct-gamer-id` → Delete.
   (The previous frontend never calls it.)
4. **Database:** SQL Editor → run `recovery/rollback_20261218000100_alliance_accounts.sql`.
   Restores every replaced function and policy exactly as before (verified
   against production) and removes the new table, columns, functions and the
   install baseline. Rank, farm status and alliance privileges are lost.
5. **Verify:** run `verify/00_baseline_snapshot.sql` from the Dec 16 kit; the
   counts must match the table above.
6. **Only if data was damaged:** restore from the step 1 backup with
   `recovery/restore_public_data.sql` (the owner-rights procedure from Dec 16).

## Gamer ID / login mismatch

See `recovery/GAMER_ID_LOGIN_RECOVERY.md` (SQL Editor, Owner only).
