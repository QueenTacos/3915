// State 3915 — administrator Gamer ID correction (keeps the login in step).
// The service-role key exists only as a Supabase Edge Function secret
// (SUPABASE_SERVICE_ROLE_KEY, provided by the platform). Never in GitHub or the browser.
// CORS: SITE_ORIGIN must be https://state3915.online (Edge Function secret).
//
// Every read and write goes through database functions that check the caller's
// authorization FIRST; any refusal returns the same "Not allowed".
//
//  1. Authorized read of the account; refuse if login and Gamer ID already differ.
//  2. core_svc_correct_gamer_id: compare-and-swap on the old Gamer ID, records an
//     open correction (one per account; concurrent requests get a conflict).
//  3. Authorization is checked AGAIN immediately before the login change and
//     FAILS CLOSED: unless the database positively confirms it, the login is
//     never changed; the profile change is rolled back (or, if that fails, the
//     correction is flagged for Owner review).
//  4. Login change, with a time limit.
//     * Success response         -> confirmed by re-reading -> completed.
//     * Definite refusal (4xx)   -> login confirmed unchanged -> rolled back.
//     * Timeout / network / 5xx  -> outcome unknown (a delayed change may still
//       apply). The login is re-read a few times; if it changed -> completed.
//       Otherwise NOTHING is rolled back (that could race a delayed change):
//       the correction is marked for Owner review, the account is blocked from
//       further corrections and appears in the Owner's mismatch report
//       (recovery/GAMER_ID_LOGIN_RECOVERY.md).
import { createClient } from "jsr:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": Deno.env.get("SITE_ORIGIN") ?? "",
  "Access-Control-Allow-Headers": "authorization, content-type, apikey, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });
const NOT_ALLOWED = () => json(403, { error: "Not allowed." });
const OWNER_REVIEW = "ATTENTION: the login change could not be confirmed. This account is blocked from further corrections until the Owner reviews it. Do not retry.";
const AUTH_TIME_LIMIT_MS = 10_000;
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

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

  type State = { gamer_id: string; login: string | null; consistent: boolean };
  const state = async (): Promise<State | "denied" | "unknown"> => {
    try {
      const { data, error } = await admin.rpc("core_svc_gamer_id_state", { p_actor: actor, p_target: targetUserId });
      if (error) return error.code === "42501" ? "denied" : "unknown";
      return (data as State[])?.[0] ?? "unknown";
    } catch {
      return "unknown";
    }
  };
  const finish = async (id: number, outcome: "completed" | "rollback" | "needs_review") => {
    try { return !(await admin.rpc("core_svc_finish_gamer_id", { p_correction: id, p_outcome: outcome })).error; }
    catch { return false; }
  };
  // Undo the pending profile change; if that cannot be done, flag it for the Owner.
  // (If even the flag cannot be written, the open correction appears in the
  // Owner's report automatically after two minutes.)
  const rollbackOrFlag = async (id: number) => {
    if (await finish(id, "rollback")) return true;
    await finish(id, "needs_review");
    return false;
  };

  // 1. Authorized read.
  const before = await state();
  if (before === "denied") return NOT_ALLOWED();
  if (before === "unknown") return json(503, { error: "Please try again." });
  if (!before.consistent) return json(409, { error: "This account's login and Gamer ID do not match. The Owner must review it first." });

  // 2. Profile change + open correction record.
  const { data: rows, error: casError } = await admin.rpc("core_svc_correct_gamer_id", {
    p_actor: actor, p_target: targetUserId, p_expected_gamer_id: before.gamer_id, p_new_gamer_id: newGamerId, p_reason: reason,
  });
  if (casError) {
    if (casError.code === "42501") return NOT_ALLOWED();
    return json(casError.code === "PT409" ? 409 : 400, { error: casError.message });
  }
  const { correction_id: correction, new_login: newLogin } = (rows as { correction_id: number; new_login: string }[])[0];

  // 3. Re-check authorization right before the login change. Fail closed:
  //    only a positive answer from the database lets the login change proceed.
  const recheck = await state();
  if (recheck === "denied" || recheck === "unknown") {
    const restored = await rollbackOrFlag(correction);
    if (recheck === "denied") return NOT_ALLOWED();
    return json(503, { error: restored ? "Please try again. Nothing was changed." : OWNER_REVIEW });
  }

  // 4. Login change with a time limit.
  let outcome: "ok" | "refused" | "unknown";
  try {
    const result = await Promise.race([
      admin.auth.admin.updateUserById(targetUserId, { email: newLogin, email_confirm: true }),
      sleep(AUTH_TIME_LIMIT_MS).then(() => "timeout" as const),
    ]);
    if (result === "timeout") outcome = "unknown";
    else if (!result.error) outcome = "ok";
    else {
      const status = (result.error as { status?: number }).status ?? 0;
      outcome = status >= 400 && status < 500 ? "refused" : "unknown";
    }
  } catch {
    outcome = "unknown";
  }

  // 'completed' is verified by the database itself (profile AND login carry the new ID).
  if (outcome === "ok") {
    if (await finish(correction, "completed")) return json(200, { gamerId: newGamerId });
    await finish(correction, "needs_review");
    return json(500, { error: OWNER_REVIEW });
  }

  if (outcome === "refused") {
    // The database itself only rolls back if the login is still the old one.
    if (await rollbackOrFlag(correction)) {
      return json(500, { error: "The login could not be updated. The Gamer ID was restored and nothing changed." });
    }
    return json(500, { error: OWNER_REVIEW });
  }

  // Unknown outcome: never roll back (a delayed change may still apply).
  for (let i = 0; i < 3; i++) {
    await sleep(3000);
    if (await finish(correction, "completed")) return json(200, { gamerId: newGamerId });
  }
  await finish(correction, "needs_review");
  console.error("gamer-id-correction: outcome unknown, marked for Owner review", { correction });
  return json(500, { error: OWNER_REVIEW });
});
