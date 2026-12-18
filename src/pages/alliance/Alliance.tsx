// Alliance Dashboard: roster, SVS bag submission status and statistics.
// Members see names, ranks and who has submitted; verified R5 leaders,
// authorized R4 administrators, the Owner and site admins see the full roster.
// Every restriction is enforced by the database (alliance_overview, RLS).
import { useCallback, useEffect, useMemo, useState } from "react";
import { supabase, rpc, errText } from "../../lib/supabase";
import { useAuth } from "../../lib/auth";
import { Layout, ErrorLine, Modal } from "../../components/ui";
import { BagWizard } from "../member/SvsBag";
import { computeBagPoints, fmtNum, type BagDoc } from "../../lib/svsBag";

type Row = { user_id: string | null; ingame_name: string; gamer_id: string | null; game_rank: string | null; farm_account: boolean;
  alliance_role: string | null; account_status: string | null; bag_status: string; bag_submitted_at: string | null; manage: string | null; version: number | null };
type Ev = { id: string; title: string; status: string };
const RANKS_FOR: Record<string, string[]> = { admin: ["R5", "R4", "R3", "R2", "R1"], leader: ["R4", "R3", "R2", "R1"], officer: ["R3", "R2", "R1"] };
const RANK_ORDER: Record<string, number> = { R5: 5, R4: 4, R3: 3, R2: 2, R1: 1 };

export function AllianceDashboard() {
  const { profile, isAdmin, isOwner, allianceRole } = useAuth();
  const [alliances, setAlliances] = useState<{ id: string; tag: string; name: string }[]>([]);
  const [al, setAl] = useState(profile?.alliance_id ?? ""); const [events, setEvents] = useState<Ev[]>([]); const [ev, setEv] = useState("");
  const [rows, setRows] = useState<Row[]>([]); const [bags, setBags] = useState<Record<string, BagDoc>>({});
  const [err, setErr] = useState(""); const [sort, setSort] = useState<{ k: keyof Row; asc: boolean }>({ k: "game_rank", asc: false });
  const [edit, setEdit] = useState<Row | null>(null); const [view, setView] = useState<Row | null>(null);

  useEffect(() => {
    supabase.from("core_alliances").select("id,tag,name").eq("active", true).order("tag").then(({ data }) => {
      const list = data ?? []; setAlliances(list); if (!al && list[0] && isAdmin) setAl(list[0].id); });
    supabase.from("svs_events").select("id,title,status").order("prep_starts_at", { ascending: false }).then(({ data }) => {
      const list = (data as Ev[]) ?? []; setEvents(list); if (list[0]) setEv((list.find((e) => e.status === "scheduled" || e.status === "active") ?? list[0]).id); });
  }, []); // eslint-disable-line react-hooks/exhaustive-deps

  const load = useCallback(async () => {
    if (!al) return; setErr("");
    try {
      const r = await rpc<Row[]>("alliance_overview", { p_alliance_id: al, p_event_id: ev || null }); setRows(r);
      if (ev && r.some((x) => x.gamer_id)) {
        const ids = r.map((x) => x.user_id).filter(Boolean) as string[];
        const { data } = await supabase.from("svs_bags").select("user_id,submitted").eq("event_id", ev).in("user_id", ids.length ? ids : ["00000000-0000-0000-0000-000000000000"]);
        setBags(Object.fromEntries((data ?? []).filter((b) => b.submitted).map((b) => [b.user_id, b.submitted as BagDoc])));
      } else setBags({});
    } catch (e) { setRows([]); setErr(errText(e)); }
  }, [al, ev]);
  useEffect(() => { load(); }, [load]);

  const full = rows.some((r) => r.gamer_id !== null);
  const active = rows.filter((r) => !r.account_status || r.account_status === "active");
  const submitted = active.filter((r) => r.bag_status === "submitted").length;
  const estTotal = useMemo(() => Object.values(bags).reduce((s, b) => s + computeBagPoints(b.values).total, 0), [bags]);
  const sorted = useMemo(() => [...rows].sort((a, b) => {
    const va = sort.k === "game_rank" ? RANK_ORDER[a.game_rank ?? ""] ?? 0 : String(a[sort.k] ?? "");
    const vb = sort.k === "game_rank" ? RANK_ORDER[b.game_rank ?? ""] ?? 0 : String(b[sort.k] ?? "");
    const c = typeof va === "number" ? va - (vb as number) : (va as string).localeCompare(vb as string, undefined, { numeric: true });
    return sort.asc ? c : -c;
  }), [rows, sort]);
  const th = (k: keyof Row, label: string) => <th aria-sort={sort.k === k ? (sort.asc ? "ascending" : "descending") : "none"}>
    <button className="secondary" style={{ padding: "3px 8px" }} onClick={() => setSort({ k, asc: sort.k === k ? !sort.asc : true })}>{label}{sort.k === k ? (sort.asc ? " ↑" : " ↓") : " ↕"}</button></th>;
  const setRole = async (r: Row, role: string | null) => {
    try { await rpc("core_set_alliance_role", { p_user_id: r.user_id, p_role: role }); await load(); } catch (e) { setErr(errText(e)); } };
  const tag = alliances.find((a) => a.id === al);

  if (!isAdmin && !profile?.alliance_id) return <Layout><h1>Alliance</h1><div className="card">Your alliance has not been verified yet. An administrator will confirm it.</div></Layout>;
  return (
    <Layout wide>
      <div className="eyebrow">// ALLIANCE DASHBOARD</div>
      <h1 className="page-title">{tag ? `[${tag.tag}] ${tag.name ?? ""}`.trim() : "Alliance"}</h1>
      <div className="row" style={{ marginBottom: 12 }}>
        {isAdmin && <label>Alliance<select value={al} onChange={(e) => setAl(e.target.value)}>{alliances.map((a) => <option key={a.id} value={a.id}>[{a.tag}] {a.name}</option>)}</select></label>}
        <label>SVS event<select value={ev} onChange={(e) => setEv(e.target.value)}>{events.length === 0 && <option value="">No SVS events yet</option>}
          {events.map((e) => <option key={e.id} value={e.id}>{e.title}</option>)}</select></label>
      </div>
      <ErrorLine e={err} />
      <div className="stats">
        <div className="stat"><b>{active.length}</b><span>Members</span></div>
        <div className="stat"><b>{submitted}</b><span>Bags submitted</span></div>
        <div className="stat"><b>{active.length ? Math.round((submitted / active.length) * 100) : 0}%</b><span>Submission completion</span></div>
        <div className="stat"><b>{active.filter((r) => r.farm_account).length}</b><span>Farm accounts</span></div>
        <div className="stat"><b>{rows.filter((r) => r.alliance_role === "officer").length}</b><span>R4 administrators</span></div>
        {full && <div className="stat"><b>{fmtNum(estTotal)}</b><span>Est. bag points (submitted)</span></div>}
      </div>
      {!full && <p className="muted">You can see who has submitted. Individual bag details are visible only to each player and their alliance leadership.</p>}
      <div style={{ overflowX: "auto" }}><table className="simple"><thead><tr>
        {th("ingame_name", "Name")}{full && th("gamer_id", "Gamer ID")}{th("game_rank", "Rank")}{th("farm_account", "Farm")}{th("alliance_role", "R4 admin")}
        {full && th("account_status", "Status")}{th("bag_status", "SVS bag")}{full && <th>Actions</th>}</tr></thead><tbody>
        {sorted.map((r, i) => <tr key={r.user_id ?? i}>
          <td>{r.ingame_name}{r.alliance_role === "leader" && <span className="badge b-yes" style={{ marginLeft: 6 }}>R5 VERIFIED</span>}</td>
          {full && <td>{r.gamer_id}</td>}<td>{r.game_rank ?? "—"}</td><td>{r.farm_account ? "Yes" : "No"}</td>
          <td>{r.alliance_role === "officer" ? <span className="badge b-status">AUTHORIZED</span> : r.alliance_role === "leader" ? "Leader" : "—"}</td>
          {full && <td>{r.account_status}</td>}
          <td>{r.bag_status === "submitted" ? <span className="badge b-yes">SUBMITTED</span> : r.bag_status === "draft" ? <span className="badge b-pending">DRAFT</span> : <span className="badge b-no">MISSING</span>}</td>
          {full && <td className="row">
            {r.manage && r.manage !== "self" && <button className="secondary" onClick={() => setEdit(r)}>Edit</button>}
            {r.bag_status !== "missing" && r.user_id && <button className="secondary" onClick={() => setView(r)}>View bag</button>}
            {(allianceRole === "leader" || isOwner) && r.manage && r.manage !== "self" && r.game_rank === "R4" && r.alliance_role !== "officer" && r.account_status === "active" &&
              <button onClick={() => setRole(r, "officer")}>Authorize R4 admin</button>}
            {(allianceRole === "leader" || isOwner) && r.alliance_role === "officer" && <button className="danger" onClick={() => setRole(r, null)}>Revoke R4 admin</button>}
          </td>}
        </tr>)}
      </tbody></table></div>
      {edit && <EditMember row={edit} onClose={() => setEdit(null)} onSaved={() => { setEdit(null); load(); }} />}
      {view && ev && <Modal title={`Bag — ${view.ingame_name} (view only)`} onClose={() => setView(null)}>
        <BagWizard eventId={ev} userId={view.user_id!} open={false} />
        {bags[view.user_id!] && <p className="muted">Estimated total: {fmtNum(computeBagPoints(bags[view.user_id!].values).total)} points</p>}
      </Modal>}
    </Layout>
  );
}

function EditMember({ row, onClose, onSaved }: { row: Row; onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState({ name: row.ingame_name, rank: row.game_rank ?? "", farm: row.farm_account });
  const [err, setErr] = useState("");
  const ranks = RANKS_FOR[row.manage ?? ""] ?? [];
  const save = async (extra?: Record<string, unknown>) => {
    setErr("");
    try {
      const { data } = await supabase.rpc("core_manage_member", { p_user_id: row.user_id, p_expected_version: row.version, p_changes: extra ?? {
        ingame_name: f.name, farm_account: f.farm, ...(f.rank && f.rank !== row.game_rank ? { game_rank: f.rank } : {}) } }).throwOnError();
      void data; onSaved();
    } catch (e) { setErr(errText(e)); }
  };
  return <Modal title={`Edit member — ${row.ingame_name}`} onClose={onClose}>
    <label>In-game name<input maxLength={40} value={f.name} onChange={(e) => setF({ ...f, name: e.target.value })} /></label>
    <label>Rank<select value={f.rank} onChange={(e) => setF({ ...f, rank: e.target.value })}>
      {!ranks.includes(f.rank) && <option value={f.rank}>{f.rank || "—"} (current)</option>}{ranks.map((r) => <option key={r}>{r}</option>)}</select></label>
    <label className="row"><input type="checkbox" checked={f.farm} onChange={(e) => setF({ ...f, farm: e.target.checked })} /> Farm account</label>
    <p className="muted">Changes are recorded in the audit history automatically. Demoting an authorized R4 below R4 removes the privilege.</p>
    <ErrorLine e={err} />
    <div className="row"><button onClick={() => save()}>Save changes</button>
      <button className="danger" onClick={() => { if (confirm(`Remove ${row.ingame_name} from the alliance? Their website account is kept.`)) save({ alliance_id: null }); }}>Remove from alliance</button></div>
  </Modal>;
}

