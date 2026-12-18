// State 3915 — administrator Gamer ID correction (keeps the login in step).
// The service-role key exists only as a Supabase Edge Function secret
// (SUPABASE_SERVICE_ROLE_KEY, provided by the platform). Never in GitHub or the browser.
//
// Flow: verify the caller's session -> read the current Gamer ID -> the database
// decides whether this caller may correct this account and records the change
// with the reason (core_svc_authorize_gamer_id_correction) -> change the login
// to <new id>@<login domain>. If the login change fails, the profile change is
// reversed so the Gamer ID and the login never disagree.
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

  const { data: before, error: readError } = await admin.from("core_profiles").select("gamer_id").eq("user_id", targetUserId).maybeSingle();
  if (readError || !before) return json(404, { error: "Account not found" });

  // The database checks permission (admins only; Owner and other admins protected),
  // the reason, uniqueness, updates the profile and records the audit entry.
  const { data: newEmail, error: authzError } = await admin.rpc("core_svc_authorize_gamer_id_correction", {
    p_actor: caller.user.id, p_target: targetUserId, p_new_gamer_id: newGamerId, p_reason: reason ?? "",
  });
  if (authzError) return json(403, { error: authzError.message });

  const { error: updateError } = await admin.auth.admin.updateUserById(targetUserId, { email: newEmail as string, email_confirm: true });
  if (updateError) {
    await admin.rpc("core_svc_authorize_gamer_id_correction", {
      p_actor: caller.user.id, p_target: targetUserId, p_new_gamer_id: before.gamer_id,
      p_reason: "Automatic rollback: the login could not be updated",
    });
    return json(500, { error: "The login could not be updated; the Gamer ID was left unchanged." });
  }
  return json(200, { gamerId: newGamerId });
});
