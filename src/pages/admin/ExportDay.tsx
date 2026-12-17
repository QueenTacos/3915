// Export Day (State 3929 export modal): screenshot table + Discord copy text.
import { useState } from "react";
import { exportBlocks, exportDayAlliances, exportFilteredEntries, EXPORT_MAX_ENTRIES_PER_BLOCK, type ExportRange, type Slot } from "../../lib/svsSchedule";

async function copy(text: string) {
  try { await navigator.clipboard.writeText(text); }
  catch {
    const ta = document.createElement("textarea"); ta.value = text; ta.style.position = "fixed"; ta.style.opacity = "0";
    document.body.appendChild(ta); ta.select(); document.execCommand("copy"); ta.remove();
  }
}

export function ExportDay({ day, slots, allianceOf, stateNumber, onClose }: { day: string; slots: Slot[]; allianceOf: Record<string, string>; stateNumber: number; onClose: () => void }) {
  const [range, setRange] = useState<ExportRange>("full"); const [alliance, setAlliance] = useState(""); const [copied, setCopied] = useState(-1);
  const rows = exportFilteredEntries(slots, allianceOf, range, alliance);
  const blocks = exportBlocks(day, rows, alliance);
  return (
    <div className="modal-bg" onClick={(e) => { if (e.target === e.currentTarget) onClose(); }}>
      <div style={{ width: "100%", maxWidth: 520 }}>
        <div className="row" style={{ justifyContent: "space-between", marginBottom: 10 }}>
          <span style={{ fontSize: 10.5, letterSpacing: ".08em", color: "var(--text-faint)" }}>SCREENSHOT OR COPY ↓</span>
          <button className="secondary" onClick={onClose}>CLOSE ✕</button>
        </div>
        <div className="row" style={{ marginBottom: 12, flexWrap: "nowrap" }}>
          <select style={{ flex: 1 }} value={range} onChange={(e) => setRange(e.target.value as ExportRange)}>
            <option value="full">Full day</option><option value="first">1st half · 00:00-11:30</option><option value="second">2nd half · 12:00-23:30</option></select>
          <select style={{ flex: 1 }} value={alliance} onChange={(e) => setAlliance(e.target.value)}>
            <option value="">All alliances</option>{exportDayAlliances(slots, allianceOf).map((a) => <option key={a}>{a}</option>)}</select>
        </div>
        <div style={{ background: "#fff", color: "#1a1a1a", borderRadius: 10, padding: 18, maxHeight: "78vh", overflowY: "auto" }}>
          <div style={{ fontSize: 16, fontWeight: 700 }}>{day} — Buff Schedule</div>
          <div style={{ fontSize: 11.5, color: "#6b7280", marginTop: 2, marginBottom: 14 }}>{slots.length} slots · State {stateNumber} · times in UTC</div>
          {rows.length ? <table style={{ width: "100%", borderCollapse: "collapse", fontSize: 12.5 }}>
            <thead><tr style={{ textAlign: "left", color: "#6b7280", fontSize: 10.5, letterSpacing: ".04em" }}><th style={{ padding: "4px 6px" }}>TIME (UTC)</th><th style={{ padding: "4px 6px" }}>ALLY</th><th style={{ padding: "4px 6px" }}>NAME</th></tr></thead>
            <tbody>{rows.map((r) => <tr key={r.time} style={{ borderTop: "1px solid #eee" }}>
              <td style={{ padding: 6, color: "#374151" }}>{r.time}</td>
              <td style={{ padding: 6 }}><span style={{ display: "inline-block", padding: "2px 9px", borderRadius: 10, fontSize: 11, fontWeight: 700, background: "#7c3aed26", color: "#7c3aed", border: "1px solid #7c3aed66" }}>{r.alliance}</span></td>
              <td style={{ padding: 6, color: "#111827", fontWeight: 600 }}>[{r.alliance}]{r.name}</td></tr>)}</tbody></table>
            : <div style={{ color: "#6b7280", fontSize: 12.5, padding: "12px 0" }}>No assigned slots match this filter.</div>}
          <div style={{ marginTop: 16, paddingTop: 12, borderTop: "1px solid #eee" }}>
            <div style={{ fontSize: 11, color: "#9ca3af", letterSpacing: ".04em", marginBottom: 8 }}>
              {alliance ? `${alliance} CHAT TEXT` : "STATE TEXT"} · DISCORD{blocks.length > 1 ? ` · ${blocks.length} POSTS (max ${EXPORT_MAX_ENTRIES_PER_BLOCK} per post)` : ""}</div>
            {blocks.map((b, i) => <div key={i} style={{ background: "#f9fafb", border: "1px solid #eee", borderRadius: 8, padding: "10px 12px", marginBottom: 8 }}>
              <div className="row" style={{ justifyContent: "space-between", marginBottom: 6 }}>
                <span style={{ fontSize: 11.5, color: "#374151", fontWeight: 600 }}>{b.heading}</span>
                <button onClick={async () => { await copy(b.text); setCopied(i); setTimeout(() => setCopied(-1), 1500); }}>{copied === i ? "COPIED ✓" : "COPY TEXT"}</button></div>
              <pre style={{ margin: 0, background: "#111827", color: "#f9fafb", fontFamily: "'SF Mono',Consolas,monospace", fontSize: 11, lineHeight: 1.6, borderRadius: 6, padding: 10, whiteSpace: "pre-wrap" }}>{b.text}</pre>
              <div style={{ fontSize: 10.5, color: "#9ca3af", marginTop: 4 }}>{b.text.length} chars</div></div>)}
          </div>
        </div>
      </div>
    </div>
  );
}
