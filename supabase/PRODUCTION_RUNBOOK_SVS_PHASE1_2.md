# SVS Phase 1 + 2 — production runbook (NOT YET APPROVED — do not run)

Everything here was tested only on an isolated local database. Nothing has been
applied to the live State 3915 database, pushed to GitHub or deployed.

## What changes
| Migration | Adds | Changes existing |
|---|---|---|
| `20261211000100_svs_phase1.sql` | `core_state_settings`, `svs_bags`, `svs_battle_signups`, validation/guard functions, `svs_admin_save_bag` | one new empty, nullable column `svs_events.battle_alliance_id` |
| `20261211000200_svs_appointments.sql` | `svs_schedule_days`, `svs_appointments`, schedule functions | nothing |

No existing rows are modified or deleted. The Owner, logins, permissions, the
Transfer module and the earlier SVS tables are untouched. The earlier
`svs_bag_items` / `svs_bag_item_types` / `svs_scoring_rules` tables stay in
place (unused by the new screens). Actual scores (`svs_scores`) stay separate
from estimated bag points.

## Risks considered
- Every new table has RLS on; visitors have no access; members see only their
  own bag/signup; the schedule is written only through admin functions.
- The new `svs_events` column is nullable with no default, so existing rows are
  not rewritten and existing pages keep working.
- A failure part-way through a migration rolls that migration back (Supabase SQL
  editor runs each script as one transaction).

## Steps (after approval)
1. Export a copy of current data (Table editor → each table → Export CSV), at minimum
   `core_profiles`, `core_admins`, `core_owner`, `core_alliances`, `svs_events`,
   `svs_scores`, and all `transfer_*` tables.
2. SQL editor: run `verify/20261211000100_svs_phase1_verify.sql` part 1–2. Save the output.
3. SQL editor: run `migrations/20261211000100_svs_phase1.sql`.
4. SQL editor: run `migrations/20261211000200_svs_appointments.sql`.
5. Run both verify files in full. Compare part 1–2 with step 2 (counts and Owner
   must be identical) and check the expected values noted in each query.
6. Dashboard → Advisors → Security: no new errors.
7. Tell Claude the results; Claude then merges branch `svs-phase1` into `main`
   (Vercel deploys the website).

## Recovery
- **Website problem only:** Vercel → project 3915 → Deployments → previous
  deployment → Promote to Production. Database stays as is (the old site ignores
  the new tables).
- **Database problem:** export the new tables (queries at the top of each
  rollback file), then run `rollback/20261211000200_svs_appointments_rollback.sql`
  and then `rollback/20261211000100_svs_phase1_rollback.sql`, then promote the
  previous website deployment. Both rollbacks were tested locally: existing data
  (Owner, Transfer applications, events, scores) was unchanged afterwards and the
  migrations re-applied cleanly.
