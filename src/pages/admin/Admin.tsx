import { useCallback, useEffect, useState, type ReactNode } from "react";
import { Link, NavLink, useLocation } from "react-router-dom";
import { supabase, rpc, errText, FUNCTIONS_URL } from "../../lib/supabase";
import { Layout, ErrorLine, Stats, useReason, utc, Modal } from "../../components/ui";
import { useAuth } from "../../lib/auth";

// Admin dashboards: landing page cards + per-dashboard navigation (no scrolling tab bar).
export const DASHBOARDS: { key: string; title: string; desc: string; accent: string; links: [string, string][] }[] = [
  { key: "state", title: "State Dashboard", desc: "State settings, alliances and member accounts.", accent: "#7c3aed",
    links: [["/admin/state-settings", "State Settings"], ["/admin/alliances", "State Alliances"], ["/admin/members", "Members"], ["/calendar", "State Event Calendar"]] },
  { key: "analytics", title: "State Analytics", desc: "Private state rankings, combined scores and reported SvS prep performance.", accent: "#38bdf8",
    links: [["/admin/state-analytics", "State Analytics"]] },
  { key: "advanced-intelligence", title: "Advanced Intelligence", desc: "Owner and site admins only. Alliance rosters, player profiles, military and power intelligence.", accent: "#a78bfa",
    links: [["/admin/advanced-intelligence", "Advanced Intelligence"]] },
  { key: "svs", title: "SVS Dashboard", desc: "Events, bags, battle signups, appointments and scores.", accent: "#ff2e92",
    links: [["/admin/svs", "Events & Schedule"], ["/admin/svs/bags", "Bag Submissions"], ["/admin/svs/signups", "Battle Signups"],
      ["/admin/svs/appointments", "Position Appointments"], ["/admin/svs/scores", "Scores"]] },
  { key: "transfer", title: "Transfer Dashboard", desc: "Applications, groups, capacity, invitations and cycles.", accent: "#22d3ee",
    links: [["/admin/transfer", "Overview"], ["/admin/transfer/management", "Recruitment Management"], ["/admin/roster", "Master Roster"], ["/admin/groups", "Groups"], ["/admin/capacity", "Alliance Capacity"],
      ["/admin/invitations", "Invitations"], ["/admin/cycles", "Cycles & Settings"]] },
  { key: "alliance", title: "Alliance Dashboard", desc: "Alliance rosters, ranks, R4 administrators and SVS bag submission status.", accent: "#3ecf8e",
    links: [["/alliance", "Alliance Dashboard"]] },
  { key: "site", title: "Website Management", desc: "Public pages, announcements and the audit history.", accent: "#ffb020",
    links: [["/admin/content", "Public Content"], ["/admin/audit", "Audit History"]] },
];
const COMING_SOON = [{ title: "NAP Dashboard", desc: "NAP rules, NAP alliances, Fortress & Stronghold." }];

export function AdminShell({ children, wide }: { children: ReactNode; wide?: boolean }) {
  const { pathname } = useLocation();
  const dash = DASHBOARDS.find((d) => d.links.some(([to]) => to === pathname));
  return (
    <Layout wide={wide}>
      <div className="admin-head">
        <Link to="/admin" className="admin-back">← ADMIN</Link>
        {dash && <span className="admin-crumb" style={{ ["--accent" as string]: dash.accent }}>{dash.title.toUpperCase()}</span>}
      </div>
      {dash && <nav className="admin-subnav" style={{ ["--accent" as string]: dash.accent }}>
        {dash.links.map(([to, l]) => <NavLink key={to} to={to} end>{l}</NavLink>)}
      </nav>}
      {children}
    </Layout>
  );
}

export function AdminHome() {
  const { hasAnalytics } = useAuth();
  const [pending, setPending] = useState(0);
  useEffect(() => { supabase.from("core_profiles").select("user_id", { count: "exact", head: true }).eq("account_status", "pending").then(({ count }) => setPending(count ?? 0)); }, []);
  return (
    <Layout>
      <div className="eyebrow">// STATE ADMINISTRATION</div>
      <h1 className="page-title">Admin</h1>
      {pending > 0 && <p><Link to="/admin/members"><b>{pending} website registration(s) waiting for approval →</b></Link></p>}
      <div className="admin-dash-grid">
        {DASHBOARDS.filter(d => d.key !== "analytics" || hasAnalytics).map((d) => (
          <div key={d.key} className="admin-dash" style={{ ["--accent" as string]: d.accent }}>
            <Link to={d.links[0][0]} className="admin-dash-head"><h3>{d.title}</h3><span className="arrow">›</span></Link>
            <p className="muted">{d.desc}</p>
            <div className="admin-dash-links">{d.links.map(([to, l]) => <Link key={to} to={to}>{l}</Link>)}</div>
          </div>
        ))}
        {COMING_SOON.map((d) => (
          <div key={d.title} className="admin-dash soon">
            <div className="admin-dash-head"><h3>{d.title}</h3><span className="badge b-pending">COMING SOON</span></div>
            <p className="muted">{d.desc}</p>
          </div>
        ))}
      </div>
    </Layout>
  );
}

export async function activeCycle(): Promise<{ id: string; name: string; code: string } | null> {
  const { data } = await supabase.from("transfer_cycles").select("id,name,code,status").order("created_at", { ascending: false });
  return (data?.find((c) => c.status === "active") ?? data?.[0] ?? null) as { id: string; name: string; code: string } | null;
}

export function Overview() {
  const [cycle, setCycle] = useState<{ id: string; name: string } | null>(null);
  const [s, setS] = useState<Record<string, unknown> | null>(null); const [err, setErr] = useState("");
  const [pending, setPending] = useState(0);
  useEffect(() => {
    activeCycle().then((c) => { setCycle(c); if (c) rpc<Record<string, unknown>>("transfer_admin_summary", { p_cycle_id: c.id }).then(setS).catch((e) => setErr(errText(e))); });
    supabase.from("core_profiles").select("user_id", { count: "exact", head: true }).eq("account_status", "pending").then(({ count }) => setPending(count ?? 0));
  }, []);
  return (
    <AdminShell>
      <h1>Overview</h1>
      <p>{pending > 0 ? <b>{pending} website registration(s) waiting for approval.</b> : <span className="muted">No pending registrations.</span>}</p>
      <h2>Transfer — {cycle?.name ?? "no cycle"}</h2>
      <ErrorLine e={err} />
      <Stats data={s} labels={[["total", "Total applicants"], ["individual", "Individual"], ["groups", "Groups"],
        ["meets_power_cap_yes", "Meet power cap"], ["meets_power_cap_no", "Over power cap"], ["meets_power_cap_pending", "Power cap pending"],
        ["power_reduction_required", "Power reduction required"], ["special_invite_required", "Special invite required"],
        ["enough_passes_yes", "Enough passes"], ["enough_passes_no", "Missing passes"], ["enough_passes_pending", "Passes pending"],
        ["approved", "Approved"], ["pending_review", "Pending"], ["waitlisted", "Waitlisted"], ["invitation_sent", "Invitations sent"],
        ["completed", "Completed"], ["unassigned", "Unassigned"], ["remaining_capacity", "Remaining capacity"],
        ["remaining_incoming", "Remaining incoming"], ["regular_invites_remaining", "Regular invites left"], ["special_invites_remaining", "Special invites left"]]} />
    </AdminShell>
  );
}

type P = { user_id: string; gamer_id: string; ingame_name: string; current_state: number | null; alliance_id: string | null;
  requested_alliance_id: string | null; alliance_text: string | null; account_class: string; account_status: string; version: number; created_at: string;
  game_rank: string | null; farm_account: boolean };

export function Members() {
  const [rows, setRows] = useState<P[]>([]); const [al, setAl] = useState<{ id: string; tag: string; name: string }[]>([]);
  const [sort, setSort] = useState<{ key: string; asc: boolean }>({ key: "registered", asc: false });
  const [q, setQ] = useState(""); const [err, setErr] = useState(""); const [temp, setTemp] = useState("");
  const [approve, setApprove] = useState<{ p: P; alliance: string } | null>(null);
  const [edit, setEdit] = useState<P | null>(null);
  const [editErr, setEditErr] = useState("");
  const [roles, setRoles] = useState<Record<string, string>>({}); const [newGid, setNewGid] = useState("");
  const { isOwner } = useAuth();
  const reason = useReason();
  const load = useCallback(async () => {
    const r = await supabase.from("core_profiles").select("*").order("created_at", { ascending: false }); setRows((r.data as P[]) ?? []);
    const a = await supabase.from("core_alliances").select("id,tag,name").order("tag"); setAl(a.data ?? []);
    const ro = await supabase.from("core_alliance_roles").select("user_id,role"); setRoles(Object.fromEntries((ro.data ?? []).map((x) => [x.user_id, x.role])));
  }, []);
  useEffect(() => { load(); }, [load]);
  const tag = (id: string | null) => al.find((a) => a.id === id)?.tag ?? "";
  const run = (fn: string, args: Record<string, unknown>) => rpc(fn, args).then(load);
  const resetPw = async (p: P) => {
    const { data: s } = await supabase.auth.getSession();
    const res = await fetch(`${FUNCTIONS_URL}/admin-reset-password`, { method: "POST",
      headers: { "Content-Type": "application/json", Authorization: `Bearer ${s.session?.access_token}`, apikey: import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY },
      body: JSON.stringify({ targetUserId: p.user_id }) });
    const b = await res.json(); if (!res.ok) setErr(b.error); else setTemp(`${p.ingame_name}: ${b.temporaryPassword}`);
  };
  const sortValue = (p: P, key: string) => ({rank:p.game_rank ?? "", farm:p.farm_account ? "yes" : "no", priv:roles[p.user_id] ?? "", name:p.ingame_name, gamer:p.gamer_id, type:p.account_class, status:p.account_status, alliance:tag(p.alliance_id || p.requested_alliance_id) || p.alliance_text || "", registered:p.created_at} as Record<string,string>)[key] || "";
  const shown = rows.filter((r) => !q || r.gamer_id.includes(q) || r.ingame_name.toLowerCase().includes(q.toLowerCase())).sort((a,b) => sortValue(a,sort.key).localeCompare(sortValue(b,sort.key), undefined, {numeric:true}) * (sort.asc ? 1 : -1));
  const heading = (key:string,label:string) => <th aria-sort={sort.key === key ? (sort.asc ? "ascending" : "descending") : "none"}><button className="secondary" onClick={() => setSort({key,asc:sort.key === key ? !sort.asc : true})}>{label}{sort.key === key ? (sort.asc ? " ↑" : " ↓") : " ↕"}</button></th>;
  return (
    <AdminShell>
      <h1>Members and accounts</h1>
      <div className="toolbar"><input placeholder="Search Gamer ID or name" value={q} onChange={(e) => setQ(e.target.value)} /></div>
      <ErrorLine e={err} />{temp && <p className="ok">Temporary password (share privately, shown once): <b>{temp}</b></p>}
      <table className="simple"><thead><tr>{heading("name","Name")}{heading("gamer","Gamer ID")}{heading("type","Type")}{heading("status","Status")}{heading("alliance","Alliance")}{heading("rank","Rank")}{heading("farm","Farm")}{heading("priv","Privilege")}{heading("registered","Registered")}<th>Actions</th></tr></thead><tbody>
        {shown.map((p) => (
          <tr key={p.user_id}>
            <td>{p.ingame_name}</td><td>{p.gamer_id}</td><td>{p.account_class === "state_member" ? "Member" : "Leader"}</td><td>{p.account_status}</td>
            <td>{p.account_class === "state_member" ? (tag(p.alliance_id) || <span className="muted">requested {tag(p.requested_alliance_id) || "—"}</span>) : p.alliance_text}</td>
            <td>{p.game_rank ?? "—"}</td><td>{p.account_class === "state_member" ? (p.farm_account ? "Yes" : "No") : "—"}</td>
            <td>{roles[p.user_id] === "leader" ? <span className="badge b-yes">R5 LEADER</span> : roles[p.user_id] === "officer" ? <span className="badge b-status">R4 ADMIN</span> : "—"}</td>
            <td>{utc(p.created_at)}</td>
            <td className="row">
              <button className="secondary" onClick={() => { setEditErr(""); setNewGid(p.gamer_id); setEdit({...p}); }}>Edit</button>
              {p.account_status === "pending" && <>
                <button onClick={() => setApprove({ p, alliance: p.requested_alliance_id ?? "" })}>Approve</button>
                <button className="danger" onClick={() => reason.ask(`Deny ${p.ingame_name}`, (r) => run("core_decide_member", { p_user_id: p.user_id, p_approve: false, p_expected_version: p.version, p_reason: r }))}>Deny</button></>}
              {p.account_class === "state_member" && p.account_status === "active" &&
                <select value="" onChange={(e) => { const v = e.target.value; reason.ask(`Change verified alliance of ${p.ingame_name}`, (r) => run("core_set_member_alliance", { p_user_id: p.user_id, p_alliance_id: v || null, p_expected_version: p.version, p_reason: r })); }}>
                  <option value="">Set alliance…</option>{al.map((a) => <option key={a.id} value={a.id}>{a.tag}</option>)}</select>}
              {p.account_status === "active" && <button className="secondary" onClick={() => reason.ask(`Suspend ${p.ingame_name}`, (r) => run("core_set_account_status", { p_user_id: p.user_id, p_status: "suspended", p_expected_version: p.version, p_reason: r }))}>Suspend</button>}
              {p.account_status === "suspended" && <button className="secondary" onClick={() => reason.ask(`Reactivate ${p.ingame_name}`, (r) => run("core_set_account_status", { p_user_id: p.user_id, p_status: "active", p_expected_version: p.version, p_reason: r }))}>Reactivate</button>}
              {p.account_class === "transfer_leader" && <button className="secondary" onClick={() => reason.ask(`Make ${p.ingame_name} a State 3915 member (needs approval)`, (r) => run("core_reclassify_account", { p_user_id: p.user_id, p_class: "state_member", p_expected_version: p.version, p_reason: r }))}>Make member</button>}
              <button className="secondary" onClick={() => { if (confirm(`Reset the password of ${p.ingame_name}?`)) resetPw(p); }}>Reset password</button>
            </td>
          </tr>))}
      </tbody></table>
      {edit && (() => { const orig = rows.find((x) => x.user_id === edit.user_id)!; const member = edit.account_class === "state_member"; const role = roles[edit.user_id];
        const changes: Record<string, unknown> = {};
        if (edit.ingame_name !== orig.ingame_name) changes.ingame_name = edit.ingame_name;
        if (edit.current_state !== orig.current_state) changes.current_state = edit.current_state;
        if (member && edit.alliance_id !== orig.alliance_id) changes.alliance_id = edit.alliance_id;
        if (!member && edit.alliance_text !== orig.alliance_text) changes.alliance_text = edit.alliance_text ?? "";
        if (member && edit.game_rank !== orig.game_rank) changes.game_rank = edit.game_rank;
        if (member && edit.farm_account !== orig.farm_account) changes.farm_account = edit.farm_account;
        const setRole = async (r: string | null) => { try { setEditErr(""); await rpc("core_set_alliance_role", { p_user_id: edit.user_id, p_role: r }); await load(); } catch (e) { setEditErr(errText(e)); } };
        const correctGid = () => reason.ask(`Correct Gamer ID ${orig.gamer_id} → ${newGid} (also changes the login)`, async (r) => {
          const { data: ss } = await supabase.auth.getSession();
          const res = await fetch(`${FUNCTIONS_URL}/admin-correct-gamer-id`, { method: "POST",
            headers: { "Content-Type": "application/json", Authorization: `Bearer ${ss.session?.access_token}`, apikey: import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY },
            body: JSON.stringify({ targetUserId: edit.user_id, newGamerId: newGid.trim(), reason: r }) });
          const body = await res.json().catch(() => ({})); if (!res.ok) throw new Error(body.error ?? "Gamer ID could not be corrected");
          setEdit(null); await load(); });
        return <Modal title={`Edit member — ${orig.ingame_name}`} onClose={() => setEdit(null)}>
          <label>In-game name<input maxLength={40} value={edit.ingame_name} onChange={e => setEdit({...edit,ingame_name:e.target.value})}/></label>
          <label>Current state<input type="number" min={1} max={99999} value={edit.current_state ?? ""} onChange={e => setEdit({...edit,current_state:e.target.value ? Number(e.target.value) : null})}/></label>
          {member ? <>
            <label>Alliance<select value={edit.alliance_id ?? ""} onChange={e => setEdit({...edit,alliance_id:e.target.value || null})}><option value="">None</option>{al.map(a => <option key={a.id} value={a.id}>[{a.tag}] {a.name}</option>)}</select></label>
            <label>Rank<select value={edit.game_rank ?? ""} onChange={e => setEdit({...edit,game_rank:e.target.value || null})}><option value="">—</option>{["R5","R4","R3","R2","R1"].map(r => <option key={r}>{r}</option>)}</select></label>
            <label className="row"><input type="checkbox" checked={edit.farm_account} onChange={e => setEdit({...edit,farm_account:e.target.checked})}/> Farm account</label>
          </> : <label>Alliance tag<input value={edit.alliance_text ?? ""} onChange={e => setEdit({...edit,alliance_text:e.target.value})}/></label>}
          <p className="muted">Routine changes are recorded in the audit history automatically. Changing alliance or lowering the rank removes alliance privileges that no longer apply.</p>
          <ErrorLine e={editErr}/>
          <button disabled={Object.keys(changes).length === 0} onClick={async () => { try { setEditErr(""); await rpc("core_manage_member",{p_user_id:edit.user_id,p_expected_version:orig.version,p_changes:changes}); setEdit(null); await load(); } catch(e) {setEditErr(errText(e));} }}>Save changes</button>
          {member && orig.account_status === "active" && <div className="card" style={{ marginTop: 12 }}>
            <h2>Alliance privileges</h2>
            <p className="muted">Current: {role === "leader" ? "Verified R5 leader" : role === "officer" ? "Authorized R4 administrator" : "None"} · in-game rank {orig.game_rank ?? "—"}. A rank alone never grants privileges.</p>
            <div className="row">
              {isOwner && role !== "leader" && orig.game_rank === "R5" && orig.alliance_id && <button onClick={() => setRole("leader")}>Verify as R5 leader</button>}
              {isOwner && role !== "officer" && orig.game_rank === "R4" && orig.alliance_id && <button onClick={() => setRole("officer")}>Authorize as R4 admin</button>}
              {isOwner && role && <button className="danger" onClick={() => setRole(null)}>Revoke privilege</button>}
              {!isOwner && <span className="muted">Only the Owner (or the alliance's verified R5, for R4s) can change privileges.</span>}
            </div></div>}
          <div className="card" style={{ marginTop: 12 }}>
            <h2>Gamer ID correction</h2>
            <p className="muted">Changes the player's login too. Requires a reason.</p>
            <div className="row"><input inputMode="numeric" value={newGid} onChange={e => setNewGid(e.target.value)} />
              <button className="secondary" disabled={!/^[0-9]{1,20}$/.test(newGid.trim()) || newGid.trim() === orig.gamer_id} onClick={correctGid}>Correct Gamer ID</button></div>
          </div>
        </Modal>; })()}
      {approve && <Modal title={`Approve ${approve.p.ingame_name}`} onClose={() => setApprove(null)}>
        <label>Verified alliance<select value={approve.alliance} onChange={(e) => setApprove({ ...approve, alliance: e.target.value })}>
          <option value="">None yet</option>{al.map((a) => <option key={a.id} value={a.id}>[{a.tag}] {a.name}</option>)}</select></label>
        <button style={{ marginTop: 8 }} onClick={async () => { try { await run("core_decide_member", { p_user_id: approve.p.user_id, p_approve: true, p_expected_version: approve.p.version, p_alliance_id: approve.alliance || null }); setApprove(null); } catch (e) { setErr(errText(e)); setApprove(null); } }}>Approve</button>
      </Modal>}
      {reason.node}
    </AdminShell>
  );
}

export function StateAlliances() {
  const [rows, setRows] = useState<{ id: string; tag: string; name: string; active: boolean; version: number }[]>([]);
  const [editing, setEditing] = useState<{ id: string; tag: string; name: string; version: number } | null>(null);
  const [f, setF] = useState({ tag: "", name: "" }); const [err, setErr] = useState("");
  const load = useCallback(() => supabase.from("core_alliances").select("*").order("tag").then(({ data }) => setRows(data ?? [])), []);
  useEffect(() => { load(); }, [load]);
  return (
    <AdminShell>
      <h1>State 3915 alliances</h1>
      <div className="row card">
        <input placeholder="Tag" value={f.tag} onChange={(e) => setF({ ...f, tag: e.target.value })} />
        <input placeholder="Name" value={f.name} onChange={(e) => setF({ ...f, name: e.target.value })} />
        <button onClick={async () => { const { error } = await supabase.from("core_alliances").insert(f); if (error) setErr(error.message); else { setF({ tag: "", name: "" }); load(); } }}>Add</button>
      </div>
      <ErrorLine e={err} />
      <table className="simple"><thead><tr><th>Tag</th><th>Name</th><th>Active</th><th>Actions</th></tr></thead><tbody>
        {rows.map((r) => <tr key={r.id}><td>{r.tag}</td><td>{r.name}</td><td>
          <input type="checkbox" checked={r.active} onChange={async (e) => { const { error } = await supabase.from("core_alliances").update({ active: e.target.checked, version: r.version }).eq("id", r.id); if (error) setErr(error.message); load(); }} /></td><td className="row"><button className="secondary" onClick={() => setEditing(r)}>Edit</button><button className="danger" onClick={async () => { if (!confirm(`Delete [${r.tag}] ${r.name}? This cannot be undone.`)) return; setErr(""); const { error, data } = await supabase.from("core_alliances").delete().eq("id", r.id).eq("version", r.version).select("id"); if (error) setErr(error.code === "23503" ? "Alliance is in use. Deactivate it instead." : error.message); else if (!data?.length) setErr("Delete not permitted or alliance changed. Refresh and try again."); load(); }}>Delete</button></td></tr>)}
      </tbody></table>
      {editing && <Modal title="Edit alliance" onClose={() => setEditing(null)}><label>Tag<input value={editing.tag} onChange={(e) => setEditing({ ...editing, tag: e.target.value })} /></label><label>Name<input value={editing.name} onChange={(e) => setEditing({ ...editing, name: e.target.value })} /></label><button onClick={async () => { setErr(""); const { error, data } = await supabase.from("core_alliances").update({ tag: editing.tag.trim(), name: editing.name.trim(), version: editing.version }).eq("id", editing.id).select("id"); if (error || !data?.length) { setErr(error?.message ?? "Alliance could not be updated."); setEditing(null); } else setEditing(null); load(); }}>Save changes</button></Modal>}
    </AdminShell>
  );
}

export function Content() {
  const [page, setPage] = useState<{ slug: string; title: string; body: string; published: boolean; version: number } | null>(null);
  const [news, setNews] = useState<{ id: string; title: string; body: string; published: boolean; version: number }[]>([]);
  const [n, setN] = useState({ title: "", body: "" }); const [msg, setMsg] = useState("");
  const load = useCallback(async () => {
    setPage((await supabase.from("core_public_pages").select("*").eq("slug", "state-info").maybeSingle()).data);
    setNews((await supabase.from("core_announcements").select("*").order("created_at", { ascending: false })).data ?? []);
  }, []);
  useEffect(() => { load(); }, [load]);
  const out = (e: { message: string } | null) => { setMsg(e ? e.message : "Saved"); load(); };
  return (
    <AdminShell>
      <h1>Public content</h1>
      {page && <div className="card">
        <h2>State information page</h2>
        <label>Title<input value={page.title} onChange={(e) => setPage({ ...page, title: e.target.value })} /></label>
        <label>Text<textarea rows={8} value={page.body} onChange={(e) => setPage({ ...page, body: e.target.value })} /></label>
        <label className="row" style={{ flexDirection: "row" }}><input type="checkbox" checked={page.published} onChange={(e) => setPage({ ...page, published: e.target.checked })} /> Published</label>
        <button onClick={async () => out((await supabase.from("core_public_pages").update({ title: page.title, body: page.body, published: page.published, version: page.version }).eq("slug", page.slug)).error)}>Save</button>
      </div>}
      <div className="card">
        <h2>New announcement</h2>
        <label>Title<input value={n.title} onChange={(e) => setN({ ...n, title: e.target.value })} /></label>
        <label>Text<textarea value={n.body} onChange={(e) => setN({ ...n, body: e.target.value })} /></label>
        <button onClick={async () => { out((await supabase.from("core_announcements").insert({ ...n, published: true, published_at: new Date().toISOString() })).error); setN({ title: "", body: "" }); }}>Publish</button>
      </div>
      {msg && <p className={msg === "Saved" ? "ok" : "err"}>{msg}</p>}
      <table className="simple"><thead><tr><th>Title</th><th>Published</th></tr></thead><tbody>
        {news.map((a) => <tr key={a.id}><td>{a.title}</td><td><input type="checkbox" checked={a.published}
          onChange={async (e) => out((await supabase.from("core_announcements").update({ published: e.target.checked, published_at: e.target.checked ? new Date().toISOString() : null, version: a.version }).eq("id", a.id)).error)} /></td></tr>)}
      </tbody></table>
    </AdminShell>
  );
}

type Audit = { id: number; occurred_at: string; module: string; actor_role: string; actor_user_id: string | null; entity_type: string;
  entity_id: string | null; action: string; field: string | null; old_value: unknown; new_value: unknown; reason: string | null; affected_user_id: string | null };

export function AuditHistory({ actor }: { actor?: string }) {
  const [rows, setRows] = useState<Audit[]>([]); const [names, setNames] = useState<Record<string, string>>({});
  const [mod, setMod] = useState(""); const [action, setAction] = useState("");
  useEffect(() => {
    let q = supabase.from("core_audit_log").select("*").order("id", { ascending: false }).limit(500);
    if (mod) q = q.eq("module", mod); if (action) q = q.eq("action", action); if (actor) q = q.eq("actor_user_id", actor);
    q.then(({ data }) => setRows((data as Audit[]) ?? []));
    supabase.from("core_profiles").select("user_id,ingame_name").then(({ data }) => setNames(Object.fromEntries((data ?? []).map((p) => [p.user_id, p.ingame_name]))));
  }, [mod, action, actor]);
  const body = (
    <>
      {!actor && <h1>Audit history</h1>}
      <div className="toolbar">
        <select value={mod} onChange={(e) => setMod(e.target.value)}><option value="">All modules</option><option value="core">Core</option><option value="transfer">Transfer</option><option value="svs">SVS</option></select>
        <input placeholder="Action (e.g. status_change)" value={action} onChange={(e) => setAction(e.target.value)} />
        <span className="muted">Latest 500 entries</span>
      </div>
      <div style={{ overflow: "auto" }}><table className="simple"><thead><tr><th>Time (UTC)</th><th>Who</th><th>Module</th><th>What</th><th>Field</th><th>Old</th><th>New</th><th>Affected player</th><th>Reason</th></tr></thead><tbody>
        {rows.map((r) => <tr key={r.id}><td>{utc(r.occurred_at)}</td><td>{r.actor_user_id ? names[r.actor_user_id] ?? r.actor_role : "system"} <span className="muted">({r.actor_role})</span></td>
          <td>{r.module}</td><td>{r.action} {r.entity_type}</td><td>{r.field}</td>
          <td>{r.old_value === null ? "" : JSON.stringify(r.old_value).slice(0, 80)}</td><td>{r.new_value === null ? "" : JSON.stringify(r.new_value).slice(0, 80)}</td>
          <td>{r.affected_user_id ? names[r.affected_user_id] ?? "" : ""}</td><td>{r.reason}</td></tr>)}
      </tbody></table></div>
    </>
  );
  return actor ? body : <AdminShell wide>{body}</AdminShell>;
}
