import { createClient } from "jsr:@supabase/supabase-js@2";
const db=createClient(Deno.env.get("SUPABASE_URL")!,Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,{auth:{persistSession:false}});
const table="owner_power_samples";
async function read(path:string){
 const res=await fetch("https://api.whiteoutstats.com/v1"+path,{headers:{Authorization:"Bearer "+Deno.env.get("WHITEOUT_STATS_API_KEY")},signal:AbortSignal.timeout(30000)});
 if(!res.ok)throw Error("provider "+res.status);
 return res.json();
}
async function ranks(state:number){
 const b="personal_power";
 const raw=await read("/states/"+state+"/ranks?limit=100&board="+b);
 const board=raw.boards?.[b]??(Array.isArray(raw.boards)?raw.boards.find((v:any)=>v.key===b||v.board===b):null)??raw.board??raw;
 const list=Array.isArray(board)?board:board.rows??board.ranks??board.entries??board.leaderboard??raw.rows??raw.ranks;
 if(!Array.isArray(list)||list.length<100||Number(raw.kid??raw.state?.kid??(typeof raw.state==="number"?raw.state:state))!==state)throw Error("invalid board");
 const rows=list.slice(0,100).map((p:any,i:number)=>{
  if(!/^[1-9]\d*$/.test(String(p.chief_id))||!p.nick_name||Number(p.kid??state)!==state||Number(p.rank??i+1)!==i+1||!(Number(p.score)>0))throw Error("invalid rank");
  return {id:String(p.chief_id),name:String(p.nick_name),power:Number(p.score)};
 });
 if(new Set(rows.map(p=>p.id)).size!==100)throw Error("duplicate ID");
 return rows;
}
Deno.serve(async req=>{
 const token=req.headers.get("x-worker-token");
 if(req.method!=="POST"||token?.length!==72||!(await db.rpc("verify_power_worker",{p_token:token})).data)return new Response("Denied",{status:403});
 const slot=new Date(Math.floor(Date.now()/21600000)*21600000).toISOString();
 if(Date.parse((await req.json()).slot)!==Date.parse(slot))return new Response("expired",{status:409});
 try{
  const {data,error}=await db.from(table).select("*").eq("slot",slot).order("state_id");
  if(error||!data)throw Error("storage read");
  let failed=false;
  for(const state_id of [4593,4641]){
   if(data.some(s=>s.state_id===state_id))continue;
   const roster=await ranks(state_id).catch(()=>null);
   if(!roster){ failed=true; continue; }
   const ins=await db.from(table).insert({slot,state_id,roster});
   if(ins.error)throw Error("roster insert");
  }
  const row=data.filter(s=>!s.completed_at).sort((a,b)=>a.attempts-b.attempts)[0];
  if(!row && failed)throw Error("invalid board");
  if(!row)return Response.json({rosters:true});
  const second=(row.attempts%2===1 && Object.keys(row.second_half??{}).length<50)||Object.keys(row.first_half??{}).length===50;
  const ids:string[]=row.roster.slice(second?50:0,second?100:50).map((p:any)=>p.id).filter(id=>!(second?row.second_half:row.first_half)?.[id]);
  const result=await read("/players?include=base&wait=20&ids="+ids.join(",")).catch(async error=>{
    if(String(error)!=="Error: provider 429"){
      await db.from(table).update({attempts:row.attempts+1}).eq("slot",slot).eq("state_id",row.state_id).eq("attempts",row.attempts);
    }
    throw error;
  });
  const details:Record<string,unknown>={...(second?row.second_half:row.first_half)};
  for(const wrap of result.players??[]){
   const p=wrap.player??wrap;
   const id=String(p.chief_id??p.fid??wrap.chief_id);
   if(!ids.includes(id)||Number(p.kid)!==row.state_id||wrap.fresh===false)continue;
   details[id]={kills:p.kills??null,furnace:p.furnace_level??null,tag:p.alliance?.abbr??null};
  }
  const count=Object.keys(details).length;
  const done=(count===50 && Object.keys((second?row.first_half:row.second_half)??{}).length===50)||row.attempts>=5;
  const patch={ [second?"second_half":"first_half"]:details,attempts:row.attempts+1,completed_at:done?new Date().toISOString():null };
  const saved=await db.from(table).update(patch).eq("slot",slot).eq("state_id",row.state_id).eq("attempts",row.attempts);
  if(saved.error)throw Error("profile write");
  return Response.json({state:row.state_id,second,count});
 }catch(e){
  const msg=String(e);
  return Response.json({error:/^Error: (provider \d+|invalid board|invalid rank|duplicate ID|storage read|roster insert|missing profiles|profile write)$/.test(msg)?msg:"collection failed"},{status:502});
 }
});