import { createClient } from "jsr:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": Deno.env.get("SITE_ORIGIN") ?? "https://state3915.online",
  "Access-Control-Allow-Headers": "authorization, content-type, apikey, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Cache-Control": "private, no-store",
  "Vary": "Origin",
};
const json = (status: number, body: unknown) => new Response(JSON.stringify(body), {
  status, headers: { ...cors, "Content-Type": "application/json" },
});
const boards = new Set(["personal_power", "kills", "furnace", "hero_total", "troop_power",
  "chief_gear", "chief_charm", "pet_power", "labyrinth", "alliance_power", "alliance_kills"]);
Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json(405, { error: "Method not allowed" });
  const token = req.headers.get("Authorization")?.match(/^Bearer (.+)$/i)?.[1];
  if (!token) return json(401, { error: "Sign in required." });
  const url = Deno.env.get("SUPABASE_URL");
  const secret = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !secret) return json(503, { error: "Analytics service is not configured." });
  const db = createClient(url, secret, { auth: { persistSession: false, autoRefreshToken: false } });
  try {
    const { data: auth, error: authError } = await db.auth.getUser(token);
    if (authError || !auth.user) return json(401, { error: "Sign in required." });
    // Owner or expressly granted member. Never trust client roles.
    const uid = auth.user.id;
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
    if (!anonKey) return json(503, { error: "Analytics authentication is not configured." });
    const caller = createClient(url, anonKey, {
      auth: { persistSession: false, autoRefreshToken: false },
      global: { headers: { Authorization: "Bearer " + token } },
    });
    // Use the existing owner-only RPC and the dedicated grant table.
    // Caller JWT and existing RLS policies decide access; no new grants.
    const [owner, grant, profile] = await Promise.all([
      caller.rpc("core_list_admins"),
      caller.from("state_analytics_access").select("user_id").eq("user_id", uid).maybeSingle(),
      caller.from("core_profiles").select("account_status,account_class,must_change_password").eq("user_id", uid).maybeSingle(),
    ]);
    if (grant.error || profile.error) return json(503, { error: "Unable to verify access." });
    if (!profile.data || profile.data.must_change_password ||
        (owner.error && !(grant.data && profile.data.account_status === "active" && profile.data.account_class === "state_member")))
      return json(403, { error: "State Analytics requires individual Owner approval." });
    let board: string;
    try { board = (await req.json()).board; } catch { return json(400, { error: "Invalid request." }); }
    if (!boards.has(board)) return json(400, { error: "Unsupported leaderboard." });
    const key = Deno.env.get("WHITEOUT_STATS_API_KEY");
    if (!key) return json(503, { error: "Whiteout Stats API key has not been configured." });
    // The provider, state, board and limit are fixed/allowlisted; credentials never reach the browser.
    const upstream = await fetch("https://api.whiteoutstats.com/v1/states/3915/ranks?limit=100&board=" + board, {
      headers: { "Authorization": "Bearer " + key, "Accept": "application/json" },
      signal: AbortSignal.timeout(15000),
    });
    if (!upstream.ok) {
      if (upstream.status === 429) return json(429, { error: "Provider request limit reached. Try again later." });
      if (upstream.status === 404) return json(404, { error: "This leaderboard is not available for State 3915." });
      return json(502, { error: "Whiteout Stats did not return leaderboard data. Check provider settings." });
    }
    const raw = await upstream.json();
    // Documented row fields; tolerate named board wrappers but reject unknown shapes.
    const candidate = raw.boards?.[board] ?? (Array.isArray(raw.boards) ? raw.boards.find((b: any) => b.key === board || b.board === board) : undefined)
      ?? raw.board ?? raw;
    const list = Array.isArray(candidate) ? candidate : candidate.rows ?? candidate.ranks ?? candidate.entries ?? candidate.leaderboard ?? raw.rows ?? raw.ranks;
    if (!Array.isArray(list)) return json(502, { error: "Provider leaderboard format was not recognized." });
    const rows = list.slice(0,100).flatMap((row: any, i: number) => {
      const alliance = board.startsWith("alliance_");
      const id = alliance ? row.aid : row.chief_id;
      const name = alliance ? row.name : row.nick_name;
      const score = Number(row.score);
      if (typeof name !== "string" || row.score == null || !Number.isFinite(score) || score < 0) return [];
      return [{ rank: Number.isInteger(row.rank) && row.rank > 0 ? row.rank : i + 1,
        id: id == null ? null : String(id), uid: row.uid == null ? null : String(row.uid),
        name, tag: typeof row.abbr === "string" ? row.abbr : null, score }];
    });
    if (list.length && !rows.length) return json(502, { error: "Provider leaderboard rows were not recognized." });
    return json(200, { rows, fetchedAt: new Date().toISOString(), source: "Whiteout Stats" });
  } catch {
    return json(502, { error: "Analytics request failed. Please try again later." });
  }
});
