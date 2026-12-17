const vm = require("vm"), fs = require("fs");
const ctx = { console: { error(){} , log: console.log }, window: {}, localStorage: { getItem(){return null}, setItem(){} }, document: { addEventListener(){} }, navigator: {} };
vm.createContext(ctx);
vm.runInContext(fs.readFileSync("/home/claude/state3929/data.js", "utf8") + "\n;globalThis.__d={emptySlots, SEED_SCHEDULE_DAYS};", ctx);
const app = fs.readFileSync("/home/claude/state3929/app.js", "utf8");
const pick = (name) => { const i = app.indexOf("function " + name + "("); let d = 0, j = app.indexOf("{", i); for (let k = j; k < app.length; k++) { if (app[k] === "{") d++; else if (app[k] === "}") { d--; if (!d) return app.slice(i, k + 1); } } };
const fns = ["bagSectionForScheduleDay","pointsForMemberOnDay","isConstructionDay","isResearchDay","isTroopDay","troopDayEligible","dayEligible","isGatedDay","availableMembersForSlot","unpublishDayOnEdit","memberTappedAnySlotForDay","manualAssignMember","unassignedPlayersForDay","resetScheduleForDay","_canMatchAllMembersToSlots","_maxCardinalityCount","optimizeScheduleForDay"];
vm.runInContext(fns.map(pick).join("\n").replace(/\bStore\./g, "__S.") + "\nglobalThis.__o={optimizeScheduleForDay,manualAssignMember,resetScheduleForDay,unassignedPlayersForDay};", ctx);
const n = require("./svsSchedule.cjs");
const S = { schedulePublished: {} }; ctx.__S = S;
const rnd = (m) => Math.floor(Math.random() * m);
const days = ctx.__d.SEED_SCHEDULE_DAYS;
let mism = 0, runs = 0, filled = 0;
for (let t = 0; t < 400; t++) {
  const M = 5 + rnd(70);
  const members = Array.from({ length: M }, (_, i) => ({ id: "m" + String(i).padStart(3, "0"), name: "P" + i }));
  const subs = {};
  members.forEach((m) => {
    if (Math.random() < .15) return;
    const values = { sp_troop_train: rnd(3) ? rnd(9000) : 0, d1_construction: rnd(3) ? rnd(9000) : 0, d2_research: rnd(3) ? rnd(9000) : 0,
      d1_fire_crystals: rnd(50), d2_fire_crystal_shards: rnd(80), d4_t5: rnd(3000), d1_furnace: ["FC10","FC3",""][rnd(3)], d1_war_academy_maxed: !rnd(3),
      sp_general: rnd(2) ? rnd(5000) : 0, sp_general_use_d1: !rnd(2), sp_general_use_d3: !rnd(2) };
    const center = rnd(48), width = 1 + rnd(12);
    const mk = () => Array.from({ length: 48 }, (_, i) => Math.abs(i - center) < width && Math.random() < .8);
    const byday = !rnd(3);
    subs[m.id] = { values, availabilityType: byday ? "byday" : "all", slots: { all: byday ? Array(48).fill(false) : mk(), byDay: Object.fromEntries(days.map((d) => [d, byday ? mk() : Array(48).fill(false)])) }, notes: "" };
  });
  const schedule = Object.fromEntries(days.map((d) => [d, ctx.__d.emptySlots()]));
  // some manual pins
  days.forEach((d) => { for (let k = 0; k < rnd(4); k++) { const m = members[rnd(M)]; if (!schedule[d].some((s) => s.member?.id === m.id)) { const i = rnd(48); schedule[d][i] = { time: schedule[d][i].time, member: { id: m.id, name: m.name }, manual: true }; } } });
  for (const day of days) {
    S.members = members; S.bagSubmissions = JSON.parse(JSON.stringify(subs)); S.schedule = JSON.parse(JSON.stringify(schedule));
    ctx.__o.optimizeScheduleForDay(day);
    const a = S.schedule[day];
    const b = n.optimizeScheduleForDay({ members, subs, schedule: JSON.parse(JSON.stringify(schedule)) }, day)[day];
    runs++; filled += b.filter((s) => s.member).length;
    if (JSON.stringify(a) !== JSON.stringify(b)) mism++;
    // unassigned list + reset + manual assign
    S.schedule = JSON.parse(JSON.stringify(schedule));
    const ua = JSON.stringify(ctx.__o.unassignedPlayersForDay(day).map((x) => [x.member.id, x.points, x.currentSlotIdx]));
    const ub = JSON.stringify(n.unassignedPlayersForDay({ members, subs, schedule }, day).map((x) => [x.member.id, x.points, x.currentSlotIdx]));
    if (ua !== ub) mism++;
    const mid = members[rnd(M)].id, si = rnd(48);
    ctx.__o.manualAssignMember(day, si, mid);
    if (JSON.stringify(S.schedule[day]) !== JSON.stringify(n.manualAssignMember({ members, subs, schedule }, day, si, mid)[day])) mism++;
    S.schedule = JSON.parse(JSON.stringify(schedule)); ctx.__o.resetScheduleForDay(day);
    if (JSON.stringify(S.schedule[day]) !== JSON.stringify(n.resetScheduleForDay({ members, subs, schedule }, day)[day])) mism++;
  }
}
console.log("optimizer runs", runs, "avg filled", (filled / runs).toFixed(1), "mismatches", mism);
