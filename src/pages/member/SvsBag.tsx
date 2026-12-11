// SVS My Bag wizard (Backpack → Review → Time Slots → Submit), State 3929 flow.
import { useCallback, useEffect, useRef, useState } from "react";
import { supabase, rpc, errText } from "../../lib/supabase";
import { useReason } from "../../components/ui";
import {
  BAG_SECTIONS, SCHEDULE_DAYS, blankDraft, loadDraft, computeBagPoints, generalSpeedupAllocation, countSelectedSlots, bestBuffDay,
  dayEligible, isGatedDay, isTroopDay, isConstructionDay, isResearchDay, constructionOpportunityOpen, researchOpportunityOpen,
  constructionFullyMaxed, constructionPartiallyMaxed, researchFullyMaxed, researchPartiallyMaxed, troopDayEligible,
  luckyWheelSpins, LUCKY_WHEEL_BUNDLE_COST, LUCKY_WHEEL_SINGLE_COST, LUCKY_WHEEL_BUNDLE_SPINS, LUCKY_WHEEL_SPIN_PTS, LUCKY_WHEEL_SPIN_CAP,
  slotTimeLabel, furnaceOptions, fmtNum, bagSubmissionIsComplete, type BagDoc, type BagValues, type BagField,
} from "../../lib/svsBag";

export type BagRow = { event_id: string; user_id: string; draft: BagDoc | null; submitted: BagDoc | null; submitted_at: string | null; draft_saved_at: string | null; version: number };
type Step = "backpack" | "review" | "timeslots" | "submit";
const STEPS: [Step, string][] = [["backpack", "BACKPACK"], ["review", "REVIEW"], ["timeslots", "TIME SLOTS"], ["submit", "SUBMIT"]];
const DRAFT_SAVE_DEBOUNCE_MS = 700;

export function useBag(eventId: string, userId: string | undefined) {
  const [row, setRow] = useState<BagRow | null>(null); const [loaded, setLoaded] = useState(false);
  const reload = useCallback(async () => {
    if (!eventId || !userId) return;
    const { data } = await supabase.from("svs_bags").select("*").eq("event_id", eventId).eq("user_id", userId).maybeSingle();
    setRow(data as BagRow | null); setLoaded(true);
  }, [eventId, userId]);
  useEffect(() => { setLoaded(false); reload(); }, [reload]);
  return { row, setRow, loaded, reload };
}

const backupKey = (e: string, u: string) => `s3915.bag.${e}.${u}`;
type Backup = { doc: BagDoc; at: string };
const readBackup = (k: string): Backup | null => { try { return JSON.parse(localStorage.getItem(k) || "null"); } catch { return null; } };
const writeBackup = (k: string, doc: BagDoc) => { try { localStorage.setItem(k, JSON.stringify({ doc, at: new Date().toISOString() })); } catch { /* storage unavailable */ } };
const clearBackup = (k: string) => { try { localStorage.removeItem(k); } catch { /* storage unavailable */ } };

export function BagWizard({ eventId, userId, open, adminEdit, onDone }: { eventId: string; userId: string; open: boolean; adminEdit?: boolean; onDone?: () => void }) {
  const { row, setRow, loaded, reload } = useBag(eventId, userId);
  const [draft, setDraft] = useState<BagDoc | null>(null);
  const [step, setStep] = useState<Step>("backpack"); const [dayTab, setDayTab] = useState(SCHEDULE_DAYS[0]);
  const [status, setStatus] = useState(""); const [err, setErr] = useState(""); const [busy, setBusy] = useState(false);
  const [conflict, setConflict] = useState(false); const [restore, setRestore] = useState<Backup | null>(null);
  const [mySlots, setMySlots] = useState<{ day: string; slot_idx: number }[]>([]); const [warned, setWarned] = useState(false);
  const timer = useRef<number | null>(null); const pending = useRef<BagDoc | null>(null);
  const chain = useRef<Promise<void>>(Promise.resolve()); // every write runs in order, one at a time
  const rowRef = useRef<BagRow | null>(null); rowRef.current = row;
  const baseRef = useRef<string | null>(null);              // submission this edit is based on
  const draftRef = useRef<BagDoc | null>(null); draftRef.current = draft;
  const bk = backupKey(eventId, userId);
  const reason = useReason();

  useEffect(() => {
    if (!loaded) return;
    baseRef.current = row?.submitted_at ?? null;
    setDraft(loadDraft(row?.submitted ?? null, adminEdit ? null : row?.draft ?? null));
    if (!adminEdit) {
      const b = readBackup(bk); const serverAt = row?.draft_saved_at ?? row?.submitted_at ?? "";
      if (b && b.at > serverAt) setRestore(b); else clearBackup(bk);
      rpc<{ day: string; slot_idx: number }[]>("svs_my_appointments", { p_event_id: eventId }).then(setMySlots).catch(() => setMySlots([]));
    }
  }, [loaded]); // eslint-disable-line react-hooks/exhaustive-deps

  const enqueue = (fn: () => Promise<void>) => (chain.current = chain.current.then(fn, fn));

  const writeDraft = useCallback(() => enqueue(async () => {
    const doc = pending.current; if (!doc || adminEdit || !open) return;
    pending.current = null;
    const cur = rowRef.current;
    const q = cur
      ? supabase.from("svs_bags").update({ draft: doc, draft_based_on: baseRef.current, version: cur.version }).eq("event_id", eventId).eq("user_id", userId).select().single()
      : supabase.from("svs_bags").insert({ event_id: eventId, user_id: userId, draft: doc, draft_based_on: null }).select().single();
    const { data, error } = await q;
    if (error) {
      pending.current = pending.current ?? doc;            // keep the unsaved entries
      writeBackup(bk, draftRef.current ?? doc);
      const c = /conflict|duplicate key/i.test(error.message); setConflict(c); setStatus("");
      setErr(c ? "This bag was changed in another session or by an administrator. Your entries are still on screen and kept on this device — nothing was overwritten." : `Draft not saved: ${errText(error)} Your entries are still on screen and kept on this device.`);
      return;
    }
    rowRef.current = data as BagRow; setRow(data as BagRow); setErr("");
    if (!pending.current) clearBackup(bk);
    setStatus(`Draft saved ${new Date().toISOString().slice(11, 19)} UTC`);
  }), [adminEdit, open, eventId, userId, bk, setRow]); // eslint-disable-line react-hooks/exhaustive-deps

  const flushNow = useCallback(() => { if (timer.current) { clearTimeout(timer.current); timer.current = null; } if (pending.current && !conflict) writeDraft(); }, [writeDraft, conflict]);
  useEffect(() => {
    window.addEventListener("pagehide", flushNow); window.addEventListener("beforeunload", flushNow);
    return () => { window.removeEventListener("pagehide", flushNow); window.removeEventListener("beforeunload", flushNow); flushNow(); };
  }, [flushNow]);

  const update = (fn: (d: BagDoc) => BagDoc) => setDraft((d) => {
    if (!d) return d;
    const next = fn(structuredClone(d));
    if (!adminEdit && open) {
      pending.current = next; writeBackup(bk, next); setWarned(false);
      if (conflict) return next;                             // wait for the member to resolve the conflict
      setStatus("Saving draft…");
      if (timer.current) clearTimeout(timer.current);
      timer.current = window.setTimeout(() => { timer.current = null; writeDraft(); }, DRAFT_SAVE_DEBOUNCE_MS);
    }
    return next;
  });
  const setVal = (k: string, v: BagValues[string]) => update((d) => { d.values[k] = v; return d; });

  const loadLatest = async () => {                          // discard local changes
    if (timer.current) clearTimeout(timer.current); pending.current = null; clearBackup(bk);
    const { data } = await supabase.from("svs_bags").select("*").eq("event_id", eventId).eq("user_id", userId).maybeSingle();
    const r = data as BagRow | null; rowRef.current = r; setRow(r); baseRef.current = r?.submitted_at ?? null;
    setDraft(loadDraft(r?.submitted ?? null, r?.draft ?? null)); setConflict(false); setErr(""); setRestore(null); setStatus("Latest saved version loaded.");
  };
  const keepMine = async () => {                            // save local entries on top of the latest version
    const { data } = await supabase.from("svs_bags").select("*").eq("event_id", eventId).eq("user_id", userId).maybeSingle();
    const r = data as BagRow | null; rowRef.current = r; setRow(r); baseRef.current = r?.submitted_at ?? null;
    setConflict(false); setErr(""); pending.current = draftRef.current; writeDraft();
  };

  if (!loaded || !draft) return <p className="muted">Loading…</p>;
  const ro = !open && !adminEdit;

  const submit = async (notes: string) => {
    setErr("");
    const doc: BagDoc = { ...draft, notes };
    if (adminEdit) {
      reason.ask("Save this member's bag", async (r) => {
        await rpc("svs_admin_save_bag", { p_event_id: eventId, p_user_id: userId, p_submitted: doc, p_expected_version: row?.version ?? null, p_reason: r });
        setStatus("Saved."); onDone?.(); reload();
      });
      return;
    }
    const lost = mySlots.filter((m) => !(doc.availabilityType === "all" ? doc.slots.all[m.slot_idx] : (doc.slots.byDay[m.day] || [])[m.slot_idx]));
    if (lost.length && !warned) { setWarned(true); return; }
    setBusy(true);
    if (timer.current) { clearTimeout(timer.current); timer.current = null; } pending.current = null;
    await enqueue(async () => {
      const cur = rowRef.current;
      const { data, error } = cur
        ? await supabase.from("svs_bags").update({ submitted: doc, draft: null, draft_based_on: baseRef.current, version: cur.version }).eq("event_id", eventId).eq("user_id", userId).select().single()
        : await supabase.from("svs_bags").insert({ event_id: eventId, user_id: userId, submitted: doc, draft_based_on: null }).select().single();
      if (error) {
        writeBackup(bk, doc); const c = /conflict|duplicate key/i.test(error.message); setConflict(c);
        setErr(c ? "Not submitted — this bag was changed in another session or by an administrator. Your entries are still on screen." : `Not submitted: ${errText(error)} Your entries are still on screen.`);
        return;
      }
      const r = data as BagRow; rowRef.current = r; setRow(r); baseRef.current = r.submitted_at; clearBackup(bk);
      setStatus("Submitted."); setStep("backpack"); onDone?.();
    });
    setBusy(false);
  };
  const lostSlots = warned ? mySlots.filter((m) => !(draft.availabilityType === "all" ? draft.slots.all[m.slot_idx] : (draft.slots.byDay[m.day] || [])[m.slot_idx])) : [];

  const stepIdx = STEPS.findIndex(([s]) => s === step);
  return (
    <div className="panel">
      <div className="wizard-steps">
        {STEPS.map(([s, l], i) => <div key={s} className={`step${i < stepIdx ? " done" : i === stepIdx ? " active" : ""}`} style={{ cursor: "pointer" }} onClick={() => setStep(s)}>
          <div className="bar" /><div className="label">{l}</div></div>)}
      </div>
      <div className="row" style={{ justifyContent: "space-between", marginBottom: 8 }}>
        <span className="muted">{ro ? "This SVS event is closed — view only." : adminEdit ? "Administrator edit — a reason is required when saving." : row?.submitted_at ? `Submitted ${row.submitted_at.slice(0, 16).replace("T", " ")} UTC${row.draft ? " · unsubmitted changes saved as draft" : ""}` : "Not submitted yet — changes autosave as a draft."}</span>
        <span className="ok">{status}</span>
      </div>
      {restore && <div className="panel" style={{ borderColor: "var(--accent-amber)" }}><p className="err" style={{ color: "var(--accent-amber)" }}>Unsaved changes from {restore.at.slice(0, 16).replace("T", " ")} UTC were kept on this device.</p>
        <div className="row"><button onClick={() => { setRestore(null); update(() => restore.doc); }}>RESTORE THEM</button><button className="secondary" onClick={() => { clearBackup(bk); setRestore(null); }}>DISCARD</button></div></div>}
      {err && <p className="err">{err}</p>}
      {conflict && <div className="row" style={{ marginBottom: 10 }}><button className="secondary" onClick={loadLatest}>LOAD LATEST SAVED VERSION</button><button className="secondary" onClick={keepMine}>KEEP MY CHANGES</button></div>}
      {!conflict && err && !adminEdit && <button className="secondary" style={{ marginBottom: 10 }} onClick={() => { pending.current = draftRef.current; writeDraft(); }}>RETRY SAVE</button>}
      {lostSlots.length > 0 && <div className="panel" style={{ borderColor: "var(--accent-amber)", color: "var(--accent-amber)", fontSize: 12 }}><b>Heads up — this won't change the schedule automatically:</b><br />
        {lostSlots.map((w) => <span key={w.day + w.slot_idx}>You are currently scheduled for {slotTimeLabel(w.slot_idx)} on {w.day}, but {slotTimeLabel(w.slot_idx)} is no longer included in your selected availability.<br /></span>)}
        Your schedule slot stays as-is unless an administrator changes it. Press SUBMIT again to confirm.</div>}
      <fieldset disabled={ro} style={{ border: 0, padding: 0, margin: 0 }}>
        {step === "backpack" && <Backpack d={draft} setVal={setVal} onNext={() => setStep("review")} />}
        {step === "review" && <Review d={draft} onBack={() => setStep("backpack")} onNext={() => setStep("timeslots")} />}
        {step === "timeslots" && <TimeSlots d={draft} update={update} dayTab={dayTab} setDayTab={setDayTab} onBack={() => setStep("review")} onNext={() => setStep("submit")} />}
        {step === "submit" && <SubmitStep d={draft} busy={busy} onBack={() => setStep("timeslots")} onSubmit={submit} resubmit={!!row?.submitted} />}
      </fieldset>
      {reason.node}
    </div>
  );
}

function Backpack({ d, setVal, onNext }: { d: BagDoc; setVal: (k: string, v: BagValues[string]) => void; onNext: () => void }) {
  const v = d.values;
  const field = (f: BagField) => {
    if (f.type === "select") return (
      <div className="field" key={f.key}><label>{f.label}<span className="rate">{f.rateNote}</span></label>
        <select value={String(v[f.key] ?? "")} onChange={(e) => setVal(f.key, e.target.value)}>
          <option value="">Select…</option>{furnaceOptions().map((o) => <option key={o}>{o}</option>)}</select></div>);
    if (f.type === "toggle") return (
      <div className="field" key={f.key}><label>{f.label}<span className="rate">{f.rateNote}</span></label>
        <button type="button" className={v[f.key] ? "" : "secondary"} style={{ width: "100%" }} onClick={() => setVal(f.key, !v[f.key])}>{v[f.key] ? "✓ MAXED" : "NOT MAXED"}</button></div>);
    const hl = f.standout || f.wildcard;
    return (
      <div className="field" key={f.key} style={hl ? { gridColumn: "1 / -1", background: "rgba(255,176,32,.06)", border: "1px solid var(--accent-amber)", borderRadius: 8, padding: "12px 14px" } : undefined}>
        <label>{f.label}{f.standout && <span style={{ color: "var(--accent-amber)", fontSize: 10, letterSpacing: 1 }}> ★ REQUIRED</span>}{f.wildcard && <span style={{ color: "var(--accent-amber)", fontSize: 10, letterSpacing: 1 }}> ★ WILDCARD</span>}<span className="rate">{f.rateNote}</span></label>
        <div className="field-unit" style={hl ? { maxWidth: 220 } : undefined}>
          <input type="number" min={0} inputMode="numeric" placeholder="0" value={v[f.key] === undefined || v[f.key] === null ? "" : String(v[f.key])}
            onChange={(e) => setVal(f.key, Number(e.target.value) || 0)}
            onBlur={(e) => { if (f.syncTo) setVal(f.syncTo, Number(e.target.value) || 0); }} />
          {f.unit && <span className="unit-suffix">{f.unit}</span>}
        </div>
        {f.staminaCalc && <StaminaCalc cans={v[f.key]} />}
        {f.gemsCalc && <GemsCalc gems={v[f.key]} />}
        {f.statusKey && <DayStatus statusKey={f.statusKey} values={v} />}
      </div>);
  };
  return <>
    {BAG_SECTIONS.map((s) => <div key={s.title}>
      <div className="section-title">{s.title}</div>
      {s.title === "SPEEDUPS" && <p className="muted" style={{ margin: "-4px 0 12px" }}>Enter what you have banked — Construction, Research, and Troop auto-fill into their matching day below. <b>General</b> is a wildcard: allocate it to the day(s) you want below.</p>}
      {s.title === "D4 — TROOP TRAINING" && <p className="muted" style={{ margin: "-4px 0 12px" }}><b style={{ color: "var(--accent-amber)" }}>Required:</b> Troop Train / Promotion Speedups (below) — this is what determines your Troop Day slot.</p>}
      <div className="field-grid">{s.fields.map(field)}</div>
      {s.title === "SPEEDUPS" && <GeneralPanel v={v} setVal={setVal} />}
    </div>)}
    <button style={{ marginTop: 14 }} onClick={onNext}>NEXT → REVIEW POINTS</button>
  </>;
}

function GeneralPanel({ v, setVal }: { v: BagValues; setVal: (k: string, val: BagValues[string]) => void }) {
  const total = Number(v.sp_general) || 0; const a = generalSpeedupAllocation(v);
  const days = [["d1", "Day 1 — Construction"], ["d2", "Day 2 — Research"], ["d3", "Day 4 — Troop"]] as const;
  return <div style={{ marginTop: 14 }}>
    <div className="rate" style={{ letterSpacing: ".5px", fontSize: 10.5, color: "var(--text-faint)" }}>USE GENERAL SPEEDUPS ON</div>
    <p className="muted">Select the day(s) you want to use your General Speedups on. Check Split Evenly to divide them equally across the selected days, or leave it unchecked to enter a custom amount for each day.</p>
    <div className="row" style={{ gap: 18 }}>{days.map(([k, l]) => <label key={k} className="row"><input type="checkbox" checked={!!v[`sp_general_use_${k}`]} onChange={(e) => setVal(`sp_general_use_${k}`, e.target.checked)} /> {l}</label>)}</div>
    <label className="row" style={{ margin: "10px 0" }}><input type="checkbox" checked={a.splitEven} onChange={(e) => setVal("sp_general_split_even", e.target.checked)} /> Split Evenly Across Selected Days</label>
    <div className="field-grid">{days.map(([k, l]) => <div className="field" key={k}><label>{l}</label>
      {a.splitEven ? <div style={{ fontSize: 13 }}>{fmtNum(a[k])} min</div>
        : <div className="field-unit"><input type="number" min={0} disabled={!v[`sp_general_use_${k}`]} value={v[`sp_general_use_${k}`] ? Number(v[`sp_general_alloc_${k}`]) || 0 : 0}
            onChange={(e) => setVal(`sp_general_alloc_${k}`, Number(e.target.value) || 0)} /><span className="unit-suffix">min</span></div>}</div>)}</div>
    {a.noneSelected && <p className="err">Select at least one day to allocate your {fmtNum(total)} min of General Speedups.</p>}
    {a.overAllocated && <p className="err">Allocated minutes exceed your total General Speedups — reduce one or more days below.</p>}
    <p className={a.remaining < 0 ? "err" : "muted"}>Remaining General Speedups: {fmtNum(a.remaining)} min</p>
  </div>;
}

function StaminaCalc({ cans }: { cans: unknown }) {
  const stamina = (Number(cans) || 0) * 10;
  if (!stamina) return <div className="rate muted" style={{ marginTop: 6 }}>Enter your stamina cans to see what that stamina can earn.</div>;
  const beasts = Math.floor(stamina / 10), terrors = Math.floor(stamina / 25);
  const bt = beasts * 12000, tt = terrors * 30000;
  const verdict = bt > tt ? `Beasts earn ${fmtNum(bt - tt)} more pts — no stamina left over.` : tt > bt ? `Polar Terror rallies earn ${fmtNum(tt - bt)} more pts.` : "Both options earn the same total.";
  return <div className="rate" style={{ marginTop: 6, lineHeight: 1.6 }}>
    <div className="muted" style={{ fontSize: 10.5, letterSpacing: ".5px" }}>OPTIMAL STAMINA USE FOR MOST POINTS</div>
    {fmtNum(stamina)} stamina from {fmtNum(Number(cans) || 0)} can{Number(cans) === 1 ? "" : "s"}<br />
    • Up to <b>{beasts}</b> Lv.26-30 beasts → {fmtNum(bt)} pts<br />• Up to <b>{terrors}</b> Polar Terror rallies (25 stamina each) → {fmtNum(tt)} pts<br />
    <span style={{ color: "var(--accent-amber)" }}>{verdict}</span></div>;
}

function GemsCalc({ gems }: { gems: unknown }) {
  const g = Number(gems) || 0;
  if (!g) return <div className="rate muted" style={{ marginTop: 6 }}>Enter total gems spent on the Lucky Wheel to see spins and points. You also get 1 free spin/day for 3 days (24,000 pts total) — free, no gems needed.</div>;
  const bundles = Math.floor(g / LUCKY_WHEEL_BUNDLE_COST), remainder = g - bundles * LUCKY_WHEEL_BUNDLE_COST, singles = Math.floor(remainder / LUCKY_WHEEL_SINGLE_COST);
  const spins = luckyWheelSpins(g), capped = bundles * LUCKY_WHEEL_BUNDLE_SPINS + singles > LUCKY_WHEEL_SPIN_CAP;
  return <div className="rate" style={{ marginTop: 6, lineHeight: 1.6 }}>
    <div className="muted" style={{ fontSize: 10.5, letterSpacing: ".5px" }}>OPTIMAL GEM USE FOR MOST POINTS</div>
    {fmtNum(g)} gems<br />• {bundles} bundle{bundles === 1 ? "" : "s"} of 10 (13,500 gems each) = {bundles * LUCKY_WHEEL_BUNDLE_SPINS} spins<br />
    • {singles} single spin{singles === 1 ? "" : "s"} from the {fmtNum(remainder)} gems left over<br />
    = {spins} spins{capped ? " (capped at the 150-spin event limit)" : ""} → {fmtNum(spins * LUCKY_WHEEL_SPIN_PTS)} pts<br />
    <span style={{ color: "var(--accent-amber)" }}>+ 1 free spin/day for 3 days (24,000 pts total) — free, not counted above. If that day's free spin is still banked, buying a 10-pack that day only costs 12,000 gems instead of 13,500.</span></div>;
}

function DayStatus({ statusKey, values }: { statusKey: "construction" | "research" | "troop"; values: BagValues }) {
  const alloc = generalSpeedupAllocation(values);
  const allocMins = alloc[statusKey === "construction" ? "d1" : statusKey === "research" ? "d2" : "d3"] || 0;
  const allocNote = allocMins ? ` (incl. ${fmtNum(allocMins)} allocated from General)` : "";
  let tone: "ok" | "warn" | "closed", primary: string;
  if (statusKey === "construction") {
    const mins = (Number(values?.d1_construction) || 0) + allocMins;
    if (constructionFullyMaxed(values)) { tone = "closed"; primary = "Furnace at the state's current cap AND War Academy maxed — Construction speedups score 0 pts. Day 1 points now come only from Chief Charm."; }
    else if (constructionPartiallyMaxed(values)) { tone = mins > 0 ? "warn" : "closed"; primary = mins > 0 ? `${fmtNum(mins)} min banked${allocNote} — furnace cap or War Academy is maxed (not both), so this may be eligible for a Construction Day time slot.` : "Furnace cap or War Academy is maxed (not both) — bank Construction minutes and you may still be eligible for a Construction Day time slot."; }
    else { tone = mins > 0 ? "ok" : "closed"; primary = mins > 0 ? `${fmtNum(mins)} min banked${allocNote} — eligible for a Construction Day time slot.` : "0 minutes — no real capacity to build on Construction Day, and no Construction Day time slot (see TIME SLOTS)."; }
  } else if (statusKey === "research") {
    const mins = (Number(values?.d2_research) || 0) + allocMins;
    if (researchFullyMaxed(values)) { tone = "closed"; primary = "War Academy Research AND Tech Research both maxed — Research speedups score 0 pts here. Fire Crystal Shards, sigils, books, and hero shards still count."; }
    else if (researchPartiallyMaxed(values)) { tone = mins > 0 ? "warn" : "closed"; primary = mins > 0 ? `${fmtNum(mins)} min banked${allocNote} — War Academy Research or Tech Research is maxed (not both), so this may be eligible for a Research Day time slot.` : "War Academy Research or Tech Research is maxed (not both) — bank Research minutes and you may still be eligible for a Research Day time slot."; }
    else { tone = mins > 0 ? "ok" : "closed"; primary = mins > 0 ? `${fmtNum(mins)} min banked${allocNote} — eligible for a Research Day time slot.` : "0 minutes — no real capacity to research on Research Day, and no Research Day time slot (see TIME SLOTS)."; }
  } else {
    const ok = troopDayEligible(values); const own = Number(values?.sp_troop_train) || 0;
    tone = ok ? "ok" : "closed";
    primary = ok ? `${fmtNum(own + allocMins)} min banked${own === 0 && allocMins > 0 ? " (from General wildcard)" : allocNote} — eligible for a Troop Day time slot.` : "0 minutes — no real capacity to promote troops on Troop Day, and no Troop Day time slot (see TIME SLOTS).";
  }
  const c = tone === "ok" ? "var(--accent-green)" : tone === "warn" ? "var(--accent-amber)" : "var(--accent-red)";
  const bg = tone === "ok" ? "rgba(62,207,142,.1)" : tone === "warn" ? "rgba(255,176,32,.1)" : "rgba(255,84,112,.1)";
  return <div className="rate" style={{ marginTop: 6, padding: "8px 10px", borderRadius: 6, background: bg, border: `1px solid ${c}`, color: c }}>{primary}</div>;
}

export function PointsBySection({ values }: { values: BagValues }) {
  const { bySection, total } = computeBagPoints(values);
  return <div>{bySection.map((s) => <div className="points-row" key={s.title}><span className="k">{s.title}</span><span className="v">{fmtNum(s.points)}</span></div>)}
    <div className="points-row total"><span className="k">TOTAL PROJECTED</span><span className="v">{fmtNum(total)}</span></div></div>;
}

function Review({ d, onBack, onNext }: { d: BagDoc; onBack: () => void; onNext: () => void }) {
  return <>
    <div className="section-title">POINTS BY SECTION</div>
    <p className="muted">Estimated from your bag with the SVS scoring formulas. Actual scores are reported separately.</p>
    <PointsBySection values={d.values} />
    <div className="row" style={{ marginTop: 16 }}><button className="secondary" onClick={onBack}>← BACK</button><button onClick={onNext}>NEXT → TIME SLOTS</button></div>
  </>;
}

const blockedReason = (day: string, v: BagValues) => {
  if (isTroopDay(day)) return "no banked Troop speedup minutes";
  if (isConstructionDay(day)) return !constructionOpportunityOpen(v) ? "no open Construction opportunity — furnace at cap AND War Academy maxed" : "no banked Construction speedup minutes";
  if (isResearchDay(day)) return !researchOpportunityOpen(v) ? "War Academy Research AND Tech Research both maxed" : "no banked Research speedup minutes";
  return "";
};

function TimeSlots({ d, update, dayTab, setDayTab, onBack, onNext }: { d: BagDoc; update: (fn: (d: BagDoc) => BagDoc) => void; dayTab: string; setDayTab: (s: string) => void; onBack: () => void; onNext: () => void }) {
  const mode = d.availabilityType;
  const blockedDays = SCHEDULE_DAYS.filter((x) => isGatedDay(x) && !dayEligible(x, d.values));
  const onLockedTab = mode === "byday" && blockedDays.includes(dayTab);
  const active = mode === "all" ? d.slots.all : d.slots.byDay[dayTab] || Array(48).fill(false);
  return <>
    <p className="muted">All times on this page are <b>UTC</b> — everyone books and reads the schedule off the same clock, no local-time conversion.</p>
    <div className="section-title">AVAILABILITY TYPE</div>
    <div className="pill-toggle">
      <button type="button" className={mode === "all" ? "active" : ""} onClick={() => update((x) => ({ ...x, availabilityType: "all" }))}>ALL DAYS<br /><span style={{ fontSize: 10, color: "var(--text-faint)" }}>Same slots across {SCHEDULE_DAYS.length} days</span></button>
      <button type="button" className={mode === "byday" ? "active" : ""} onClick={() => update((x) => ({ ...x, availabilityType: "byday" }))}>BY DAY<br /><span style={{ fontSize: 10, color: "var(--text-faint)" }}>Pick slots separately per day</span></button>
    </div>
    {blockedDays.length > 0 && <div className="panel" style={{ background: "rgba(255,176,32,.1)", borderColor: "var(--accent-amber)", color: "var(--accent-amber)", fontSize: 11.5 }}>
      You won't be scheduled for: {blockedDays.map((x, i) => <span key={x}>{i > 0 && ", "}<b>{x}</b> ({blockedReason(x, d.values)})</span>)}{mode === "all" ? " — those taps apply to your other days only" : ""}. Go back to BACKPACK and add the matching speedup minutes (or General wildcard minutes) if you have them.</div>}
    {mode === "byday" && <div className="day-tabs">{SCHEDULE_DAYS.map((x) => { const locked = blockedDays.includes(x);
      return <button type="button" key={x} disabled={locked} className={x === dayTab ? "active" : ""} style={locked ? { opacity: .4 } : undefined} onClick={() => setDayTab(x)}>{x.toUpperCase()}{locked ? " 🔒" : ""}</button>; })}</div>}
    <div className="section-title">TAP EVERY SLOT YOU COULD BE ONLINE</div>
    {onLockedTab ? <div className="panel" style={{ textAlign: "center" }}>{dayTab} is locked for you — {blockedReason(dayTab, d.values)}.</div> : <>
      <p className="muted">More slots = better chance of getting assigned. We prioritise high scorers across the widest availability window.</p>
      <div className="toggle-grid">{active.map((on, i) => <button type="button" key={i} className={on ? "on" : ""} onClick={() => update((x) => {
        const arr = mode === "all" ? x.slots.all : (x.slots.byDay[dayTab] ||= Array(48).fill(false)); arr[i] = !arr[i]; return x; })}>{slotTimeLabel(i)}</button>)}</div></>}
    <div className="row" style={{ marginTop: 16 }}><button className="secondary" onClick={onBack}>← BACK</button><button onClick={onNext}>NEXT → SUBMIT</button></div>
  </>;
}

function SubmitStep({ d, busy, onBack, onSubmit, resubmit }: { d: BagDoc; busy: boolean; onBack: () => void; onSubmit: (notes: string) => void; resubmit: boolean }) {
  const [notes, setNotes] = useState(d.notes || ""); const { n, denom } = countSelectedSlots(d);
  return <>
    <div className="panel" style={{ background: "var(--panel-2)" }}>
      <div className="eyebrow" style={{ marginBottom: 8 }}>CONFIRM & SUBMIT</div>
      <div className="summary-row"><span className="k">Availability</span><span className="v">{n} / {denom} slots ({d.availabilityType === "all" ? "all days" : "by day"})</span></div>
      <div className="summary-row"><span className="k">Best buff day</span><span className="v">{bestBuffDay(d.values)}</span></div>
      <div className="summary-row"><span className="k">Total projected</span><span className="v">{fmtNum(computeBagPoints(d.values).total)}</span></div>
    </div>
    {!bagSubmissionIsComplete(d) && <p className="err">Select at least 4 time slots — fewer than 4 counts as incomplete.</p>}
    <div className="section-title">NOTES (OPTIONAL)</div>
    <textarea maxLength={1000} value={notes} onChange={(e) => setNotes(e.target.value)} />
    <div className="row" style={{ marginTop: 16 }}><button className="secondary" onClick={onBack}>← BACK</button>
      <button disabled={busy} onClick={() => onSubmit(notes)}>{resubmit ? "SAVE CHANGES" : "SUBMIT"}</button></div>
  </>;
}

export { blankDraft };
