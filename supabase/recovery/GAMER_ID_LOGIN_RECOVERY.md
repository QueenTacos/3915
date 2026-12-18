# Gamer ID / login mismatch — Owner recovery

A Gamer ID correction changes two things: the profile's Gamer ID and the login
(`<gamer id>@<login domain>`). If the correction is interrupted (timeout, crash,
Auth outage) the two can disagree. The Edge Function says
"ATTENTION … the Owner must review this account" when it cannot confirm the result.

While they disagree, the account cannot be corrected again (every further
correction is refused). The player signs in with the **login**.

## 1. Find affected accounts (Supabase SQL Editor)

```sql
select * from private.login_mismatch_report();
```

No rows = nothing to fix.

Each row shows `issue` and `correction_started_at` (UTC).

## 2. Wait out possible delayed login changes

Auth can apply a login change late, after the website reported a failure or a
time-out. Do not resolve an account until **10 minutes after
`correction_started_at`**; the recovery step refuses earlier and says until
when to wait.

## 3. Resolve one account

Aligns the profile's Gamer ID to the login the player actually signs in with
(or, if they already agree because a delayed change completed, just closes the
open correction). Auth is not changed. Audited with your reason.

```sql
select private.owner_resolve_login_mismatch('<user_id from step 1>', 'Recovery after interrupted Gamer ID correction');
```

## 4. Confirm

Run step 1 again — the account must no longer be listed. Run it once more about
10 minutes later: if a very late login change arrived after all, the account is
listed again; simply repeat step 3 (it then aligns to the final login).
If the intended new Gamer ID is still wanted, run the correction again from the
website (Admin → Members → Edit → Gamer ID correction).

Only the Owner has access to the Supabase dashboard, so these functions are
Owner-only; they cannot be called from the website or the API.
