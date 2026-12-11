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
  useEffect(() => {
    setV(null);
    supabase.from("svs_battle_signups").select("*").eq("event_id", eventId).eq("user_id", userId).maybeSingle().then(({ data }) => {
      const r = data as Row | null; setRow(r);
      setV(r ? { furnaceLevel: r.furnace_level, participation: r.participation, troops: { ...blankTroops(), ...r.troops }, heroes: r.heroes || {}, pets: r.pets || {} }
        : { furnaceLevel: bagFurnace && FURNACE_LEVELS.includes(bagFurnace) ? bagFurnace : "", participation: "", troops: blankTroops(), heroes: {}, pets: {} });
    });
  }, [eventId, userId, bagFurnace]);
  if (!v) return <p className="muted">Loading…</p>;
  const building = buildingOptions(maxBuilding);
  const setHero = (key: string, patch: Partial<HeroEntry>) => {
    const n = HERO_RARITY_SKILL_COUNT[HEROES.find((h) => h.key === key)!.rarity];
    const cur = v.heroes[key] || { stars: null, starProgress: null, skills: Array(n).fill(null) };
    const next = { ...cur, ...patch }; if (next.stars === 5) next.starProgress = 0;
    setV({ ...v, heroes: { ...v.heroes, [key]: next } }); setOk("");
  };
  const save = async () => {
    setErr(""); setOk("");
    const msg = validateSignup(v, maxBuilding); if (msg) return setErr(msg);
    setBusy(true);
    const body = { furnace_level: v.furnaceLevel, participation: v.participation, troops: v.troops, heroes: v.heroes, pets: v.pets };
    const { data, error } = row
      ? await supabase.from("svs_battle_signups").update({ ...body, version: row.version }).eq("event_id", eventId).eq("user_id", userId).select().single()
      : await supabase.from("svs_battle_signups").insert({ ...body, event_id: eventId, user_id: userId }).select().single();
    setBusy(false);
    if (error) return setErr(errText(error));
    setRow(data as Row); setOk(row ? "Signup updated." : "Signed up.");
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
          <div className="field-grid">{HEROES.filter((h) => h.rarity === rar).map((h) => {
            const n = HERO_RARITY_SKILL_COUNT[rar]; const e = v.heroes[h.key]; const stars = e?.stars ?? null;
            return <div className="field" key={h.key} style={{ background: "var(--panel-2)", padding: 10, borderRadius: 6 }}><label>{h.name}</label>
              <div className="row" style={{ gap: 4 }}>{Array.from({ length: HERO_MAX_STARS }, (_, i) => i + 1).map((s) =>
                <button type="button" key={s} className={stars !== null && s <= stars ? "" : "secondary"} style={{ padding: "4px 7px" }} onClick={() => setHero(h.key, { stars: stars === s ? null : s })}>★</button>)}
                {stars === 5 ? <span className="badge b-yes">MAX</span> :
                  <select style={{ width: 70 }} value={e?.starProgress ?? ""} onChange={(x) => setHero(h.key, { starProgress: x.target.value === "" ? null : Number(x.target.value) })}>
                    <option value="">—</option>{Array.from({ length: HERO_STAR_PROGRESS_MAX + 1 }, (_, p) => <option key={p} value={p}>{p}/{HERO_STAR_PROGRESS_MAX}</option>)}</select>}</div>
              <span className="rate" style={{ marginTop: 6 }}>Skill levels</span>
              <div className="row" style={{ gap: 4 }}>{Array.from({ length: n }, (_, i) => <select key={i} style={{ width: 54, padding: 4 }} value={e?.skills?.[i] ?? ""}
                onChange={(x) => { const sk = Array.from({ length: n }, (_, j) => e?.skills?.[j] ?? null); sk[i] = x.target.value === "" ? null : Number(x.target.value); setHero(h.key, { skills: sk }); }}>
                <option value="">—</option>{[1, 2, 3, 4, 5].map((l) => <option key={l} value={l}>{l}</option>)}</select>)}</div></div>; })}</div></div>)}
        <div className="section-title">PETS (OPTIONAL)</div>
        <div className="field-grid">{PETS.map(([k, name]) => <div className="field" key={k}><label>{name}</label>
          <input type="number" min={PET_LEVEL_MIN} max={PET_LEVEL_MAX} placeholder="Level" value={v.pets[k] ?? ""}
            onChange={(e) => { const p = { ...v.pets }; if (e.target.value === "") delete p[k]; else p[k] = Math.trunc(Number(e.target.value)); setV({ ...v, pets: p }); }} /></div>)}</div>
        {err && <p className="err">{err}</p>}{ok && <p className="ok">{ok}</p>}
        <button style={{ marginTop: 14 }} disabled={busy} onClick={save}>{row ? "UPDATE SIGNUP" : "SIGN UP"}</button>
      </fieldset>
    </div>
  );
}
