import Papa from "papaparse";

// Cells starting with = + - @ are prefixed so spreadsheets never run them as formulas.
const safe = (v: unknown) => {
  const s = v === null || v === undefined ? "" : String(v);
  return /^[=+\-@]/.test(s) ? `'${s}` : s;
};

export function downloadCsv(filename: string, rows: Record<string, unknown>[], columns: { key: string; label: string }[]) {
  const data = rows.map((r) => Object.fromEntries(columns.map((c) => [c.label, safe(r[c.key])])));
  const csv = "﻿" + Papa.unparse(data, { columns: columns.map((c) => c.label) });
  const a = document.createElement("a");
  a.href = URL.createObjectURL(new Blob([csv], { type: "text/csv;charset=utf-8" }));
  a.download = filename;
  a.click();
  URL.revokeObjectURL(a.href);
}

export const utcStamp = () => new Date().toISOString().slice(0, 10);

export const TEMPLATE_COLUMNS = [
  "In-Game Name", "Player ID", "State", "Furnace Level", "Power (Million)", "Transfer Passes Owned", "Transfer Passes Required", "Contact Person",
];
const MAP: Record<string, string> = {
  "In-Game Name": "ingame_name", "Player ID": "player_id", "State": "origin_state", "Furnace Level": "furnace_level",
  "Power (Million)": "power_millions", "Transfer Passes Owned": "passes_owned", "Transfer Passes Required": "passes_required",
  "Contact Person": "contact_person",
};

export function downloadTemplate() {
  const csv = "﻿" + Papa.unparse({ fields: TEMPLATE_COLUMNS, data: [] });
  const a = document.createElement("a");
  a.href = URL.createObjectURL(new Blob([csv], { type: "text/csv" }));
  a.download = "transfer-roster-template.csv";
  a.click();
}

/** Parse an uploaded roster CSV into the fields the database expects. */
export function parseRoster(text: string): Record<string, string | number>[] {
  const res = Papa.parse<Record<string, string>>(text.replace(/^﻿/, ""), { header: true, skipEmptyLines: true });
  return res.data.map((row) => {
    const out: Record<string, string | number> = {};
    for (const [label, key] of Object.entries(MAP)) {
      const v = (row[label] ?? "").trim();
      if (v !== "") out[key] = v;
    }
    return out;
  });
}
