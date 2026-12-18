// State 3915 — administrator Gamer ID correction (keeps the login in step).
// The service-role key exists only as a Supabase Edge Function secret
// (SUPABASE_SERVICE_ROLE_KEY, provided by the platform). Never in GitHub or the browser.
//
// 1. Verify the caller's session; read the target's Gamer ID and login.
// 2. Refuse if the login and Gamer ID are already out of step.
// 3. core_svc_correct_gamer_id (compare-and-swap on the old Gamer ID; checks
//    permission, reason, uniqueness, and that the login still matches) updates
//    the profile and records the audit entry.
// 4. Change the login. If that fails, roll the profile back with the same
//    compare-and-swap call and CONFIRM the rollback by re-reading both sides.
// 5. Confirm the final state (profile Gamer ID and login agree).
// Concurrent corrections of the same account: only one compare-and-swap can
// succeed; any other attempt gets a conflict and changes nothing.
import { createClient } from "jsr:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": Deno.env.get("SITE_ORIGIN") ?? "",
  "Access-Control-Allow-Headers": "authorization, content-type, apikey, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json(405, { error: "Method not allowed" });

  const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
    { auth: { persistSession: false, autoRefreshToken: false } });

  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const { data: caller, error: authError } = await admin.auth.getUser(token);
  if (authError || !caller?.user) return json(401, { error: "Not signed in" });

  let targetUserId: string, newGamerId: string, reason: string;
  try {
    ({ targetUserId, newGamerId, reason } = await req.json());
  } catch {
    return json(400, { error: "Invalid request" });
  }
  if (!/^[0-9a-f-]{36}$/i.test(targetUserId ?? "")) return json(400, { error: "Invalid account" });
  if (!/^[0-9]{1,20}$/.test(newGamerId ?? "")) return json(400, { error: "Gamer ID must be digits only." });

  // Current state of both sides.
  const snapshot = async () => {
    const [{ data: p }, { data: u }, { data: s }] = await Promise.all([
      admin.from("core_profiles").select("gamer_id").eq("user_id", targetUserId).maybeSingle(),
      admin.auth.admin.getUserById(targetUserId),
      admin.from("core_site_settings").select("login_domain").maybeSingle(),
    ]);
    const gamerId = p?.gamer_id as string | undefined;
    const login = u?.user?.email?.toLowerCase();
    const domain = s?.login_domain as string | undefined;
    return { gamerId, login, domain, consistent: !!gamerId && !!domain && login === `${gamerId}@${domain}` };
  };

  const before = await snapshot();
  if (!before.gamerId || !before.login) return json(404, { error: "Account not found" });
  if (!before.consistent) {
    return json(409, { error: "This account's login and Gamer ID do not match. The Owner must review it before any correction." });
  }

  const { data: newEmail, error: casError } = await admin.rpc("core_svc_correct_gamer_id", {
    p_actor: caller.user.id, p_target: targetUserId, p_expected_gamer_id: before.gamerId,
    p_new_gamer_id: newGamerId, p_reason: reason ?? "",
  });
  if (casError) return json(casError.code === "PT409" ? 409 : 403, { error: casError.message });

  const { error: updateError } = await admin.auth.admin.updateUserById(targetUserId, { email: newEmail as string, email_confirm: true });
  if (updateError) {
    const { error: rbError } = await admin.rpc("core_svc_correct_gamer_id", {
      p_actor: caller.user.id, p_target: targetUserId, p_expected_gamer_id: newGamerId,
      p_new_gamer_id: before.gamerId, p_reason: "Automatic rollback: the login could not be updated",
    });
    const after = await snapshot();
    if (!rbError && after.consistent && after.gamerId === before.gamerId) {
      return json(500, { error: "The login could not be updated. The Gamer ID was restored and nothing changed." });
    }
    console.error("gamer-id-correction: rollback not confirmed", { targetUserId, rbError: rbError?.message, after });
    return json(500, { error: "ATTENTION: the login could not be updated and the automatic rollback could not be confirmed. "
      + "The Gamer ID and login of this account may not match. Do not retry; the Owner must review this account." });
  }

  const after = await snapshot();
  if (!after.consistent || after.gamerId !== newGamerId) {
    console.error("gamer-id-correction: final state inconsistent", { targetUserId, after });
    return json(500, { error: "ATTENTION: the correction finished but the login and Gamer ID do not match. The Owner must review this account." });
  }
  return json(200, { gamerId: newGamerId });
});
