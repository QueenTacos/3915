# SVS Phase 1 + 2 — production runbook

Status: **awaiting approval — do not run yet.** Everything below has been
rehearsed only on an isolated local copy (`tests/install_verification_tests.sh`,
28/28 passed). Nothing has been applied to the live database, pushed or deployed.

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
| 1 | Ask everyone (admins included) not to use the website until step 9. | — |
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
| Snapshot shows EXISTING data changed (last resort) | After both rollbacks: `pg_restore --data-only -n public -f restore_data.sql s3915_app_BEFORE.dump`, then `psql "<connection string>" -f recovery/restore_public_data.sql` (one transaction: all tables reloaded exactly, or nothing changes). Re-run the snapshot: FINGERPRINT must equal BEFORE. |

A full `pg_restore --clean` of the schemas is deliberately **not** used: the
rehearsal showed it fails on the auth trigger that depends on
`private.handle_new_auth_user()`. Schema is restored by the rollback scripts
(proven identical by the fingerprint) and data by the one-transaction reload.
Auth accounts are never touched by these migrations; the auth backup is kept
only as an extra safeguard.
