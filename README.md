# State 3915 website

React + Vite + TypeScript on Vercel, Supabase (project `nlbjzekqvkwoyozepalv`) for database, login and Edge Functions.

- `src/` — website (public pages, member SVS, group leader, admin, Owner)
- `supabase/migrations/` — database (apply in filename order)
- `supabase/functions/` — Edge Functions: `submit-transfer-application`, `admin-reset-password`
- `supabase/tests/` — security and concurrency tests (local throwaway database only)

Environment variables (public values only): see `.env.example`. Secrets live only in Supabase Edge Function secrets.
