import { useCallback, useEffect, useState } from "react";
import { supabase, rpc, errText } from "../../lib/supabase";
import { Layout, ErrorLine, useReason, utc, Modal } from "../../components/ui";
import { AuditHistory } from "../admin/Admin";

type Adm = { user_id: string; gamer_id: string; ingame_name: string; status: string; appointed_at: string; appointed_by_name: string | null; last_active_at: string | null };
type Found = { user_id: string; gamer_id: string; ingame_name: string; account_class: string; account_status: string; admin_status: string | null; is_owner: boolean };

export function OwnerPage() {
  const [admins, setAdmins] = useState<Adm[]>([]); const [gid, setGid] = useState(""); const [found, setFound] = useState<Found | null>(null);
  const [reg, setReg] = useState<boolean | null>(null); const [err, setErr] = useState(""); const [activity, setActivity] = useState<Adm | null>(null);
  const reason = useReason();
  const load = useCallback(async () => {
    setAdmins(await rpc<Adm[]>("core_list_admins").catch((e) => { setErr(errText(e)); return []; }));
    setReg(((await supabase.from("core_site_settings").select("registration_open").maybeSingle()).data?.registration_open) ?? null);
  }, []);
  useEffect(() => { load(); }, [load]);
  const go = (p: Promise<unknown>) => p.then(() => { setErr(""); load(); }).catch((e) => setErr(errText(e)));
  const search = async () => { setErr(""); setFound(null);
    const r = await rpc<Found[]>("core_find_account", { p_gamer_id: gid }).catch((e) => { setErr(errText(e)); return []; });
    if (!r.length) setErr("No account with that Gamer ID."); else setFound(r[0]); };

  return (
    <Layout>
      <h1>Owner</h1><ErrorLine e={err} />
      <div className="card">
        <h2>Website registration</h2>
        <p>Registration is <b>{reg ? "OPEN" : "CLOSED"}</b>. (Public transfer applications are controlled separately in Cycles & Settings.)</p>
        <button className={reg ? "danger" : ""} onClick={() => { if (confirm(reg ? "Close registration?" : "Open website registration?")) go(rpc("core_set_registration_open", { p_open: !reg })); }}>
          {reg ? "Close registration" : "Open registration"}</button>
        <p className="muted">Also turn Supabase Auth "Allow new users to sign up" on when you open registration.</p>
      </div>
      <div className="card">
        <h2>Appoint an administrator</h2>
        <div className="row"><input placeholder="Gamer ID" value={gid} onChange={(e) => setGid(e.target.value)} /><button onClick={search}>Find</button></div>
        {found && <p>{found.ingame_name} ({found.gamer_id}) · {found.account_class} · {found.account_status}
          {found.is_owner ? " · Owner" : found.admin_status ? ` · admin (${found.admin_status})` : <> <button onClick={() => go(rpc("core_appoint_admin", { p_user_id: found.user_id })).then(() => setFound(null))}>Appoint as site administrator</button></>}</p>}
        <p className="muted">Site administrators get full operational access to every module. Only approved State 3915 members can be appointed.</p>
      </div>
      <h2>Administrators</h2>
      <table className="simple"><thead><tr><th>Name</th><th>Gamer ID</th><th>Status</th><th>Appointed (UTC)</th><th>By</th><th>Last active</th><th>Actions</th></tr></thead><tbody>
        {admins.map((a) => <tr key={a.user_id}><td>{a.ingame_name}</td><td>{a.gamer_id}</td><td>{a.status}</td><td>{utc(a.appointed_at)}</td><td>{a.appointed_by_name}</td><td>{utc(a.last_active_at)}</td>
          <td className="row">
            {a.status === "active" && <button className="secondary" onClick={() => reason.ask(`Suspend ${a.ingame_name}`, (r) => rpc("core_suspend_admin", { p_user_id: a.user_id, p_reason: r }).then(load))}>Suspend</button>}
            {a.status === "suspended" && <button className="secondary" onClick={() => reason.ask(`Reinstate ${a.ingame_name}`, (r) => rpc("core_reinstate_admin", { p_user_id: a.user_id, p_reason: r }).then(load))}>Reinstate</button>}
            {a.status !== "revoked" && <button className="danger" onClick={() => reason.ask(`Remove ${a.ingame_name} as administrator`, (r) => rpc("core_revoke_admin", { p_user_id: a.user_id, p_reason: r }).then(load))}>Remove</button>}
            {a.status === "revoked" && <button onClick={() => go(rpc("core_appoint_admin", { p_user_id: a.user_id }))}>Re-appoint</button>}
            <button className="secondary" onClick={() => setActivity(a)}>Activity</button>
          </td></tr>)}
      </tbody></table>
      {activity && <Modal title={`Activity — ${activity.ingame_name}`} onClose={() => setActivity(null)}><AuditHistory actor={activity.user_id} /></Modal>}
      {reason.node}
    </Layout>
  );
}
