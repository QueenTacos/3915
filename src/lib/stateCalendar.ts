export type EventRow = {id:string;title:string;category:string;starts_at:string;ends_at:string|null;registration_closes_at:string|null;repeat_every_days:number;repeat_until:string|null;details:string;signup_url:string|null;reminder_minutes:number[]};
export type SvsEvent={id:string;title:string;status:string;prep_starts_at:string|null;battle_starts_at:string|null;ends_at:string|null;opponent_state:number|null};
export type SvsDay={id:string;event_id:string;day_number:number;title:string;starts_at:string|null;ends_at:string|null};
export type CalendarItem={key:string;sourceKey:string;source:"custom"|"svs";title:string;category:string;start:number;end:number|null;deadline:number|null;details:string;signup:string|null;offsets:number[];row?:EventRow;historical?:boolean;isDeadline?:boolean};
export const DAY=86400000;
export const categories=["Battle","State event","Registration","Transfer","Meeting","Other"];
export const colors:Record<string,string>={"SvS":"#ff517d","Battle":"#ff913f","State event":"#74baff","Registration":"#ffcf63","Transfer":"#2dd8d5","Meeting":"#ab9cf7","Other":"#9ba8bd"};
const nullableTime=(s:string|null)=>s?Date.parse(s):null;
export function expand(rows:EventRow[],events:SvsEvent[],days:SvsDay[],opts:Record<string,number[]>):CalendarItem[]{
 const out:CalendarItem[]=[];
 for(const r of rows){
   const begin=Date.parse(r.starts_at), finish=nullableTime(r.ends_at), close=nullableTime(r.registration_closes_at);
   const repeat=r.repeat_every_days>0&&r.repeat_until?Math.min(366,Math.floor((Date.parse(r.repeat_until)-begin)/DAY)):0;
   for(let d=0;d<=repeat;d+=Math.max(1,r.repeat_every_days)) {
     const shift=d*DAY; const item:CalendarItem={key:r.id+":"+d,sourceKey:r.id,source:"custom",title:r.title,category:r.category,start:begin+shift,end:finish===null?null:finish+shift,deadline:close===null?null:close+shift,details:r.details,signup:r.signup_url,offsets:r.reminder_minutes??[],row:r};
     out.push(item);
     if(item.deadline!==null&&item.deadline!==item.start)out.push({...item,key:item.key+":deadline",title:r.title+" — Registration closes",category:"Registration",start:item.deadline,end:null,deadline:null,isDeadline:true});
   }
 }
 const add=(sourceKey:string,title:string,start:string|null,end:string|null,e:SvsEvent)=>{
   if(!start||e.status==="cancelled")return;
   out.push({key:sourceKey,sourceKey,source:"svs",title,category:"SvS",start:Date.parse(start),end:nullableTime(end),deadline:null,details:e.opponent_state?"Opponent: State "+e.opponent_state:"",signup:null,offsets:opts[sourceKey]??[],historical:e.status==="completed"});
 };
 for(const e of events){add("svs:"+e.id+":prep",e.title+" — Prep starts",e.prep_starts_at,null,e);add("svs:"+e.id+":battle",e.title+" — Battle starts",e.battle_starts_at,e.ends_at,e);}
 for(const d of days){const e=events.find(x=>x.id===d.event_id);if(e)add("svsday:"+d.id,e.title+" — Day "+d.day_number+": "+d.title,d.starts_at,d.ends_at,e);}
 return out.filter(i=>Number.isFinite(i.start)).sort((a,b)=>a.start-b.start||a.key.localeCompare(b.key));
}
export function dateKey(ms:number,utc:boolean){const d=new Date(ms);return utc?d.toISOString().slice(0,10):[d.getFullYear(),String(d.getMonth()+1).padStart(2,"0"),String(d.getDate()).padStart(2,"0")].join("-");}
export function timeLabel(ms:number,utc:boolean){return new Intl.DateTimeFormat(undefined,{hour:"2-digit",minute:"2-digit",hourCycle:"h23",...(utc?{timeZone:"UTC"}:{})}).format(ms);}
export function stamp(ms:number,utc:boolean){return new Intl.DateTimeFormat(undefined,{month:"short",day:"numeric",year:"numeric",hour:"2-digit",minute:"2-digit",...(utc?{timeZone:"UTC"}:{})}).format(ms)+(utc?" UTC":" local");}
export function countdown(item:CalendarItem,now:number){
 if(item.start<=now)return item.end!==null&&item.end>now?"In progress":"Started";
 let secs=Math.ceil((item.start-now)/1000);const days=Math.floor(secs/86400);secs%=86400;const h=Math.floor(secs/3600);secs%=3600;const m=Math.floor(secs/60);
 return days?days+"d "+h+"h "+m+"m":h?h+"h "+m+"m":m?m+"m "+secs%60+"s":secs+"s";
}
const icsText=(s:string)=>s.replace(/\\/g,"\\\\").replace(/\r?\n/g,"\\n").replace(/,/g,"\\,").replace(/;/g,"\\;");
const icsDate=(ms:number)=>new Date(ms).toISOString().replace(/[-:]/g,"").replace(/\.\d{3}Z$/,"Z");
export function ics(items:CalendarItem[],now:number){
 const lines=["BEGIN:VCALENDAR","VERSION:2.0","PRODID:-//State 3915//Event Calendar//EN","CALSCALE:GREGORIAN"];
 for(const e of items){lines.push("BEGIN:VEVENT","UID:"+e.key+"@state3915.online","DTSTAMP:"+icsDate(now),"DTSTART:"+icsDate(e.start));if(e.end!==null&&e.end>e.start)lines.push("DTEND:"+icsDate(e.end));lines.push("SUMMARY:"+icsText(e.title),"DESCRIPTION:"+icsText(e.details+(e.signup?"\nSignup: "+e.signup:"")),"END:VEVENT");}
 lines.push("END:VCALENDAR");return lines.join("\r\n")+"\r\n";
}
