import { useCallback, useEffect, useRef, useState } from "react";
import { errText } from "../../lib/supabase";
import { analyticsRequest } from "../../lib/analytics";

type Metric = number | string | null;
type Overview = Record<string, Metric>;
type Facility = { facility_id: number; name: string | null; level: number | null; x: number | null; y: number | null;
  state: string | null; verified: boolean; end_time: number | null; updated_at: number | null;
  owner: { abbr: string | null; name: string | null } | null; buff: {name: string | null; pct: number | null} | null };
type Facilities = { count: number | null; total: number | null; fresh: boolean | null; cached_at: number | null; facilities: Facility[] };
type HistoryRow = { season: number | null; date: string | null; opponent: number | null; prep: string | null;
  castle: string | null; label: string | null; pending: boolean; prep_score: number | null; opponent_prep_score: number | null;
  king: { name: string | null; alliance: string | null } | null;
  prep_days: { day: number | null; state_score: number | null; opponent_score: number | null; status: string | null }[] };
type History = { count: number | null; prep_won: number | null; prep_lost: number | null; castle_won: number | null;
  castle_lost: number | null; castle_held: number | null; svs: HistoryRow[] };
type Snapshot<T> = { data: T; fetchedAt: string; source: string };
type FetchState<T> = { snapshot?: Snapshot<T>; loading: boolean; error?: string };
const format = (v: Metric | undefined) => v == null ? "—" : typeof v === "number" ? v.toLocaleString("en-US") : v;
const time = (v: number | null) => v == null ? "—" : new Date(v * 1000).toISOString().replace("T"," ").slice(0,16) + " UTC";
const date = (v: string | null) => v ? v.slice(0,10) : "—";

async function fetchIntel<T>(board: string): Promise<Snapshot<T>> {
  const data=await analyticsRequest<Snapshot<T>>({board});
  if (!data?.data || !data.fetchedAt) throw new Error("Unexpected provider response.");
  return data as Snapshot<T>;
}
function stamp<T>(state: FetchState<T>) {
  return state.snapshot ? "Retrieved " + new Date(state.snapshot.fetchedAt).toLocaleString() : "";
}
function status<T>(state: FetchState<T>) {
  return <>{state.loading && <p className="muted">Loading…</p>}{state.error && <p className="err" role="alert">{state.error}</p>}
    {state.snapshot && <p className="muted">{stamp(state)}</p>}</>;
}
function tiles(values: [string, Metric | undefined][]) {
  return <div className="stats">{values.map(([label,value]) => <div className="stat" key={label}>
    <b>{format(value)}</b><span>{label}</span>
  </div>)}</div>;
}
function titlecase(v: string | null) { return v ? v.charAt(0).toUpperCase()+v.slice(1) : "—"; }

export function StateIntelligence() {
  const [overview, setOverview] = useState<FetchState<Overview>>({loading:true});
  const [facilities, setFacilities] = useState<FetchState<Facilities>>({loading:true});
  const [history, setHistory] = useState<FetchState<History>>({loading:true});
  const [section,setSection]=useState<"overview"|"facilities"|"history">("overview");
  const [filter, setFilter] = useState("");
  const [search, setSearch] = useState("");
  const [now, setNow] = useState(Date.now());
  const generation = useRef(0);

  const refresh = useCallback(async () => {
    const id = ++generation.current;
    const load = async <T,>(board: string, set: (s: FetchState<T>) => void) => {
      set({loading:true});
      try { const snapshot = await fetchIntel<T>(board); if(generation.current === id) set({loading:false,snapshot}); }
      catch (e) { if(generation.current === id) set({loading:false,error:errText(e)}); }
    };
    await Promise.all([load("state_overview",setOverview), load("state_facilities",setFacilities), load("state_history",setHistory)]);
  },[]);
  useEffect(() => { void refresh(); return () => { generation.current++; }; }, [refresh]);
  useEffect(() => { const timer = setInterval(()=>setNow(Date.now()),30000); return ()=>clearInterval(timer); },[]);
  const o = overview.snapshot?.data;
  const f = facilities.snapshot?.data;
  const h = history.snapshot?.data;
  const rows = (f?.facilities ?? []).filter(r => (!filter || r.state === filter) &&
    ((r.name ?? "")+" "+(r.owner?.abbr ?? "")+" "+(r.owner?.name ?? "")).toLowerCase().includes(search.trim().toLowerCase()));
  const statuses = [...new Set((f?.facilities ?? []).map(r=>r.state).filter((v):v is string=>!!v))].sort();
  const remaining = (f: Facility) => {
    if (f.end_time == null || f.end_time<=0) return "—";
    const minutes=Math.ceil((f.end_time*1000-now)/60000);
    if (minutes<=0) return "Timer elapsed; refresh";
    return Math.floor(minutes/60)+"h "+minutes%60+"m remaining";
  };
  return <>
    <div className="card"><div className="row" style={{flexWrap:"wrap"}}>{(["overview","facilities","history"] as const).map(t=><button key={t} className={section===t?"":"secondary"} onClick={()=>setSection(t)}>{t==="overview"?"State Overview":t==="facilities"?"Facility Control":"SvS History"}</button>)}</div></div>
    {section==="overview" && <div className="card">
      <div className="row" style={{justifyContent:"space-between"}}><h2>State Intelligence — 3915</h2>
        <button disabled={overview.loading || facilities.loading || history.loading} onClick={() => void refresh()}>Refresh intelligence</button>
      </div>
      <p className="muted">Source: Whiteout Stats. Data may be cached; timestamps show retrieval time, not necessarily when the game last updated.</p>
      {status(overview)}
      {o && <>
        {tiles([["Tracked chiefs",o.player_count],["Chiefs on map",o.located],["Alliances",o.alliance_count],
          ["State power",o.power],["Average chief power",o.avg_power],["Kills",o.kills],
          ["Power gained (7 days)",o.power_gain_7d],["Power rank",o.power_rank],
          ["Activity rank",o.activity_rank],["State age (days)",o.age_days],["Provider health indicator",o.health],["Active (7 days)",o.active_7d],["Active (14 days)",o.active_14d],["Active (30 days)",o.active_30d]])}
        <p className="muted">Active means a tracked chief increased power or furnace level during that window; it is not a login or online count.</p>
      </>}
    </div>}
    {section==="facilities" && <div className="card">
      <div className="row" style={{justifyContent:"space-between"}}><h2>Facility control</h2><button disabled={facilities.loading} onClick={()=>void refresh()}>Refresh</button></div>{status(facilities)}
      {f && <>
        {tiles([["Facilities returned",f.facilities.length],["Protected",f.facilities.filter(r=>r.state==="protected").length],
          ["Vulnerable (reported)",f.facilities.filter(r=>r.state==="vulnerable").length],
          ["Unverified",f.facilities.filter(r=>!r.verified).length]])}
        <div className="row">
          <label>Facility or alliance<input placeholder="Search facility / alliance" value={search} onChange={e=>setSearch(e.target.value)}/></label>
          <label>Status<select value={filter} onChange={e=>setFilter(e.target.value)}><option value="">All</option>
            {statuses.map(s=><option key={s} value={s}>{titlecase(s)}</option>)}</select></label>
        </div>
        <p className="muted">Countdowns are estimates based on the reported timer; unverified or elapsed records require a refresh. Provider cache: {time(f.cached_at)}.</p>
        <div style={{overflowX:"auto"}}><table className="simple"><thead><tr><th>Facility</th><th>Owner</th><th>Status</th><th>Buff</th><th>Coordinates</th><th>Timer</th></tr></thead><tbody>
          {rows.map((r,i)=><tr key={r.facility_id ?? i}>
            <td>{r.name ?? ("Facility "+r.facility_id)}</td><td>{r.owner?.abbr ? "["+r.owner.abbr+"] "+(r.owner.name ?? "") : r.owner?.name ?? "—"}</td>
            <td><span className={"badge "+(r.state==="vulnerable"?"b-missing":r.state==="protected"?"b-yes":"b-status")}>{titlecase(r.state)}</span>
              {!r.verified && <div className="muted">Unverified</div>}</td>
            <td>{r.buff?.name ?? "—"} {r.buff?.pct != null ? r.buff.pct+"%" : ""}</td>
            <td>{r.x == null || r.y == null ? "—" : "X:"+r.x+" Y:"+r.y}</td>
            <td>{r.end_time && r.end_time>0 ? <>{time(r.end_time)}<div className="muted">{remaining(r)}</div></> : "—"}</td>
          </tr>)}
        </tbody></table></div>
        {!rows.length && <p className="muted">No matching facilities.</p>}
      </>}
    </div>}
    {section==="history" && <div className="card">
      <div className="row" style={{justifyContent:"space-between"}}><h2>SvS history</h2><button disabled={history.loading} onClick={()=>void refresh()}>Refresh</button></div>{status(history)}
      {h && <>
        {tiles([["Prep wins",h.prep_won],["Prep losses",h.prep_lost],["Castle victories",h.castle_won],["Castle losses",h.castle_lost],["Castle defended",h.castle_held]])}
        <div style={{overflowX:"auto"}}><table className="simple"><thead><tr><th>Date (UTC)</th><th>Opponent</th><th>Prep</th><th>Castle</th><th>3915 prep</th><th>Opponent prep</th><th>Result</th></tr></thead><tbody>
          {h.svs.map((r,i)=><tr key={i}><td>{date(r.date)}</td><td>{r.opponent==null?"—":"#"+r.opponent}</td>
            <td>{titlecase(r.prep)}</td><td>{r.pending?"Pending":titlecase(r.castle)}</td><td>{format(r.prep_score)}</td>
            <td>{format(r.opponent_prep_score)}</td><td>{r.label ?? "—"}</td></tr>)}
        </tbody></table></div>
        {!h.svs.length && <p className="muted">No recorded SvS history.</p>}
        <p className="muted">Historical coverage varies. Missing scores are shown as dashes rather than zero.</p>
      </>}
    </div>}
  </>;
}
