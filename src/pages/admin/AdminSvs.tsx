import { useCallback, useEffect, useState } from "react";
import { supabase, rpc, errText } from "../../lib/supabase";
import { ErrorLine, utc, useReason } from "../../components/ui";
import { AdminShell } from "./Admin";

type Ev = { id: string; title: string; opponent_state: number | null; prep_starts_at: string | null; battle_starts_at: string | null; ends_at: string | null;
  status: string; public_notes: string | null; score_entry_open: boolean; version: number };

export function AdminSvs() {
  const [events, setEvents] = useState<Ev[]>([]); const [ev, setEv] = useState("");
  const [types, setTypes] = useState<{ key: string; label: string; unit: string }[]>([]);
  const [rules, setRules] = useState<{ id: string; event_id: string | null; day_number: number | null; item_key: string; points_per_unit: number; version: number }[]>([]);
  const [members, setMembers] = useState<{ user_id: string; ingame_name: string; gamer_id: string }[]>([]);
  const [player, setPlayer] = useState(""); const [bag, setBag] = useState<{ item_key: string; quantity: number; version: number }[]>([]);
  const [note, setNote] = useState<{ note: string; version: number } | null>(null);
  const [board, setBoard] = useState<{ score_id: string; user_id: string; ingame_name: string; alliance_tag: string | null; day_number: number; points: number; version: number }[]>([]);
  const [err, setErr] = useState(""); const reason = useReason();
  const [ne, setNe] = useState({ title: "", opponent: "", prep: "", battle: "", ends: "" });
  const [day, setDay] = useState({ n: "1", title: "", starts: "", ends: "" }); const [it, setIt] = useState({ key: "", label: "", unit: "count" });
  const [rule, setRule] = useState({ item: "", day: "", ppu: "", scope: "default" });

  const load = useCallback(async () => {
    const e = ((await supabase.from("svs_events").select("*").order("prep_starts_at", { ascending: false })).data as Ev[]) ?? [];
    setEvents(e); if (!ev && e[0]) setEv(e[0].id);
    setTypes((await supabase.from("svs_bag_item_types").select("key,label,unit").order("sort_order")).data ?? []);
    setRules((await supabase.from("svs_scoring_rules").select("*")).data ?? []);
    setMembers((await supabase.from("core_profiles").select("user_id,ingame_name,gamer_id").eq("account_class", "state_member").eq("account_status", "active").order("ingame_name")).data ?? []);
  }, [ev]);
  useEffect(() => { load(); }, [load]);
  const loadPlayer = useCallback(async () => {
    if (ev) setBoard(await rpc("svs_scoreboard", { p_event_id: ev }).catch(() => []) as typeof board);
    if (!player) return;
    setBag((await supabase.from("svs_bag_items").select("item_key,quantity,version").eq("user_id", player)).data ?? []);
    setNote((await supabase.from("svs_bag_admin_notes").select("note,version").eq("user_id", player).maybeSingle()).data);
  }, [player, ev]);
  useEffect(() => { loadPlayer(); }, [loadPlayer]);
  const go = (p: PromiseLike<{ error: { message: string } | null }> | Promise<unknown>) =>
    Promise.resolve(p).then((r) => { const e = (r as { error?: { message: string } | null })?.error; if (e) setErr(e.message); else setErr(""); load(); loadPlayer(); })
      .catch((e) => setErr(errText(e)));
  const iso = (v: string) => (v ? v + ":00Z" : null);
  const cur = events.find((e) => e.id === ev);

  return (
    <AdminShell>
      <h1>SVS management</h1><ErrorLine e={err} />
      <div className="card">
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
      </div>
      <div className="card">
        <h2>Bag items and scoring</h2>
        <div className="row"><input placeholder="key (e.g. speedup_min)" value={it.key} onChange={(e) => setIt({ ...it, key: e.target.value })} />
          <input placeholder="Label" value={it.label} onChange={(e) => setIt({ ...it, label: e.target.value })} />
          <input placeholder="Unit" value={it.unit} onChange={(e) => setIt({ ...it, unit: e.target.value })} />
          <button onClick={() => go(supabase.from("svs_bag_item_types").insert(it))}>Add item</button></div>
        <div className="row" style={{ marginTop: 6 }}>
          <select value={rule.item} onChange={(e) => setRule({ ...rule, item: e.target.value })}><option value="">Item…</option>{types.map((t) => <option key={t.key} value={t.key}>{t.label}</option>)}</select>
          <select value={rule.scope} onChange={(e) => setRule({ ...rule, scope: e.target.value })}><option value="default">Default (all events)</option><option value="event">This event only</option></select>
          <input placeholder="Day (blank = any)" value={rule.day} onChange={(e) => setRule({ ...rule, day: e.target.value })} />
          <input placeholder="Points per unit" value={rule.ppu} onChange={(e) => setRule({ ...rule, ppu: e.target.value })} />
          <button onClick={() => go(supabase.from("svs_scoring_rules").insert({ item_key: rule.item, event_id: rule.scope === "event" ? ev : null, day_number: rule.day === "" ? null : Number(rule.day), points_per_unit: Number(rule.ppu) }))}>Add rule</button></div>
        <table className="simple" style={{ marginTop: 6 }}><thead><tr><th>Item</th><th>Scope</th><th>Day</th><th>Points / unit</th></tr></thead><tbody>
          {rules.map((r) => <tr key={r.id}><td>{types.find((t) => t.key === r.item_key)?.label}</td><td>{r.event_id ? events.find((e) => e.id === r.event_id)?.title : "Default"}</td><td>{r.day_number ?? "any"}</td>
            <td><input type="number" defaultValue={r.points_per_unit} onBlur={(e) => Number(e.target.value) !== Number(r.points_per_unit) && go(supabase.from("svs_scoring_rules").update({ points_per_unit: Number(e.target.value), version: r.version }).eq("id", r.id))} /></td></tr>)}
        </tbody></table>
      </div>
      <div className="card">
        <h2>Player data (every change to another player needs a reason)</h2>
        <select value={player} onChange={(e) => setPlayer(e.target.value)}><option value="">Choose a member…</option>{members.map((m) => <option key={m.user_id} value={m.user_id}>{m.ingame_name} ({m.gamer_id})</option>)}</select>
        {player && <>
          <table className="simple" style={{ marginTop: 6 }}><thead><tr><th>Bag item</th><th>Quantity</th><th /></tr></thead><tbody>
            {types.map((t) => { const b = bag.find((x) => x.item_key === t.key); return <tr key={t.key}><td>{t.label}</td><td>{b?.quantity ?? "—"}</td>
              <td><button className="secondary" onClick={() => { const v = prompt(`New quantity for ${t.label}`, String(b?.quantity ?? "")); if (v === null) return;
                reason.ask(`Change ${t.label}`, (r) => rpc("svs_admin_set_bag_item", { p_user_id: player, p_item_key: t.key, p_quantity: Number(v), p_expected_version: b?.version ?? null, p_reason: r }).then(loadPlayer)); }}>Edit</button></td></tr>; })}
          </tbody></table>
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
      </div>
      {reason.node}
    </AdminShell>
  );
}
