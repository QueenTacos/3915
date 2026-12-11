// SVS My Bag, time slots and battle signup logic — ported from the State 3929
// source (data.js / app.js) WITHOUT changing any formula, rate, gate or rule.
// Only the data access differs: the furnace cap comes from State 3915's
// state settings (max furnace level) instead of 3929's admin furnace list.

export type BagValues = Record<string, number | boolean | string | null | undefined>;
export type BagDoc = { values: BagValues; availabilityType: "all" | "byday"; slots: { all: boolean[]; byDay: Record<string, boolean[]> }; notes: string };

export const FURNACE_LEVELS = ["28", "29", "30", "FC1", "FC2", "FC3", "FC4", "FC5", "FC6", "FC7", "FC8", "FC9", "FC10"];
export const BUILDING_LEVELS = ["LVL 30", "FC1", "FC2", "FC3", "FC4", "FC5", "FC6", "FC7", "FC8", "FC9", "FC10"];
export const TROOP_LEVELS = ["T6", "T7", "T8", "T9", "T10", "T11", "T12"];

// Furnace options = every level up to the state's max furnace level; the last
// option is the state's current cap (same rule as 3929's furnace list).
let furnaceList: string[] = FURNACE_LEVELS;
export function setStateCaps(maxFurnace: string) {
  const i = FURNACE_LEVELS.indexOf(maxFurnace);
  furnaceList = i === -1 ? FURNACE_LEVELS : FURNACE_LEVELS.slice(0, i + 1);
}
export const furnaceOptions = () => furnaceList;
export function buildingOptions(maxBuilding: string) {
  const i = BUILDING_LEVELS.indexOf(maxBuilding);
  return i === -1 ? BUILDING_LEVELS.slice() : BUILDING_LEVELS.slice(0, i + 1);
}

const num = (v: unknown) => Number(v) || 0;

function furnaceAtStateCap(values: BagValues) {
  const cap = furnaceList[furnaceList.length - 1];
  return !!values?.d1_furnace && values.d1_furnace === cap;
}
export function constructionFullyMaxed(values: BagValues) { return furnaceAtStateCap(values) && !!values?.d1_war_academy_maxed; }
export function constructionPartiallyMaxed(values: BagValues) { return furnaceAtStateCap(values) !== !!values?.d1_war_academy_maxed; }
export function constructionOpportunityOpen(values: BagValues) { return !constructionFullyMaxed(values); }
function d1ConstructionPoints(mins: unknown, values: BagValues) {
  if (!constructionOpportunityOpen(values)) return 0;
  return (num(mins) + generalSpeedupAllocation(values).d1) * 30;
}
function d1FireCrystalPoints(qty: unknown, values: BagValues) {
  if (!constructionOpportunityOpen(values)) return 0;
  return num(qty) * 2000;
}
export function constructionDayEligible(values: BagValues) {
  if (!constructionOpportunityOpen(values)) return false;
  return num(values?.d1_construction) > 0 || generalSpeedupAllocation(values).d1 > 0;
}
export function researchFullyMaxed(values: BagValues) { return !!values?.d2_war_academy_research_maxed && !!values?.d2_tech_research_maxed; }
export function researchPartiallyMaxed(values: BagValues) { return !!values?.d2_war_academy_research_maxed !== !!values?.d2_tech_research_maxed; }
export function researchOpportunityOpen(values: BagValues) { return !researchFullyMaxed(values); }
function d2ResearchPoints(mins: unknown, values: BagValues) {
  if (!researchOpportunityOpen(values)) return 0;
  return (num(mins) + generalSpeedupAllocation(values).d2) * 30;
}
export function researchDayEligible(values: BagValues) {
  if (!researchOpportunityOpen(values)) return false;
  return num(values?.d2_research) > 0 || generalSpeedupAllocation(values).d2 > 0;
}
function troopTrainPoints(mins: unknown, values: BagValues) {
  return (num(mins) + generalSpeedupAllocation(values).d3) * 30;
}
export function troopDayEligible(values: BagValues) {
  return num(values?.sp_troop_train) > 0 || generalSpeedupAllocation(values).d3 > 0;
}

type Day3 = "d1" | "d2" | "d3";
export function generalSpeedupAllocation(values: BagValues) {
  const total = num(values?.sp_general);
  const selected = (["d1", "d2", "d3"] as Day3[]).filter((d) => !!values?.[`sp_general_use_${d}`]);
  const splitEven = values?.sp_general_split_even !== false;
  const raw = { d1: 0, d2: 0, d3: 0 };
  if (total > 0 && selected.length) {
    if (splitEven) {
      const base = Math.floor(total / selected.length);
      let extra = total - base * selected.length;
      selected.forEach((d) => { raw[d] = base + (extra > 0 ? 1 : 0); if (extra > 0) extra--; });
    } else {
      selected.forEach((d) => { raw[d] = Math.max(0, num(values?.[`sp_general_alloc_${d}`])); });
    }
  }
  const rawAllocated = raw.d1 + raw.d2 + raw.d3;
  const effective = { d1: 0, d2: 0, d3: 0 };
  let budget = total;
  (["d1", "d2", "d3"] as Day3[]).forEach((d) => { const take = Math.min(raw[d], budget); effective[d] = take; budget -= take; });
  return {
    total, selected, splitEven, d1: effective.d1, d2: effective.d2, d3: effective.d3,
    allocated: effective.d1 + effective.d2 + effective.d3,
    remaining: total - rawAllocated,
    overAllocated: rawAllocated > total,
    noneSelected: total > 0 && selected.length === 0,
  };
}

const TROOP_TIER_POINTS: Record<string, number> = { T1: 3, T2: 4, T3: 5, T4: 8, T5: 12, T6: 18, T7: 25, T8: 35, T9: 45, T10: 60, T11: 75 };
function troopPromotionPointsPerTroop(fromTier: string, toTier: string) { return (TROOP_TIER_POINTS[toTier] || 0) - (TROOP_TIER_POINTS[fromTier] || 0); }
const T11_PROMO = (tier: string) => troopPromotionPointsPerTroop(tier, "T11");

export const LUCKY_WHEEL_SINGLE_COST = 1500, LUCKY_WHEEL_BUNDLE_COST = 13500, LUCKY_WHEEL_BUNDLE_SPINS = 10, LUCKY_WHEEL_SPIN_PTS = 8000, LUCKY_WHEEL_SPIN_CAP = 150;
export function luckyWheelSpins(gems: unknown) {
  const g = num(gems);
  if (g <= 0) return 0;
  const bundles = Math.floor(g / LUCKY_WHEEL_BUNDLE_COST);
  const remainder = g - bundles * LUCKY_WHEEL_BUNDLE_COST;
  const singles = Math.floor(remainder / LUCKY_WHEEL_SINGLE_COST);
  return Math.min(bundles * LUCKY_WHEEL_BUNDLE_SPINS + singles, LUCKY_WHEEL_SPIN_CAP);
}
function luckyWheelPoints(gems: unknown) { return luckyWheelSpins(gems) * LUCKY_WHEEL_SPIN_PTS; }

export type BagField = {
  key: string; label: string; unit?: string; rateNote?: string | null; points?: number | null; type?: "toggle" | "select";
  calc?: (v: unknown, values: BagValues) => number; standout?: boolean; wildcard?: boolean; statusKey?: "construction" | "research" | "troop";
  staminaCalc?: boolean; gemsCalc?: boolean; syncTo?: string;
};
export type BagSection = { title: string; fields: BagField[] };

export const BAG_SECTIONS: BagSection[] = [
  { title: "SPEEDUPS", fields: [
    { key: "sp_construction", label: "Construction", unit: "min", rateNote: "Auto-fills into D1 — Construction Day below", points: null, syncTo: "d1_construction" },
    { key: "sp_research", label: "Research", unit: "min", rateNote: "Auto-fills into D2 — Research Day below", points: null, syncTo: "d2_research" },
    { key: "sp_troop", label: "Troop", unit: "min", rateNote: "Auto-fills into D4 — Troop Training below", points: null, syncTo: "sp_troop_train" },
    { key: "sp_general", label: "General (Wildcard)", unit: "min", rateNote: "30 pts per min (General/Expert Skill speedups) — allocate it across Day 1/2/4 below; it scores through whichever day(s) you assign it to, not on its own", points: null, wildcard: true },
  ] },
  { title: "D1 — CONSTRUCTION DAY", fields: [
    { key: "d1_construction", label: "Construction", unit: "min", rateNote: "30 pts per min — zero if your furnace is at the state's current cap AND your War Academy is maxed (see below)", calc: d1ConstructionPoints, standout: true, statusKey: "construction" },
    { key: "d1_war_academy_maxed", label: "War Academy Maxed", type: "toggle", rateNote: "Zero pts only if your furnace is ALSO at the state cap — otherwise Construction speedups still earn points upgrading it", points: null },
    { key: "d1_furnace", label: "Current Furnace Level", type: "select", rateNote: "caps usable FC", points: null },
    { key: "d1_fire_crystals", label: "Fire Crystals", rateNote: "2,000 pts per FC — same gating as Construction speedups above", calc: d1FireCrystalPoints },
    { key: "d1_charm_guide", label: "Charm Guide", rateNote: "70 pts each", points: 70 },
    { key: "d1_charm_design", label: "Charm Design", rateNote: "70 pts each", points: 70 },
  ] },
  { title: "D2 — RESEARCH DAY", fields: [
    { key: "d2_research", label: "Research", unit: "min", rateNote: "30 pts per min — zero only if War Academy Research AND Tech Research are BOTH maxed (see below)", calc: d2ResearchPoints, standout: true, statusKey: "research" },
    { key: "d2_war_academy_research_maxed", label: "War Academy Research Maxed", type: "toggle", rateNote: "Zero pts only if Tech Research is ALSO maxed — otherwise Research speedups still earn points", points: null },
    { key: "d2_tech_research_maxed", label: "Tech Research Maxed", type: "toggle", rateNote: "Zero pts only if War Academy Research is ALSO maxed — otherwise Research speedups still earn points", points: null },
    { key: "d2_fire_crystal_shards", label: "Fire Crystal Shards", rateNote: "1,000 pts per shard", points: 1000 },
    { key: "d2_expert_sigils", label: "Expert Sigils (excl. Common)", rateNote: "6,000 pts per sigil", points: 6000 },
    { key: "d2_books_of_knowledge", label: "Books of Knowledge", rateNote: "60 pts per book", points: 60 },
    { key: "d2_hero_rare_shards", label: "Rare Hero Shards", rateNote: "350 pts per shard", points: 350 },
    { key: "d2_hero_epic_shards", label: "Epic Hero Shards", rateNote: "1,220 pts per shard", points: 1220 },
    { key: "d2_hero_mythic_shards", label: "Mythic Hero Shards", rateNote: "3,040 pts per shard", points: 3040 },
  ] },
  { title: "D3 — BEAST SLAY", fields: [
    { key: "d3_stamina_cans", label: "Stamina Cans (1 can = 10 stamina)", rateNote: "12,000 pts per can — regular beasts cost 10 stamina each, top-tier (Lv.26-30) rate", points: 12000, staminaCalc: true },
    { key: "d3_lucky_wheels", label: "Total Gems (Lucky Wheel)", rateNote: "1,500 gems = 1 spin · 13,500 gems = 10 spins · 8,000 pts/spin · +1 free spin/day for 3 days (10-spin bundle is 12,000 gems when your free spin is still banked)", calc: luckyWheelPoints, gemsCalc: true },
  ] },
  { title: "D4 — TROOP TRAINING", fields: [
    { key: "sp_troop_train", label: "Troop Train / Promotion Speedups", unit: "min", rateNote: "30 pts per min — also gates whether you can get a Troop Day time slot at all (see TIME SLOTS)", calc: troopTrainPoints, standout: true, statusKey: "troop" },
    ...["T1", "T2", "T3", "T4", "T5", "T6", "T7", "T8", "T9"].map((t, i) => ({
      key: `d4_t${i + 1}`, label: `${t} Troops (promotable)`, rateNote: `${T11_PROMO(t)} pts each (${t}→T11)${t === "T1" ? " — also submitted to the Rookie-Off contest" : ""}`, points: T11_PROMO(t),
    })),
  ] },
  { title: "D5 — HERO / POWER", fields: [
    { key: "d5_adv_wild_marks", label: "Adv Wild Marks", rateNote: "15,000 pts per mark", points: 15000 },
    { key: "d5_common_wild_marks", label: "Common Wild Marks", rateNote: "1,150 pts per mark", points: 1150 },
    { key: "d5_mithril", label: "Mithril", rateNote: "144,000 pts per Mithril", points: 144000 },
    { key: "d5_essence_stones", label: "Hero Gear Essence Stones", rateNote: "4,000 pts per stone", points: 4000 },
    { key: "d5_widgets", label: "Hero Exclusive Gear Widgets", rateNote: "8,000 pts per widget", points: 8000 },
    { key: "d5_design_plans", label: "Design Plans", rateNote: null, points: null },
    { key: "d5_polishing_solution", label: "Polishing Solution", rateNote: null, points: null },
    { key: "d5_hardened_alloy", label: "Hardened Alloy", rateNote: null, points: null },
    { key: "d5_hero_exp_1k", label: "Hero EXP (1,000)", rateNote: "Point value not yet confirmed — tracked only", points: null },
    { key: "d5_hero_exp_5k", label: "Hero EXP (5,000)", rateNote: "Point value not yet confirmed — tracked only", points: null },
    { key: "d5_hero_exp_10k", label: "Hero EXP (10,000)", rateNote: "Point value not yet confirmed — tracked only", points: null },
    { key: "d5_hero_exp_50k", label: "Hero EXP (50,000)", rateNote: "Point value not yet confirmed — tracked only", points: null },
    { key: "d5_gear_enhance_10xp", label: "Hero Gear Enhancement (10 XP)", rateNote: "Point value not yet confirmed — tracked only", points: null },
    { key: "d5_gear_enhance_100xp", label: "Hero Gear Enhancement (100 XP)", rateNote: "Point value not yet confirmed — tracked only", points: null },
  ] },
];

export function computeBagPoints(values: BagValues) {
  values = values || {};
  const bySection = BAG_SECTIONS.map((section) => ({
    title: section.title,
    points: section.fields.reduce((sum, f) => {
      if (typeof f.calc === "function") return sum + f.calc(values[f.key], values);
      if (f.points == null) return sum;
      return sum + num(values[f.key]) * f.points;
    }, 0),
  }));
  return { bySection, total: bySection.reduce((s, x) => s + x.points, 0) };
}

// --- Time slots ---------------------------------------------------------------
export const SCHEDULE_DAYS = ["Day 1 — Construction", "Day 2 — Research", "Day 4 — Troop"];
export const BAG_SUBMITTED_MIN_SLOTS = 4;
export const isConstructionDay = (d: string) => /construction/i.test(d || "");
export const isResearchDay = (d: string) => /research/i.test(d || "");
export const isTroopDay = (d: string) => /troop/i.test(d || "");
export const isGatedDay = (d: string) => isConstructionDay(d) || isResearchDay(d) || isTroopDay(d);
export function dayEligible(day: string, values: BagValues) {
  if (isConstructionDay(day)) return constructionDayEligible(values);
  if (isResearchDay(day)) return researchDayEligible(values);
  if (isTroopDay(day)) return troopDayEligible(values);
  return true;
}
export function slotTimeLabel(i: number) { return `${String(Math.floor(i / 2)).padStart(2, "0")}:${i % 2 === 0 ? "00" : "30"}`; }
export function countSelectedSlots(sub: BagDoc) {
  if (sub.availabilityType === "all") return { n: (sub.slots?.all || []).filter(Boolean).length, denom: 48 };
  let n = 0;
  SCHEDULE_DAYS.forEach((d) => (n += (sub.slots?.byDay?.[d] || []).filter(Boolean).length));
  return { n, denom: 48 * SCHEDULE_DAYS.length };
}
export function bagSubmissionIsComplete(sub: BagDoc | null | undefined) { return !!sub && countSelectedSlots(sub).n >= BAG_SUBMITTED_MIN_SLOTS; }
export function blankDraft(): BagDoc {
  return { values: {}, availabilityType: "all", slots: { all: Array(48).fill(false), byDay: Object.fromEntries(SCHEDULE_DAYS.map((d) => [d, Array(48).fill(false)])) }, notes: "" };
}
// Draft layered over the last submission (3929 loadDraft).
export function loadDraft(submitted: BagDoc | null, draft: BagDoc | null): BagDoc {
  const d = blankDraft();
  if (!submitted && !draft) return d;
  const b = submitted || ({} as BagDoc), o = draft || ({} as BagDoc);
  return {
    ...d, ...b, ...o,
    values: { ...(b.values || {}), ...(o.values || {}) },
    slots: { all: o.slots?.all || b.slots?.all || d.slots.all, byDay: { ...d.slots.byDay, ...(b.slots?.byDay || {}), ...(o.slots?.byDay || {}) } },
    notes: o.notes ?? b.notes ?? "",
  };
}
export function bestBuffDay(values: BagValues) {
  const dayScored = computeBagPoints(values).bySection.filter((s) => /^D\d/.test(s.title));
  if (!dayScored.length || dayScored.every((s) => s.points === 0)) return "—";
  const top = dayScored.reduce((a, b) => (b.points > a.points ? b : a));
  return `${top.title.split("—")[1]?.trim() || top.title} · ${fmtNum(top.points)}`;
}
export const fmtNum = (n: number) => Math.round(n).toLocaleString("en-US");

// --- Battle signup (3929 SVS Battle Sign Up) ---------------------------------------
export const PARTICIPATION_OPTIONS = [
  { value: "STAYING", label: "Staying in my alliance" },
  { value: "TRAVELING", label: "Traveling to SVS Alliance" },
];
export const TROOP_TYPES = [{ key: "infantry", label: "Infantry" }, { key: "lancer", label: "Lancer" }, { key: "marksman", label: "Marksman" }] as const;
export const HERO_RARITY_SKILL_COUNT: Record<string, number> = { SR: 5, SSR: 6 };
export const HEROES = [
  { key: "jessie", name: "Jessie", rarity: "SR" }, { key: "patrick", name: "Patrick", rarity: "SR" }, { key: "jasser", name: "Jasser", rarity: "SR" },
  { key: "seo_yoon", name: "Seo-yon", rarity: "SR" }, { key: "lumak", name: "Lumak", rarity: "SR" }, { key: "ling_xue", name: "Ling Xue", rarity: "SR" },
  { key: "mia", name: "Mia", rarity: "SSR" }, { key: "reina", name: "Reina", rarity: "SSR" }, { key: "jeronimo", name: "Jeronimo", rarity: "SSR" },
  { key: "hector", name: "Hector", rarity: "SSR" }, { key: "norah", name: "Nora", rarity: "SSR" }, { key: "philly", name: "Philly", rarity: "SSR" },
  { key: "lynn", name: "Lynn", rarity: "SSR" },
];
export const HERO_MAX_STARS = 5, HERO_STAR_PROGRESS_MAX = 6;
export const PETS = [
  ["cave_hyena", "Cave Hyena"], ["musk_ox", "Musk Ox"], ["arctic_wolf", "Arctic Wolf"], ["titan_roc", "Titan Roc"], ["giant_tapir", "Giant Tapir"],
  ["snow_leopard", "Snow Leopard"], ["giant_elk", "Giant Elk"], ["frost_gorilla", "Frost Gorilla"], ["frostscale_chameleon", "Frostscale Chameleon"],
  ["mammoth", "Mammoth"], ["sabertooth_tiger", "Saber-tooth Tiger"], ["iron_rhino", "Iron Rhino"], ["snow_ape", "Snow Ape"], ["cave_lion", "Cave Lion"],
] as const;
export const PET_LEVEL_MIN = 1, PET_LEVEL_MAX = 60;
export type Troops = Record<string, { troopLevel: string; buildingLevel: string }>;
export type HeroEntry = { stars: number | null; starProgress: number | null; skills: (number | null)[] };
export type Signup = { furnaceLevel: string; participation: string; troops: Troops; heroes: Record<string, HeroEntry>; pets: Record<string, number> };
export function validateSignup(v: Signup, maxBuilding: string): string | null {
  if (!v.furnaceLevel) return "Please select your Furnace / FC Level.";
  if (!v.participation) return "Please choose whether you're staying or traveling for SVS.";
  const available = buildingOptions(maxBuilding);
  for (const t of TROOP_TYPES) {
    const e = v.troops?.[t.key] || { troopLevel: "", buildingLevel: "" };
    if (!e.troopLevel) return `Please select your ${t.label} troop level.`;
    if (!e.buildingLevel) return `Please select your ${t.label} Training Camp level.`;
    if (!available.includes(e.buildingLevel)) return `Your ${t.label} Training Camp level is above the state's current maximum (${available[available.length - 1]}) — please choose a valid level.`;
  }
  return null;
}
