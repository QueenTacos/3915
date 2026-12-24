const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict'),{stripTypeScriptTypes}=require('node:module');
const source=stripTypeScriptTypes(fs.readFileSync(require('node:path').join(__dirname,'../functions/state-analytics/index.ts'),'utf8')).replace(/^import .*;\n/,'');
let handler,role='member',key='test-key',calls=[],wrong=false,lookupError=false;
const db={rpc:async()=>({error:role==='owner'?null:{message:'not owner'}}),auth:{getUser:async t=>t==='valid'?{data:{user:{id:'test'}}}:{data:{user:null},error:true}},from:table=>({select:()=>({eq:()=>({maybeSingle:async()=>({error:lookupError?{message:'db failed'}:null,data:table==='core_profiles'?{account_status:role==='suspended'?'suspended':'active',account_class:'state_member',must_change_password:role==='reset'}:table==='core_owner'&&role==='owner'?{user_id:'test'}:table==='core_admins'&&['admin','suspended','reset','revoked'].includes(role)?{status:role==='revoked'?'revoked':'active'}:table==='state_analytics_access'&&['granted','suspended','reset','r5','r4'].includes(role)?{user_id:'test'}:null})})})})};
vm.runInNewContext(source,{createClient:()=>db,Deno:{env:{get:n=>n==='WHITEOUT_STATS_API_KEY'?key:'test'},serve:fn=>handler=fn},Response,AbortSignal,fetch:async(url,opts)=>{calls.push(url);assert.match(url,/^https:\/\/api\.whiteoutstats\.com\/v1\//);assert.equal(opts.headers.Authorization,'Bearer test-key');
if(url.includes('/alliances/4641/ABC'))return Response.json({alliance:{kid:4641,abbr:'ABC',leader_name:'Enemy Chief',count:2},members:[{kid:4641,chief_id:987,nick_name:'Enemy'},{kid:3915,chief_id:123,nick_name:'Wrong state'}]});
if(url.endsWith('/players/987/stats'))return Response.json({kid:4641,chief_id:987,nick_name:'Enemy',stats:{troop_power:{value:500,rank:3}}});
if(url.includes('/players/987?'))return Response.json({player:{kid:4641,chief_id:987,nick_name:'Enemy',vip:11,alliance:{abbr:'ABC'}},ranks:{migrant_score:900},troops:[{type:'infantry',tier:11,fire_crystal_level:5}]});
if(url.includes('/states/4641/ranks'))return Response.json({kid:wrong?3915:4641,rows:[{kid:4641,rank:1,chief_id:987,nick_name:'Enemy',score:555},{kid:3915,rank:2,chief_id:123,nick_name:'Not enemy',score:444}]});
if(url.endsWith('/states/4641/facilities'))return Response.json({kid:wrong?3915:4641,facilities:[{facility_id:22,name:'Defense',verified:true}]});
if(url.endsWith('/states/4641/svs/history'))return Response.json({state:wrong?3915:4641,prep_won:4,svs:[{opponent:3915,prep:'won'}]});
if(url.endsWith('/states/4641'))return Response.json({state:{kid:wrong?3915:4641,player_count:700,troop_power:999}});
if(url.includes('/alliances/3915/YUM'))return Response.json({alliance:{kid:3915,abbr:'YUM',leader_name:'Leader',count:1},members:[{kid:3915,chief_id:123,nick_name:'Chief',alliance_rank_label:'R4',power:999}]});
if(url.endsWith('/players/123/stats'))return Response.json({kid:wrong?1234:3915,chief_id:123,nick_name:'Chief',stats:{troop_power:{value:55,rank:4},expert_power:null}});
if(url.includes('/players/123?'))return Response.json({player:{kid:wrong?1234:3915,chief_id:123,nick_name:'Chief',vip:9,alliance:{abbr:'YUM'}},ranks:{migrant_score:88},heroes:[{name:'Hero',exclusive_gear_level:8}],chief_gear:{hidden:false,items:[{name:'Gear',gems:[{id:5}]}]},troops:[{type:'infantry',tier:10,fire_crystal_level:3}]});
if(url.endsWith('/facilities'))return Response.json({kid:3915,facilities:[]});
if(url.endsWith('/svs/history'))return Response.json({state:3915,svs:[]});
if(url.endsWith('/3915'))return Response.json({state:{kid:3915,player_count:400,troop_power:55}});
return Response.json({rows:[url.includes('alliance_power')?{rank:1,aid:321,name:'Alliance',abbr:'YUM',score:888}:{rank:1,chief_id:123,nick_name:'Chief',score:999}]});}});
const request=(board,params={},token='valid')=>new Request('https://example.test',{method:'POST',headers:token?{Authorization:'Bearer '+token}:{},body:JSON.stringify({board,...params})});
let n=0;async function check(board,status,params={},token='valid'){let r=await handler(request(board,params,token));assert.equal(r.status,status,role+' '+board);n++;return r.json()}
(async()=>{await check('advanced_access',401,{},'');await check('advanced_access',401,{},'invalid');
for(role of ['member','granted','r5','r4','suspended','reset','revoked']){let before=calls.length;for(const board of ['advanced_access','advanced_player','advanced_power','advanced_roster','advanced_player_list','advanced_alliance_list','chief_gear','chief_charm','troop_power','migrant_score'])await check(board,403,{id:'123',tag:'YUM'});assert.equal(calls.length,before);}
role='granted';await check('personal_power',200);await check('alliance_power',200);let overview=await check('state_overview',200);assert.equal(overview.data.player_count,400);assert.equal(overview.data.troop_power,undefined);await check('state_facilities',200);await check('state_history',200);
role='admin';await check('personal_power',403);await check('advanced_access',200);await check('chief_gear',200);let roster=await check('advanced_roster',200,{tag:'YUM'});assert.equal(roster.data.members[0].chief_id,'123');
let p=await check('advanced_player',200,{id:'123'});assert.equal(p.data.ranks.migrant_score,88);assert.equal(p.data.heroes[0].exclusive_gear_level,8);assert.equal(p.data.troops[0].fire_crystal_level,3);assert.equal(p.data.chief_gear.items[0].gems[0].id,5);
let stats=await check('advanced_power',200,{id:'123'});assert.equal(stats.data.stats.troop_power.value,55);assert.equal(stats.data.stats.expert_power,null);
let alliances=await check('advanced_alliance_list',200);assert.equal(alliances.rows[0].tag,'YUM');await check('advanced_player_list',200);
wrong=true;await check('advanced_player',404,{id:'123'});await check('advanced_power',404,{id:'123'});wrong=false;let before=calls.length;await check('advanced_roster',400,{tag:'../YUM'});await check('advanced_player',400,{id:'123?x=1'});await check('unknown',400);assert.equal(calls.length,before);
const scouts=['scout_overview','scout_rank','scout_roster','scout_player','scout_power','scout_history','scout_facilities'];
for(role of ['member','granted','r5','r4','suspended','reset','revoked']){const previous=calls.length;for(const board of scouts)await check(board,403,{state:4641,category:'personal_power',id:'987',tag:'ABC'});assert.equal(calls.length,previous);}
role='owner';await check('scout_overview',401,{state:4641},'');await check('scout_rank',401,{state:4641,category:'personal_power'},'invalid');
for(role of ['owner','admin']){
  let o=await check('scout_overview',200,{state:4641});assert.equal(o.stateId,4641);assert.equal(o.data.player_count,700);assert.equal(o.data.troop_power,999);
  let h=await check('scout_overview',200,{state:3915});assert.equal(h.data.player_count,400);assert.equal(h.data.troop_power,55);
  let r=await check('scout_rank',200,{state:'4641',category:'personal_power'});assert.equal(r.rows.length,1);assert.equal(r.rows[0].id,'987');assert.equal(r.stateId,4641);
  let a=await check('scout_roster',200,{state:4641,tag:'ABC'});assert.equal(a.data.members.length,1);assert.equal(a.data.members[0].chief_id,'987');
  let p=await check('scout_player',200,{state:4641,id:'987'});assert.equal(p.data.player.vip,11);
  let w=await check('scout_power',200,{state:4641,id:'987'});assert.equal(w.data.stats.troop_power.value,500);
  let t=await check('scout_history',200,{state:4641});assert.equal(t.data.prep_won,4);
  let f=await check('scout_facilities',200,{state:4641});assert.equal(f.data.facilities.length,1);
  await check('scout_player',404,{state:4641,id:'123'});await check('scout_power',404,{state:3915,id:'987'});
}
role='owner';let beforeInvalid=calls.length;for(const state of [null,0,-1,1.5,'001','4/641','https://bad.test',{},1000000])await check('scout_overview',400,{state});
await check('scout_rank',400,{state:4641,category:'personal_power&limit=500'});await check('scout_roster',400,{state:4641,tag:'../ABC'});await check('scout_player',400,{state:4641,id:'987?include=all'});assert.equal(calls.length,beforeInvalid);
wrong=true;await check('scout_overview',502,{state:4641});await check('scout_rank',502,{state:4641,category:'personal_power'});await check('scout_history',502,{state:4641});await check('scout_facilities',502,{state:4641});wrong=false;
role='granted';let fixed=await check('state_overview',200,{state:4641});assert.equal(fixed.data.kid,3915);assert.equal(fixed.data.troop_power,undefined);assert.ok(calls.at(-1).endsWith('/3915'));await check('personal_power',200,{state:4641});assert.match(calls.at(-1),/states\/3915\/ranks/);
role='owner';await check('advanced_player',404,{state:4641,id:'987'});await check('advanced_access',200);await check('advanced_roster',200,{tag:'YUM'});await check('personal_power',200);lookupError=true;await check('advanced_access',503);lookupError=false;key='';await check('advanced_player',503,{id:'123'}); console.log(n+' mocked security and data checks passed');})().catch(e=>{console.error(e);process.exitCode=1});