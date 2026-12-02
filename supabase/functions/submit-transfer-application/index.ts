// State 3915 — public transfer application endpoint (DRAFT FOR APPROVAL; not deployed).
// No account, password or email is involved. This function is the ONLY way to
// submit: visitors cannot call the database submission function directly.
//
// Layers: request size + shape checks -> honeypot -> Cloudflare Turnstile CAPTCHA
// -> salted hash of the client address -> database function, which validates
// every field again and enforces per-address and overall rate limits.
//
// Secrets (Supabase Edge Function secrets, never in GitHub or the browser):
//   SUPABASE_SERVICE_ROLE_KEY (provided by the platform), TURNSTILE_SECRET_KEY,
//   SUBMISSION_IP_SALT (random string), SITE_ORIGIN (the website's address).
import { createClient } from "jsr:@supabase/supabase-js@2";

const ALLOWED_FIELDS = [
  "ingame_name", "player_id", "origin_state", "furnace_level", "power_millions",
  "passes_owned", "passes_required", "applied_alliance_id", "contact_person",
];

const cors = {
  "Access-Control-Allow-Origin": Deno.env.get("SITE_ORIGIN") ?? "",
  "Access-Control-Allow-Headers": "content-type, apikey, x-client-info, authorization",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

async function sha256Hex(text: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, "0")).join("");
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json(405, { error: "Method not allowed" });

  const raw = await req.text();
  if (raw.length > 8_000) return json(413, { error: "Request too large" });

  let body: { fields?: Record<string, unknown>; groupToken?: string | null; turnstileToken?: string; website?: string };
  try { body = JSON.parse(raw); } catch { return json(400, { error: "Invalid request" }); }

  // Honeypot: a hidden "website" field that people never fill in.
  if (body.website) return json(400, { error: "Invalid request" });

  const fields = body.fields ?? {};
  if (typeof fields !== "object" || Array.isArray(fields) ||
      Object.keys(fields).some((k) => !ALLOWED_FIELDS.includes(k))) {
    return json(400, { error: "Unexpected fields in the application" });
  }
  const groupToken = body.groupToken ?? null;
  if (groupToken !== null && !/^[0-9a-f]{64}$/.test(groupToken)) return json(400, { error: "Invalid group link" });

  const ip = req.headers.get("cf-connecting-ip") ??
    ((req.headers.get("x-forwarded-for") ?? "").split(",")[0].trim() || "unknown");

  // CAPTCHA (Cloudflare Turnstile, free)
  const form = new FormData();
  form.append("secret", Deno.env.get("TURNSTILE_SECRET_KEY")!);
  form.append("response", body.turnstileToken ?? "");
  form.append("remoteip", ip);
  const captcha = await fetch("https://challenges.cloudflare.com/turnstile/v0/siteverify", { method: "POST", body: form })
    .then((r) => r.json()).catch(() => ({ success: false }));
  if (!captcha.success) return json(400, { error: "Please complete the verification and try again" });

  // Only a salted hash of the address is ever stored.
  const ipHash = await sha256Hex(`${Deno.env.get("SUBMISSION_IP_SALT")}:${ip}`);

  const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data, error } = await admin.rpc("transfer_svc_submit_application", {
    p_fields: fields, p_group_token: groupToken, p_ip_hash: ipHash,
  });
  if (error) {
    const status = error.code === "PT429" ? 429 : 400;
    return json(status, { error: error.message });
  }
  // { reference, application_number, submitted_at_utc, group, status }
  return json(200, data);
});
