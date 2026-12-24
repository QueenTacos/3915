import { useEffect, useMemo, useRef, useState } from "react";
import { Layout } from "../../components/ui";
import { useAuth } from "../../lib/auth";
import { Link } from "react-router-dom";
import { supabase, errText, rpc } from "../../lib/supabase";
import { ErrorLine } from "../../components/ui";
import { StateIntelligence } from "./StateIntelligence";
import { analyticsRequest } from "../../lib/analytics";

const BOARDS = [
  ["personal_power", "Chief power"], ["kills", "Kills"], ["furnace", "Furnace"],
  ["labyrinth", "Labyrinth"], ["alliance_power", "Alliance power"], ["alliance_kills", "Alliance kills"],
] as const;
type Row = { rank: number; id: string | null; uid: string | null; name: string; tag: string | null; score: number };
type Snapshot = { rows: Row[]; fetchedAt: string; source: string };
type Event = { id: string; title: string };
type Score = { user_id: string; ingame_name: string; alliance_tag: string | null; day_number: number; points: number };
const fmt = (n: number) => n.toLocaleString("en-US");

async function fetchBoard(board: string): Promise<Snapshot> {
  const data = await analyticsRequest<Snapshot>({board});
  if (!data || !Array.isArray(data.rows)) throw new Error("Invalid analytics response.");
  return data as Snapshot;
}

export function StateAnalytics() {
  const { isAdmin } = useAuth();
  const [mode, setMode] = useState<"boards" | "combined" | "svs" | "intelligence">("intelligence");
  const [board, setBoard] = useState<string>("personal_power");
  const [snapshot, setSnapshot] = useState<Snapshot | null>(null);
  const [combined, setCombined] = useState<{ power: Snapshot; kills: Snapshot } | null>(null);
  const [weight, setWeight] = useState(50);
  const [events, setEvents] = useState<Event[]>([]);
  const [event, setEvent] = useState("");
  const [scores, setScores] = useState<Score[]>([]);
  const [query, setQuery] = useState("");
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState("");
  const request = useRef(0);

  useEffect(() => {
    let active = true;
    if (!isAdmin) { setMode(m => m === "svs" ? "boards" : m); setScores([]); return; }
    supabase.from("svs_events").select("id,title").order("prep_starts_at", { ascending: false })
      .then(({ data, error }) => {
        if (!active || error) return;
        const list = (data ?? []) as Event[];
        setEvents(list); setEvent(list[0]?.id ?? "");
      });
    return () => { active = false; request.current++; };
  }, [isAdmin]);

  function changeMode(next: typeof mode) {
    request.current++; setMode(next); setBusy(false); setErr(""); setQuery("");
  }
  function changeBoard(next: string) {
    request.current++; setBoard(next); setSnapshot(null); setBusy(false); setErr("");
  }

  async function refresh() {
    const seq = ++request.current;
    setBusy(true); setErr("");
    if (mode === "boards") setSnapshot(null);
    if (mode === "combined") setCombined(null);
    if (mode === "svs") setScores([]);
    try {
      if (mode === "boards") {
        const result = await fetchBoard(board);
        if (seq === request.current) setSnapshot(result);
      } else if (mode === "combined") {
        const [power, kills] = await Promise.all([fetchBoard("personal_power"), fetchBoard("kills")]);
        if (seq === request.current) setCombined({ power, kills });
      } else {
        const result = await rpc<Score[]>("svs_scoreboard", { p_event_id: event });
        if (seq === request.current) setScores(result);
      }
    } catch (e) { if (seq === request.current) setErr(errText(e)); }
    finally { if (seq === request.current) setBusy(false); }
  }

  const ranked = useMemo(() => {
    if (!combined) return [];
    const key = (r: Row) => r.id ? "chief:" + r.id : r.uid ? "uid:" + r.uid : null;
    const kills = new Map(combined.kills.rows.flatMap(r => { const k = key(r); return k ? [[k, r] as const] : []; }));
    const pMax = Math.max(1, ...combined.power.rows.map(r => r.score));
    const kMax = Math.max(1, ...combined.kills.rows.map(r => r.score));
    return combined.power.rows.flatMap(p => {
      const k = key(p); const match = k ? kills.get(k) : undefined;
      return match ? [{ ...p, power: p.score, kills: match.score,
        score: weight * p.score / pMax + (100 - weight) * match.score / kMax }] : [];
    }).sort((a,b) => b.score - a.score || b.power - a.power).map((r,i) => ({ ...r, rank: i+1 })).slice(0,100);
  }, [combined, weight]);

  const svs = useMemo(() => {
    const totals = new Map<string, { name: string; tag: string | null; total: number }>();
    for (const r of scores) {
      const prev = totals.get(r.user_id);
      totals.set(r.user_id, { name: r.ingame_name, tag: r.alliance_tag, total: (prev?.total ?? 0) + Number(r.points) });
    }
    return [...totals.values()].sort((a,b) => b.total-a.total).slice(0,100).map((r,i) => ({ ...r, rank: i+1 }));
  }, [scores]);
  const matches = (r: { name: string; tag: string | null; id?: string | null }) =>
    (r.name + " " + (r.tag ?? "") + " " + (r.id ?? "")).toLowerCase().includes(query.trim().toLowerCase());

  function exportCsv() {
    const cells = (value: unknown) => {
      const s = String(value ?? ""); const safe = /^[=+\-@\t\r]/.test(s) ? "'" + s : s;
      return '"' + safe.replace(/"/g, '""') + '"';
    };
    const rows: unknown[][] = mode === "boards"
      ? [["Rank","Name","Gamer/Alliance ID","Tag","Score"], ...(snapshot?.rows ?? []).filter(matches).map(r => [r.rank,r.name,r.id,r.tag,r.score])]
      : mode === "combined"
        ? [["Rank","Name","Gamer ID","Power","Kills","Combined score"], ...ranked.filter(matches).map(r => [r.rank,r.name,r.id,r.power,r.kills,r.score.toFixed(2)])]
        : [["Rank","Name","Alliance","Reported prep points"], ...svs.filter(matches).map(r => [r.rank,r.name,r.tag,r.total])];
    const objectUrl = URL.createObjectURL(new Blob([rows.map(r => r.map(cells).join(",")).join("\r\n")], {type:"text/csv;charset=utf-8"}));
    const a = document.createElement("a"); a.href=objectUrl; a.download="state3915-" + mode + ".csv"; a.click();
    setTimeout(() => URL.revokeObjectURL(objectUrl), 1000);
  }

  const count = mode === "boards" ? snapshot?.rows.length ?? 0 : mode === "combined" ? ranked.length : svs.length;
  return <Layout>
    {isAdmin && <Link to="/admin" className="admin-back">← ADMIN</Link>}
    <h1>State Analytics</h1>
    <p className="muted">Restricted to the Owner and individually approved accounts.</p>
    {isAdmin && <p><Link to="/admin/advanced-intelligence">🔒 Advanced Intelligence (site admins only) →</Link></p>}
    <div className="card">
      <div className="row">
        <button className={mode === "intelligence" ? "" : "secondary"} onClick={() => changeMode("intelligence")}>State Intelligence</button>
        <button className={mode === "boards" && !board.startsWith("alliance_") ? "" : "secondary"} onClick={() => {changeMode("boards");changeBoard("personal_power");}}>Leaderboards</button>
        <button className={mode === "boards" && board.startsWith("alliance_") ? "" : "secondary"} onClick={() => {changeMode("boards");changeBoard("alliance_power");}}>Alliance comparisons</button>
        <button className={mode === "combined" ? "" : "secondary"} onClick={() => changeMode("combined")}>Combined ranking</button>
        {isAdmin && <button className={mode === "svs" ? "" : "secondary"} onClick={() => changeMode("svs")}>SvS prep</button>}
      </div>
      {mode !== "intelligence" && <>
      <div className="row" style={{ marginTop: 14, alignItems: "end" }}>
        {mode === "boards" && <label>Ranking category<select value={board} onChange={e => changeBoard(e.target.value)}>
          {BOARDS.filter(([key])=>key.startsWith("alliance_")===board.startsWith("alliance_")).map(([key,label]) => <option key={key} value={key}>{label}</option>)}
        </select></label>}
        {mode === "svs" && <label>SvS event<select value={event} onChange={e => {request.current++;setEvent(e.target.value);setScores([]);setErr("");setBusy(false);}}>
          {events.map(e => <option key={e.id} value={e.id}>{e.title}</option>)}
        </select></label>}
        <button disabled={busy || (mode === "svs" && !event)} onClick={refresh}>{busy ? "Loading…" : "Load / refresh rankings"}</button>
        <button className="secondary" disabled={!count || busy} onClick={exportCsv}>Export CSV</button>
      </div>
      {mode === "combined" && <>
        <label style={{marginTop:12}}>Power {weight}% · Kills {100-weight}% <input type="range" min="0" max="100" step="5" value={weight} onChange={e => setWeight(Number(e.target.value))}/></label>
        <p className="muted">Score out of 100, normalized against each board's highest value. Only players appearing in both top-100 boards with a matching ID are ranked; this is not a complete state-wide aggregate.</p>
      </>}
      {mode === "boards" && <p className="muted">Provider: Whiteout Stats. Data may be cached upstream; refresh time is the retrieval time, not the in-game update time.</p>}
      {mode === "svs" && <p className="muted">Based on submitted website prep scores for the selected event, not estimated bag points or a verified game leaderboard.</p>}
      <ErrorLine e={err}/>
      </>}
    </div>
    {mode === "intelligence" ? <StateIntelligence/> : <>
    <div className="stats">
      <div className="stat"><b>{count}</b><span>Ranked records</span></div>
      <div className="stat"><b>3915</b><span>State</span></div>
    </div>
    {mode === "boards" && snapshot && <p className="muted">Retrieved {new Date(snapshot.fetchedAt).toLocaleString()} · {snapshot.source}</p>}
    <div className="card">
      <label>Search player, alliance or ID<input value={query} onChange={e => setQuery(e.target.value)} placeholder="Search rankings"/></label>
      <div style={{overflowX:"auto", marginTop:12}}>
        {mode === "boards" && <table className="simple"><thead><tr><th>Rank</th><th>Name</th><th>ID</th><th>Score</th></tr></thead><tbody>
          {(snapshot?.rows ?? []).filter(matches).map((r,i) => <tr key={i}><td>{r.rank}</td><td>{r.tag ? "["+r.tag+"] " : ""}{r.name}</td><td>{r.id ?? "—"}</td><td>{fmt(r.score)}</td></tr>)}
        </tbody></table>}
        {mode === "combined" && <table className="simple"><thead><tr><th>Rank</th><th>Player</th><th>Power</th><th>Kills</th><th>Score / 100</th></tr></thead><tbody>
          {ranked.filter(matches).map((r,i) => <tr key={i}><td>{r.rank}</td><td>{r.name}</td><td>{fmt(r.power)}</td><td>{fmt(r.kills)}</td><td>{r.score.toFixed(2)}</td></tr>)}
        </tbody></table>}
        {mode === "svs" && <table className="simple"><thead><tr><th>Rank</th><th>Player</th><th>Alliance</th><th>Prep points</th></tr></thead><tbody>
          {svs.filter(matches).map((r,i) => <tr key={i}><td>{r.rank}</td><td>{r.name}</td><td>{r.tag ?? "—"}</td><td>{fmt(r.total)}</td></tr>)}
        </tbody></table>}
      </div>
      {!count && !busy && <p className="muted">No rankings loaded. Select a category and load rankings.</p>}
    </div>
    </>}
  </Layout>;
}
