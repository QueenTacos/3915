export type ScoutRow=Record<string,any>;
export type ScoutRecord={stateId:number;board:string;category?:string;tag?:string;id?:string;fetchedAt:string;source:string;data?:ScoutRow;rows?:ScoutRow[]};
export type ScoutDataset={format:"state3915.svs-scout.v1";homeState:3915;enemyState:number;collectedAt:string;records:ScoutRecord[]};
export const HOME_STATE=3915;
export const scoutRecordKey=(r:ScoutRecord)=>JSON.stringify([r.stateId,r.board,r.category??"",r.tag??"",r.id??""]);
const boards=new Set(["scout_overview","scout_rank","scout_roster","scout_player","scout_power","scout_history","scout_facilities"]);
export const isNumber=(v:unknown):v is number=>typeof v==="number"&&Number.isFinite(v);
export const difference=(a:unknown,b:unknown)=>isNumber(a)&&isNumber(b)?b-a:null;
const validRecord=(r:any,enemy:number):r is ScoutRecord=>!!r&&boards.has(r.board)&&(r.stateId===HOME_STATE||r.stateId===enemy)&&typeof r.fetchedAt==="string"&&Number.isFinite(Date.parse(r.fetchedAt))&&typeof r.source==="string"&&(r.data&&typeof r.data==="object"&&!Array.isArray(r.data)||Array.isArray(r.rows));
export function makeDataset(enemy:number,records:ScoutRecord[],now=new Date().toISOString()):ScoutDataset {
  if(!Number.isInteger(enemy)||enemy<1||enemy>999999||enemy===HOME_STATE)throw new Error("Invalid opponent.");
  const latest=new Map<string,ScoutRecord>();
  for(const r of records){if(!validRecord(r,enemy))continue;const key=scoutRecordKey(r);const prev=latest.get(key);if(!prev||Date.parse(r.fetchedAt)>=Date.parse(prev.fetchedAt))latest.set(key,r);}
  if(!latest.size)throw new Error("Collect scouting data first.");
  if(latest.size>500)throw new Error("Dataset exceeds 500 records. Start a new collection.");
  const dataset:ScoutDataset={format:"state3915.svs-scout.v1",homeState:HOME_STATE,enemyState:enemy,collectedAt:now,records:[...latest.values()].sort((a,b)=>scoutRecordKey(a).localeCompare(scoutRecordKey(b)))};
  if(new TextEncoder().encode(JSON.stringify(dataset)).length>4800000)throw new Error("Dataset is too large. Start a smaller collection.");
  return dataset;
}
export function readDataset(value:unknown,enemy:number):ScoutDataset {
  const d=value as ScoutDataset;
  if(!d||d.format!=="state3915.svs-scout.v1"||d.homeState!==3915||d.enemyState!==enemy||!Array.isArray(d.records)||d.records.length<1||d.records.length>500||typeof d.collectedAt!=="string"||!Number.isFinite(Date.parse(d.collectedAt))||!d.records.every(r=>validRecord(r,enemy)))throw new Error("Snapshot data is invalid or has an incompatible format.");
  return d;
}
const idKey=(v:unknown)=>typeof v==="string"&&/^[0-9]+$/.test(v)?v:typeof v==="number"&&Number.isSafeInteger(v)&&v>0?String(v):null;
const rows=(v:unknown):ScoutRow[]=>Array.isArray(v)?v.filter(x=>x&&typeof x==="object"):[];
function indexRows(records:ScoutRow[],key:(r:ScoutRow)=>string|null){const m=new Map<string,ScoutRow>();for(const r of records){const k=key(r);if(k)m.set(k,r);}return m;}
export const stateMetrics:[string,string][]=[["Tracked players","player_count"],["Active (30 days)","active_30d"],["Alliances","alliance_count"],["State power","power"],["7-day power gain","power_gain_7d"],["Kills","kills"],["Alliance power","alliance_power"],["Troop power","troop_power"],["Building power","building_power"],["Research power","research_power"],["Hero total","hero_total"],["Chief gear","chief_gear_power"],["Chief charms","chief_charm_power"],["Pet power","pet_power"],["Expert power","master_power"]];
export function compareDatasets(before:ScoutDataset,after:ScoutDataset){
 if(before.enemyState!==after.enemyState)throw new Error("Select snapshots for the same opponent.");
 const a=new Map(before.records.map(r=>[scoutRecordKey(r),r])), b=new Map(after.records.map(r=>[scoutRecordKey(r),r]));
 const shared=[...a.keys()].filter(k=>b.has(k));
 const metrics=shared.flatMap(k=>{const l=a.get(k)!,r=b.get(k)!;return l.board==="scout_overview"?stateMetrics.map(([label,key])=>({state:l.stateId,label,before:l.data?.[key],after:r.data?.[key],change:difference(l.data?.[key],r.data?.[key])})):[];});
 const rankings=shared.flatMap(k=>{const l=a.get(k)!,r=b.get(k)!;if(l.board!=="scout_rank")return [];
   const key=(p:ScoutRow)=>idKey(p.id)??(l.category?.startsWith("alliance_")&&typeof p.tag==="string"?"tag:"+p.tag:null);
   const old=indexRows(rows(l.rows),key),next=indexRows(rows(r.rows),key);
   const entries=[...new Set([...old.keys(),...next.keys()])].map(id=>{const p=old.get(id),q=next.get(id);return {id,name:q?.name??p?.name??id,oldScore:p?.score,newScore:q?.score,scoreChange:difference(p?.score,q?.score),oldRank:p?.rank,newRank:q?.rank,rankGain:difference(q?.rank,p?.rank),status:!p?"Newly listed":!q?"Not in newer list":"Matched"};});
   entries.sort((x,y)=>Math.abs(y.scoreChange??0)-Math.abs(x.scoreChange??0));
   return [{state:l.stateId,category:l.category??"",oldCount:old.size,newCount:next.size,entries}];
 });
 // Only report positively observed tag changes, not assumptions from missing rosters.
 function rosterMap(d:ScoutDataset,state:number){const m=new Map<string,{name:string;tag:string;power:unknown;at:number}>();for(const r of d.records){if(r.stateId!==state||r.board!=="scout_roster"||typeof r.tag!=="string")continue;for(const p of rows(r.data?.members)){const id=idKey(p.chief_id);if(!id)continue;const at=Date.parse(r.fetchedAt),prev=m.get(id);if(!prev||at>=prev.at)m.set(id,{name:String(p.nick_name??id),tag:r.tag,power:p.power,at});}}return m;}
 const movements=[HOME_STATE,before.enemyState].flatMap(state=>{const old=rosterMap(before,state),next=rosterMap(after,state);return [...old].flatMap(([id,p])=>{const q=next.get(id);return q&&p.tag!==q.tag?[{state,id,name:q.name,from:p.tag,to:q.tag,powerChange:difference(p.power,q.power)}]:[];});});
 const playerPower=shared.flatMap(k=>{const l=a.get(k)!,r=b.get(k)!;if(l.board!=="scout_power"||!l.id||!l.data?.stats||!r.data?.stats)return [];const keys=Object.keys(l.data.stats).filter(key=>Object.hasOwn(r.data!.stats,key));return keys.map(key=>({state:l.stateId,id:l.id!,name:String(r.data?.player?.nick_name??l.id),category:key,before:l.data?.stats[key]?.value,after:r.data?.stats[key]?.value,change:difference(l.data?.stats[key]?.value,r.data?.stats[key]?.value)}));});
 return {matchedRecords:shared.length,olderOnly:a.size-shared.length,newerOnly:b.size-shared.length,metrics,rankings,movements,playerPower};
}
