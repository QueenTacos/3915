import { useEffect } from "react";
import { supabase } from "./supabase";

export type AppRow = {
  id: string; cycle_id: string; application_number: number; created_at: string; reference: string;
  ingame_name: string; player_id: string; player_id_corrected: boolean; origin_state: number | null; furnace_level: string | null;
  power_millions: number | null; passes_owned: number | null; passes_required: number | null;
  meets_power_cap: "yes" | "no" | "pending"; enough_passes: "yes" | "no" | "pending";
  applied_alliance_id: string | null; assigned_alliance_id: string | null; contact_person: string | null; group_id: string | null;
  status: string; submission_source: string; invitation_stage: string; readiness: string; missing_fields: string[];
  updated_at: string; updated_by: string | null; created_by: string | null; version: number;
};

/** Fields leaders and admins may edit inline (the database enforces the same list). */
export const EDITABLE = new Set(["ingame_name", "origin_state", "furnace_level", "power_millions", "passes_owned", "passes_required", "contact_person"]);
const NUMERIC = new Set(["origin_state", "power_millions", "passes_owned", "passes_required"]);

export async function editApplication(row: AppRow, key: string, value: string) {
  if (!EDITABLE.has(key)) throw new Error("That field cannot be edited here.");
  const v = value.trim() === "" ? null : NUMERIC.has(key) ? Number(value) : value.trim();
  const { error } = await supabase.from("transfer_applications").update({ [key]: v, version: row.version }).eq("id", row.id);
  if (error) throw new Error(error.message.startsWith("conflict")
    ? "Someone else changed this application. The latest values have been loaded — review them and try again." : error.message);
}

/** Live updates: private channel; messages carry only ids/versions, so we refetch through RLS. */
export function useLive(topic: string | null, onChange: () => void) {
  useEffect(() => {
    if (!topic) return;
    const ch = supabase.channel(topic, { config: { private: true } }).on("broadcast", { event: "changed" }, () => onChange()).subscribe();
    const t = setInterval(onChange, 30_000);   // fallback if Realtime is unavailable
    return () => { supabase.removeChannel(ch); clearInterval(t); };
  }, [topic, onChange]);
}

export const ROSTER_EXPORT_COLUMNS = [
  { key: "reference", label: "Application Number" }, { key: "created_at", label: "Date & Time Added (UTC)" },
  { key: "ingame_name", label: "In-Game Name" }, { key: "player_id", label: "Player ID" }, { key: "origin_state", label: "State" },
  { key: "furnace_level", label: "Furnace Level" }, { key: "power_millions", label: "Power (Million)" },
  { key: "meets_power_cap", label: "Can/Does Meet Power Cap?" }, { key: "passes_owned", label: "Passes Owned" },
  { key: "passes_required", label: "Passes Required" }, { key: "enough_passes", label: "Enough Passes?" },
  { key: "applied_alliance", label: "Applied Alliance" }, { key: "assigned_alliance", label: "Assigned Alliance" },
  { key: "contact_person", label: "Contact Person" }, { key: "group_name", label: "Group Name" }, { key: "status", label: "Transfer Status" },
  { key: "readiness", label: "Readiness" }, { key: "submission_source", label: "Submission Source" },
];
