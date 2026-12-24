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
const intelPaths: Record<string,string> = {
  state_overview: "", state_facilities: "/facilities", state_history: "/svs/history",
};
const num = (v: unknown) => typeof v === "number" && Number.isFinite(v) ? v : null;
const str = (v: unknown) => typeof v === "string" ? v : null;
function pickNumbers(obj: any, keys: string[]) {
  return Object.fromEntries(keys.map(k => [k, num(obj?.[k])]));
}
function intelligence(board: string, raw: any) {
  if (board === "state_overview") {
    const s = typeof raw.state === "object" && raw.state !== null ? raw.state : raw;
    if (Number(s.kid) !== 3915) throw new Error("Wrong state or missing state details");
    return { ...pickNumbers(s, ["kid","player_count","located","active_players","active_7d","active_14d","active_30d",
      "alliance_count","age_days","power","avg_power","power_rank","activity_rank","power_gain_7d","tc_pushers_7d",
      "kills","alliance_power","alliance_kills","troop_power","building_power","research_power","hero_total",
      "hero_no_equip","hero_equip","chief_gear_power","chief_charm_power","pet_power"]),
      health: num(s.health) ?? str(s.health), name: str(s.name), opened_on: str(s.opened_on),
    };
  }
  if (board === "state_facilities") {
    if (Number(raw.kid) !== 3915 || !Array.isArray(raw.facilities)) throw new Error("Wrong state or missing facilities");
    return { count: num(raw.count), total: num(raw.total), fresh: typeof raw.fresh === "boolean" ? raw.fresh : null,
      cached_at: num(raw.cached_at), facilities: raw.facilities.slice(0,100).map((f: any) => ({
        ...pickNumbers(f, ["facility_id","level","x","y","end_time","updated_at"]),
        name: str(f.name), state: str(f.state), verified: f.verified === true,
        owner: f.owner ? { abbr: str(f.owner.abbr), name: str(f.owner.name) } : null,
        buff: f.buff ? { name: str(f.buff.name), pct: num(f.buff.pct) } : null,
      })) };
  }
  if (Number(raw.state) !== 3915 || !Array.isArray(raw.svs)) throw new Error("Wrong state or missing history");
  return { ...pickNumbers(raw, ["count","prep_won","prep_lost","castle_won","castle_lost","castle_held"]),
    svs: raw.svs.slice(0,100).map((s: any) => ({
      ...pickNumbers(s, ["season","opponent","prep_score","opponent_prep_score"]),
      date: str(s.date), prep: str(s.prep), castle: str(s.castle), label: str(s.label),
      pending: s.pending === true, king: s.king ? { name: str(s.king.name), alliance: str(s.king.alliance) } : null,
      prep_days: Array.isArray(s.prep_days) ? s.prep_days.slice(0,5).map((d: any) => ({
        ...pickNumbers(d, ["day","state_score","opponent_score"]), status: str(d.status)
      })) : [],
    })) };
}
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
    const intel = typeof board === "string" && Object.hasOwn(intelPaths, board);
    if (!boards.has(board) && !intel) return json(400, { error: "Unsupported analytics request." });
    const key = Deno.env.get("WHITEOUT_STATS_API_KEY");
    if (!key) return json(503, { error: "Whiteout Stats API key has not been configured." });
    // The provider, state, board and limit are fixed/allowlisted; credentials never reach the browser.
    const path = intel ? intelPaths[board] : "/ranks?limit=100&board=" + board;
    const upstream = await fetch("https://api.whiteoutstats.com/v1/states/3915" + path, {
      headers: { "Authorization": "Bearer " + key, "Accept": "application/json" },
      signal: AbortSignal.timeout(15000),
    });
    if (!upstream.ok) {
      if (upstream.status === 429) return json(429, { error: "Provider request limit reached. Try again later." });
      if (upstream.status === 404) return json(404, { error: "This data is not available for State 3915." });
      return json(502, { error: "Whiteout Stats did not return data. Check provider settings." });
    }
    const raw = await upstream.json();
    if (intel) return json(200, { data: intelligence(board, raw), fetchedAt: new Date().toISOString(), source: "Whiteout Stats" });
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
