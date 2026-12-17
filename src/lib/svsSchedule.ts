// SVS position appointment logic — ported from State 3929 app.js / data.js
// WITHOUT changing the optimizer, priorities or rules. The only change is
// that 3929's global Store is replaced by an explicit context object.
import { BAG_SECTIONS, computeBagPoints, dayEligible, isGatedDay, SCHEDULE_DAYS, type BagDoc } from "./svsBag";

export type SlotMember = { id: string; name: string };
export type Slot = { time: string; member: SlotMember | null; manual: boolean };
export type Schedule = Record<string, Slot[]>;
export type Ctx = { members: SlotMember[]; subs: Record<string, BagDoc>; schedule: Schedule };

export function emptySlots(): Slot[] {
  const slots: Slot[] = [];
  for (let h = 0; h < 24; h++) for (const m of [0, 30]) slots.push({ time: `${String(h).padStart(2, "0")}:${String(m).padStart(2, "0")}`, member: null, manual: false });
  return slots;
}
export const emptySchedule = (): Schedule => Object.fromEntries(SCHEDULE_DAYS.map((d) => [d, emptySlots()]));

export function bagSectionForScheduleDay(day: string) {
  const m = /Day (\d+)/.exec(day || "");
  if (!m) return null;
  return BAG_SECTIONS.find((s) => s.title.startsWith(`D${m[1]} `)) || null;
}

export function pointsForMemberOnDay(ctx: Ctx, memberId: string, day: string) {
  const section = bagSectionForScheduleDay(day);
  if (!section) return 0;
  const sub = ctx.subs[memberId];
  if (!sub) return 0;
  const { bySection } = computeBagPoints(sub.values);
  const found = bySection.find((s) => s.title === section.title);
  return found ? found.points : 0;
}

export function countFilledSlots(ctx: Ctx) {
  return Object.values(ctx.schedule).reduce((sum, day) => sum + day.filter((s) => s.member).length, 0);
}

export function availableMembersForSlot(ctx: Ctx, day: string, i: number) {
  return Object.entries(ctx.subs)
    .filter(([, sub]) => {
      const onAll = !!sub.slots?.all?.[i];
      const onDay = !!sub.slots?.byDay?.[day]?.[i];
      if (!(onAll || onDay)) return false;
      if (isGatedDay(day) && !dayEligible(day, sub.values)) return false;
      return true;
    })
    .map(([memberId]) => ctx.members.find((m) => m.id === memberId))
    .filter(Boolean) as SlotMember[];
}

export function memberTappedAnySlotForDay(day: string, sub: BagDoc | undefined) {
  if (!sub) return false;
  const all = sub.slots?.all;
  const byDay = sub.slots?.byDay?.[day];
  return (Array.isArray(all) && all.some(Boolean)) || (Array.isArray(byDay) && byDay.some(Boolean));
}

// Returns a new schedule (3929 mutated Store.schedule in place).
export function manualAssignMember(ctx: Ctx, day: string, slotIdx: number, memberId: string | null): Schedule {
  const s = structuredClone(ctx.schedule);
  if (!memberId) {
    s[day][slotIdx].member = null;
    s[day][slotIdx].manual = false;
  } else {
    const dupeSlot = s[day].find((slot, j) => j !== slotIdx && slot.member?.id === memberId);
    if (dupeSlot) { dupeSlot.member = null; dupeSlot.manual = false; }
    const m = ctx.members.find((mm) => mm.id === memberId);
    s[day][slotIdx].member = m ? { id: m.id, name: m.name } : null;
    s[day][slotIdx].manual = !!m;
  }
  return s;
}

export function unassignedPlayersForDay(ctx: Ctx, day: string) {
  const schedDay = ctx.schedule[day] || [];
  return ctx.members
    .filter((m) => {
      const sub = ctx.subs[m.id];
      if (!sub) return false;
      if (isGatedDay(day) && !dayEligible(day, sub.values)) return false;
      if (memberTappedAnySlotForDay(day, sub)) return false;
      return pointsForMemberOnDay(ctx, m.id, day) > 0;
    })
    .map((m) => ({ member: m, points: pointsForMemberOnDay(ctx, m.id, day), currentSlotIdx: schedDay.findIndex((s) => s.member?.id === m.id) }))
    .sort((a, b) => b.points - a.points);
}

export function resetScheduleForDay(ctx: Ctx, day: string): Schedule {
  const sched = structuredClone(ctx.schedule);
  sched[day] = sched[day].map((s) => (s.manual && s.member ? s : { time: s.time, member: null, manual: false }));
  return sched;
}

type Cand = { id: string; name: string; points: number; slots: number[] };

function _canMatchAllMembersToSlots(members: Cand[], availableSlotsSet: Set<number>) {
  const matchSlot: Record<number, number> = {};
  function tryMatch(memberIdx: number, visited: Set<number>): boolean {
    const member = members[memberIdx];
    for (const slotIdx of member.slots) {
      if (!availableSlotsSet.has(slotIdx)) continue;
      if (visited.has(slotIdx)) continue;
      visited.add(slotIdx);
      if (matchSlot[slotIdx] === undefined || tryMatch(matchSlot[slotIdx], visited)) { matchSlot[slotIdx] = memberIdx; return true; }
    }
    return false;
  }
  for (let i = 0; i < members.length; i++) if (!tryMatch(i, new Set())) return false;
  return true;
}

function _maxCardinalityCount(members: Cand[], availableSlotsSet: Set<number>) {
  const matchSlot: Record<number, number> = {};
  function tryMatch(memberIdx: number, visited: Set<number>): boolean {
    const member = members[memberIdx];
    for (const slotIdx of member.slots) {
      if (!availableSlotsSet.has(slotIdx)) continue;
      if (visited.has(slotIdx)) continue;
      visited.add(slotIdx);
      if (matchSlot[slotIdx] === undefined || tryMatch(matchSlot[slotIdx], visited)) { matchSlot[slotIdx] = memberIdx; return true; }
    }
    return false;
  }
  let count = 0;
  for (let i = 0; i < members.length; i++) if (tryMatch(i, new Set())) count++;
  return count;
}

// Original 3929 optimizer: maximum coverage, highest points first, manual
// slots never touched, latest feasible slot first. Returns a new schedule.
export function optimizeScheduleForDay(ctx: Ctx, day: string): Schedule {
  const slots = ctx.schedule[day];
  const openIdxs = slots.map((_s, i) => i).filter((i) => !(slots[i].manual && slots[i].member));
  const lockedMemberIds = new Set(slots.filter((s) => s.manual && s.member).map((s) => s.member!.id));
  const openIdxSet = new Set(openIdxs);
  const candidates: Cand[] = ctx.members
    .filter((m) => !lockedMemberIds.has(m.id))
    .map((m) => ({
      id: m.id, name: m.name, points: pointsForMemberOnDay(ctx, m.id, day),
      slots: openIdxs.filter((i) => availableMembersForSlot(ctx, day, i).some((am) => am.id === m.id)),
    }))
    .filter((c) => c.slots.length > 0)
    .sort((a, b) => b.points - a.points);

  const maxCardinality = _maxCardinalityCount(candidates, openIdxSet);

  const bySlot: Record<number, Cand> = {};
  function augment(candidate: Cand, visited: Set<number>): boolean {
    for (const slotIdx of candidate.slots) {
      if (visited.has(slotIdx)) continue;
      visited.add(slotIdx);
      const occupant = bySlot[slotIdx];
      if (!occupant || augment(occupant, visited)) { bySlot[slotIdx] = candidate; return true; }
    }
    return false;
  }
  candidates.forEach((c) => augment(c, new Set()));

  let selectedIds = new Set(Object.values(bySlot).map((c) => c.id));
  let selectedCandidates = candidates.filter((c) => selectedIds.has(c.id));

  if (selectedCandidates.length < maxCardinality) {
    console.error(`optimizeScheduleForDay: points-weighted selection only matched ${selectedCandidates.length}/${maxCardinality} achievable slots on day ${day} — falling back to a coverage-maximizing (points-blind) selection.`);
    const fallbackBySlot: Record<number, Cand> = {};
    function fallbackAugment(candidate: Cand, visited: Set<number>): boolean {
      for (const slotIdx of candidate.slots) {
        if (visited.has(slotIdx)) continue;
        visited.add(slotIdx);
        const occupant = fallbackBySlot[slotIdx];
        if (!occupant || fallbackAugment(occupant, visited)) { fallbackBySlot[slotIdx] = candidate; return true; }
      }
      return false;
    }
    candidates.forEach((c) => fallbackAugment(c, new Set()));
    selectedIds = new Set(Object.values(fallbackBySlot).map((c) => c.id));
    selectedCandidates = candidates.filter((c) => selectedIds.has(c.id));
  }

  const assignmentOrder = selectedCandidates.slice().sort((a, b) => b.points - a.points || a.slots.length - b.slots.length || String(a.id).localeCompare(String(b.id)));

  const remainingOpen = new Set(openIdxs);
  const finalSlotByMemberId: Record<string, number> = {};
  for (let k = 0; k < assignmentOrder.length; k++) {
    const member = assignmentOrder[k];
    const remainingAfter = assignmentOrder.slice(k + 1);
    const openSlotsForMember = member.slots.filter((s) => remainingOpen.has(s));
    const latestFirst = openSlotsForMember.slice().sort((a, b) => b - a);
    let placed = false;
    for (const slotIdx of latestFirst) {
      const trialRemainingOpen = new Set(remainingOpen);
      trialRemainingOpen.delete(slotIdx);
      if (_canMatchAllMembersToSlots(remainingAfter, trialRemainingOpen)) {
        finalSlotByMemberId[member.id] = slotIdx; remainingOpen.delete(slotIdx); placed = true; break;
      }
    }
    if (!placed) console.error(`optimizeScheduleForDay: PHASE 2 failed to place selected member ${member.id} on day ${day}.`);
  }

  const sched = structuredClone(ctx.schedule);
  openIdxSet.forEach((i) => {
    const matchedMember = selectedCandidates.find((c) => finalSlotByMemberId[c.id] === i);
    sched[day][i] = { time: slots[i].time, member: matchedMember ? { id: matchedMember.id, name: matchedMember.name } : null, manual: false };
  });
  return sched;
}

// Database row format <-> 3929 slot grid
export type ApptRow = { day: string; slot_idx: number; user_id: string; manual: boolean };
export function scheduleFromRows(rows: ApptRow[], members: SlotMember[]): Schedule {
  const s = emptySchedule();
  rows.forEach((r) => { if (!s[r.day]) return; const m = members.find((x) => x.id === r.user_id); s[r.day][r.slot_idx] = { ...s[r.day][r.slot_idx], member: { id: r.user_id, name: m?.name ?? "(former member)" }, manual: r.manual }; });
  return s;
}
export const dayToRows = (slots: Slot[]) => slots.map((s, i) => (s.member ? { slot: i, user_id: s.member.id, manual: s.manual } : null)).filter(Boolean);

// --- Export Day (3929 export modal) -----------------------------------------------
// State 3915 change (approved): no Game IDs (they are login usernames here) and
// no points — lines are "time - [TAG]name", headings carry the day and UTC.
export const EXPORT_MAX_ENTRIES_PER_BLOCK = 10;
export type ExportRange = "full" | "first" | "second";
export type ExportEntry = { time: string; alliance: string; name: string };
export function exportDayAlliances(slots: Slot[], allianceOf: Record<string, string>) {
  const tags = new Set<string>();
  slots.forEach((s) => { if (s.member && allianceOf[s.member.id]) tags.add(allianceOf[s.member.id]); });
  return Array.from(tags).sort();
}
export function exportFilteredEntries(slots: Slot[], allianceOf: Record<string, string>, range: ExportRange, alliance: string): ExportEntry[] {
  const rangeSlots = range === "first" ? slots.slice(0, 24) : range === "second" ? slots.slice(24, 48) : slots;
  return rangeSlots.filter((s) => s.member)
    .map((s) => ({ time: s.time, alliance: allianceOf[s.member!.id] || "—", name: s.member!.name }))
    .filter((r) => !alliance || r.alliance === alliance)
    .sort((a, b) => a.time.localeCompare(b.time));
}
export function chunkEntries<T>(entries: T[], maxEntries = EXPORT_MAX_ENTRIES_PER_BLOCK) {
  const groups: T[][] = [];
  for (let i = 0; i < entries.length; i += maxEntries) groups.push(entries.slice(i, i + maxEntries));
  return groups;
}
export const formatExportEntry = (e: ExportEntry) => `${e.time} - [${e.alliance}]${e.name}`;
export function exportBlocks(day: string, entries: ExportEntry[], alliance: string) {
  const groups = chunkEntries(entries);
  const headingBase = alliance ? `${day} — ${alliance} Buffs (UTC)` : `${day} — State Buff Schedule (UTC)`;
  if (!groups.length) return [{ heading: headingBase, lines: [] as string[], text: headingBase }];
  return groups.map((group, i) => {
    const heading = groups.length > 1 ? `${headingBase} (${i + 1}/${groups.length})` : headingBase;
    const lines = group.map(formatExportEntry);
    return { heading, lines, text: [heading, ...lines].join("\n") };
  });
}
