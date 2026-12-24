import { useEffect, useRef, useState, type ReactNode } from "react";
import { analyticsRequest } from "../../lib/analytics";
import { errText } from "../../lib/supabase";
import { ErrorLine } from "../../components/ui";
import { ScoutingSnapshots } from "./ScoutingSnapshots";
import { scoutRecordKey, type ScoutRecord } from "../../lib/scoutDataset";

type Item=Record<string,any>;
type Snap={stateId:number;data?:Item;rows?:Item[];fetchedAt:string;source:string};
type Result={snap?:Snap;error?:string};
type Section="compare"|"rankings"|"alliances"|"players"|"history"|"facilities";
const HOME=3915;
const sections:[Section,string][]=[["compare","State comparison"],["rankings","Top 100 comparison"],["alliances","Enemy alliances"],["players","Enemy players"],["history","SvS history"],["facilities","Facilities"]];
const categories:[string,string][]=[["personal_power","Chief power"],["kills","Kills"],["furnace","Furnace"],["alliance_power","Alliance power"],["alliance_kills","Alliance kills"],["troop_power","Troop power"],["building_power","Building power"],["research_power","Research power"],["hero_total","Hero total"],["hero_no_equip","Hero power"],["hero_equip","Hero gear"],["chief_gear","Chief gear"],["chief_charm","Chief charms"],["pet_power","Pet power"],["migrant_score","Migration score"],["master_power","Expert power"]];
const metrics:[string,string][]=[["Tracked players","player_count"],["Active (30 days)","active_30d"],["Active (7 days)","active_7d"],["Alliances","alliance_count"],["State power","power"],["Power gained (7 days)","power_gain_7d"],["Power rank","power_rank"],["Activity rank","activity_rank"],["Kills","kills"],["Alliance power","alliance_power"],["Troop power","troop_power"],["Building power","building_power"],["Research power","research_power"],["Hero total","hero_total"],["Chief gear power","chief_gear_power"],["Chief charm power","chief_charm_power"],["Pet power","pet_power"],["Expert power","master_power"]];
const fmt=(v:unknown)=>v==null||v===""?"—":typeof v==="number"?v.toLocaleString("en-US"):String(v);
const rows=(v:unknown):Item[]=>Array.isArray(v)?v:[];
function Stamp({result,state}:{result?:Result;state:number}){return <>{result?.error&&<p className="err" role="alert">State {state}: {result.error}</p>}{result?.snap&&<p className="muted">State {state} · Retrieved {new Date(result.snap.fetchedAt).toLocaleString()} · {result.snap.source}</p>}</>}
const sum=(v:Item[]|undefined)=>v?.length? v.reduce((n,r)=>n+Number(r.score),0):null;
export function SvSScouting({renderRoster,renderProfile,renderPower}:{renderRoster:(d:Item,onPick:(id:string)=>void)=>ReactNode;renderProfile:(d:Item)=>ReactNode;renderPower:(d:Item)=>ReactNode}){
  const [draft,setDraft]=useState("");const [enemy,setEnemy]=useState<number|null>(null);
  const [section,setSection]=useState<Section>("compare");const [category,setCategory]=useState("personal_power");
  const [home,setHome]=useState<Result>();const [opponent,setOpponent]=useState<Result>();const [detail,setDetail]=useState<Result>();const [power,setPower]=useState<Result>();
  const [tag,setTag]=useState("");const [id,setId]=useState("");const [search,setSearch]=useState("");const [busy,setBusy]=useState(false);const [err,setErr]=useState("");const seq=useRef(0);
  const [records,setRecords]=useState<ScoutRecord[]>([]);
  const [collecting,setCollecting]=useState(false);const [progress,setProgress]=useState("");
  const collectionEpoch=useRef(0);const activeEnemy=useRef<number|null>(null);
  useEffect(()=>()=>{seq.current++;collectionEpoch.current++;activeEnemy.current=null;},[]);
  const valid=/^[1-9][0-9]{0,5}$/.test(draft.trim())&&Number(draft.trim())!==HOME;
  function clear(){seq.current++;setHome(undefined);setOpponent(undefined);setDetail(undefined);setPower(undefined);setErr("");setSearch("");setBusy(false);}
  async function get(state:number,board:string,params:Item={}):Promise<Result>{
    const epoch=collectionEpoch.current;
    try{const snap=await analyticsRequest<Snap>({board,state,...params});if(snap?.stateId!==state||!snap.fetchedAt)throw new Error("State mismatch or incomplete response.");
      if(epoch===collectionEpoch.current && (state===HOME||state===activeEnemy.current) && activeEnemy.current!==null){
        const record:ScoutRecord={...snap,board,...(board==="scout_rank"?{category:String(params.category)}:board==="scout_roster"?{tag:String(params.tag)}:board==="scout_player"||board==="scout_power"?{id:String(params.id)}:{})};
        setRecords(prev=>{const key=scoutRecordKey(record);const old=prev.find(r=>scoutRecordKey(r)===key);return old&&Date.parse(old.fetchedAt)>Date.parse(record.fetchedAt)?prev:[...prev.filter(r=>scoutRecordKey(r)!==key),record];});
      }
      return {snap};
    }catch(e){return {error:errText(e)};}
  }
  async function collectCore(){
    if(!enemy||collecting||busy)return;
    const captured=enemy,epoch=collectionEpoch.current;
    setCollecting(true);setErr("");setProgress("Starting core collection…");
    const tasks=[HOME,captured].flatMap(state=>[
      ...["scout_overview","scout_history","scout_facilities"].map(board=>({state,board,params:{}})),
      ...categories.map(([category])=>({state,board:"scout_rank",params:{category}}))
    ]);
    let done=0,failed=0,stop=false;
    for(let i=0;i<tasks.length&&!stop;i+=3){
      if(epoch!==collectionEpoch.current)return;
      const result=await Promise.all(tasks.slice(i,i+3).map(t=>get(t.state,t.board,t.params)));
      if(epoch!==collectionEpoch.current)return;
      done+=result.length;failed+=result.filter(r=>r.error).length;
      stop=result.some(r=>r.error&&/limit reached|sign.in|session expired|access|restricted/i.test(r.error));
      setProgress("Collecting "+done+" / "+tasks.length+" requests ("+failed+" unavailable) …");
    }
    if(epoch===collectionEpoch.current){setCollecting(false);setProgress("Core collection finished: "+(done-failed)+" successful, "+failed+" unavailable, "+(tasks.length-done)+" not attempted. Earlier collected records retain their original timestamps.");}
  }
  async function run(state:number,view:Section,rank=category){const request=++seq.current;setBusy(true);setErr("");setHome(undefined);setOpponent(undefined);setDetail(undefined);setPower(undefined);
    const board=view==="compare"?"scout_overview":view==="history"?"scout_history":view==="facilities"?"scout_facilities":"scout_rank";
    const params={category:view==="alliances"?"alliance_power":view==="players"?"personal_power":rank};
    const compare=["compare","rankings","history"].includes(view);
    // Independent responses retain useful results when one state is unavailable.
    await Promise.all([get(state,board,params).then(r=>{if(seq.current===request)setOpponent(r);}),...(compare?[get(HOME,board,params).then(r=>{if(seq.current===request)setHome(r);})]:[])]);
    if(seq.current===request)setBusy(false);
  }
  function select(state:number){if(collecting)return;if(activeEnemy.current!==state){collectionEpoch.current++;activeEnemy.current=state;setRecords([]);setProgress("");}clear();setEnemy(state);setTag("");setId("");setSection("compare");void run(state,"compare");}
  function change(view:Section){clear();setSection(view);if(enemy)void run(enemy,view);}
  async function lookup(state:number,kind:"scout_roster"|"scout_player"|"scout_power",value:string){const request=++seq.current;setBusy(true);setErr("");if(kind==="scout_power")setPower(undefined);else{setDetail(undefined);setPower(undefined);}
    const result=await get(state,kind,kind==="scout_roster"?{tag:value}:{id:value});
    if(seq.current===request){if(kind==="scout_power")setPower(result);else setDetail(result);setBusy(false);}
  }
  function pickPlayer(value:string){if(!enemy)return;clear();setSection("players");setId(value);void lookup(enemy,"scout_player",value);}
  function pickAlliance(value:string){if(!enemy)return;setTag(value);void lookup(enemy,"scout_roster",value);}
  const rankedHome=home?.snap?.rows;const rankedEnemy=opponent?.snap?.rows;
  const h=home?.snap?.data;const e=opponent?.snap?.data;const allianceRank=category.startsWith("alliance_");
  const rankName=(category:string)=>categories.find(([k])=>k===category)?.[1]??category;
  function rankTable(data:Item[]|undefined,state:number,isAlliance:boolean,clickable:boolean){const filtered=(data??[]).filter(r=>[r.name,r.id,r.tag].map(fmt).join(" ").toLowerCase().includes(search.trim().toLowerCase()));return <div style={{overflowX:"auto"}}><table className="simple"><thead><tr><th>Rank</th><th>{isAlliance?"Alliance":"Player"}</th><th>{isAlliance?"Tag":"Gamer ID"}</th><th>Score</th></tr></thead><tbody>{filtered.map((r,i)=>{const value=isAlliance?r.tag:r.id;return <tr key={i}><td>{fmt(r.rank)}</td><td>{clickable&&value?<button className="secondary" disabled={busy||collecting} onClick={()=>{if(isAlliance){clear();setSection("alliances");pickAlliance(String(value));}else pickPlayer(String(value));}}>{fmt(r.name)}</button>:fmt(r.name)}</td><td>{fmt(value)}</td><td>{fmt(r.score)}</td></tr>;})}</tbody></table>{!filtered.length&&<p className="muted">No matching records for State {state}.</p>}</div>;}
  function historyTable(data:Item|undefined,state:number){return <div className="card"><h2>State {state} — SvS record</h2><div className="stats">{([["Prep wins",data?.prep_won],["Prep losses",data?.prep_lost],["Castle wins",data?.castle_won],["Castle losses",data?.castle_lost],["Castle held",data?.castle_held]] as [string,unknown][]).map(([k,v])=><div className="stat" key={k}><b>{fmt(v)}</b><span>{k}</span></div>)}</div><div style={{overflowX:"auto"}}><table className="simple"><thead><tr>{["Date","Opponent","Prep","Castle","Prep score","Opponent score"].map(x=><th key={x}>{x}</th>)}</tr></thead><tbody>{rows(data?.svs).map((r,i)=><tr key={i}><td>{fmt(r.date?String(r.date).slice(0,10):null)}</td><td>{fmt(r.opponent)}</td><td>{fmt(r.prep)}</td><td>{r.pending?"Pending":fmt(r.castle)}</td><td>{fmt(r.prep_score)}</td><td>{fmt(r.opponent_prep_score)}</td></tr>)}</tbody></table></div>{!rows(data?.svs).length&&<p className="muted">No historical rows returned.</p>}</div>}
  const selectedDetail=detail?.snap?.data;const selectedPower=power?.snap?.data;
  return <>
    <div className="card"><h2>SvS Scouting</h2><p className="muted">Owner and active site admins only. Enter an opponent to scout; State 3915 remains your home comparison.</p>
      <form onSubmit={event=>{event.preventDefault();if(valid&&!collecting)select(Number(draft.trim()));}}><div className="row" style={{alignItems:"end",flexWrap:"wrap"}}><label>Home state<input value="3915" readOnly/></label><label>Enemy state<input value={draft} onChange={event=>setDraft(event.target.value)} inputMode="numeric" maxLength={6} placeholder="Enter state number"/></label><button disabled={!valid||collecting} type="submit">Load opponent</button></div></form>
      {enemy&&<p><b>Active opponent: State {enemy}</b> <span className="muted">· Manual selection, not an automatically confirmed SvS matchup. Selecting a different opponent starts a new unsaved collection.</span></p>}
    </div>
    {enemy&&<>
      <ScoutingSnapshots key={enemy} enemy={enemy} records={records} collecting={collecting||busy} onCollect={()=>void collectCore()}/>
      {progress&&<p role="status" className="muted">{progress}</p>}
      <div className="card"><div className="row" style={{flexWrap:"wrap"}}>{sections.map(([key,label])=><button key={key} className={section===key?"":"secondary"} disabled={collecting} onClick={()=>change(key)}>{label}</button>)}<button className="secondary" disabled={busy} onClick={()=>void run(enemy,section)}>Refresh view</button></div><p className="muted">Provider data may be cached, hidden or incomplete. No automatic bulk lookups or live prep scores.</p>{busy&&<p role="status">Loading scouting data…</p>}<ErrorLine e={err}/></div>
      {section==="compare"&&<div className="card"><h2>3915 vs {enemy}</h2><Stamp result={home} state={HOME}/><Stamp result={opponent} state={enemy}/><div style={{overflowX:"auto"}}><table className="simple"><thead><tr><th>Metric</th><th>3915</th><th>{enemy}</th><th>Enemy − home</th></tr></thead><tbody>{metrics.map(([label,k])=>{const a=h?.[k],b=e?.[k];return <tr key={k}><td>{label}</td><td>{fmt(a)}</td><td>{fmt(b)}</td><td>{typeof a==="number"&&typeof b==="number"?fmt(b-a):"—"}</td></tr>;})}</tbody></table></div><p className="muted">Active counts are estimated from player growth, not online status. Lower rank numbers are stronger. Missing values are not zero.</p></div>}
      {section==="rankings"&&<><div className="card"><h2>Top 100 comparison</h2><div className="row"><label>Ranking category<select value={category} disabled={collecting} onChange={event=>{const value=event.target.value;setCategory(value);void run(enemy,"rankings",value);}}>{categories.map(([k,v])=><option key={k} value={k}>{v}</option>)}</select></label><label>Search ranking<input value={search} onChange={event=>setSearch(event.target.value)} placeholder="Name, ID or alliance tag"/></label></div><p className="muted">Same ranking category for both states. Counts reflect returned records, not the complete population.</p>{category!=="furnace"&&<div className="stats"><div className="stat"><b>{fmt(sum(rankedHome))}</b><span>3915 · {rankName(category)} sum ({rankedHome?.length??0})</span></div><div className="stat"><b>{fmt(sum(rankedEnemy))}</b><span>{enemy} · {rankName(category)} sum ({rankedEnemy?.length??0})</span></div></div>}</div>
       <div style={{display:"grid",gridTemplateColumns:"repeat(auto-fit,minmax(min(100%,380px),1fr))",gap:12}}><div className="card"><h2>State 3915</h2><Stamp result={home} state={HOME}/>{rankTable(rankedHome,HOME,allianceRank,false)}</div><div className="card"><h2>State {enemy}</h2><Stamp result={opponent} state={enemy}/>{rankTable(rankedEnemy,enemy,allianceRank,true)}</div></div></>}
      {section==="alliances"&&<><div className="card"><h2>Enemy alliance roster</h2><form onSubmit={event=>{event.preventDefault();if(/^[A-Za-z0-9]{1,8}$/.test(tag.trim()))pickAlliance(tag.trim());}}><div className="row"><label>Exact alliance tag<input value={tag} onChange={event=>setTag(event.target.value)} maxLength={8}/></label><button disabled={busy||collecting||!/^[A-Za-z0-9]{1,8}$/.test(tag.trim())}>Load roster</button></div></form><Stamp result={detail} state={enemy}/></div>{selectedDetail&&renderRoster(selectedDetail,pickPlayer)}<details className="card" open={!detail}><summary><b>Top 100 enemy alliances</b></summary><Stamp result={opponent} state={enemy}/><label>Search<input value={search} onChange={event=>setSearch(event.target.value)} placeholder="Alliance name or tag"/></label>{rankTable(rankedEnemy,enemy,true,true)}</details></>}
      {section==="players"&&<><div className="card"><h2>Enemy player intelligence</h2><form onSubmit={event=>{event.preventDefault();if(/^[1-9][0-9]{0,19}$/.test(id.trim()))void lookup(enemy,"scout_player",id.trim());}}><div className="row"><label>Gamer ID<input inputMode="numeric" value={id} onChange={event=>setId(event.target.value)} maxLength={20}/></label><button disabled={busy||!/^[1-9][0-9]{0,19}$/.test(id.trim())}>Load profile</button><button type="button" className="secondary" disabled={busy||!/^[1-9][0-9]{0,19}$/.test(id.trim())} onClick={()=>{setDetail(undefined);void lookup(enemy,"scout_power",id.trim());}}>Load power breakdown</button></div></form><Stamp result={detail} state={enemy}/><Stamp result={power} state={enemy}/></div>{selectedDetail&&renderProfile(selectedDetail)}{selectedPower&&renderPower(selectedPower)}<details className="card" open={!detail&&!power}><summary><b>Top 100 enemy players</b></summary><Stamp result={opponent} state={enemy}/><label>Search<input value={search} onChange={event=>setSearch(event.target.value)} placeholder="Name or Gamer ID"/></label>{rankTable(rankedEnemy,enemy,false,true)}</details></>}
      {section==="history"&&<><Stamp result={home} state={HOME}/><Stamp result={opponent} state={enemy}/>{historyTable(h,HOME)}{historyTable(e,enemy)}<p className="muted">Historical scores only, where recorded by the provider.</p></>}
      {section==="facilities"&&<div className="card"><h2>State {enemy} — Facilities</h2><Stamp result={opponent} state={enemy}/><label>Search facility or alliance<input value={search} onChange={event=>setSearch(event.target.value)}/></label><div style={{overflowX:"auto"}}><table className="simple"><thead><tr>{["Facility","Owner","Status","Buff","Coordinates","Reported timer (UTC)"].map(k=><th key={k}>{k}</th>)}</tr></thead><tbody>{rows(e?.facilities).filter(f=>[f.name,f.owner?.abbr,f.owner?.name].map(fmt).join(" ").toLowerCase().includes(search.toLowerCase())).map((f,i)=><tr key={f.facility_id??i}><td>{fmt(f.name)}</td><td>{fmt(f.owner?.abbr??f.owner?.name)}</td><td>{fmt(f.state)}{!f.verified?" · Unverified":""}</td><td>{fmt(f.buff?.name)} {f.buff?.pct==null?"":fmt(f.buff.pct)+"%"}</td><td>{fmt(f.x)}, {fmt(f.y)}</td><td>{Number(f.end_time)>0?new Date(Number(f.end_time)*1000).toISOString().replace("T"," ").slice(0,16):"—"}</td></tr>)}</tbody></table></div><p className="muted">Timers are provider snapshots; refresh to confirm elapsed or unverified ownership.</p></div>}
    </>}
  </>;
}
