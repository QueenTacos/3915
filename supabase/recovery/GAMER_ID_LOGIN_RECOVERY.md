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

## 2. Resolve one account

Aligns the profile's Gamer ID to the login the player actually signs in with.
Auth is not changed. Audited with your reason.

```sql
select private.owner_resolve_login_mismatch('<user_id from step 1>', 'Recovery after interrupted Gamer ID correction');
```

## 3. Confirm

Run step 1 again — the account must no longer be listed.
If the intended new Gamer ID is still wanted, run the correction again from the
website (Admin → Members → Edit → Gamer ID correction).

Only the Owner has access to the Supabase dashboard, so these functions are
Owner-only; they cannot be called from the website or the API.
