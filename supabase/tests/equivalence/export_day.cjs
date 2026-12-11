const vm = require("vm"), fs = require("fs");
const ctx = { console, window: {}, localStorage: { getItem(){return null}, setItem(){} }, document: {}, navigator: {} };
vm.createContext(ctx);
vm.runInContext(fs.readFileSync("/home/claude/state3929/data.js", "utf8") + "\n;globalThis.__d={emptySlots, SEED_SCHEDULE_DAYS};", ctx);
const app = fs.readFileSync("/home/claude/state3929/app.js", "utf8");
const pick = (name) => { const i = app.indexOf("function " + name + "("); let d = 0, j = app.indexOf("{", i); for (let k = j; k < app.length; k++) { if (app[k] === "{") d++; else if (app[k] === "}") { d--; if (!d) return app.slice(i, k + 1); } } };
vm.runInContext("var exportModalState; const EXPORT_MAX_ENTRIES_PER_BLOCK = 10;\n" + ["exportModalDayAlliances","exportModalFilteredEntries","chunkEntries","formatAllianceEntry","formatStateEntry","exportModalBlocks"].map(pick).join("\n").replace(/\bStore\./g, "__S.") + "\nglobalThis.__o={exportModalBlocks,exportModalDayAlliances,set:(s)=>{exportModalState=s}};", ctx);
const n = require("./svsSchedule.cjs");
const rnd = (m) => Math.floor(Math.random() * m); let mism = 0, runs = 0;
for (let t = 0; t < 2000; t++) {
  const tags = ["AAA", "BBB", "CCC"]; const members = Array.from({ length: 40 }, (_, i) => ({ id: "m" + i, name: "P" + i, alliance: tags[rnd(3)], gamerId: String(9000 + i) }));
  const slots = ctx.__d.emptySlots(); const used = new Set();
  slots.forEach((s) => { if (Math.random() < .5) { const m = members[rnd(40)]; if (!used.has(m.id)) { used.add(m.id); s.member = { id: m.id, name: m.name }; } } });
  const day = "Day 1 — Construction"; ctx.__S = { schedule: { [day]: slots }, members };
  const allianceOf = Object.fromEntries(members.map((m) => [m.id, m.alliance]));
  if (JSON.stringify(ctx.__o.exportModalDayAlliances(day)) !== JSON.stringify(n.exportDayAlliances(slots, allianceOf))) mism++;
  for (const range of ["full", "first", "second"]) for (const al of ["", "AAA", "CCC"]) {
    ctx.__o.set({ day, range, alliance: al }); runs++;
    const a = ctx.__o.exportModalBlocks().map((b) => ({ heading: b.heading.replace(/ (Buffs|State Buff Schedule)/, " $1 (UTC)").replace(/ \(UTC\)( \(\d+\/\d+\))?$/, " (UTC)$1"), lines: b.lines.map((l) => l.replace(/ - \d+$/, "")) }));
    const b = n.exportBlocks(day, n.exportFilteredEntries(slots, allianceOf, range, al), al).map((x) => ({ heading: x.heading, lines: x.lines }));
    if (JSON.stringify(a) !== JSON.stringify(b)) { mism++; if (mism < 3) console.log(JSON.stringify(a[0]), JSON.stringify(b[0])); }
  }
}
console.log("export comparisons", runs, "mismatches", mism, "(3929 output with Game IDs removed and '(UTC)' added to headings)");
