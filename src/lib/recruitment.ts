import type { AppRow } from "./transfer";
export type Capacity = { alliance_id: string; name: string; tag: string; accepting: boolean; open_spaces: number; group_reserved: number; general_reserved: number; pending_incoming: number; held_for_incoming: number; current_members: number; max_capacity: number };
export type FarmLink = { farm_player_id: string; main_player_id: string; created_at: string };
export const gamerId = (id: string) => /^\d+$/.test(id.trim()) ? id.trim().replace(/^0+/, "") : "";
export const isOpen = (r: AppRow) => !["transferred","denied","withdrawn"].includes(r.status);
export const gap = (r: AppRow) => r.passes_owned == null || r.passes_required == null ? null : Math.max(0, r.passes_required - r.passes_owned);
export const hasInvite = (r: AppRow) => ["reserved","sent","used"].includes(r.invitation_stage);
export function score(r: AppRow) {
  if (!isOpen(r)) return null;
  const missing = r.missing_fields?.length ?? 6;
  const passes = gap(r) === null ? 0 : r.passes_required === 0 ? 30 : Math.round(30 * Math.min(1, Math.max(0,r.passes_owned! / r.passes_required!)));
  return Math.round(20 * Math.max(0, 6 - missing) / 6) + passes + (r.meets_power_cap === "yes" || hasInvite(r) ? 25 : 0) + (r.assigned_alliance_id ? 15 : 0) + (hasInvite(r) ? 10 : 0);
}
export function placement(r: AppRow, caps: Capacity[]) {
  if (!isOpen(r)) return "Closed application";
  if (r.assigned_alliance_id) return "Assigned — " + (caps.find(c => c.alliance_id === r.assigned_alliance_id)?.tag ?? "existing alliance");
  if (r.group_id) return "Group — review group reservations before placing";
  if (r.meets_power_cap === "no" && !hasInvite(r)) return "Review power cap / invitation first";
  const choices = caps.filter(c => c.accepting && c.open_spaces > 0).sort((a,b) => b.open_spaces-a.open_spaces || a.tag.localeCompare(b.tag));
  const pref = choices.find(c => c.alliance_id === r.applied_alliance_id);
  if (pref) return "["+pref.tag+"] Preferred ("+pref.open_spaces+" open)";
  return choices.length ? choices.slice(0,3).map(c => "["+c.tag+"] "+c.open_spaces+" open").join(" · ") : "No unreserved open spaces";
}
export function duplicates(rows: AppRow[]) {
  const map = new Map<string,AppRow[]>();
  for (const r of rows) {
    const id = gamerId(r.player_id);
    const name = r.ingame_name.trim().normalize("NFKC").toLowerCase().replace(/\s+/g," ");
    for (const key of [id ? "Gamer ID: "+id : "", name && r.origin_state != null ? "Name + state: "+name+" / "+r.origin_state : ""]) {
      if (!key) continue;
      const found = map.get(key) ?? []; found.push(r); map.set(key,found);
    }
  }
  return [...map.entries()].filter(([k,v]) => v.length > 1 && (k.startsWith("Gamer ID") || new Set(v.map(r => gamerId(r.player_id))).size > 1));
}
