// SVS position appointments — administrator schedule (State 3929 SCHEDULE tab).
import { useCallback, useEffect, useMemo, useState } from "react";
import { supabase, rpc, errText } from "../../lib/supabase";
import { ExportDay } from "./ExportDay";
import { SCHEDULE_DAYS, fmtNum, type BagDoc } from "../../lib/svsBag";
import {
  availableMembersForSlot, manualAssignMember, optimizeScheduleForDay, pointsForMemberOnDay, resetScheduleForDay,
  scheduleFromRows, unassignedPlayersForDay, dayToRows, type Ctx, type Schedule, type SlotMember, type ApptRow,
} from "../../lib/svsSchedule";

type DayRow = { day: string; published: boolean; version: number };

export function AdminSchedule({ eventId, open, members, subs, allianceOf, stateNumber, optimizeBlocked }: { eventId: string; open: boolean; members: SlotMember[]; subs: Record<string, BagDoc>; allianceOf: Record<string, string>; stateNumber: number; optimizeBlocked?: string }) {
  const [exporting, setExporting] = useState(false); const [exportMsg, setExportMsg] = useState("");
  const [day, setDay] = useState(SCHEDULE_DAYS[0]);
  const [schedule, setSchedule] = useState<Schedule | null>(null); const [days, setDays] = useState<DayRow[]>([]);
  const [err, setErr] = useState(""); const [unsaved, setUnsaved] = useState(false); const [busy, setBusy] = useState(false);

  const load = useCallback(async () => {
    const [a, d] = await Promise.all([
      supabase.from("svs_appointments").select("day,slot_idx,user_id,manual").eq("event_id", eventId),
      supabase.from("svs_schedule_days").select("day,published,version").eq("event_id", eventId),
    ]);
    setSchedule(scheduleFromRows((a.data as ApptRow[]) ?? [], members)); setDays((d.data as DayRow[]) ?? []); setUnsaved(false); setErr("");
  }, [eventId, members]);
  useEffect(() => { load(); }, [load]);

  const ctx: Ctx | null = useMemo(() => (schedule ? { members, subs, schedule } : null), [members, subs, schedule]);
  if (!ctx || !schedule) return <p className="muted">Loading schedule…</p>;
  const dayRow = days.find((d) => d.day === day);
  const isPublished = !!dayRow?.published;

  // Every change is saved immediately as the day's draft; the screen keeps the
  // change if the save fails, so it can be retried or reloaded deliberately.
  const commit = async (next: Schedule) => {
    setSchedule(next); setBusy(true); setErr("");
    try {
      await rpc("svs_save_schedule_day", { p_event_id: eventId, p_day: day, p_slots: dayToRows(next[day]), p_expected_version: dayRow?.version ?? null });
      const d = await supabase.from("svs_schedule_days").select("day,published,version").eq("event_id", eventId);
      setDays((d.data as DayRow[]) ?? []); setUnsaved(false);
    } catch (e) {
      setUnsaved(true);
      setErr(/conflict/i.test(String((e as Error).message)) ? "Not saved — another administrator changed this day. Your version is still on screen." : `Not saved: ${errText(e)}`);
    }
    setBusy(false);
  };
  const togglePublish = async () => {
    setBusy(true); setErr("");
    try { await rpc("svs_set_schedule_published", { p_event_id: eventId, p_day: day, p_published: !isPublished, p_expected_version: dayRow?.version ?? null }); await load(); }
    catch (e) { setErr(errText(e)); }
    setBusy(false);
  };

  const slots = schedule[day] || [];
  const filled = slots.filter((s) => s.member).length;
  const scheduledPoints = slots.reduce((sum, s) => sum + (s.member ? pointsForMemberOnDay(ctx, s.member.id, day) : 0), 0);
  const unassigned = unassignedPlayersForDay(ctx, day);
  const ro = !open;

  return <>
    <div className="panel">
      <div className="planner-header" style={{ flexWrap: "wrap", gap: 8 }}>
        <div><strong>svs_schedule</strong><span className="eyebrow"> · POSITION APPOINTMENTS</span></div>
        <div className="row">
          <button disabled={ro || busy || unsaved || !!optimizeBlocked} title={optimizeBlocked} onClick={() => { if (!optimizeBlocked) commit(optimizeScheduleForDay(ctx, day)); }}>⚡ OPTIMIZE THIS DAY</button>
          <button className="secondary" disabled={ro || busy || unsaved} onClick={() => commit(resetScheduleForDay(ctx, day))}>RESET THIS DAY</button>
          <button className="secondary" onClick={() => { if (!isPublished) setExportMsg("This day must be published before exporting"); else { setExportMsg(""); setExporting(true); } }}>EXPORT DAY</button>
        </div>
      </div>
      <p className="muted" style={{ fontSize: 11 }}>OPTIMIZE fills every open slot with whoever's signed-up availability maximizes total points — it never touches or reassigns a slot you picked manually. RESET clears every slot except the ones you picked manually. Any change returns the day to draft until you publish it again.</p>
      {exportMsg && <p className="err">{exportMsg}</p>}
      {err && <p className="err">{err}</p>}
      {unsaved && <div className="row" style={{ marginBottom: 8 }}><button className="secondary" onClick={() => commit(schedule)}>RETRY SAVE</button><button className="secondary" onClick={load}>LOAD LATEST SCHEDULE</button></div>}
      {exporting && <ExportDay day={day} slots={slots} allianceOf={allianceOf} stateNumber={stateNumber} onClose={() => setExporting(false)} />}
      <div className="day-tabs">{SCHEDULE_DAYS.map((d) => <button key={d} className={d === day ? "active" : ""} onClick={() => { setDay(d); setExportMsg(""); }}>{d.toUpperCase()}{days.find((x) => x.day === d)?.published ? " ●" : ""}</button>)}</div>
      <div className="fill-status" style={{ display: "flex", alignItems: "center", justifyContent: "space-between", gap: 10, flexWrap: "wrap" }}>
        <span>{filled} / {slots.length} SLOTS FILLED · {fmtNum(scheduledPoints)} SCHEDULED PTS · PROVISIONAL</span>
        <span className="row">
          <span className={`badge ${isPublished ? "b-yes" : "b-missing"}`}>{isPublished ? "● PUBLISHED" : "○ DRAFT"}</span>
          <button className={isPublished ? "secondary" : ""} disabled={ro || busy || unsaved} onClick={togglePublish}>{isPublished ? "Unpublish this day" : "Publish this day"}</button>
        </span>
      </div>
      <div className="slot-grid">
        {slots.map((s, i) => {
          const avail = availableMembersForSlot(ctx, day, i);
          const assignedElsewhere = new Set(slots.filter((o, j) => j !== i && o.member).map((o) => o.member!.id));
          const currentMember = s.member ? members.find((m) => m.id === s.member!.id) ?? s.member : null;
          const optionMembers = avail.filter((m) => !assignedElsewhere.has(m.id));
          const grandfathered = !!currentMember && !optionMembers.some((m) => m.id === currentMember.id);
          if (grandfathered && currentMember) optionMembers.push(currentMember);
          return <div className="slot-cell" key={i}>
            <div className={`slot ${s.member ? "filled" : "empty"}`}>
              <span className="time">{s.time}</span>
              <select disabled={ro || busy || unsaved} value={s.member?.id ?? ""} onChange={(e) => commit(manualAssignMember(ctx, day, i, e.target.value || null))}
                style={{ flex: 1, margin: "0 8px", padding: "3px 6px", fontSize: 11.5, minWidth: 0 }}>
                <option value="">— EMPTY —</option>
                {optionMembers.map((m) => <option key={m.id} value={m.id}>{m.name}{grandfathered && currentMember && m.id === currentMember.id ? " (didn't sign up for this slot)" : ""}</option>)}
              </select>
              {!optionMembers.length && <span style={{ fontSize: 10.5, color: "var(--text-faint)" }}>no signups for this slot</span>}
              {s.member && <span style={{ fontSize: 11, color: "var(--accent-amber)", whiteSpace: "nowrap" }}>{fmtNum(pointsForMemberOnDay(ctx, s.member.id, day))} pts</span>}
              {s.manual && s.member && <span title="Manually assigned — RESET and OPTIMIZE won't touch this slot" style={{ fontSize: 10, color: "var(--accent-pink)", whiteSpace: "nowrap" }}>📌 manual</span>}
            </div>
            {avail.length ? <div className="slot-avail">Available: {avail.map((m) => `${m.name} (${fmtNum(pointsForMemberOnDay(ctx, m.id, day))} pts)`).join(", ")}</div>
              : <div className="slot-avail empty-avail">no submissions for this slot</div>}
          </div>;
        })}
      </div>
    </div>
    <div className="panel">
      <div className="planner-header"><strong>Unassigned players</strong><span className="eyebrow"> · eligible, {fmtNum(unassigned.length)} with no submitted availability for {day}</span></div>
      <p className="muted" style={{ fontSize: 11.5 }}>These members are eligible and have real points on the line for this day, but never tapped a time slot for it — "no slots selected" is treated as <b>availability unknown</b>, not "available anytime," so the optimizer skips them entirely. Confirm their availability yourself, then use the dropdown to place them — it only offers slots that are currently open.</p>
      {unassigned.length ? <div style={{ overflowX: "auto" }}><table className="simple"><thead><tr><th>PLAYER</th><th>POTENTIAL POINTS</th><th>STATUS</th><th>ASSIGN SLOT</th></tr></thead><tbody>
        {unassigned.map(({ member, points, currentSlotIdx }) => {
          const openIdxs = slots.map((_s, i) => i).filter((i) => !slots[i].member || i === currentSlotIdx);
          return <tr key={member.id}><td>{member.name}</td><td>{fmtNum(points)}</td>
            <td>{currentSlotIdx !== -1 ? <span className="ok">Assigned · {slots[currentSlotIdx].time}</span> : <span className="muted">Unassigned · not counted in scheduled pts</span>}</td>
            <td><select disabled={ro || busy || unsaved} value={currentSlotIdx === -1 ? "" : String(currentSlotIdx)} onChange={(e) => {
              const slotIdx = e.target.value === "" ? null : Number(e.target.value);
              let next = schedule;
              if (currentSlotIdx !== -1 && currentSlotIdx !== slotIdx) next = manualAssignMember({ ...ctx, schedule: next }, day, currentSlotIdx, null);
              if (slotIdx !== null) next = manualAssignMember({ ...ctx, schedule: next }, day, slotIdx, member.id);
              commit(next);
            }}><option value="">— unassigned —</option>{openIdxs.map((i) => <option key={i} value={i}>{slots[i].time}</option>)}</select></td></tr>;
        })}</tbody></table></div>
        : <span className="muted">Everyone eligible for {day} has submitted at least one time slot.</span>}
    </div>
  </>;
}
