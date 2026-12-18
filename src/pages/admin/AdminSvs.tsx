import { useCallback, useEffect, useMemo, useState } from "react";
import { supabase, rpc, errText } from "../../lib/supabase";
import { ErrorLine, utc, useReason, Modal } from "../../components/ui";
import { useStateSettings } from "../../lib/stateSettings";
import { FURNACE_LEVELS, BUILDING_LEVELS, computeBagPoints, countSelectedSlots, bagSubmissionIsComplete, fmtNum, type BagDoc } from "../../lib/svsBag";
import { BagWizard } from "../member/SvsBag";
import { AdminSchedule } from "./AdminSchedule";
import { AdminShell } from "./Admin";
import { useAuth } from "../../lib/auth";

type Ev = { id: string; title: string; opponent_state: number | null; prep_starts_at: string | null; battle_starts_at: string | null; ends_at: string | null;
  status: string; public_notes: string | null; score_entry_open: boolean; battle_alliance_id: string | null; version: number };
type SubRow = { user_id: string; submitted: BagDoc | null; draft: BagDoc | null; submitted_at: string | null };
type SigRow = { user_id: string; alliance_id: string | null; participation: string; furnace_level: string };

const EV_KEY = "s3915.admin.svsEvent"; // selected event is kept while moving between SVS pages
const TITLES = { events: "Events & Schedule", bags: "Bag Submissions", signups: "Battle Signups", appointments: "Position Appointments", scores: "Scores", settings: "State Settings" } as const;
export type SvsSection = "events" | "bags" | "signups" | "appointments" | "scores" | "settings";
export function AdminSvs({ section }: { section: SvsSection }) {
  const [events, setEvents] = useState<Ev[]>([]); const [ev, setEvState] = useState(() => { try { return sessionStorage.getItem(EV_KEY) ?? ""; } catch { return ""; } });
  const setEv = (id: string) => { setEvState(id); try { sessionStorage.setItem(EV_KEY, id); } catch { /* storage unavailable */ } };
  const [tick, setTick] = useState(0); const settings = useStateSettings(tick);
  const [alliances, setAlliances] = useState<{ id: string; tag: string }[]>([]);
  const [subs, setSubs] = useState<SubRow[]>([]); const [sigs, setSigs] = useState<SigRow[]>([]); const [editBag, setEditBag] = useState("");
  const [status, setStatus] = useState<Record<string, string>>({}); const { isOwner } = useAuth();
  // The state-wide optimizer must never run on partial bag data: Owner only, and
  // only when every submitted bag (per the database's status list) was loaded.
  const submittedCount = Object.values(status).filter((v) => v === "submitted").length;
  const loadedCount = subs.filter((b) => b.submitted).length;
  const optimizeBlocked = !isOwner ? "the state-wide optimizer is limited to the Owner."
    : submittedCount !== loadedCount ? `only ${loadedCount} of ${submittedCount} submitted bags could be loaded. Reload the page and try again.` : "";
  const [members, setMembers] = useState<{ user_id: string; ingame_name: string; gamer_id: string; alliance_id: string | null }[]>([]);
  const [player, setPlayer] = useState("");
  const [note, setNote] = useState<{ note: string; version: number } | null>(null);
  const [board, setBoard] = useState<{ score_id: string; user_id: string; ingame_name: string; alliance_tag: string | null; day_number: number; points: number; version: number }[]>([]);
  const [err, setErr] = useState(""); const reason = useReason();
  const [ne, setNe] = useState({ title: "", opponent: "", prep: "", battle: "", ends: "" });
  const [day, setDay] = useState({ n: "1", title: "", starts: "", ends: "" });

  const load = useCallback(async () => {
    const e = ((await supabase.from("svs_events").select("*").order("prep_starts_at", { ascending: false })).data as Ev[]) ?? [];
    setEvents(e); if ((!ev || !e.some((x) => x.id === ev)) && e[0]) setEv(e[0].id);
    setAlliances((await supabase.from("core_alliances").select("id,tag").order("tag")).data ?? []);
    setMembers((await supabase.from("core_profiles").select("user_id,ingame_name,gamer_id,alliance_id").eq("account_class", "state_member").eq("account_status", "active").order("ingame_name")).data ?? []);
  }, [ev]);
  useEffect(() => { load(); }, [load]);
  const loadPlayer = useCallback(async () => {
    if (ev) setBoard(await rpc("svs_scoreboard", { p_event_id: ev }).catch(() => []) as typeof board);
    if (ev) {
      // Bag contents: only rows this account may read (Owner: all; others: own
      // and, for alliance leadership, their alliance). Status comes separately.
      setSubs(((await supabase.from("svs_bags").select("user_id,submitted,draft,submitted_at").eq("event_id", ev)).data as SubRow[]) ?? []);
      const st = await rpc<{ user_id: string; bag_status: string }[]>("svs_bag_status", { p_event_id: ev }).catch(() => []);
      setStatus(Object.fromEntries(st.map((x) => [x.user_id, x.bag_status])));
      setSigs(((await supabase.from("svs_battle_signups").select("user_id,alliance_id,participation,furnace_level").eq("event_id", ev)).data as SigRow[]) ?? []);
    }
    if (!player) return;
    setNote((await supabase.from("svs_bag_admin_notes").select("note,version").eq("user_id", player).maybeSingle()).data);
  }, [player, ev]);
  useEffect(() => { loadPlayer(); }, [loadPlayer]);
  const schedMembers = useMemo(() => members.map((m) => ({ id: m.user_id, name: m.ingame_name })), [members]);
  const allianceOf = useMemo(() => Object.fromEntries(members.map((m) => [m.user_id, alliances.find((a) => a.id === m.alliance_id)?.tag ?? ""]).filter(([, t]) => t)), [members, alliances]);
  const schedSubs = useMemo(() => Object.fromEntries(subs.filter((x) => x.submitted).map((x) => [x.user_id, x.submitted!])), [subs]);
  const [st, setSt] = useState({ n: "", f: "", b: "" });
  useEffect(() => { if (settings) setSt({ n: String(settings.state_number), f: settings.max_furnace_level, b: settings.max_troop_building_level }); }, [settings]);
  const go = (p: PromiseLike<{ error: { message: string } | null }> | Promise<unknown>) =>
    Promise.resolve(p).then((r) => { const e = (r as { error?: { message: string } | null })?.error; if (e) setErr(e.message); else setErr(""); load(); loadPlayer(); })
      .catch((e) => setErr(errText(e)));
  const iso = (v: string) => (v ? v + ":00Z" : null);
  const cur = events.find((e) => e.id === ev);

  return (
    <AdminShell>
      <h1>{TITLES[section]}</h1><ErrorLine e={err} />
      {section !== "events" && section !== "settings" && <label style={{ maxWidth: 360, marginBottom: 12 }}>Event<select value={ev} onChange={(e) => setEv(e.target.value)}>
        {events.length === 0 && <option value="">No events yet — create one in Events & Schedule</option>}{events.map((e) => <option key={e.id} value={e.id}>{e.title}</option>)}</select></label>}
      {section === "events" && <div className="card">
        <h2>Events and schedule (public)</h2>
        <div className="row"><input placeholder="Title" value={ne.title} onChange={(e) => setNe({ ...ne, title: e.target.value })} />
          <input placeholder="Opponent state" value={ne.opponent} onChange={(e) => setNe({ ...ne, opponent: e.target.value })} />
          <label>Prep (UTC)<input type="datetime-local" value={ne.prep} onChange={(e) => setNe({ ...ne, prep: e.target.value })} /></label>
          <label>Battle (UTC)<input type="datetime-local" value={ne.battle} onChange={(e) => setNe({ ...ne, battle: e.target.value })} /></label>
          <label>Ends (UTC)<input type="datetime-local" value={ne.ends} onChange={(e) => setNe({ ...ne, ends: e.target.value })} /></label>
          <button onClick={() => go(supabase.from("svs_events").insert({ title: ne.title, opponent_state: ne.opponent ? Number(ne.opponent) : null, prep_starts_at: iso(ne.prep), battle_starts_at: iso(ne.battle), ends_at: iso(ne.ends) }))}>Add event</button></div>
        <label style={{ maxWidth: 360 }}>Event<select value={ev} onChange={(e) => setEv(e.target.value)}>{events.map((e) => <option key={e.id} value={e.id}>{e.title}</option>)}</select></label>
        {cur && <div className="row" style={{ marginTop: 6 }}>
          <span className="muted">{utc(cur.prep_starts_at)} → {utc(cur.ends_at)}</span>
          <select value={cur.status} onChange={(e) => go(supabase.from("svs_events").update({ status: e.target.value, version: cur.version }).eq("id", cur.id))}>
            {["scheduled", "active", "completed", "cancelled"].map((s) => <option key={s}>{s}</option>)}</select>
          <label className="row" style={{ flexDirection: "row" }}><input type="checkbox" checked={cur.score_entry_open}
            onChange={(e) => go(supabase.from("svs_events").update({ score_entry_open: e.target.checked, version: cur.version }).eq("id", cur.id))} /> Member score entry open</label>
        </div>}
        {cur && <div className="row" style={{ marginTop: 6 }}><b>Add day</b>
          <input type="number" min={0} max={14} value={day.n} onChange={(e) => setDay({ ...day, n: e.target.value })} style={{ width: 70 }} title="0 = battle day" />
          <input placeholder="Title" value={day.title} onChange={(e) => setDay({ ...day, title: e.target.value })} />
          <input type="datetime-local" value={day.starts} onChange={(e) => setDay({ ...day, starts: e.target.value })} />
          <input type="datetime-local" value={day.ends} onChange={(e) => setDay({ ...day, ends: e.target.value })} />
          <button onClick={() => go(supabase.from("svs_event_days").insert({ event_id: cur.id, day_number: Number(day.n), title: day.title, starts_at: iso(day.starts), ends_at: iso(day.ends) }))}>Add</button></div>}
      </div>}
      {section === "settings" && <div className="card">
        <h2>State settings</h2>
        <div className="row">
          <label>State number<input type="number" value={st.n} onChange={(e) => setSt({ ...st, n: e.target.value })} style={{ width: 110 }} /></label>
          <label>Max furnace level<select value={st.f} onChange={(e) => setSt({ ...st, f: e.target.value })}>{FURNACE_LEVELS.map((l) => <option key={l}>{l}</option>)}</select></label>
          <label>Max troop building level<select value={st.b} onChange={(e) => setSt({ ...st, b: e.target.value })}>{BUILDING_LEVELS.map((l) => <option key={l}>{l}</option>)}</select></label>
          <button style={{ alignSelf: "end" }} disabled={!settings} onClick={() => go(supabase.from("core_state_settings").update({ state_number: Number(st.n), max_furnace_level: st.f, max_troop_building_level: st.b, version: settings!.version }).eq("singleton", true)).then(() => setTick((t) => t + 1))}>Save settings</button>
        </div>
      </div>}
      {cur && section === "bags" && <div className="card">
        <h2>Bag submissions — {cur.title}</h2>
        <p className="muted">Estimated points are calculated from bags and are separate from actual reported scores.</p>
        {!isOwner && <p className="muted">Individual bag details are private: you see submission status for everyone, and bag details only for players whose bags you are entitled to see.</p>}
        <div style={{ overflowX: "auto" }}><table className="simple"><thead><tr><th>Member</th><th>Bag</th><th>Time slots</th><th>Est. points</th><th /></tr></thead><tbody>
          {members.map((m) => { const b = subs.find((x) => x.user_id === m.user_id); const sub = b?.submitted;
            return <tr key={m.user_id}><td>{m.ingame_name}</td>
              <td>{status[m.user_id] === "submitted" ? <span className="badge b-yes">SUBMITTED</span> : status[m.user_id] === "draft" ? <span className="badge b-pending">DRAFT</span> : <span className="badge b-no">MISSING</span>}</td>
              <td>{sub ? `${countSelectedSlots(sub).n}${bagSubmissionIsComplete(sub) ? "" : " (incomplete)"}` : status[m.user_id] === "submitted" ? <span className="muted">private</span> : "—"}</td>
              <td>{sub ? fmtNum(computeBagPoints(sub.values).total) : status[m.user_id] === "submitted" ? <span className="muted">private</span> : "—"}</td>
              <td>{isOwner && <button className="secondary" onClick={() => setEditBag(m.user_id)}>{sub ? "Edit bag" : "Enter bag"}</button>}</td></tr>; })}
        </tbody></table></div>
      </div>}
      {cur && section === "signups" && <div className="card">
        <h2>Battle signups — {cur.title}</h2>
        <label style={{ maxWidth: 320 }}>Designated SVS battle alliance<select value={cur.battle_alliance_id ?? ""} onChange={(e) => go(supabase.from("svs_events").update({ battle_alliance_id: e.target.value || null, version: cur.version }).eq("id", cur.id))}>
          <option value="">Not designated</option>{alliances.map((a) => <option key={a.id} value={a.id}>{a.tag}</option>)}</select></label>
        <div style={{ overflowX: "auto" }}><table className="simple"><thead><tr><th>Member</th><th>Alliance</th><th>Signup</th><th>Battle alliance</th><th>Furnace</th></tr></thead><tbody>
          {members.map((m) => { const g = sigs.find((x) => x.user_id === m.user_id); const tag = (id: string | null) => alliances.find((a) => a.id === id)?.tag ?? "—";
            return <tr key={m.user_id}><td>{m.ingame_name}</td><td>{tag(g?.alliance_id ?? m.alliance_id)}</td>
              <td>{g ? (g.participation === "TRAVELING" ? "Traveling" : "Staying") : <span className="badge b-no">MISSING</span>}</td>
              <td>{g ? (g.participation === "TRAVELING" ? tag(cur.battle_alliance_id) : tag(g.alliance_id)) : "—"}</td>
              <td>{g?.furnace_level ?? "—"}</td></tr>; })}
        </tbody></table></div>
      </div>}
      {cur && section === "appointments" && <>
        <h2>{cur.title}</h2>
        {optimizeBlocked && <p className="muted">⚡ Optimizer unavailable: {optimizeBlocked}</p>}
        <AdminSchedule eventId={cur.id} open={cur.status === "scheduled" || cur.status === "active"}
          members={schedMembers} subs={schedSubs} allianceOf={allianceOf} stateNumber={settings?.state_number ?? 3915} optimizeBlocked={optimizeBlocked} />
      </>}
      {editBag && cur && <Modal title={`Bag — ${members.find((m) => m.user_id === editBag)?.ingame_name ?? ""}`} onClose={() => setEditBag("")}>
        <BagWizard eventId={cur.id} userId={editBag} open={false} adminEdit onDone={() => { setEditBag(""); loadPlayer(); }} />
      </Modal>}
      {section === "scores" && <div className="card">
        <h2>Player data (every change to another player needs a reason)</h2>
        <select value={player} onChange={(e) => setPlayer(e.target.value)}><option value="">Choose a member…</option>{members.map((m) => <option key={m.user_id} value={m.user_id}>{m.ingame_name} ({m.gamer_id})</option>)}</select>
        {player && <>
          <p><b>Confidential bag note:</b> {note?.note ?? <span className="muted">none</span>}{" "}
            <button className="secondary" onClick={() => { const v = prompt("Note (administrators only)", note?.note ?? ""); if (!v) return;
              reason.ask("Save bag note", (r) => rpc("svs_admin_set_bag_note", { p_user_id: player, p_note: v, p_expected_version: note?.version ?? null, p_reason: r }).then(loadPlayer)); }}>Edit note</button></p>
          <button className="secondary" onClick={() => { const d = prompt("Day (0 = battle)"); const p = d === null ? null : prompt("Points"); if (d === null || p === null) return;
            const existing = board.find((s) => s.user_id === player && s.day_number === Number(d));
            reason.ask("Set score", (r) => rpc("svs_admin_set_score", { p_event_id: ev, p_user_id: player, p_day_number: Number(d), p_points: Number(p), p_expected_version: existing?.version ?? null, p_reason: r }).then(loadPlayer)); }}>Set a score</button>
        </>}
        <h2>All scores — {cur?.title}</h2>
        <table className="simple"><thead><tr><th>Player</th><th>Alliance</th><th>Day</th><th>Points</th></tr></thead><tbody>
          {board.map((s) => <tr key={s.score_id}><td>{s.ingame_name}</td><td>{s.alliance_tag}</td><td>{s.day_number}</td><td>{Number(s.points).toLocaleString("en-US")}</td></tr>)}
        </tbody></table>
      </div>}
      {reason.node}
    </AdminShell>
  );
}
