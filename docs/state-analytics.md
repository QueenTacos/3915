# State Analytics (admin-only)

State 3915 dashboard under Admin > State Analytics. Owner and active global website admins only. Alliance roles alone do not grant access. The Edge Function checks the authenticated caller against the current owner/admin/profile records before retrieving any provider data.

## Activation
1. Confirm Whiteout Stats covers 3915 and permits this restricted integration and export. Create a key at https://api.whiteoutstats.com/ using Discord login. Do not paste keys into source or chat.
2. In the State 3915 Supabase dashboard > Edge Functions > Secrets, add WHITEOUT_STATS_API_KEY. Set SITE_ORIGIN to the website origin (https://state3915.online unless different).
3. Deploy supabase/functions/state-analytics. It verifies each caller with Supabase Auth and checks their current database role. Never publish the service-role or provider secret in the frontend.
4. Verify logged-out and ordinary member requests are denied (401/403); active admin and Owner requests return a valid leaderboard; confirm a suspended admin is denied. Verify provider response structure and coverage with an actual key. Check the preview on mobile before merging.
5. Merge the feature into main for the existing Vercel deployment.

No DB migration is required. No private bag data is queried. The page retrieves the provider's top 100 on demand and exports only the selected filtered view. The combined ranking is limited to players identified on both power and kills lists; it is not a complete state-wide score. Website SvS points are reported scores. No scheduled refresh or persistent historical snapshots in this initial version.
