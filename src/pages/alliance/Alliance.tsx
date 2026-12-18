// Alliance Dashboard: roster, SVS bag submission status and statistics.
// Statistics come from one database function (alliance_stats) for every viewer,
// so members, leaders, the Owner and administrators always see the same numbers.
// Individual bags open only where the database allows it (can_view_bag):
// the player, the Owner, and the alliance's verified R5 and authorized R4s.
import { useCallback, useEffect, useMemo, useState } from "react";
import { supabase, rpc, errText } from "../../lib/supabase";
import { useAuth } from "../../lib/auth";
import { Layout, ErrorLine, Modal, useReason } from "../../components/ui";
import { BagWizard } from "../member/SvsBag";
import { fmtNum } from "../../lib/svsBag";

type Row = { user_id: string | null; ingame_name: string; gamer_id: string | null; game_rank: string | null; farm_account: boolean;
  alliance_role: string | null; account_status: string | null; bag_status: string; bag_submitted_at: string | null; manage: string | null;
  version: number | null; can_view_bag: boolean };
type Stats = { active_members: number; pending_members: number; bags_submitted: number; completion_pct: number;
  farm_accounts: number; r4_admins: number; est_points: number };
type Ev = { id: string; title: string; status: string };
const RANKS_FOR: Record<string, string[]> = { admin: ["R5", "R4", "R3", "R2", "R1"], leader: ["R4", "R3", "R2", "R1"], officer: ["R3", "R2", "R1"] };
const RANK_ORDER: Record<string, number> = { R5: 5, R4: 4, R3: 3, R2: 2, R1: 1 };
const SORTS: [keyof Row, string][] = [["ingame_name", "Name"], ["gamer_id", "Gamer ID"], ["game_rank", "Rank"], ["farm_account", "Farm"],
  ["alliance_role", "R4 admin"], ["account_status", "Status"], ["bag_status", "SVS bag"]];

export function AllianceDashboard() {
  const { profile, isAdmin, isOwner, allianceRole } = useAuth();
  const [alliances, setAlliances] = useState<{ id: string; tag: string; name: string }[]>([]);
  const [al, setAl] = useState(profile?.alliance_id ?? ""); const [events, setEvents] = useState<Ev[]>([]); const [ev, setEv] = useState("");
  const [rows, setRows] = useState<Row[]>([]); const [stats, setStats] = useState<Stats | null>(null);
  const [err, setErr] = useState(""); const [sort, setSort] = useState<{ k: keyof Row; asc: boolean }>({ k: "game_rank", asc: false });
  const [edit, setEdit] = useState<Row | null>(null); const [view, setView] = useState<Row | null>(null);
  const reason = useReason();

  useEffect(() => {
    supabase.from("core_alliances").select("id,tag,name").eq("active", true).order("tag").then(({ data }) => {
      const list = data ?? []; setAlliances(list); if (!al && list[0] && isAdmin) setAl(list[0].id); });
    supabase.from("svs_events").select("id,title,status").order("prep_starts_at", { ascending: false }).then(({ data }) => {
      const list = (data as Ev[]) ?? []; setEvents(list); if (list[0]) setEv((list.find((e) => e.status === "scheduled" || e.status === "active") ?? list[0]).id); });
  }, []); // eslint-disable-line react-hooks/exhaustive-deps

  const load = useCallback(async () => {
    if (!al) return; setErr("");
    try {
      const [r, s] = await Promise.all([
        rpc<Row[]>("alliance_overview", { p_alliance_id: al, p_event_id: ev || null }),
        rpc<Stats[]>("alliance_stats", { p_alliance_id: al, p_event_id: ev || null }),
      ]);
      setRows(r); setStats(s[0] ?? null);
    } catch (e) { setRows([]); setStats(null); setErr(errText(e)); }
  }, [al, ev]);
  useEffect(() => { load(); }, [load]);

  const full = rows.some((r) => r.gamer_id !== null);
  const active = useMemo(() => rows.filter((r) => r.account_status !== "pending"), [rows]);
  const pending = useMemo(() => rows.filter((r) => r.account_status === "pending"), [rows]);
  const sorted = useMemo(() => [...active].sort((a, b) => {
    const va = sort.k === "game_rank" ? RANK_ORDER[a.game_rank ?? ""] ?? 0 : String(a[sort.k] ?? "");
    const vb = sort.k === "game_rank" ? RANK_ORDER[b.game_rank ?? ""] ?? 0 : String(b[sort.k] ?? "");
    const c = typeof va === "number" ? va - (vb as number) : (va as string).localeCompare(vb as string, undefined, { numeric: true });
    return sort.asc ? c : -c;
  }), [active, sort]);
  const th = (k: keyof Row, label: string) => <th aria-sort={sort.k === k ? (sort.asc ? "ascending" : "descending") : "none"}>
    <button className="secondary" style={{ padding: "3px 8px" }} onClick={() => setSort({ k, asc: sort.k === k ? !sort.asc : true })}>{label}{sort.k === k ? (sort.asc ? " ↑" : " ↓") : " ↕"}</button></th>;
  const setRole = async (r: Row, role: string | null) => {
    try { await rpc("core_set_alliance_role", { p_user_id: r.user_id, p_role: role }); await load(); } catch (e) { setErr(errText(e)); } };
  const tag = alliances.find((a) => a.id === al);
  const canGrant = allianceRole === "leader" || isOwner;
  // Approvals: Owner/administrators for any alliance; the verified R5 for their own.
  const canDecide = isAdmin || (allianceRole === "leader" && profile?.alliance_id === al);
  const decide = async (r: Row, approve: boolean, why?: string) => {
    await rpc("core_decide_member", { p_user_id: r.user_id, p_approve: approve, p_expected_version: r.version,
      p_alliance_id: approve ? al : null, p_reason: why ?? null });
    await load();
  };
  const bagBadge = (s: string) => s === "submitted" ? <span className="badge b-yes">SUBMITTED</span> : s === "draft" ? <span className="badge b-pending">DRAFT</span> : <span className="badge b-no">MISSING</span>;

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
      {stats && <div className="stats">
        <div className="stat"><b>{stats.active_members}</b><span>Active members</span></div>
        <div className="stat"><b>{stats.bags_submitted}</b><span>Bags submitted</span></div>
        <div className="stat"><b>{stats.completion_pct}%</b><span>Submission completion</span></div>
        <div className="stat"><b>{stats.farm_accounts}</b><span>Farm accounts</span></div>
        <div className="stat"><b>{stats.r4_admins}</b><span>R4 administrators</span></div>
        <div className="stat"><b>{fmtNum(Number(stats.est_points))}</b><span>Est. points (submitted bags)</span></div>
        {full && <div className="stat"><b>{stats.pending_members}</b><span>Pending approval</span></div>}
      </div>}
      <p className="muted">Statistics count active members only.{full ? "" : " Individual bag details are visible only to each player and their alliance leadership."}</p>
      <div className="row mobile-sort">
        <label>Sort by<select value={sort.k} onChange={(e) => setSort({ k: e.target.value as keyof Row, asc: sort.asc })}>
          {SORTS.filter(([k]) => full || (k !== "gamer_id" && k !== "account_status")).map(([k, l]) => <option key={k} value={k}>{l}</option>)}</select></label>
        <button className="secondary" onClick={() => setSort({ ...sort, asc: !sort.asc })}>{sort.asc ? "↑ Ascending" : "↓ Descending"}</button>
      </div>
      <div className="roster-wrap"><table className="simple roster"><thead><tr>
        {th("ingame_name", "Name")}{full && th("gamer_id", "Gamer ID")}{th("game_rank", "Rank")}{th("farm_account", "Farm")}{th("alliance_role", "R4 admin")}
        {full && th("account_status", "Status")}{th("bag_status", "SVS bag")}{full && <th>Actions</th>}</tr></thead><tbody>
        {sorted.map((r, i) => <tr key={r.user_id ?? i}>
          <td data-label="Name"><b>{r.ingame_name}</b>{r.alliance_role === "leader" && <span className="badge b-yes" style={{ marginLeft: 6 }}>R5 VERIFIED</span>}</td>
          {full && <td data-label="Gamer ID">{r.gamer_id}</td>}
          <td data-label="Rank">{r.game_rank ?? "—"}</td><td data-label="Farm">{r.farm_account ? "Yes" : "No"}</td>
          <td data-label="R4 admin">{r.alliance_role === "officer" ? <span className="badge b-status">AUTHORIZED</span> : r.alliance_role === "leader" ? "Leader" : "—"}</td>
          {full && <td data-label="Status">{r.account_status}</td>}
          <td data-label="SVS bag">{bagBadge(r.bag_status)}</td>
          {full && <td data-label="Actions" className="row">
            {r.manage && r.manage !== "self" && <button className="secondary" onClick={() => setEdit(r)}>Edit</button>}
            {r.can_view_bag && <button className="secondary" onClick={() => setView(r)}>View bag</button>}
            {canGrant && r.manage && r.manage !== "self" && r.game_rank === "R4" && r.alliance_role !== "officer" && r.account_status === "active" &&
              <button onClick={() => setRole(r, "officer")}>Authorize R4 admin</button>}
            {canGrant && r.alliance_role === "officer" && <button className="danger" onClick={() => setRole(r, null)}>Revoke R4 admin</button>}
          </td>}
        </tr>)}
        {sorted.length === 0 && <tr><td colSpan={8} className="muted">No active members yet.</td></tr>}
      </tbody></table></div>
      {full && pending.length > 0 && <div className="card" style={{ marginTop: 16 }}>
        <h2>Pending approval ({pending.length})</h2>
        <p className="muted">Registered and requested this alliance. Not counted in the statistics until approved.</p>
        <div className="roster-wrap"><table className="simple roster"><thead><tr><th>Name</th><th>Gamer ID</th><th>Rank</th><th>Farm</th>{canDecide && <th>Decision</th>}</tr></thead><tbody>
          {pending.map((r, i) => <tr key={r.user_id ?? i}><td data-label="Name"><b>{r.ingame_name}</b></td><td data-label="Gamer ID">{r.gamer_id}</td>
            <td data-label="Rank">{r.game_rank ?? "—"}</td><td data-label="Farm">{r.farm_account ? "Yes" : "No"}</td>
            {canDecide && <td data-label="Actions" className="row">
              <button onClick={async () => { if (!confirm(`Approve ${r.ingame_name} into ${tag ? `[${tag.tag}]` : "this alliance"}? No leadership or R4 privileges are granted.`)) return;
                try { setErr(""); await decide(r, true); } catch (e) { setErr(errText(e)); } }}>Approve</button>
              <button className="danger" onClick={() => reason.ask(`Reject ${r.ingame_name}`, (why) => decide(r, false, why))}>Reject</button>
            </td>}</tr>)}
        </tbody></table></div>
        <p className="muted">Approving places the player in this alliance as a regular member. Leadership and R4 privileges are granted separately.</p>
      </div>}
      {reason.node}
      {edit && <EditMember row={edit} canRemove={edit.manage === "admin" || edit.manage === "leader"} onClose={() => setEdit(null)} onSaved={() => { setEdit(null); load(); }} />}
      {view && ev && <Modal title={`Bag — ${view.ingame_name} (view only)`} onClose={() => setView(null)}>
        <BagWizard eventId={ev} userId={view.user_id!} open={false} />
      </Modal>}
    </Layout>
  );
}

function EditMember({ row, canRemove, onClose, onSaved }: { row: Row; canRemove: boolean; onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState({ name: row.ingame_name, rank: row.game_rank ?? "", farm: row.farm_account });
  const [err, setErr] = useState("");
  const ranks = RANKS_FOR[row.manage ?? ""] ?? [];
  const save = async (changes?: Record<string, unknown>) => {
    setErr("");
    const c: Record<string, unknown> = changes ?? {};
    if (!changes) {
      if (f.name !== row.ingame_name) c.ingame_name = f.name;
      if (f.farm !== row.farm_account) c.farm_account = f.farm;
      if (f.rank && f.rank !== row.game_rank) c.game_rank = f.rank;
      if (Object.keys(c).length === 0) return onClose();
    }
    try { await rpc("core_manage_member", { p_user_id: row.user_id, p_expected_version: row.version, p_changes: c }); onSaved(); }
    catch (e) { setErr(errText(e)); }
  };
  return <Modal title={`Edit member — ${row.ingame_name}`} onClose={onClose}>
    <label>In-game name<input maxLength={40} value={f.name} onChange={(e) => setF({ ...f, name: e.target.value })} /></label>
    <label>Rank<select value={f.rank} onChange={(e) => setF({ ...f, rank: e.target.value })}>
      {!ranks.includes(f.rank) && <option value={f.rank}>{f.rank || "—"} (current)</option>}{ranks.map((r) => <option key={r}>{r}</option>)}</select></label>
    <label className="row"><input type="checkbox" checked={f.farm} onChange={(e) => setF({ ...f, farm: e.target.checked })} /> Farm account</label>
    <p className="muted">Changes are recorded in the audit history automatically. An R4 administrator whose rank changes from R4 loses the privilege.</p>
    <ErrorLine e={err} />
    <div className="row"><button onClick={() => save()}>Save changes</button>
      {canRemove && <button className="danger" onClick={() => { if (confirm(`Remove ${row.ingame_name} from the alliance? Their website account is kept.`)) save({ alliance_id: null }); }}>Remove from alliance</button>}</div>
  </Modal>;
}
