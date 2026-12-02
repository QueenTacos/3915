// State 3915 — admin-assisted password reset (DRAFT FOR APPROVAL; not deployed).
// The service-role key exists only as a Supabase Edge Function secret
// (SUPABASE_SERVICE_ROLE_KEY is provided by the platform). Never in GitHub or the browser.
//
// Flow: verify the caller's session -> database decides whether this caller may
// reset this target (core_svc_authorize_password_reset: permission, Owner and
// admin protection, audit entry) -> set a one-time temporary password.
import { createClient } from "jsr:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": Deno.env.get("SITE_ORIGIN") ?? "",
  "Access-Control-Allow-Headers": "authorization, content-type, apikey, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function json(status: number, body: unknown) {
  return new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });
}

function tempPassword(): string {
  // 16 characters from an unambiguous alphabet, from a cryptographic source.
  const alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789";
  const bytes = crypto.getRandomValues(new Uint8Array(16));
  return Array.from(bytes, (b) => alphabet[b % alphabet.length]).join("");
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json(405, { error: "Method not allowed" });

  const url = Deno.env.get("SUPABASE_URL")!;
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const admin = createClient(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });

  // 1. Who is calling? (verified by Supabase Auth, not trusted from the body)
  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const { data: caller, error: authError } = await admin.auth.getUser(token);
  if (authError || !caller?.user) return json(401, { error: "Not signed in" });

  let targetUserId: string;
  try {
    ({ targetUserId } = await req.json());
  } catch {
    return json(400, { error: "Invalid request" });
  }
  if (!/^[0-9a-f-]{36}$/i.test(targetUserId ?? "")) return json(400, { error: "Invalid account" });

  // 2. May this caller reset this account? The database decides and audits.
  const { error: authzError } = await admin.rpc("core_svc_authorize_password_reset", {
    p_actor: caller.user.id,
    p_target: targetUserId,
  });
  if (authzError) return json(403, { error: authzError.message });

  // 3. Set the temporary password. must_change_password was set in step 2.
  const password = tempPassword();
  const { error: updateError } = await admin.auth.admin.updateUserById(targetUserId, { password });
  if (updateError) return json(500, { error: "Password could not be updated" });

  // Shown once to the admin, who passes it to the player privately.
  return json(200, { temporaryPassword: password });
});
