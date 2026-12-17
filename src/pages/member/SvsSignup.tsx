// SVS Battle Sign Up (State 3929 form): furnace, staying/traveling, troops,
// optional heroes and pets. One record per member per event.
import { useEffect, useState } from "react";
import { supabase, errText } from "../../lib/supabase";
import {
  FURNACE_LEVELS, TROOP_LEVELS, TROOP_TYPES, HEROES, HERO_RARITY_SKILL_COUNT, HERO_MAX_STARS, HERO_STAR_PROGRESS_MAX, PETS,
  PET_LEVEL_MIN, PET_LEVEL_MAX, PARTICIPATION_OPTIONS, buildingOptions, validateSignup, type Signup, type HeroEntry,
} from "../../lib/svsBag";

type Row = { furnace_level: string; participation: string; troops: Signup["troops"]; heroes: Signup["heroes"]; pets: Signup["pets"]; submitted_at: string; updated_at: string; version: number };
const blankTroops = () => Object.fromEntries(TROOP_TYPES.map((t) => [t.key, { troopLevel: "", buildingLevel: "" }]));

export function SignupForm({ eventId, userId, open, maxBuilding, allianceTag, battleAllianceTag, bagFurnace }:
  { eventId: string; userId: string; open: boolean; maxBuilding: string; allianceTag: string | null; battleAllianceTag: string | null; bagFurnace?: string }) {
  const [row, setRow] = useState<Row | null>(null); const [v, setV] = useState<Signup | null>(null);
  const [err, setErr] = useState(""); const [ok, setOk] = useState(""); const [busy, setBusy] = useState(false);
  const [open_, setOpen] = useState<Set<string>>(new Set()); const [conflict, setConflict] = useState(false);
  const toggle = (k: string) => setOpen((o) => { const n = new Set(o); if (n.has(k)) n.delete(k); else n.add(k); return n; });
  const fetchRow = () => supabase.from("svs_battle_signups").select("*").eq("event_id", eventId).eq("user_id", userId).maybeSingle();
  const load = () => {
    setV(null); setConflict(false); setErr("");
    fetchRow().then(({ data }) => {
      const r = data as Row | null; setRow(r);
      setV(r ? { furnaceLevel: r.furnace_level, participation: r.participation, troops: { ...blankTroops(), ...r.troops }, heroes: r.heroes || {}, pets: r.pets || {} }
        : { furnaceLevel: bagFurnace && FURNACE_LEVELS.includes(bagFurnace) ? bagFurnace : "", participation: "", troops: blankTroops(), heroes: {}, pets: {} });
    });
  };
  useEffect(load, [eventId, userId]); // eslint-disable-line react-hooks/exhaustive-deps
  if (!v) return <p className="muted">Loading…</p>;
  const building = buildingOptions(maxBuilding);
  const setHero = (key: string, patch: Partial<HeroEntry>) => {
    const n = HERO_RARITY_SKILL_COUNT[HEROES.find((h) => h.key === key)!.rarity];
    const cur = v.heroes[key] || { stars: null, starProgress: null, skills: Array(n).fill(null) };
    const next = { ...cur, ...patch }; if (next.stars === 5) next.starProgress = 0;
    setV({ ...v, heroes: { ...v.heroes, [key]: next } }); setOk("");
  };
  const save = async (keepMine = false) => {
    setErr(""); setOk(""); setConflict(false);
    let base = row;
    if (keepMine) { const { data } = await fetchRow(); base = data as Row | null; setRow(base); }
    const msg = validateSignup(v, maxBuilding); if (msg) return setErr(msg);
    setBusy(true);
    const body = { furnace_level: v.furnaceLevel, participation: v.participation, troops: v.troops, heroes: v.heroes, pets: v.pets };
    const { data, error } = base
      ? await supabase.from("svs_battle_signups").update({ ...body, version: base.version }).eq("event_id", eventId).eq("user_id", userId).select().single()
      : await supabase.from("svs_battle_signups").insert({ ...body, event_id: eventId, user_id: userId }).select().single();
    setBusy(false);
    if (error) {
      // Entries stay on screen; nothing is overwritten.
      const c = /conflict|duplicate key/i.test(error.message);
      setConflict(c);
      return setErr(c ? "Your signup was changed in another session. Your entries are still on screen — choose below." : errText(error) + " Your entries are still on screen.");
    }
    setRow(data as Row); setOk(base ? "Signup updated." : "Signed up.");
  };

  return (
    <div className="panel">
      <p className="muted">{row ? `Signed up ${row.submitted_at.slice(0, 16).replace("T", " ")} UTC · last updated ${row.updated_at.slice(0, 16).replace("T", " ")} UTC` : "Not signed up yet."}{!open && " This SVS event is closed — view only."}</p>
      <fieldset disabled={!open} style={{ border: 0, padding: 0, margin: 0 }}>
        <div className="section-title">PLAYER</div>
        <div className="field-grid">
          <div className="field"><label>Alliance</label><div>{allianceTag ?? <span className="err">Not verified yet</span>}</div></div>
          <div className="field"><label>Furnace / FC Level</label>
            <select value={v.furnaceLevel} onChange={(e) => setV({ ...v, furnaceLevel: e.target.value })}><option value="">Select furnace / FC level…</option>
              {FURNACE_LEVELS.map((l) => <option key={l}>{l}</option>)}</select></div>
        </div>
        <div className="section-title">SVS PARTICIPATION</div>
        {PARTICIPATION_OPTIONS.map((o) => <label key={o.value} className="row" style={{ marginBottom: 6 }}>
          <input type="radio" name="svsPart" checked={v.participation === o.value} onChange={() => setV({ ...v, participation: o.value })} /> {o.label}
          {o.value === "TRAVELING" && <span className="muted"> — {battleAllianceTag ? `battle alliance: ${battleAllianceTag}` : "battle alliance not designated yet"}</span>}</label>)}
        <div className="section-title">TROOPS</div>
        <div className="field-grid">{TROOP_TYPES.map((t) => <div className="field" key={t.key}><label>{t.label}</label>
          <select value={v.troops[t.key]?.troopLevel ?? ""} onChange={(e) => setV({ ...v, troops: { ...v.troops, [t.key]: { ...v.troops[t.key], troopLevel: e.target.value } } })}>
            <option value="">Select level…</option>{TROOP_LEVELS.map((l) => <option key={l}>{l}</option>)}</select>
          <span className="rate" style={{ marginTop: 6 }}>Training Camp level (max {building[building.length - 1]})</span>
          <select value={v.troops[t.key]?.buildingLevel ?? ""} onChange={(e) => setV({ ...v, troops: { ...v.troops, [t.key]: { ...v.troops[t.key], buildingLevel: e.target.value } } })}>
            <option value="">Select level…</option>{building.map((l) => <option key={l}>{l}</option>)}</select></div>)}</div>
        <div className="section-title">HEROES (OPTIONAL)</div>
        {(["SR", "SSR"] as const).map((rar) => <div key={rar}>
          <div className="eyebrow" style={{ margin: "8px 0" }}>{rar} HEROES</div>
          <div style={{ display: "grid", gridTemplateColumns: "repeat(auto-fill,minmax(260px,1fr))", gap: 8 }}>{HEROES.filter((h) => h.rarity === rar).map((h) => {
            const n = HERO_RARITY_SKILL_COUNT[rar]; const e = v.heroes[h.key]; const stars = e?.stars ?? null; const ex = open_.has(h.key);
            return <div key={h.key} style={{ border: "1px solid var(--border)", borderRadius: 8, background: "var(--panel)", overflow: "hidden" }}>
              <div role="button" tabIndex={0} onClick={() => toggle(h.key)} onKeyDown={(k) => k.key === "Enter" && toggle(h.key)} style={{ cursor: "pointer", display: "flex", alignItems: "center", gap: 10, padding: "8px 10px" }}>
                <img src={`/heroes/${h.key}.webp`} alt="" style={{ width: 34, height: 34, borderRadius: 6, objectFit: "cover", border: "1px solid var(--border)" }} />
                <span style={{ flex: 1, fontSize: 13, fontWeight: 700, color: "#fff" }}>{h.name}</span>
                <span className={`badge ${rar === "SSR" ? "b-yes" : "b-pending"}`}>{rar}</span>
                {e && <span className="muted">{stars ? `${stars}★` : ""}</span>}
                <span className="muted">{ex ? "▾" : "▸"}</span></div>
              {ex && <div style={{ padding: "10px 12px 12px", borderTop: "1px solid var(--border)", display: "flex", flexDirection: "column", gap: 10 }}>
                <div><span className="rate">STARS</span>
                  <div className="row" style={{ gap: 4 }}>{Array.from({ length: HERO_MAX_STARS }, (_, i) => i + 1).map((s2) =>
                    <span key={s2} role="button" style={{ cursor: "pointer", fontSize: 20, lineHeight: 1, color: stars !== null && s2 <= stars ? "var(--accent-amber)" : "var(--text-faint)" }} onClick={() => setHero(h.key, { stars: stars === s2 ? null : s2 })}>★</span>)}</div></div>
                {stars !== 5 && <div><span className="rate">STAR PROGRESS</span>
                  <select style={{ width: 90 }} value={e?.starProgress ?? ""} onChange={(x) => setHero(h.key, { starProgress: x.target.value === "" ? null : Number(x.target.value) })}>
                    <option value="">—</option>{Array.from({ length: HERO_STAR_PROGRESS_MAX + 1 }, (_, p) => <option key={p} value={p}>{p}/{HERO_STAR_PROGRESS_MAX}</option>)}</select></div>}
                <div><span className="rate">SKILL LEVELS</span>
                  <div className="row" style={{ gap: 4 }}>{Array.from({ length: n }, (_, i) => <select key={i} style={{ width: 54, padding: 4 }} value={e?.skills?.[i] ?? ""}
                    onChange={(x) => { const sk = Array.from({ length: n }, (_, j) => e?.skills?.[j] ?? null); sk[i] = x.target.value === "" ? null : Number(x.target.value); setHero(h.key, { skills: sk }); }}>
                    <option value="">—</option>{[1, 2, 3, 4, 5].map((l) => <option key={l} value={l}>{l}</option>)}</select>)}</div></div>
              </div>}</div>; })}</div></div>)}
        <div className="section-title">PETS (OPTIONAL)</div>
        <div className="field-grid">{PETS.map(([k, name]) => <div className="field" key={k}><label>{name}</label>
          <input type="number" min={PET_LEVEL_MIN} max={PET_LEVEL_MAX} placeholder="Level" value={v.pets[k] ?? ""}
            onChange={(e) => { const p = { ...v.pets }; if (e.target.value === "") delete p[k]; else p[k] = Math.trunc(Number(e.target.value)); setV({ ...v, pets: p }); }} /></div>)}</div>
        {err && <p className="err">{err}</p>}{ok && <p className="ok">{ok}</p>}
        {conflict && <div className="row"><button className="secondary" onClick={load}>LOAD LATEST SAVED SIGNUP</button><button className="secondary" onClick={() => save(true)}>KEEP MY CHANGES</button></div>}
        <button style={{ marginTop: 14 }} disabled={busy} onClick={() => save()}>{row ? "UPDATE SIGNUP" : "SIGN UP"}</button>
      </fieldset>
    </div>
  );
}
