import { useCallback, useEffect, useState } from "react";
import { supabase, rpc, errText } from "../../lib/supabase";
import { useAuth } from "../../lib/auth";
import { Layout, ErrorLine } from "../../components/ui";
import { useStateSettings } from "../../lib/stateSettings";
import { BagWizard, PointsBySection, useBag } from "./SvsBag";
import { SignupForm } from "./SvsSignup";
import { countSelectedSlots, bagSubmissionIsComplete, bestBuffDay, SCHEDULE_DAYS, slotTimeLabel } from "../../lib/svsBag";

type Ev = { id: string; title: string; score_entry_open: boolean; status: string; battle_alliance_id: string | null };
type Score = { id: string; user_id: string; event_id: string; day_number: number; points: number; version: number; alliance_id: string | null };

export function MemberSvs() {
  const { profile } = useAuth();
  const [events, setEvents] = useState<Ev[]>([]); const [ev, setEv] = useState("");
  const [tab, setTab] = useState<"bag" | "mine" | "signup" | "schedule" | "scores">("bag");
  const [tags, setTags] = useState<Record<string, string>>({});
  const settings = useStateSettings();
  const [scores, setScores] = useState<Score[]>([]); const [names, setNames] = useState<Record<string, string>>({});
  const [totals, setTotals] = useState<{ day_number: number; players: number; points: number }[]>([]);
  const [err, setErr] = useState(""); const [entry, setEntry] = useState({ day: "1", points: "" }); const [tick, setTick] = useState(0);

  const load = useCallback(async () => {
    const e = await supabase.from("svs_events").select("id,title,score_entry_open,status,battle_alliance_id").order("prep_starts_at", { ascending: false });
    const list = (e.data as Ev[]) ?? []; setEvents(list);
    if (!ev && list[0]) setEv((list.find((x) => x.status === "scheduled" || x.status === "active") ?? list[0]).id);
    const a = await supabase.from("core_alliances").select("id,tag");
    setTags(Object.fromEntries((a.data ?? []).map((x: { id: string; tag: string }) => [x.id, x.tag])));
  }, [ev]);
  useEffect(() => { load(); }, [load]);

  useEffect(() => {
    if (!ev) return;
    rpc<{ score_id: string; user_id: string; ingame_name: string; day_number: number; points: number; version: number }[]>("svs_scoreboard", { p_event_id: ev })
      .then((rows) => {
        setScores(rows.map((r) => ({ id: r.score_id, user_id: r.user_id, event_id: ev, day_number: r.day_number, points: r.points, version: r.version, alliance_id: null })));
        setNames(Object.fromEntries(rows.map((r) => [r.user_id, r.ingame_name])));
      }).catch((e) => setErr(errText(e)));
    supabase.from("svs_alliance_totals").select("day_number,players,points").eq("event_id", ev).then(({ data }) => setTotals((data as typeof totals) ?? []));
  }, [ev, profile, tick]);

  const saveScore = async () => {
    setErr("");
    const day = Number(entry.day); const pts = Number(entry.points);
    const mine = scores.find((s) => s.user_id === profile!.user_id && s.day_number === day);
    const r = mine
      ? await supabase.from("svs_scores").update({ points: pts, version: mine.version }).eq("id", mine.id)
      : await supabase.from("svs_scores").insert({ event_id: ev, user_id: profile!.user_id, day_number: day, points: pts });
    if (r.error) setErr(errText(r.error)); else { setEntry({ ...entry, points: "" }); setTick((t) => t + 1); }
  };
  const current = events.find((e) => e.id === ev);
  const open = current?.status === "scheduled" || current?.status === "active";
  const bag = useBag(ev, profile?.user_id);
  const tabs: [typeof tab, string][] = [["bag", "MY BAG"], ["mine", "MY SUBMISSION"], ["signup", "BATTLE SIGNUP"], ["schedule", "SCHEDULE"], ["scores", "SCORES"]];

  return (
    <Layout>
      <h1>My SVS</h1>
      {!profile?.alliance_id && <p className="err">Your alliance has not been verified yet. Ask an administrator.</p>}
      <label style={{ maxWidth: 320 }}>Event<select value={ev} onChange={(e) => setEv(e.target.value)}>
        {events.map((e) => <option key={e.id} value={e.id}>{e.title}</option>)}</select></label>
      <ErrorLine e={err} />
      {events.length === 0 && <p className="muted">No SVS events have been created yet.</p>}
      {current && <>
        <div className="tabs" style={{ margin: "10px 0 14px" }}>{tabs.map(([k, l]) => <button key={k} className={tab === k ? "active" : ""} onClick={() => { setTab(k); if (k === "mine") bag.reload(); }}>{l}</button>)}</div>
        {tab === "bag" && <BagWizard key={ev} eventId={ev} userId={profile!.user_id} open={open} onDone={() => { bag.reload(); setTab("mine"); }} />}
        {tab === "mine" && <MySubmission row={bag.row} onEdit={() => setTab("bag")} />}
        {tab === "signup" && settings && <SignupForm key={ev} eventId={ev} userId={profile!.user_id} open={open} maxBuilding={settings.max_troop_building_level}
          allianceTag={profile?.alliance_id ? tags[profile.alliance_id] ?? null : null} battleAllianceTag={current.battle_alliance_id ? tags[current.battle_alliance_id] ?? null : null}
          bagFurnace={String(bag.row?.submitted?.values?.d1_furnace ?? "")} />}
        {tab === "schedule" && <PublishedSchedule key={ev} eventId={ev} />}
      </>}
      {current && tab === "scores" && <div className="card">
        <h2>Actual scores — my alliance</h2>
        {current?.score_entry_open ? (
          <div className="row"><label>Day<input type="number" min={0} max={14} value={entry.day} onChange={(e) => setEntry({ ...entry, day: e.target.value })} /></label>
            <label>My points<input type="number" min={0} value={entry.points} onChange={(e) => setEntry({ ...entry, points: e.target.value })} /></label>
            <button onClick={saveScore} style={{ alignSelf: "end" }}>Save my score</button></div>
        ) : <p className="muted">Score entry is closed for this event.</p>}
        <table className="simple"><thead><tr><th>Player</th><th>Day</th><th>Points</th></tr></thead><tbody>
          {scores.map((s) => <tr key={s.id}><td>{names[s.user_id]}</td><td>{s.day_number}</td><td>{Number(s.points).toLocaleString("en-US")}</td></tr>)}
        </tbody></table>
        {totals.length > 0 && <p className="muted">Alliance totals: {totals.map((t) => `Day ${t.day_number}: ${Number(t.points).toLocaleString("en-US")} (${t.players} players)`).join(" · ")}</p>}
      </div>}
    </Layout>
  );
}

function MySubmission({ row, onEdit }: { row: ReturnType<typeof useBag>["row"]; onEdit: () => void }) {
  if (!row?.submitted) return <div className="panel gate"><p>You haven't submitted your bag for this event yet.</p>{row?.draft && <p className="muted">A draft is saved.</p>}<button onClick={onEdit}>GO TO MY BAG</button></div>;
  const s = row.submitted; const { n, denom } = countSelectedSlots(s);
  return <div className="panel">
    <div className="summary-row"><span className="k">Submitted</span><span className="v">{row.submitted_at?.slice(0, 16).replace("T", " ")} UTC</span></div>
    <div className="summary-row"><span className="k">Time slots</span><span className="v">{n} / {denom} ({s.availabilityType === "all" ? "all days" : "by day"}) {bagSubmissionIsComplete(s) ? <span className="badge b-yes">SUBMITTED</span> : <span className="badge b-missing">INCOMPLETE</span>}</span></div>
    <div className="summary-row"><span className="k">Best buff day</span><span className="v">{bestBuffDay(s.values)}</span></div>
    {row.draft && <p className="err">You have unsubmitted changes saved as a draft.</p>}
    <div className="section-title">ESTIMATED POINTS (FROM BAG)</div>
    <PointsBySection values={s.values} />
    {s.notes && <p className="muted">Notes: {s.notes}</p>}
    <button style={{ marginTop: 12 }} onClick={onEdit}>EDIT SUBMISSION</button>
  </div>;
}

type PubRow = { day: string; slot_idx: number; ingame_name: string; alliance_tag: string | null; is_me: boolean };
function PublishedSchedule({ eventId }: { eventId: string }) {
  const [rows, setRows] = useState<PubRow[] | null>(null); const [pub, setPub] = useState<Record<string, boolean>>({});
  const [day, setDay] = useState(SCHEDULE_DAYS[0]);
  useEffect(() => {
    rpc<PubRow[]>("svs_published_schedule", { p_event_id: eventId }).then(setRows).catch(() => setRows([]));
    rpc<{ day: string; published: boolean }[]>("svs_schedule_status", { p_event_id: eventId }).then((d) => setPub(Object.fromEntries(d.map((x) => [x.day, x.published])))).catch(() => undefined);
  }, [eventId]);
  if (!rows) return <p className="muted">Loading…</p>;
  const dayRows = rows.filter((r) => r.day === day);
  return <div className="panel">
    <div className="planner-header"><div><strong>svs_schedule</strong><span className="eyebrow"> · POSITION APPOINTMENTS (UTC)</span></div></div>
    <div className="day-tabs">{SCHEDULE_DAYS.map((d) => <button key={d} className={d === day ? "active" : ""} onClick={() => setDay(d)}>{d.toUpperCase()}</button>)}</div>
    {!pub[day] ? <div className="panel" style={{ background: "var(--panel-2)", textAlign: "center", padding: "26px 16px" }}>
        <div style={{ fontSize: 13, color: "var(--text-dim)" }}>This day's schedule hasn't been published yet.</div>
        <div style={{ fontSize: 11.5, color: "var(--text-faint)", marginTop: 4 }}>Check back once your alliance leadership finalizes it.</div></div>
      : <><div className="fill-status">{dayRows.length} / 48 SLOTS FILLED · FINALIZED</div>
        <div className="slot-grid">{Array.from({ length: 48 }, (_, i) => { const r = dayRows.find((x) => x.slot_idx === i);
          return <div className="slot-cell" key={i}><div className={`slot ${r ? "filled" : "empty"} ${r?.is_me ? "mine" : ""}`}>
            <span className="time">{slotTimeLabel(i)}</span><span className="who">{r ? `${r.ingame_name}${r.alliance_tag ? ` [${r.alliance_tag}]` : ""}${r.is_me ? " · YOU" : ""}` : "— EMPTY —"}</span></div></div>; })}</div></>}
  </div>;
}
