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
const boards = new Set(["personal_power","kills","furnace","labyrinth","alliance_power","alliance_kills"]);
const detailedBoards = new Set(["hero_total","hero_no_equip","hero_equip","troop_power","building_power","research_power","chief_gear","chief_charm","pet_power","migrant_score","master_power"]);
const advancedActions = new Set(["advanced_access","advanced_roster","advanced_player","advanced_power","advanced_alliance_list","advanced_player_list"]);
const scoutActions = new Set(["scout_overview","scout_rank","scout_history","scout_facilities","scout_roster","scout_player","scout_power"]);
const intelPaths: Record<string,string> = {
  state_overview: "", state_facilities: "/facilities", state_history: "/svs/history",
};
const num = (v: unknown) => typeof v === "number" && Number.isFinite(v) ? v : null;
const str = (v: unknown) => typeof v === "string" ? v : null;
function pickNumbers(obj: any, keys: string[]) {
  return Object.fromEntries(keys.map(k => [k, num(obj?.[k])]));
}
function intelligence(board: string, raw: any, stateId=3915, scout=false) {
  if (board === "state_overview") {
    const s = typeof raw.state === "object" && raw.state !== null ? raw.state : raw;
    if (Number(s.kid) !== stateId) throw new Error("Wrong state or missing state details");
    return { ...pickNumbers(s, ["kid","player_count","located","active_players","active_7d","active_14d","active_30d",
      "alliance_count","age_days","power","avg_power","power_rank","activity_rank","power_gain_7d","tc_pushers_7d",
      "kills","alliance_power","alliance_kills",...(scout?["troop_power","building_power","research_power","hero_total","hero_no_equip","hero_equip","chief_gear_power","chief_charm_power","pet_power","master_power"]:[])]),
      health: num(s.health) ?? str(s.health), name: str(s.name), opened_on: str(s.opened_on),
    };
  }
  if (board === "state_facilities") {
    if (Number(raw.kid) !== stateId || !Array.isArray(raw.facilities)) throw new Error("Wrong state or missing facilities");
    return { count: num(raw.count), total: num(raw.total), fresh: typeof raw.fresh === "boolean" ? raw.fresh : null,
      cached_at: num(raw.cached_at), facilities: raw.facilities.slice(0,100).map((f: any) => ({
        ...pickNumbers(f, ["facility_id","level","x","y","end_time","updated_at"]),
        name: str(f.name), state: str(f.state), verified: f.verified === true,
        owner: f.owner ? { abbr: str(f.owner.abbr), name: str(f.owner.name) } : null,
        buff: f.buff ? { name: str(f.buff.name), pct: num(f.buff.pct) } : null,
      })) };
  }
  if (Number(raw.state) !== stateId || !Array.isArray(raw.svs)) throw new Error("Wrong state or missing history");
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

const scalar = (v: unknown) => typeof v === "boolean" ? v : num(v) ?? str(v);
const fields = (obj: any, keys: string[]) => Object.fromEntries(keys.map(k=>[k,scalar(obj?.[k])]));
const listOf = (v: unknown, cap=250): any[] => Array.isArray(v) ? v.slice(0,cap) : [];
const idValue = (v: unknown) => typeof v === "number" && Number.isSafeInteger(v) && v>0 ? String(v) : typeof v==="string" && /^[0-9]{1,20}$/.test(v) ? v : null;
const identity = (p: any) => ({...fields(p,["nick_name","kid","power","kills","furnace_level","vip","alliance_rank","alliance_rank_label"]),chief_id:idValue(p?.chief_id ?? p?.fid)});
const statsKeys = ["troop_power","building_power","research_power","hero_power","hero_gear_power","hero_total_power","chief_gear_power","chief_charm_power","pet_power","expert_power"];
function advancedData(board: string, raw: any, tag: string, id: string, stateId=3915) {
  const meta = fields(raw,["fresh","cached_at","age_seconds","refresh","retry_after"]);
  if (board==="advanced_roster") {
    const a=raw.alliance;
    if (!a || Number(a.kid)!==stateId || a.abbr!==tag || !Array.isArray(raw.members)) throw new Error("Unrecognized alliance roster");
    return {...meta, alliance:{...fields(a,["name","abbr","kid","power","count","leader_name","power_rank"]),leader_chief_id:idValue(a.leader_chief_id)},
      members:listOf(raw.members,250).filter(m=>m.kid==null || Number(m.kid)===stateId).map(identity)};
  }
  const p=board==="advanced_player"?raw.player:raw;
  if (!p || Number(p.kid)!==stateId || idValue(p.chief_id ?? p.fid ?? raw.chief_id)!==id) return null;
  if (board==="advanced_power") {
    return {...meta,player:identity(p),stats:raw.stats==null?null:Object.fromEntries(statsKeys.map(k=>[k,raw.stats[k]==null?null:fields(raw.stats[k],["value","rank"])])),updated_at:num(raw.stats?.updated_at)};
  }
  const heroes=raw.heroes ?? p.heroes;
  const ranks=raw.ranks ?? p.ranks;
  const gear=raw.chief_gear ?? p.chief_gear;
  const troops=raw.troops ?? p.troops;
  return {...meta, player:{...identity(p),alliance:p.alliance?fields(p.alliance,["abbr","name","rank","rank_label","power","count","leader_name"]):null},
    ranks:ranks?fields(ranks,["power_rank","kills_rank","furnace_rank","migrant_score","migrant_rank","labyrinth","labyrinth_rank"]):null,
    heroes:listOf(heroes,20).map(h=>({...fields(h,["name","level","star","stars","star_label","quality","power","position","exclusive_gear_level"]),
      exclusive_gear:h.exclusive_gear?fields(h.exclusive_gear,["name","level"]):null,
      gear:listOf(h.gear,12).map(g=>fields(g,["slot","name","enhancement_level","refine_level","gear_level","quality_label"]))})),
    chief_gear:gear?{hidden:gear.hidden===true,message:str(gear.message),items:listOf(gear.items,20).map(g=>({...fields(g,["slot","name","quality","tier","star","strength_level","score","combat"]),gems:listOf(g.gems,12).map(gem=>fields(gem,["slot","id"]))}))}:null,
    troops:listOf(Array.isArray(troops)?troops:troops?.troops,12).map(t=>fields(t,["type","tier","fire_crystal_level"])),
    troops_checked_at:num(raw.troops_checked_at ?? p.troops_checked_at ?? troops?.troops_checked_at)};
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
    const uid = auth.user.id;
    let body: any;
    try { body = await req.json(); } catch { return json(400,{error:"Invalid request."}); }
    const board = body?.board;
    const scout = scoutActions.has(board);
    const advanced = scout || advancedActions.has(board) || detailedBoards.has(board);
    const intel = typeof board === "string" && Object.hasOwn(intelPaths,board);
    if (!advanced && !boards.has(board) && !intel) return json(400,{error:"Unsupported analytics request."});
    // The project's service role intentionally lacks table SELECT. Use the verified
    // caller's JWT with the existing owner-only RPC and self-read RLS policies.
    const anonKey=Deno.env.get("SUPABASE_ANON_KEY");
    if (!anonKey) return json(503,{error:"Analytics authentication is not configured."});
    const caller=createClient(url,anonKey,{auth:{persistSession:false,autoRefreshToken:false},global:{headers:{Authorization:"Bearer "+token}}});
    const [owner, admin, grant, profile] = await Promise.all([
      caller.rpc("core_list_admins"),
      caller.from("core_admins").select("status").eq("user_id",uid).maybeSingle(),
      caller.from("state_analytics_access").select("user_id").eq("user_id",uid).maybeSingle(),
      caller.from("core_profiles").select("account_status,account_class,must_change_password").eq("user_id",uid).maybeSingle(),
    ]);
    if (admin.error || grant.error || profile.error) return json(503,{error:"Unable to verify access."});
    const active=profile.data?.account_status==="active";
    const isOwner=!owner.error;
    const isSiteAdmin=active && admin.data?.status==="active";
    const allowed=!!profile.data && !profile.data.must_change_password && (advanced
      ? active && (isOwner || isSiteAdmin)
      : isOwner || (active && profile.data.account_class==="state_member" && !!grant.data));
    if (!allowed) return json(403,{error:advanced?"Advanced Intelligence is restricted to the Owner and active site admins.":"State Analytics requires individual Owner approval."});
    if (board==="advanced_access") return json(200,{data:{allowed:true}});
    // Only the explicitly admin-gated scouting actions accept another state.
    // No caller-supplied URL, query fragment, or arbitrary board is accepted.
    const requestedState=typeof body.state==="number" || typeof body.state==="string"?String(body.state):"";
    if (scout && !/^[1-9][0-9]{0,5}$/.test(requestedState)) return json(400,{error:"Enter a valid positive state number."});
    const stateId=scout?Number(requestedState):3915;
    const action=board==="scout_roster"?"advanced_roster":board==="scout_player"?"advanced_player":board==="scout_power"?"advanced_power":board==="scout_overview"?"state_overview":board==="scout_history"?"state_history":board==="scout_facilities"?"state_facilities":board;
    const stateIntel=typeof action==="string" && Object.hasOwn(intelPaths,action);
    if(board==="scout_rank" && !boards.has(body.category) && !detailedBoards.has(body.category)) return json(400,{error:"Unsupported scouting ranking."});
    const tag=typeof body.tag==="string"?body.tag.trim():"";
    const id=typeof body.id==="string"?body.id.trim():"";
    if (action==="advanced_roster" && !/^[A-Za-z0-9]{1,8}$/.test(tag)) return json(400,{error:"Enter the exact alliance tag."});
    if ((action==="advanced_player" || action==="advanced_power") && !/^[1-9][0-9]{0,19}$/.test(id)) return json(400,{error:"Enter a valid Gamer ID."});
    const key = Deno.env.get("WHITEOUT_STATS_API_KEY");
    if (!key) return json(503, { error: "Whiteout Stats API key has not been configured." });
    // The provider, state, board and limit are fixed/allowlisted; credentials never reach the browser.
    const rankBoard=board==="scout_rank"?body.category:board==="advanced_alliance_list"?"alliance_power":board==="advanced_player_list"?"personal_power":board;
    const path = action==="advanced_roster" ? "/alliances/"+stateId+"/"+encodeURIComponent(tag)+"?include=info,roster"
      : action==="advanced_player" ? "/players/"+id+"?include=base,heroes,ranks,chief_gear,troops"
      : action==="advanced_power" ? "/players/"+id+"/stats"
      : "/states/"+stateId+(stateIntel?intelPaths[action]:"/ranks?limit=100&board="+rankBoard);
    const upstream = await fetch("https://api.whiteoutstats.com/v1" + path, {
      headers: { "Authorization": "Bearer " + key, "Accept": "application/json" },
      signal: AbortSignal.timeout(15000),
    });
    if (!upstream.ok) {
      if (upstream.status === 429) return json(429, { error: "Provider request limit reached. Try again later." });
      if (upstream.status === 404) return json(404, { error: "This data is not available for State "+stateId+"." });
      return json(502, { error: "Whiteout Stats did not return data. Check provider settings." });
    }
    if (upstream.status===202) return json(409,{error:"Provider is still collecting this record. Try again shortly."});
    const raw = await upstream.json();
    if (["advanced_roster","advanced_player","advanced_power"].includes(action)) {
      const data=advancedData(action,raw,tag,id,stateId);
      if (!data) return json(404,{error:"This player is not confirmed in State "+stateId+"."});
      return json(200,{data,stateId,fetchedAt:new Date().toISOString(),source:"Whiteout Stats"});
    }
    if (stateIntel) return json(200, { data: intelligence(action, raw,stateId,scout), stateId, fetchedAt: new Date().toISOString(), source: "Whiteout Stats" });
    // Documented row fields; tolerate named board wrappers but reject unknown shapes.
    const candidate = raw.boards?.[rankBoard] ?? (Array.isArray(raw.boards) ? raw.boards.find((b: any) => b.key === rankBoard || b.board === rankBoard) : undefined)
      ?? raw.board ?? raw;
    const list = Array.isArray(candidate) ? candidate : candidate.rows ?? candidate.ranks ?? candidate.entries ?? candidate.leaderboard ?? raw.rows ?? raw.ranks;
    if (!Array.isArray(list)) return json(502, { error: "Provider leaderboard format was not recognized." });
    if(scout && (raw.kid!=null && Number(raw.kid)!==stateId || typeof raw.state==="number" && raw.state!==stateId || typeof raw.state==="object" && raw.state?.kid!=null && Number(raw.state.kid)!==stateId)) return json(502,{error:"Provider returned a different state."});
    const rows = list.slice(0,100).flatMap((row: any, i: number) => {
      if(scout && row.kid!=null && Number(row.kid)!==stateId) return [];
      const alliance = rankBoard.startsWith("alliance_");
      const id = alliance ? row.aid : row.chief_id;
      const name = alliance ? row.name : row.nick_name;
      const score = Number(row.score);
      if (typeof name !== "string" || row.score == null || !Number.isFinite(score) || score < 0) return [];
      return [{ rank: Number.isInteger(row.rank) && row.rank > 0 ? row.rank : i + 1,
        id: id == null ? null : String(id), uid: row.uid == null ? null : String(row.uid),
        name, tag: typeof row.abbr === "string" ? row.abbr : null, score }];
    });
    if (list.length && !rows.length) return json(502, { error: "Provider leaderboard rows were not recognized." });
    return json(200, { rows, stateId, fetchedAt: new Date().toISOString(), source: "Whiteout Stats" });
  } catch {
    return json(502, { error: "Analytics request failed. Please try again later." });
  }
});
