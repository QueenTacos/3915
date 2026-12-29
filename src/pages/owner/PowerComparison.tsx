import { useEffect, useState } from "react";
import { rpc, errText } from "../../lib/supabase";

type Chief = { id: string; name: string; power: number };
type Stats = { tag?: string | null; kills?: number | null; furnace?: number | null };
type Sample = {
  state_id: number; slot: string; captured_at: string; completed_at: string | null;
  roster: Chief[]; first_half: Record<string, Stats> | null; second_half: Record<string, Stats> | null;
};
const hour = 3600000;
const fmt = (n: number) => n.toLocaleString("en-US");
const diff = (n: number | null) => n == null ? "—" : (n > 0 ? "+" : "") + fmt(n);
const stamp = (iso: string) => new Date(iso).toISOString().slice(0,16).replace("T"," ") + " UTC";

function compare(samples: Sample[], state: number, hours: number) {
  const history = samples.filter(s => s.state_id === state).sort((a,b) => Date.parse(b.slot) - Date.parse(a.slot))
    .map(s => ({...s, time: Date.parse(s.captured_at), stats: {...s.first_half,...s.second_half},
      players: new Map(s.roster.map(p => [p.id,p]))}));
  const latest = history[0];
  if (!latest) return null;
  const base = history.find(s => Date.parse(latest.slot) - Date.parse(s.slot) === hours*hour);
  const rows = latest.roster.map(p => {
    const stat: Stats = latest.stats[p.id] ?? {};
    const before = base?.players.get(p.id);
    const was = base?.stats[p.id];
    const power = before ? p.power - before.power : null;
    const kills = before && stat.kills != null && was?.kills != null ? stat.kills - was.kills : null;
    const furnace = before && stat.furnace != null && was?.furnace != null ? stat.furnace - was.furnace : null;
    let last = "";
    let complete = true;
    for (let i=1; i<history.length; i++) {
      const newer = history[i-1], older = history[i];
      const a = newer.players.get(p.id), b = older.players.get(p.id);
      const x = newer.stats[p.id], y = older.stats[p.id];
      if (!a || !b || Date.parse(newer.slot)-Date.parse(older.slot)!==6*hour) { complete=false; break; }
      if (a.power!==b.power || (x?.kills!=null && y?.kills!=null && x.kills!==y.kills) ||
        (x?.furnace!=null && y?.furnace!=null && x.furnace!==y.furnace)) { last=newer.captured_at; break; }
      if (x?.kills==null || y?.kills==null || x?.furnace==null || y?.furnace==null) complete=false;
      if (latest.time-older.time>=168*hour) break;
    }
    const age = last ? (latest.time-Date.parse(last))/hour : Infinity;
    const status = last ? age<=24 ? "Within 24h" : age<=72 ? "Within 3d" : age<=168 ? "Within 7d" : "Over 7d"
      : complete && latest.time-history[history.length-1].time>=168*hour ? "Unchanged 7d" : "Insufficient history";
    return { ...p, stat, powerDelta: power, kills, furnace, last, status };
  });
  return {latest, base, rows, total: rows.reduce((sum,p)=>sum+p.power,0)};
}

export default function PowerComparison() {
  const [samples,setSamples] = useState<Sample[]>([]);
  const [error,setError] = useState("");
  const [loading,setLoading] = useState(true);
  const [refresh,setRefresh] = useState(0);
  const [hours,setHours] = useState(6);
  const [search,setSearch] = useState("");
  const [filter,setFilter] = useState("");
  useEffect(()=>{
    let live=true;
    setLoading(true);
    setError("");
    rpc<Sample[]>("owner_power_history").then(data=>{if(live)setSamples(data)})
      .catch(e=>{if(live)setError(errText(e))}).finally(()=>{if(live)setLoading(false)});
    return ()=>{live=false};
  },[refresh]);
  const sides=[compare(samples,4593,hours),compare(samples,4641,hours)];
  const query=search.trim().toLowerCase();
  const matches=Array.from({length:100},(_,i)=>i).filter(i=>sides.some(side=>{
    const p=side?.rows[i];
    return p && (!filter || p.status===filter) && [p.name,p.id,p.stat.tag].some(v=>v?.toLowerCase().includes(query));
  }));
  return <section className="card" id="state-comparison">
    <h2>State comparison · 4593 vs 4641</h2>
    <p>Top 100 by power · 00, 06, 12 and 18 UTC. Each row compares equal ranks. Changes follow Gamer ID within each state.</p>
    <p>Last change means a difference in power, kills or Furnace score between snapshots. Login times are unavailable. A dash means data is missing.</p>
    <div style={{display:"flex",flexWrap:"wrap",gap:12,alignItems:"end"}}>
      <label>Search both states<input type="search" placeholder="Player, ID or tag" value={search} onChange={e=>setSearch(e.target.value)}/></label>
      <label>Compare with<select value={hours} onChange={e=>setHours(Number(e.target.value))}>
        <option value={6}>Previous snapshot</option><option value={24}>1 day earlier</option>
        <option value={72}>3 days earlier</option><option value={168}>7 days earlier</option>
      </select></label>
      <label>Last observed change<select value={filter} onChange={e=>setFilter(e.target.value)}>
        <option value="">All players</option>
        {["Within 24h","Within 3d","Within 7d","Over 7d","Unchanged 7d","Insufficient history"].map((v,i)=>
          <option key={v} value={v}>{i===1?"1–3 days ago":i===2?"3–7 days ago":v}</option>)}
      </select></label>
      <button disabled={loading} onClick={()=>setRefresh(v=>v+1)}>{loading?"Loading…":"Refresh results"}</button>
    </div>
    {error && <p role="alert">{error}</p>}
    <div style={{display:"grid",gridTemplateColumns:"repeat(auto-fit,minmax(min(100%,235px),1fr))",gap:12,marginBlock:16}}>
      {sides.map((s,i)=><div key={i} style={{padding:12,border:"1px solid #8597ae66",borderRadius:12}}>
        <b>{i?4641:4593}</b>
        {s ? <><div>{fmt(s.total)} combined power</div>
          <div>{stamp(s.latest.captured_at)}</div>
          <div>{Object.keys(s.latest.stats).length}/100 profiles {s.latest.completed_at?"collected":"· collecting"}</div>
          <div>{s.base?"Compared with "+stamp(s.base.captured_at):"No comparison snapshot for this interval"}</div>
          {s.base && <div>{s.rows.filter(p=>p.powerDelta!=null).length} matched by ID</div>}
          {Date.now()-s.latest.time>7*hour && <b>Snapshot overdue</b>}
        </>:<p>{loading?"Loading…":"Awaiting first snapshot"}</p>}
      </div>)}
    </div>
    {sides[0] && sides[1] && sides[0].latest.slot!==sides[1].latest.slot && <p role="alert">States are from different collection windows.</p>}
    {!loading && <p>{matches.length} matching ranks</p>}
    <div style={{maxHeight:"68vh",overflow:"auto"}}>
      <table className="simple" style={{minWidth:570,width:"100%",whiteSpace:"normal"}}>
        <thead style={{position:"sticky",top:0,zIndex:1,background:"#15263b",color:"white"}}><tr><th>#</th><th>4593</th><th>4641</th></tr></thead>
        <tbody>{matches.map(i=><tr key={i}><th scope="row">{i+1}</th>{sides.map((s,j)=>{
          const p=s?.rows[i];
          return <td key={j} style={{verticalAlign:"top",lineHeight:1.6,width:"46%",whiteSpace:"normal"}}>
            {p && <><strong>{p.stat.tag && "["+p.stat.tag+"] "}{p.name}</strong> <small>#{p.id}</small>
              <div>Power {fmt(p.power)} ({diff(p.powerDelta)})</div>
              <div>Kills {p.stat.kills==null?"—":fmt(p.stat.kills)} ({diff(p.kills)})</div>
              <div>Furnace score {p.stat.furnace??"—"} ({diff(p.furnace)})</div>
              <div><b>{p.status}</b>{p.last && <div><small>Observed {stamp(p.last)}</small></div>}</div>
            </>}
          </td>;
        })}</tr>)}</tbody>
      </table>
    </div>
  </section>;
}
