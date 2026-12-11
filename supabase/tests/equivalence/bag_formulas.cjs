const vm = require("vm"), fs = require("fs");
const ctx = { console, window: {}, localStorage: { getItem(){return null}, setItem(){} }, document: { addEventListener(){} }, navigator: {} };
vm.createContext(ctx);
let src = fs.readFileSync("/home/claude/state3929/data.js", "utf8");
src += "\n;globalThis.__x = { computeBagPoints, generalSpeedupAllocation, constructionDayEligible, researchDayEligible, BAG_SECTIONS };";
vm.runInContext(src, ctx);
const app = fs.readFileSync("/home/claude/state3929/app.js", "utf8");
const pick = (name) => { const i = app.indexOf("function " + name + "("); let d = 0, j = app.indexOf("{", i); for (let k = j; k < app.length; k++) { if (app[k] === "{") d++; else if (app[k] === "}") { d--; if (!d) return app.slice(i, k + 1); } } };
vm.runInContext(["troopDayEligible","isConstructionDay","isResearchDay","isTroopDay","dayEligible","isGatedDay","countSelectedSlots"].map(pick).join("\n") + "\nconst SEED_SCHEDULE_DAYS2=1;globalThis.__y={dayEligible,countSelectedSlots};", ctx);
const o = ctx.__x, y = ctx.__y, n = require("./svsBag.cjs"); n.setStateCaps("FC10");
const keys = o.BAG_SECTIONS.flatMap(s => s.fields.map(f => f.key));
let mism = 0, N = 20000;
const rnd = (m) => Math.floor(Math.random() * m);
for (let t = 0; t < N; t++) {
  const v = {};
  for (const k of keys) if (Math.random() < .6) v[k] = [0, 1, 7, 13, 59, 600, 13500, 15000, 30001, 200000, 2e6][rnd(11)];
  v.d1_furnace = ["", "FC1", "FC9", "FC10", "30"][rnd(5)];
  for (const k of ["d1_war_academy_maxed","d2_war_academy_research_maxed","d2_tech_research_maxed","sp_general_use_d1","sp_general_use_d2","sp_general_use_d3"]) v[k] = Math.random() < .5;
  if (Math.random() < .5) v.sp_general_split_even = Math.random() < .5;
  for (const d of ["d1","d2","d3"]) if (Math.random()<.5) v["sp_general_alloc_"+d] = rnd(5000);
  const a = o.computeBagPoints(v), b = n.computeBagPoints(v);
  if (JSON.stringify(a) !== JSON.stringify(b)) mism++;
  if (JSON.stringify(o.generalSpeedupAllocation(v)) !== JSON.stringify(n.generalSpeedupAllocation(v))) mism++;
  for (const d of ["Day 1 — Construction","Day 2 — Research","Day 4 — Troop"]) if (y.dayEligible(d, v) !== n.dayEligible(d, v)) mism++;
}
// field metadata identical
const strip = (s) => JSON.stringify(s.map(x => ({ title: x.title, fields: x.fields.map(f => ({ key: f.key, label: f.label, unit: f.unit, points: f.points ?? null, rate: (f.rateNote ?? null) && String(f.rateNote).replace("Day 1/2/4", "Day 1/2/3"), calc: !!f.calc })) })));
console.log("cases", N, "mismatches", mism, "fields identical (except approved label fix Day 1/2/3 -> Day 1/2/4)", strip(o.BAG_SECTIONS) === strip(n.BAG_SECTIONS));
