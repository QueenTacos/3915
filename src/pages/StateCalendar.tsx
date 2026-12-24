import { useCallback,useEffect,useMemo,useState } from "react";
import { Link } from "react-router-dom";
import { Layout,ErrorLine,Modal } from "../components/ui";
import { useAuth } from "../lib/auth";
import { supabase,rpc,errText } from "../lib/supabase";
import { categories,colors,expand,dateKey,timeLabel,stamp,countdown,ics,DAY,type CalendarItem,type EventRow,type SvsEvent,type SvsDay } from "../lib/stateCalendar";

type Pair={paired:boolean;last_poll:string|null};
type Opt={source_key:string;reminder_minutes:number[]};
const blank=()=>({title:"",category:"State event",start:"",end:"",deadline:"",repeat:0,until:"",details:"",signup:"",offsets:[] as number[]});
const toInput=(s:string|null)=>s?new Date(s).toISOString().slice(0,16):"";
const parseUTC=(s:string)=>s?new Date(s+"Z").toISOString():null;
const calendarDay=(key:string)=>Date.parse(key+"T00:00:00Z");
const shiftKey=(s:string,d:number)=>dateKey(calendarDay(s)+d*DAY,true);
const formatKey=(s:string,opts:Intl.DateTimeFormatOptions)=>new Intl.DateTimeFormat(undefined,{...opts,timeZone:"UTC"}).format(calendarDay(s));
async function pages<T>(f:(a:number,b:number)=>PromiseLike<{data:unknown;error:{message:string}|null}>){
 const out:T[]=[];for(let i=0;;i+=500){const {data,error}=await f(i,i+499);if(error)throw error;const rows=(data??[]) as T[];out.push(...rows);if(rows.length<500)return out;}
}
function Offsets({value,onChange}:{value:number[];onChange:(v:number[])=>void}){
 return <div style={{display:"flex",gap:12,flexWrap:"wrap"}}>{[60,30,15,0].map(m=><label key={m} style={{display:"flex",alignItems:"center",gap:5,margin:0}}><input type="checkbox" checked={value.includes(m)} onChange={e=>onChange(e.target.checked?[...value,m]:value.filter(x=>x!==m))}/>{m?m+" min before":"At start"}</label>)}</div>;
}
export default function StateCalendar(){
 const {isAdmin,isOwner}=useAuth();
 const [rows,setRows]=useState<EventRow[]>([]),[svs,setSvs]=useState<SvsEvent[]>([]),[days,setDays]=useState<SvsDay[]>([]),[opts,setOpts]=useState<Opt[]>([]);
 const [now,setNow]=useState(Date.now()),[utc,setUTC]=useState(true),[view,setView]=useState("month"),[focus,setFocus]=useState(dateKey(Date.now(),true));
 const [category,setCategory]=useState("all"),[search,setSearch]=useState(""),[err,setErr]=useState(""),[loading,setLoading]=useState(true),[loaded,setLoaded]=useState(false);
 const [selected,setSelected]=useState<CalendarItem|null>(null),[edit,setEdit]=useState<EventRow|null|undefined>(undefined),[form,setForm]=useState(blank),[busy,setBusy]=useState(false);
 const [pair,setPair]=useState<Pair|null>(null),[token,setToken]=useState(""),[svsOffsets,setSvsOffsets]=useState<number[]>([]);
 const refresh=useCallback(async()=>{
 setLoading(true);setErr("");
 try {
   const [a,b,c,d]=await Promise.all([
     pages<EventRow>((f,t)=>supabase.from("state_calendar_events").select("*").order("starts_at").order("id").range(f,t)),
     pages<SvsEvent>((f,t)=>supabase.from("svs_events").select("id,title,status,prep_starts_at,battle_starts_at,ends_at,opponent_state").order("id").range(f,t)),
     pages<SvsDay>((f,t)=>supabase.from("svs_event_days").select("id,event_id,day_number,title,starts_at,ends_at").order("id").range(f,t)),
     pages<Opt>((f,t)=>supabase.from("state_calendar_svs_reminders").select("*").order("source_key").range(f,t))]);
   setRows(a);setSvs(b);setDays(c);setOpts(d);setLoaded(true);
   if(isAdmin){try{setPair(await rpc<Pair>("state_calendar_greg_status"));}catch{setPair(null);}}
 }catch(e){setErr(errText(e));setLoaded(false);}finally{setLoading(false);}
 },[isAdmin]);
 useEffect(()=>{void refresh();const id=setInterval(()=>void refresh(),60000);return()=>clearInterval(id);},[refresh]);
 useEffect(()=>{const id=setInterval(()=>setNow(Date.now()),1000);return()=>clearInterval(id);},[]);
 const items=useMemo(()=>expand(rows,svs,days,Object.fromEntries(opts.map(o=>[o.source_key,o.reminder_minutes]))),[rows,svs,days,opts]);
 const filtered=useMemo(()=>items.filter(i=>(category==="all"||i.category===category)&&(i.title+" "+i.details).toLowerCase().includes(search.trim().toLowerCase())),[items,category,search]);
 const next=filtered.filter(i=>!i.historical&&i.start>now).slice(0,3);
 const upcoming=filtered.filter(i=>!i.historical&&(i.start>=now||(i.end??0)>now));
 const busyText=busy?"Saving…":"Save event";
 const field=(key:keyof ReturnType<typeof blank>,value:string|number|number[])=>setForm(f=>({...f,[key]:value}));
 function openEdit(row:EventRow|null){
   setSelected(null);setErr("");setEdit(row);
   setForm(row?{title:row.title,category:row.category,start:toInput(row.starts_at),end:toInput(row.ends_at),deadline:toInput(row.registration_closes_at),repeat:row.repeat_every_days,until:toInput(row.repeat_until),details:row.details,signup:row.signup_url??"",offsets:row.reminder_minutes??[]}:{...blank(),start:focus+"T12:00"});
 }
 async function saveEvent(){
   setBusy(true);setErr("");
   try {
     const value={title:form.title.trim(),category:form.category,starts_at:parseUTC(form.start),ends_at:parseUTC(form.end),registration_closes_at:parseUTC(form.deadline),repeat_every_days:form.repeat,repeat_until:form.repeat?parseUTC(form.until):null,details:form.details.trim(),signup_url:form.signup.trim()||null,reminder_minutes:form.offsets};
     if(!value.title||!value.starts_at)throw new Error("Title and start time are required.");
     if(form.repeat&&!value.repeat_until)throw new Error("Recurring events need a final occurrence date.");
     const q=edit?supabase.from("state_calendar_events").update(value).eq("id",edit.id).select("id").single():supabase.from("state_calendar_events").insert(value).select("id").single();
     const {error}=await q;if(error)throw error;setEdit(undefined);await refresh();
   }catch(e){setErr(errText(e));}finally{setBusy(false);}
 }
 async function remove(row:EventRow){
   if(!window.confirm("Delete this event and all its recurring occurrences?"))return;
   setBusy(true);setErr("");try{const {error}=await supabase.from("state_calendar_events").delete().eq("id",row.id).select("id").single();if(error)throw error;setEdit(undefined);setSelected(null);await refresh();}catch(e){setErr(errText(e));}finally{setBusy(false);}
 }
 async function saveSvs(){
   if(!selected)return;setBusy(true);setErr("");
   try{const {error}=await supabase.from("state_calendar_svs_reminders").upsert({source_key:selected.sourceKey,reminder_minutes:svsOffsets});if(error)throw error;setSelected(null);await refresh();}catch(e){setErr(errText(e));}finally{setBusy(false);}
 }
 async function pairGreg(){
   if(!window.confirm("Create a new Greg calendar pairing token? Previous calendar tokens will stop working."))return;
   setBusy(true);setErr("");setToken("");
   try{
     const raw=Array.from(crypto.getRandomValues(new Uint8Array(32)),b=>b.toString(16).padStart(2,"0")).join("");
     const hash=Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256",new TextEncoder().encode(raw))),b=>b.toString(16).padStart(2,"0")).join("");
     await rpc("state_calendar_pair_greg",{p_token_hash:hash});setToken(raw);setPair({paired:true,last_poll:null});
   }catch(e){setErr(errText(e));}finally{setBusy(false);}
 }
 function exportCalendar(items:CalendarItem[]){
   const url=URL.createObjectURL(new Blob([ics(items,now)],{type:"text/calendar;charset=utf-8"}));const a=document.createElement("a");a.href=url;a.download="state-3915-events.ics";a.click();setTimeout(()=>URL.revokeObjectURL(url),1000);
 }
 function selectItem(item:CalendarItem){setErr("");setSelected(item);setSvsOffsets(item.offsets);}
 const first=focus.slice(0,7)+"-01",startMonth=calendarDay(first),monthStart=shiftKey(first,-new Date(startMonth).getUTCDay());
 const weekStart=shiftKey(focus,-new Date(calendarDay(focus)).getUTCDay());
 const gridStart=view==="week"?weekStart:monthStart;
 const dayCount=view==="week"?7:42;
 const dates=Array.from({length:dayCount},(_,i)=>shiftKey(gridStart,i));
 const move=(direction:number)=>{
   if(view==="week")setFocus(shiftKey(focus,direction*7));
   else {const d=new Date(startMonth);d.setUTCMonth(d.getUTCMonth()+direction);setFocus(dateKey(+d,true));}
 };
 const dot=(i:CalendarItem)=><span aria-hidden="true" style={{background:colors[i.category]??colors.Other,width:8,height:8,borderRadius:99,display:"inline-block",flexShrink:0}}/>;
 const itemRow=(i:CalendarItem)=><button key={i.key} className="secondary" onClick={()=>selectItem(i)} style={{display:"flex",textAlign:"left",width:"100%",alignItems:"center",gap:10,margin:"5px 0",padding:"10px 12px",whiteSpace:"normal"}}>{dot(i)}<span style={{flex:1,minWidth:0,overflowWrap:"anywhere"}}><b>{i.title}</b><br/><small>{stamp(i.start,utc)}</small></span><span style={{fontVariantNumeric:"tabular-nums",fontSize:12}}>{countdown(i,now)}</span></button>;
 return <Layout wide><div style={{display:"flex",alignItems:"start",justifyContent:"space-between",gap:10,flexWrap:"wrap"}}><div><h1 style={{marginBottom:4}}>State Event Calendar</h1><p className="muted" style={{marginTop:0}}>State 3915 · {utc?"Game time (UTC)":"Your local time"}</p></div><div style={{display:"flex",gap:8,flexWrap:"wrap"}}>{isAdmin&&<button onClick={()=>openEdit(null)}>+ Add event</button>}<button className="secondary" disabled={!loaded} onClick={()=>exportCalendar(upcoming.filter(i=>i.start<now+90*DAY))}>Export next 90 days (.ics)</button><button className="secondary" onClick={()=>void refresh()} disabled={loading}>{loading?"Refreshing…":"Refresh"}</button></div></div>
 <ErrorLine e={err}/>
 {!loaded?<p className="muted">{loading?"Loading calendar…":"Calendar could not load. Refresh to retry."}</p>:<>
 <div style={{display:"grid",gridTemplateColumns:"repeat(auto-fit,minmax(210px,1fr))",gap:12,margin:"12px 0 20px"}}>{next.map(i=><button key={i.key} className="card" style={{textAlign:"left",borderLeft:"3px solid "+colors[i.category],color:"inherit",whiteSpace:"normal",padding:16}} onClick={()=>selectItem(i)}><small className="muted">{i.category} · {stamp(i.start,utc)}</small><h3 style={{margin:"8px 0"}}>{i.title}</h3><b style={{fontSize:22,fontVariantNumeric:"tabular-nums"}}>{countdown(i,now)}</b></button>)}{!next.length&&<p className="muted">No upcoming matching events.</p>}</div>
 <div className="card" style={{padding:12}}>
 <div style={{display:"flex",gap:8,flexWrap:"wrap",alignItems:"center",marginBottom:12}}><div style={{display:"flex",gap:5}}>{["month","week","upcoming"].map(v=><button key={v} className={v===view?"":"secondary"} onClick={()=>setView(v)} aria-pressed={view===v}>{v[0].toUpperCase()+v.slice(1)}</button>)}</div><select aria-label="Time zone" value={utc?"utc":"local"} onChange={e=>{setUTC(e.target.value==="utc");setFocus(dateKey(now,e.target.value==="utc"));}} style={{width:"auto"}}><option value="utc">UTC</option><option value="local">Local time</option></select><select aria-label="Event category" value={category} onChange={e=>setCategory(e.target.value)} style={{width:"auto"}}><option value="all">All categories</option>{["SvS",...categories].map(c=><option key={c}>{c}</option>)}</select><input aria-label="Search events" placeholder="Search events" value={search} onChange={e=>setSearch(e.target.value)} style={{flex:"1 1 130px",minWidth:0}}/></div>
 {view==="upcoming"?<div>{upcoming.slice(0,150).map(itemRow)}{!upcoming.length&&<p className="muted">No upcoming events scheduled.</p>}{upcoming.length>150&&<p className="muted">Showing the next 150 matching events.</p>}</div>:<>
 <div style={{display:"flex",alignItems:"center",gap:8,flexWrap:"wrap",margin:"8px 0 12px"}}><button className="secondary" aria-label="Previous period" onClick={()=>move(-1)}>‹</button><h2 style={{margin:0,flex:1,fontSize:20}}>{view==="month"?formatKey(first,{month:"long",year:"numeric"}):formatKey(weekStart,{month:"short",day:"numeric"})+" – "+formatKey(shiftKey(weekStart,6),{month:"short",day:"numeric",year:"numeric"})}</h2><button className="secondary" onClick={()=>setFocus(dateKey(now,utc))}>Today</button><button className="secondary" aria-label="Next period" onClick={()=>move(1)}>›</button></div>
 <div style={{overflowX:"auto"}}><div style={{display:"grid",gridTemplateColumns:"repeat(7,minmax(90px,1fr))",gap:2,minWidth:640}}>{["Sun","Mon","Tue","Wed","Thu","Fri","Sat"].map(d=><small className="muted" style={{textAlign:"center",padding:6}} key={d}>{d}</small>)}{dates.map(day=>{
 const dayItems=filtered.filter(i=>dateKey(i.start,utc)===day);const today=day===dateKey(now,utc),outside=view==="month"&&day.slice(0,7)!==first.slice(0,7);
 return <div key={day} style={{minHeight:view==="month"?105:200,border:"1px solid "+(today?"#38bdf8":"#40516a66"),padding:5,borderRadius:5,opacity:outside?.62:1,overflow:"hidden"}}><div style={{display:"flex",justifyContent:"space-between",alignItems:"center"}}><b style={{color:today?"#38bdf8":undefined}}>{Number(day.slice(-2))}</b>{isAdmin&&<button className="secondary" aria-label={"Add event on "+day} style={{padding:"0 5px",fontSize:12}} onClick={()=>{openEdit(null);setForm(f=>({...f,start:day+"T12:00"}));}}>+</button>}</div>{dayItems.map(i=><button key={i.key} title={i.title} onClick={()=>selectItem(i)} className="secondary" style={{marginTop:4,width:"100%",textAlign:"left",padding:"4px",fontSize:11,display:"block",borderLeft:"3px solid "+colors[i.category],whiteSpace:"normal",overflowWrap:"anywhere"}}>{timeLabel(i.start,utc)} {i.title}</button>)}</div>;
 })}</div></div></>}
 <div style={{display:"flex",gap:12,flexWrap:"wrap",marginTop:12}}>{["SvS",...categories].map(c=><small key={c} className="muted" style={{display:"inline-flex",gap:5,alignItems:"center"}}><span style={{background:colors[c],width:8,height:8,borderRadius:8}}/>{c}</small>)}</div></div>
 {isAdmin&&<section className="card" style={{marginTop:16}}><h2>Discord reminders · Greg</h2><p>{pair?.last_poll?("Last authenticated bot poll: "+stamp(Date.parse(pair.last_poll),true)):pair?.paired?"Paired — waiting for bot connection.":"Not connected yet."}</p><p className="muted">Configure reminders on a state event or an imported SvS entry. Greg posts only to a separately approved state-wide channel, with no role or user pings. Private alliance schedules are not imported. Existing Discord-created reminders remain in Greg's separate reminder list.</p>{isOwner&&<button className="secondary" disabled={busy} onClick={()=>void pairGreg()}>{pair?.paired?"Rotate calendar pairing token":"Create calendar pairing token"}</button>}{token&&<div style={{marginTop:10}}><p>Copy this one-time token into Greg's Railway variable <code>GREG_STATE_CALENDAR_TOKEN</code>. Do not share it.</p><input aria-label="One-time pairing token" readOnly value={token}/><button className="secondary" onClick={()=>navigator.clipboard.writeText(token).catch(()=>setErr("Copy manually from the field."))}>Copy token</button> <button className="secondary" onClick={()=>setToken("")}>Hide token</button></div>}<p><Link to="/admin/svs">Manage existing SvS schedule →</Link></p></section>}
 </>}
 {selected&&<Modal title={selected.title} onClose={()=>{setSelected(null);setErr("");}}><p>{stamp(selected.start,utc)}{selected.end!==null?" – "+stamp(selected.end,utc):""}</p><b>{countdown(selected,now)}</b>{selected.deadline!==null&&<p>Registration closes: {stamp(selected.deadline,utc)}</p>}{selected.details&&<p style={{whiteSpace:"pre-wrap",overflowWrap:"anywhere"}}>{selected.details}</p>}{selected.signup&&<p><a href={selected.signup} target="_blank" rel="noopener noreferrer">Open Discord signup →</a></p>}<p className="muted">{selected.source==="svs"?"Synced from the existing SvS schedule":selected.row?.repeat_every_days?"Repeating every "+selected.row.repeat_every_days+" days":"State event"}</p><ErrorLine e={err}/><button className="secondary" onClick={()=>exportCalendar([selected])}>Add to personal calendar (.ics)</button>{isAdmin&&selected.row&&<div className="row" style={{marginTop:12}}><button onClick={()=>openEdit(selected.row!)}>Edit event</button><button disabled={busy} className="secondary" onClick={()=>void remove(selected.row!)}>Delete event</button></div>}{isAdmin&&selected.source==="svs"&&!selected.historical&&<div style={{marginTop:12}}><h3>Greg reminders</h3><Offsets value={svsOffsets} onChange={setSvsOffsets}/><button disabled={busy} onClick={()=>void saveSvs()}>Save reminders</button></div>}</Modal>}
 {edit!==undefined&&<Modal title={edit?"Edit state event":"New state event"} onClose={()=>{if(!busy){setEdit(undefined);setErr("");}}}><form onSubmit={e=>{e.preventDefault();void saveEvent();}}><p className="muted">All times below are UTC (game time). Only publish state-wide information.</p><label>Title<input required maxLength={100} value={form.title} onChange={e=>field("title",e.target.value)}/></label><label>Category<select value={form.category} onChange={e=>field("category",e.target.value)}>{categories.map(c=><option key={c}>{c}</option>)}</select></label><label>Starts (UTC)<input required type="datetime-local" value={form.start} onChange={e=>field("start",e.target.value)}/></label><label>Ends (optional)<input type="datetime-local" value={form.end} onChange={e=>field("end",e.target.value)}/></label><label>Registration closes (optional)<input type="datetime-local" value={form.deadline} onChange={e=>field("deadline",e.target.value)}/></label><label>Repeat<select value={form.repeat} onChange={e=>field("repeat",Number(e.target.value))}>{[[0,"Does not repeat"],[1,"Daily"],[2,"Every other day"],[7,"Weekly"],[14,"Every two weeks"],[28,"Every four weeks"]].map(([n,l])=><option key={n} value={n}>{l}</option>)}</select></label>{!!form.repeat&&<label>Repeat until (UTC; within one year)<input required type="datetime-local" value={form.until} onChange={e=>field("until",e.target.value)}/></label>}<label>Event details<textarea maxLength={2000} value={form.details} onChange={e=>field("details",e.target.value)}/></label><label>State-wide Discord signup message URL (optional)<input type="url" placeholder="https://discord.com/channels/…" value={form.signup} onChange={e=>field("signup",e.target.value)}/></label><h3>Greg reminders</h3><Offsets value={form.offsets} onChange={v=>field("offsets",v)}/><p className="muted">Reminders will only post once the bot is paired and a state-wide channel is configured.</p><ErrorLine e={err}/><button type="submit" disabled={busy}>{busyText}</button></form></Modal>}
 </Layout>;
}
