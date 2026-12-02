import { useCallback, useEffect, useState } from "react";
import { supabase, rpc, errText } from "../../lib/supabase";
import { useAuth } from "../../lib/auth";
import { Layout, ErrorLine } from "../../components/ui";

type Ev = { id: string; title: string; score_entry_open: boolean; status: string };
type ItemType = { key: string; label: string; unit: string };
type Bag = { item_key: string; quantity: number; version: number };
type Score = { id: string; user_id: string; event_id: string; day_number: number; points: number; version: number; alliance_id: string | null };

export function MemberSvs() {
  const { profile } = useAuth();
  const [events, setEvents] = useState<Ev[]>([]); const [ev, setEv] = useState("");
  const [types, setTypes] = useState<ItemType[]>([]); const [bag, setBag] = useState<Bag[]>([]);
  const [scores, setScores] = useState<Score[]>([]); const [names, setNames] = useState<Record<string, string>>({});
  const [proj, setProj] = useState<{ day_number: number; projected_points: number }[]>([]);
  const [totals, setTotals] = useState<{ day_number: number; players: number; points: number }[]>([]);
  const [err, setErr] = useState(""); const [entry, setEntry] = useState({ day: "1", points: "" }); const [tick, setTick] = useState(0);

  const load = useCallback(async () => {
    const e = await supabase.from("svs_events").select("id,title,score_entry_open,status").order("prep_starts_at", { ascending: false });
    setEvents((e.data as Ev[]) ?? []); if (!ev && e.data?.[0]) setEv(e.data[0].id);
    setTypes(((await supabase.from("svs_bag_item_types").select("key,label,unit").eq("active", true).order("sort_order")).data as ItemType[]) ?? []);
    setBag(((await supabase.from("svs_bag_items").select("item_key,quantity,version").eq("user_id", profile!.user_id)).data as Bag[]) ?? []);
  }, [ev, profile]);
  useEffect(() => { load(); }, [load]);

  useEffect(() => {
    if (!ev) return;
    rpc<{ score_id: string; user_id: string; ingame_name: string; day_number: number; points: number; version: number }[]>("svs_scoreboard", { p_event_id: ev })
      .then((rows) => {
        setScores(rows.map((r) => ({ id: r.score_id, user_id: r.user_id, event_id: ev, day_number: r.day_number, points: r.points, version: r.version, alliance_id: null })));
        setNames(Object.fromEntries(rows.map((r) => [r.user_id, r.ingame_name])));
      }).catch((e) => setErr(errText(e)));
    rpc<{ day_number: number; projected_points: number }[]>("svs_projected_points", { p_event_id: ev }).then(setProj).catch(() => setProj([]));
    supabase.from("svs_alliance_totals").select("day_number,players,points").eq("event_id", ev).then(({ data }) => setTotals((data as typeof totals) ?? []));
  }, [ev, profile, tick]);

  const saveBag = async (key: string, qty: string) => {
    setErr("");
    const existing = bag.find((b) => b.item_key === key);
    const q = Number(qty); if (Number.isNaN(q) || q < 0) return setErr("Enter a number of 0 or more.");
    const r = existing
      ? await supabase.from("svs_bag_items").update({ quantity: q, version: existing.version }).eq("user_id", profile!.user_id).eq("item_key", key)
      : await supabase.from("svs_bag_items").insert({ user_id: profile!.user_id, item_key: key, quantity: q });
    if (r.error) setErr(r.error.message); load(); setTick((t) => t + 1);
  };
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

  return (
    <Layout>
      <h1>My SVS</h1>
      {!profile?.alliance_id && <p className="err">Your alliance has not been verified yet. Ask an administrator.</p>}
      <label style={{ maxWidth: 320 }}>Event<select value={ev} onChange={(e) => setEv(e.target.value)}>
        {events.map((e) => <option key={e.id} value={e.id}>{e.title}</option>)}</select></label>
      <ErrorLine e={err} />
      <div className="card">
        <h2>My bag</h2><p className="muted">Only you and administrators can see this.</p>
        <table className="simple"><thead><tr><th>Item</th><th>Quantity</th><th /></tr></thead><tbody>
          {types.map((t) => <BagRow key={t.key} t={t} q={bag.find((b) => b.item_key === t.key)?.quantity} onSave={saveBag} />)}
        </tbody></table>
        {proj.length > 0 && <p>Projected points: {proj.map((p) => `${p.day_number < 0 ? "Any day" : "Day " + p.day_number}: ${Math.round(p.projected_points).toLocaleString("en-US")}`).join(" · ")}</p>}
      </div>
      <div className="card">
        <h2>Scores — my alliance</h2>
        {current?.score_entry_open ? (
          <div className="row"><label>Day<input type="number" min={0} max={14} value={entry.day} onChange={(e) => setEntry({ ...entry, day: e.target.value })} /></label>
            <label>My points<input type="number" min={0} value={entry.points} onChange={(e) => setEntry({ ...entry, points: e.target.value })} /></label>
            <button onClick={saveScore} style={{ alignSelf: "end" }}>Save my score</button></div>
        ) : <p className="muted">Score entry is closed for this event.</p>}
        <table className="simple"><thead><tr><th>Player</th><th>Day</th><th>Points</th></tr></thead><tbody>
          {scores.map((s) => <tr key={s.id}><td>{names[s.user_id]}</td><td>{s.day_number}</td><td>{Number(s.points).toLocaleString("en-US")}</td></tr>)}
        </tbody></table>
        {totals.length > 0 && <p className="muted">Alliance totals: {totals.map((t) => `Day ${t.day_number}: ${Number(t.points).toLocaleString("en-US")} (${t.players} players)`).join(" · ")}</p>}
      </div>
    </Layout>
  );
}

function BagRow({ t, q, onSave }: { t: ItemType; q?: number; onSave: (k: string, v: string) => void }) {
  const [v, setV] = useState(q === undefined ? "" : String(q));
  useEffect(() => setV(q === undefined ? "" : String(q)), [q]);
  return <tr><td>{t.label} <span className="muted">({t.unit})</span></td>
    <td><input type="number" min={0} value={v} onChange={(e) => setV(e.target.value)} /></td>
    <td><button className="secondary" onClick={() => onSave(t.key, v)}>Save</button></td></tr>;
}
