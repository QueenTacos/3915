import { useEffect, useState, useMemo, useCallback } from "react";
import { Link } from "react-router-dom";
import { AdminShell } from "./Admin";
import { ErrorLine, Status, READINESS_LABEL } from "../../components/ui";
import { supabase, rpc, errText } from "../../lib/supabase";
import { type AppRow, useLive } from "../../lib/transfer";
import { type Capacity, type FarmLink, score, placement, isOpen, gamerId, gap, duplicates } from "../../lib/recruitment";

type Cycle = {id:string;name:string;code:string;status:string};
const tabs = ["Scoring & placement","Readiness & passes","Farm links","Duplicates","Recruitment reports"];
async function allPages<T>(get:(from:number,to:number)=>PromiseLike<{data:unknown;error:{message:string}|null}>):Promise<T[]> {
  const out:T[]=[];
  for(let i=0;;i+=500) {
    const result=await get(i,i+499);
    if(result.error) throw new Error(result.error.message);
    const rows=(result.data??[]) as T[];
    out.push(...rows); if(rows.length<500) return out;
  }
}
const person = (r:AppRow) => r.ingame_name+" · "+r.player_id;
function Person({r}:{r:AppRow}) { return <><b>{r.ingame_name || "Unnamed"}</b><br/><small className="muted">{r.player_id} · {r.reference}</small></>; }
function Stat({label,n}:{label:string;n:number|string}){return <div className="card" style={{flex:"1 1 130px",minWidth:120,padding:14}}><small className="muted">{label}</small><h2 style={{margin:"4px 0"}}>{n}</h2></div>;}
function Table({heads,children}:{heads:string[];children:React.ReactNode}) { return <div style={{overflowX:"auto"}}><table className="simple" style={{width:"100%",minWidth:650}}><thead><tr>{heads.map(h=><th key={h}>{h}</th>)}</tr></thead><tbody>{children}</tbody></table></div>; }

function PassEditor({r,refresh,reportError}:{r:AppRow;refresh:()=>Promise<void>;reportError:(s:string)=>void}){
  const [owned,setOwned]=useState(r.passes_owned?.toString()??"");
  const [req,setReq]=useState(r.passes_required?.toString()??"");
  const [busy,setBusy]=useState(false);
  useEffect(()=>{setOwned(r.passes_owned?.toString()??"");setReq(r.passes_required?.toString()??"");},[r.id,r.version,r.passes_owned,r.passes_required]);
  const valid=(s:string)=>s==="" || (/^\d+$/.test(s) && Number.isSafeInteger(Number(s)) && Number(s)<=2147483647);
  const save=async()=>{
    setBusy(true);reportError("");
    try {
      const {error}=await supabase.from("transfer_applications").update({passes_owned:owned===""?null:Number(owned),passes_required:req===""?null:Number(req),version:r.version}).eq("id",r.id);
      if(error)throw error;
    }catch(e){reportError(errText(e));}finally{await refresh();setBusy(false);}
  };
  const changed=owned!==(r.passes_owned?.toString()??"") || req!==(r.passes_required?.toString()??"");
  return <div style={{display:"flex",gap:6,alignItems:"center",flexWrap:"wrap"}}>
    <input aria-label={"Passes owned by "+r.ingame_name} type="number" min={0} step={1} value={owned} onChange={e=>setOwned(e.target.value)} disabled={busy||!isOpen(r)} style={{width:72}}/>
    <span>/</span><input aria-label={"Passes required by "+r.ingame_name} type="number" min={0} step={1} value={req} onChange={e=>setReq(e.target.value)} disabled={busy||!isOpen(r)} style={{width:72}}/>
    <button className="secondary" disabled={!changed||busy||!valid(owned)||!valid(req)||!isOpen(r)} onClick={save}>{busy?"Saving…":"Save"}</button>
  </div>;
}

export default function TransferManagement(){
  const [cycles,setCycles]=useState<Cycle[]>([]);const [selected,setSelected]=useState("");const [loading,setLoading]=useState(true);const [err,setErr]=useState("");
  useEffect(()=>{let alive=true;(async()=>{
    try{const c=await allPages<Cycle>((f,t)=>supabase.from("transfer_cycles").select("id,name,code,status").order("created_at",{ascending:false}).order("id").range(f,t));
    if(alive){setCycles(c);setSelected((c.find(x=>x.status==="active")??c[0])?.id??"");}}
    catch(e){if(alive)setErr(errText(e));}finally{if(alive)setLoading(false);}
  })();return()=>{alive=false;};},[]);
  const cycle=cycles.find(c=>c.id===selected);
  return <AdminShell wide><h1>Recruitment Management</h1><ErrorLine e={err}/>
    <div className="row" style={{alignItems:"center",gap:12,flexWrap:"wrap"}}><label>Transfer cycle <select value={selected} onChange={e=>setSelected(e.target.value)} disabled={loading}><option value="">Select cycle</option>{cycles.map(c=><option value={c.id} key={c.id}>{c.name} ({c.status})</option>)}</select></label><Link to="/admin/roster">Master roster →</Link></div>
    {loading?<p>Loading cycles…</p>:cycle?<Recruitment key={cycle.id} cycle={cycle}/>:!err&&<p>No transfer cycle yet. Create one in <Link to="/admin/cycles">Cycles & Settings</Link>.</p>}
  </AdminShell>;
}

function Recruitment({cycle}:{cycle:Cycle}){
  const [rows,setRows]=useState<AppRow[]>([]);const [caps,setCaps]=useState<Capacity[]>([]);const [links,setLinks]=useState<FarmLink[]>([]);
  const [tab,setTab]=useState(0);const [q,setQ]=useState("");const [filter,setFilter]=useState("open");const [err,setErr]=useState("");const [loading,setLoading]=useState(true);const [loaded,setLoaded]=useState(false);const [stamp,setStamp]=useState("");
  const [farm,setFarm]=useState("");const [main,setMain]=useState("");const [busy,setBusy]=useState(false);
  const refresh=useCallback(async()=>{
    setLoading(true);
    try{
      const [r,c,l]=await Promise.all([
        allPages<AppRow>((f,t)=>supabase.from("transfer_application_readiness").select("*").eq("cycle_id",cycle.id).order("application_number").order("id").range(f,t)),
        rpc<Capacity[]>("transfer_alliance_overview",{p_cycle_id:cycle.id}),
        allPages<FarmLink>((f,t)=>supabase.from("transfer_farm_links").select("farm_player_id,main_player_id,created_at").order("farm_player_id").range(f,t))
      ]);
      setRows(r);setCaps(c??[]);setLinks(l);setLoaded(true);setStamp(new Date().toISOString());
    }catch(e){setErr(errText(e));setLoaded(false);}finally{setLoading(false);}
  },[cycle.id]);
  useEffect(()=>{void refresh();},[refresh]);
  useLive("transfer:cycle:"+cycle.id,refresh);
  const open=rows.filter(isOpen);
  const filtered=useMemo(()=>rows.filter(r=>(filter==="all"||filter==="open"&&isOpen(r)||filter==="missing"&&isOpen(r)&&(gap(r)===null||gap(r)!>0)||filter==="ready"&&isOpen(r)&&r.readiness==="ready"||filter==="blocked"&&isOpen(r)&&r.readiness==="blocked") && (person(r)+" "+r.reference+" "+(r.origin_state??"")).toLowerCase().includes(q.toLowerCase().trim())),[rows,filter,q]);
  const idRows=useMemo(()=>{const map=new Map<string,AppRow>();for(const r of rows){const id=gamerId(r.player_id);if(id)map.set(id,r);}return [...map.entries()];},[rows]);
  const labels=new Map(idRows.map(([id,r])=>[id,person(r)]));
  const linkFarm=async()=>{
    if(!farm||!main||farm===main||!window.confirm("Confirm this farm belongs to the selected main?"))return;
    setBusy(true);setErr("");
    try{const {error}=await supabase.from("transfer_farm_links").insert({farm_player_id:farm,main_player_id:main});if(error)throw error;setFarm("");setMain("");}catch(e){setErr(errText(e));}finally{await refresh();setBusy(false);}
  };
  const unlink=async(id:string)=>{
    if(!window.confirm("Remove this farm-to-main link? Applications will not be changed."))return;
    setBusy(true);setErr("");try{const {error}=await supabase.from("transfer_farm_links").delete().eq("farm_player_id",id);if(error)throw error;}catch(e){setErr(errText(e));}finally{await refresh();setBusy(false);}
  };
  const report={
    cycle:cycle.code,generated_at:stamp,total:rows.length,active:open.length,transferred:rows.filter(r=>r.status==="transferred").length,
    approved:rows.filter(r=>r.status==="approved").length,ready:open.filter(r=>r.readiness==="ready").length,
    missing_passes:open.filter(r=>(gap(r)??0)>0).length,unknown_passes:open.filter(r=>gap(r)===null).length,
    known_pass_shortfall:open.reduce((n,r)=>n+(gap(r)??0),0),unassigned:open.filter(r=>!r.assigned_alliance_id).length,
    statuses:Object.fromEntries([...new Set(rows.map(r=>r.status))].sort().map(s=>[s,rows.filter(r=>r.status===s).length])),
    alliances:caps.map(c=>({tag:c.tag,accepting:c.accepting,open_spaces:c.open_spaces,assigned_active:open.filter(r=>r.assigned_alliance_id===c.alliance_id).length,preferred_active:open.filter(r=>r.applied_alliance_id===c.alliance_id).length})),
    origin_states:[...new Set(rows.map(r=>r.origin_state))].map(s=>({state:s,applicants:rows.filter(r=>r.origin_state===s).length})).sort((a,b)=>b.applicants-a.applicants)
  };
  const download=()=>{const url=URL.createObjectURL(new Blob([JSON.stringify(report,null,2)],{type:"application/json"}));const a=document.createElement("a");a.href=url;a.download="recruitment-"+cycle.code+"-"+new Date().toISOString().slice(0,10)+".json";a.click();setTimeout(()=>URL.revokeObjectURL(url),1000);};
  return <>
    <div style={{display:"flex",gap:10,flexWrap:"wrap",margin:"16px 0"}}><Stat label="Active applicants" n={open.length}/><Stat label="Ready to transfer" n={report.ready}/><Stat label="Missing passes" n={report.missing_passes}/><Stat label="Unassigned" n={report.unassigned}/><Stat label="Transferred" n={report.transferred}/></div>
    <div role="tablist" aria-label="Recruitment tools" style={{display:"flex",gap:8,flexWrap:"wrap",marginBottom:16}}>{tabs.map((t,i)=><button key={t} role="tab" aria-selected={i===tab} className={i===tab?"":"secondary"} onClick={()=>{setTab(i);setQ("");setFilter("open");}}>{t}</button>)}</div>
    <ErrorLine e={err}/><div className="row" style={{gap:8,alignItems:"center",flexWrap:"wrap"}}><button className="secondary" disabled={loading} onClick={()=>{setErr("");void refresh();}}>{loading?"Refreshing…":"Refresh data"}</button>{loaded&&<small className="muted">Updated {new Date(stamp).toLocaleString()}</small>}</div>
    {!loaded?<p>{loading?"Loading recruitment data…":"Could not load data. Refresh to try again."}</p>:<section className="card" style={{marginTop:16}} role="tabpanel" aria-label={tabs[tab]}>
    {tab<2&&<><div style={{display:"flex",gap:8,flexWrap:"wrap",marginBottom:12}}><input aria-label="Search applicants" placeholder="Search name, ID, state or reference" value={q} onChange={e=>setQ(e.target.value)} style={{flex:"1 1 230px"}}/><select aria-label="Applicant filter" value={filter} onChange={e=>setFilter(e.target.value)}><option value="open">Active applicants</option><option value="all">All applicants</option><option value="missing">Missing / unknown passes</option><option value="ready">Ready</option><option value="blocked">Blocked</option></select></div>
      {tab===0?<><h2>Applicant scoring & alliance placement</h2><p className="muted">Readiness score: profile completeness 20, pass progress 30, power cap or reserved invitation 25, alliance assignment 15, invitation reserved/sent/used 10. Recommendations are independent suggestions based on current open spaces, not reservations or approvals. Groups require manual review.</p>
      <Table heads={["Applicant","Score / 100","Power (M)","Readiness","Recommended placement"]}>{[...filtered].sort((a,b)=>(score(b)??-1)-(score(a)??-1)).map(r=><tr key={r.id}><td><Person r={r}/></td><td><b>{score(r)??"—"}</b></td><td>{r.power_millions??"—"}</td><td>{READINESS_LABEL[r.readiness]??r.readiness}</td><td>{placement(r,caps)}</td></tr>)}</Table></>:<><h2>Transfer readiness & passes</h2><p className="muted">Edit owned and required passes together, then save. Missing values remain unknown; shortfall totals only include known values.</p><Table heads={["Applicant","Readiness / status","Owned / required","Still needed","Missing information","Invitation"]}>{filtered.map(r=><tr key={r.id}><td><Person r={r}/></td><td>{READINESS_LABEL[r.readiness]??r.readiness}<br/><Status v={r.status}/></td><td><PassEditor r={r} refresh={refresh} reportError={setErr}/></td><td>{gap(r)??"Unknown"}</td><td>{r.missing_fields?.join(", ")||"—"}</td><td>{r.invitation_stage}</td></tr>)}</Table></>}
      {!filtered.length&&<p className="muted">No matching applicants in this cycle.</p>}</>}
    {tab===2&&<><h2>Farm-to-main account links</h2><p className="muted">Select two existing applicant Gamer IDs to confirm a farm relationship. Links persist across cycles; they do not change applicant status, alliance placement, or required passes.</p>
      <div style={{display:"flex",gap:12,alignItems:"end",flexWrap:"wrap"}}><label>Farm account<select value={farm} onChange={e=>setFarm(e.target.value)}><option value="">Select farm</option>{idRows.filter(([id])=>!links.some(l=>l.farm_player_id===id||l.main_player_id===id)).map(([id,r])=><option key={id} value={id}>{person(r)}</option>)}</select></label><label>Main account<select value={main} onChange={e=>setMain(e.target.value)}><option value="">Select main</option>{idRows.filter(([id])=>id!==farm&&!links.some(l=>l.farm_player_id===id)).map(([id,r])=><option key={id} value={id}>{person(r)}</option>)}</select></label><button disabled={busy||!farm||!main||farm===main} onClick={linkFarm}>Link accounts</button></div>
      <h3>All confirmed links</h3><Table heads={["Farm","Main","Action"]}>{links.map(l=><tr key={l.farm_player_id}><td>{labels.get(l.farm_player_id)??l.farm_player_id}</td><td>{labels.get(l.main_player_id)??l.main_player_id}</td><td><button className="secondary" disabled={busy} onClick={()=>unlink(l.farm_player_id)}>Unlink</button></td></tr>)}</Table>{!links.length&&<p className="muted">No confirmed farm links yet.</p>}</>}
    {tab===3&&<><h2>Duplicate applicant detection</h2><p className="muted">Checks this cycle for matching normalized Gamer IDs and possible same-name/same-state applicants. A match is a review flag, not proof of a duplicate; nothing is merged or deleted automatically.</p><Table heads={["Flag","Applications to review"]}>{duplicates(rows).map(([k,rs])=><tr key={k}><td>{k.startsWith("Gamer ID")?"Matching Gamer ID":"Possible name/state match"}<br/><small>{k}</small></td><td>{rs.map(r=><div key={r.id}><Person r={r}/> · <Status v={r.status}/></div>)}</td></tr>)}</Table>{!duplicates(rows).length&&<p className="muted">No duplicate flags in this cycle.</p>}</>}
    {tab===4&&<><h2>Recruitment reports</h2><button className="secondary" onClick={download}>Export report (JSON dataset)</button><div style={{display:"flex",gap:10,flexWrap:"wrap",margin:"12px 0"}}><Stat label="Total applications" n={report.total}/><Stat label="Approved" n={report.approved}/><Stat label="Known pass shortfall" n={report.known_pass_shortfall}/><Stat label="Unknown pass counts" n={report.unknown_passes}/></div>
      <h3>Application status</h3><Table heads={["Status","Count"]}>{Object.entries(report.statuses).map(([s,n])=><tr key={s}><td><Status v={s}/></td><td>{n}</td></tr>)}</Table><h3>Alliance demand & capacity</h3><Table heads={["Alliance","Accepting","Preferred","Assigned (active)","Open spaces"]}>{report.alliances.map(a=><tr key={a.tag}><td>{a.tag}</td><td>{a.accepting?"Yes":"No"}</td><td>{a.preferred_active}</td><td>{a.assigned_active}</td><td>{a.open_spaces}</td></tr>)}</Table><h3>Recruitment source states</h3><Table heads={["Origin state","Applicants"]}>{report.origin_states.map(a=><tr key={a.state??"unknown"}><td>{a.state??"Unknown"}</td><td>{a.applicants}</td></tr>)}</Table></>}
    </section>}
  </>;
}
