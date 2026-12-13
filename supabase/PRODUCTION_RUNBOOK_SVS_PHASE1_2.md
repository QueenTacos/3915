# SVS Phase 1 + 2 — production runbook

Status: **in progress — step 1.** Everything below has been rehearsed on an
isolated local copy (`tests/install_verification_tests.sh`, 37/37 passed) with
every install, rollback, backup and recovery command run as a NON-superuser
role that has the same rights as Supabase's hosted `postgres` role (table
owner; cannot set `session_replication_role`). Nothing has been applied to the live database, pushed or deployed.

We go **one step at a time**: after each step you send the result, we check it
together, and only then continue. If any step does not give the expected result,
we stop there.

## What gets installed
| Migration | Adds | Changes to existing objects |
|---|---|---|
| `20261211000100_svs_phase1.sql` | `core_state_settings`, `svs_bags`, `svs_battle_signups` + their functions | one new empty, nullable column `svs_events.battle_alliance_id` (no default, no row rewrite) and its two column grants |
| `20261211000200_svs_appointments.sql` | `svs_schedule_days`, `svs_appointments` + schedule functions | none |

No existing row, policy, grant, trigger or function is changed or removed. The
installation writes no audit-log rows. Proven locally by the baseline
fingerprint (below) being identical before and after.

## Safety properties (all tested locally)
- **Atomic.** Each migration is wrapped in `begin; … commit;`. A failure at any
  point — first statement, middle, or the very last statement — leaves nothing
  from that file behind (no tables, column, functions), including when the whole
  file is sent as one string the way the SQL editor does.
- **Prerequisite gate.** Each migration first checks the schema it depends on
  and that it is not already installed; otherwise it stops and changes nothing.
  Phase 2 refuses to run before Phase 1; re-running either is refused.
- **Lock timeout.** If a table is busy for more than 10 seconds the migration
  stops cleanly instead of waiting.

## Known cosmetic difference (documented 2026-12-13)
The production functions were installed from files with Windows line endings.
`verify/00_function_diagnostic.sql` showed all 111 public/private functions are
identical to the approved migrations apart from CR characters (no code,
security, missing or extra differences). The preflight function fingerprint
now ignores CR characters only; nothing in production was changed. The
migrations' own prerequisite gates check names and signatures, not code text,
so they were unaffected. The before/after baseline snapshot compares the
database with itself, so it is also unaffected.

## Recoverable backup without paid services
The Free plan has no restorable dashboard backups; Supabase recommends Free
projects take their own `pg_dump` backups. This costs nothing:

1. Install the free PostgreSQL command-line tools, **version 17 or newer**
   (Windows: EnterpriseDB installer → select only *Command Line Tools*;
   Mac: `brew install libpq`). No database server is needed on your computer.
2. Supabase Dashboard → **Connect** → copy the **Session pooler** connection
   string. It needs the database password; if you don't have it, reset it in
   Project Settings → Database (the website and Edge Functions use API keys, not
   this password, so nothing else is affected).
3. In a terminal (replace the connection string):
   ```
   pg_dump "<connection string>" -Fc -n public -n private -f s3915_app_BEFORE.dump
   pg_dump "<connection string>" -Fc --data-only -n auth -f s3915_auth_BEFORE.dump
   pg_restore -l s3915_app_BEFORE.dump | find /c "TABLE DATA public"     (Windows)
   pg_restore -l s3915_app_BEFORE.dump | grep -c "TABLE DATA public"     (Mac)
   ```
   The last command must print **29** (one data entry per existing table).
4. Keep both files private and off GitHub: they contain every record, including
   password hashes.

## Steps
| # | Action | Expected result |
|---|---|---|
| 1 | Ask everyone (admins included) not to use the website until step 9; run `verify/01_write_pause_check.sql` (read-only). | every row **OK** |
| 2 | SQL editor: run `verify/00_preflight_schema_check.sql` (read-only). | every row **OK** |
| 3 | Take the backup (section above). | 29 table data entries |
| 4 | SQL editor: run `verify/00_baseline_snapshot.sql` (read-only). Download the result as CSV ("BEFORE"). | one row per check + a FINGERPRINT |
| 5 | SQL editor: run `migrations/20261211000100_svs_phase1.sql`. | "Success. No rows returned" |
| 6 | Run `verify/00_baseline_snapshot.sql` again. | FINGERPRINT identical to BEFORE |
| 7 | SQL editor: run `migrations/20261211000200_svs_appointments.sql`. | "Success. No rows returned" |
| 8 | Run `verify/00_baseline_snapshot.sql` again, then `verify/20261211000100_svs_phase1_verify.sql` and `verify/20261211000200_svs_appointments_verify.sql`. | FINGERPRINT identical to BEFORE; values as noted in each verify file |
| 9 | Dashboard → Advisors → Security. | no new errors |
| 10 | Claude merges branch `svs-phase1` (tag `svs-phase1-2-frozen` + these fixes) into `main`; Vercel deploys. | site loads; live testing begins |

The baseline snapshot covers: an order-independent checksum and row count of
every existing table, Owner identity and permissions, administrators, RLS
flags and policies, triggers, table and column privileges, every existing
function's definition, security mode and permissions, Transfer data, and
authentication account counts. Signing in between snapshots changes nothing it
measures, but admin page visits update `core_admins.last_active_at`, hence step 1.

## Recovery
| Situation | Action |
|---|---|
| A migration fails | Nothing to undo (atomic). Send me the error; we fix and retry from that step. |
| Website problem after step 10 | Vercel → project 3915 → Deployments → previous deployment → **Promote to Production**. |
| New features must be removed | Export the new tables if wanted (queries at the top of each rollback file), run `rollback/20261211000200_svs_appointments_rollback.sql`, then `rollback/20261211000100_svs_phase1_rollback.sql`, then run the baseline snapshot: FINGERPRINT must equal BEFORE. |
| Snapshot shows EXISTING data changed (last resort) | After both rollbacks: `pg_restore --data-only -n public -f restore_data.sql s3915_app_BEFORE.dump`, then, in the same folder, `psql "<connection string>" -f restore_public_data.sql` (copy of `recovery/restore_public_data.sql`). Re-run the snapshot: FINGERPRINT must equal BEFORE. |

How the data reload works within hosted permissions: in ONE transaction it
sets aside the public foreign keys (remembering their exact definitions),
pauses only user-defined triggers (`ALTER TABLE … DISABLE TRIGGER USER`),
empties the public tables, loads the backup, re-enables the triggers and
re-creates every foreign key with its original name and definition — which
re-checks every row. All of these are rights the table owner already has; no
superuser setting, extra grant or security change is used. If anything fails,
nothing changes (rehearsed: a deliberately broken backup file left the
database and every trigger exactly as before).

Not used, by design: `session_replication_role` (not permitted on hosted
Supabase — confirmed in step 1) and a full `pg_restore --clean` of the schemas
(fails on the auth trigger that depends on `private.handle_new_auth_user()`).
Auth accounts are never touched by these migrations; the auth backup is an
extra safeguard only.
