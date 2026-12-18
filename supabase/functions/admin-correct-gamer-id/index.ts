// State 3915 — administrator Gamer ID correction (keeps the login in step).
// The service-role key exists only as a Supabase Edge Function secret
// (SUPABASE_SERVICE_ROLE_KEY, provided by the platform). Never in GitHub or the browser.
//
// Every read and write of the target goes through database functions that
// check the caller's authorization FIRST (core_svc_gamer_id_state,
// core_svc_correct_gamer_id). Any refusal returns the same "Not allowed"
// answer, so the endpoint reveals nothing about accounts to unauthorized callers.
//
// Failure handling:
//  * Concurrent corrections: the profile change is a compare-and-swap on the
//    old Gamer ID and requires the login to match; only one can succeed.
//  * Auth API error or timeout: the outcome is ambiguous, so the login is
//    re-read. Changed -> success. Unchanged -> the profile is rolled back and
//    the rollback is confirmed. Unknown -> nothing more is changed.
//  * Interrupted function (profile changed, login not): the account shows as a
//    mismatch, every further correction is refused, and the Owner resolves it
//    (supabase/recovery/GAMER_ID_LOGIN_RECOVERY.md).
import { createClient } from "jsr:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": Deno.env.get("SITE_ORIGIN") ?? "",
  "Access-Control-Allow-Headers": "authorization, content-type, apikey, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });
const NOT_ALLOWED = () => json(403, { error: "Not allowed." });
const OWNER_REVIEW = "ATTENTION: this account's login and Gamer ID may not match. Do not retry; the Owner must review this account.";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json(405, { error: "Method not allowed" });

  const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
    { auth: { persistSession: false, autoRefreshToken: false } });

  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const { data: caller, error: authError } = await admin.auth.getUser(token);
  if (authError || !caller?.user) return json(401, { error: "Not signed in" });
  const actor = caller.user.id;

  let targetUserId: unknown, newGamerId: unknown, reason: unknown;
  try {
    ({ targetUserId, newGamerId, reason } = await req.json());
  } catch {
    return json(400, { error: "Invalid request" });
  }
  if (typeof targetUserId !== "string" || !/^[0-9a-f-]{36}$/i.test(targetUserId)) return json(400, { error: "Invalid request" });
  if (typeof newGamerId !== "string" || !/^[0-9]{1,20}$/.test(newGamerId)) return json(400, { error: "Gamer ID must be digits only." });
  if (typeof reason !== "string") return json(400, { error: "A reason is required." });

  // Authorized read of the target's current state (refuses before reading).
  type State = { gamer_id: string; login: string | null; consistent: boolean };
  const state = async (): Promise<State | "denied" | "unknown"> => {
    const { data, error } = await admin.rpc("core_svc_gamer_id_state", { p_actor: actor, p_target: targetUserId });
    if (error) return error.code === "42501" ? "denied" : "unknown";
    return (data as State[])[0] ?? "unknown";
  };

  const before = await state();
  if (before === "denied") return NOT_ALLOWED();
  if (before === "unknown") return json(503, { error: "Please try again." });
  if (!before.consistent) return json(409, { error: "This account's login and Gamer ID do not match. The Owner must review it first." });

  const { data: newEmail, error: casError } = await admin.rpc("core_svc_correct_gamer_id", {
    p_actor: actor, p_target: targetUserId, p_expected_gamer_id: before.gamer_id, p_new_gamer_id: newGamerId, p_reason: reason,
  });
  if (casError) {
    if (casError.code === "42501") return NOT_ALLOWED();
    return json(casError.code === "PT409" ? 409 : 400, { error: casError.message });
  }

  // Change the login. A thrown error or timeout is treated like an API error: ambiguous.
  let authFailed = false;
  try {
    const { error } = await admin.auth.admin.updateUserById(targetUserId, { email: newEmail as string, email_confirm: true });
    authFailed = !!error;
  } catch {
    authFailed = true;
  }

  const after = await state();
  if (after !== "denied" && after !== "unknown" && after.consistent && after.gamer_id === newGamerId) {
    return json(200, { gamerId: newGamerId });   // includes an "error" whose change actually went through
  }
  if (!authFailed) {
    console.error("gamer-id-correction: final state not confirmed", { targetUserId });
    return json(500, { error: OWNER_REVIEW });
  }
  // The login change failed. Roll back only if the login is confirmed unchanged.
  if (after !== "denied" && after !== "unknown" && after.login === before.login) {
    const { error: rbError } = await admin.rpc("core_svc_correct_gamer_id", {
      p_actor: actor, p_target: targetUserId, p_expected_gamer_id: newGamerId,
      p_new_gamer_id: before.gamer_id, p_reason: "Automatic rollback: the login could not be updated",
    });
    const check = await state();
    if (!rbError && check !== "denied" && check !== "unknown" && check.consistent && check.gamer_id === before.gamer_id) {
      return json(500, { error: "The login could not be updated. The Gamer ID was restored and nothing changed." });
    }
  }
  console.error("gamer-id-correction: rollback not confirmed", { targetUserId });
  return json(500, { error: OWNER_REVIEW });
});
