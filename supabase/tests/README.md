# State 3915 — local test harness (never run against Supabase)

These files rebuild a throwaway local Postgres that imitates Supabase, apply the
three migrations, and run the security and concurrency tests.

1. Create an empty local database.
2. psql -f supabase/tests/local_supabase_stub.sql   (stand-ins for auth, realtime, default privileges)
3. psql -f each file in supabase/migrations, in order (5 files)
4. psql -f supabase/tests/security_tests.sql
5. bash supabase/tests/concurrency_tests.sh   (expects socket /tmp, port 54329)
6. select * from test.results where not passed;   -- expect zero rows

Result on 2026-12-11 (SVS Phase 1): 233 passed, 0 failed (security + concurrency + svs_phase1_tests.sql).
7. psql -f supabase/tests/svs_phase1_tests.sql after step 5.
8. bash svs_concurrency_tests.sh (after step 7 and svs_phase2_tests.sql).
9. bash install_verification_tests.sh — production install rehearsal (own database): preflight/baseline fingerprints, atomic failure, gates, rollback, backup + recovery.
