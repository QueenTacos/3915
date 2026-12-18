// Equivalence: private.bag_points (SQL) vs computeBagPoints (src/lib/svsBag.ts).
// Usage: node bag_points_sql.cjs <bundled svsBag.cjs> > cases.json ; then load into SQL and compare.
const n = require(process.argv[2]);
const out = [];
const rnd = (m) => Math.floor(Math.random() * m);
const keys = n.BAG_SECTIONS.flatMap((s) => s.fields.map((f) => f.key));
const caps = ["FC10", "FC5", "30"];
const vals = [0, 1, 7, 13, 59, 600, 1499, 1500, 13499, 13500, 15000, 30001, 200000, 2e6, 2.5, -4, "12", " 7 ", "", "abc", null, true];
for (let t = 0; t < 5000; t++) {
  const cap = caps[rnd(3)]; n.setStateCaps(cap);
  const v = {};
  for (const k of keys) if (Math.random() < 0.6) v[k] = vals[rnd(vals.length)];
  v.d1_furnace = ["", "FC1", "FC5", "FC9", "FC10", "30"][rnd(6)];
  for (const k of ["d1_war_academy_maxed", "d2_war_academy_research_maxed", "d2_tech_research_maxed", "sp_general_use_d1", "sp_general_use_d2", "sp_general_use_d3"])
    v[k] = [true, false, 1, 0, "x", ""][rnd(6)];
  if (Math.random() < 0.5) v.sp_general_split_even = [true, false, 0, null][rnd(4)];
  for (const d of ["d1", "d2", "d3"]) if (Math.random() < 0.5) v["sp_general_alloc_" + d] = [rnd(5000), -3, "40", 2.5][rnd(4)];
  if (Math.random() < 0.3) v.sp_general = [10.5, 7, 3, 100001][rnd(4)];
  out.push({ cap, v, ts: n.computeBagPoints(v).total });
}
process.stdout.write(JSON.stringify(out));
