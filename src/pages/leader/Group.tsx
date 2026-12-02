import { useCallback, useEffect, useMemo, useState } from "react";
import { supabase, rpc, errText } from "../../lib/supabase";
import { Layout, ErrorLine, Elig, Status, Stats, READINESS_LABEL, utc, Modal } from "../../components/ui";
import { DataGrid, type Col } from "../../components/DataGrid";
import { editApplication, useLive, ROSTER_EXPORT_COLUMNS, type AppRow } from "../../lib/transfer";
import { downloadCsv, downloadTemplate, parseRoster, utcStamp } from "../../lib/csv";

type Group = { id: string; name: string; approval_status: string; cycle_id: string };

export function GroupPage() {
  const [groups, setGroups] = useState<Group[]>([]); const [gid, setGid] = useState("");
  const [rows, setRows] = useState<AppRow[]>([]); const [summary, setSummary] = useState<Record<string, unknown> | null>(null);
  const [token, setToken] = useState(""); const [alliances, setAlliances] = useState<Record<string, string>>({});
  const [err, setErr] = useState(""); const [upload, setUpload] = useState<{ rows: Record<string, unknown>[]; report: Record<string, unknown> } | null>(null);
  const [add, setAdd] = useState<Record<string, string>>({}); const [reg, setReg] = useState({ name: "", state: "", tag: "", contact: "" });

  useEffect(() => {
    supabase.from("transfer_groups").select("id,name,approval_status,cycle_id").order("registered_at", { ascending: false })
      .then(({ data }) => { setGroups((data as Group[]) ?? []); if (data?.[0]) setGid(data[0].id); });
  }, []);
  const group = groups.find((g) => g.id === gid);
  const approved = group?.approval_status === "approved";

  const load = useCallback(async () => {
    if (!gid || !approved) return;
    const r = await supabase.from("transfer_application_readiness").select("*").eq("group_id", gid).order("application_number");
    setRows((r.data as AppRow[]) ?? []);
    rpc<Record<string, unknown>>("transfer_group_summary", { p_group_id: gid }).then(setSummary).catch(() => undefined);
    const l = await supabase.from("transfer_group_links").select("token").eq("group_id", gid).maybeSingle(); setToken(l.data?.token ?? "");
    const a = await supabase.from("transfer_alliances").select("id,tag,name"); setAlliances(Object.fromEntries((a.data ?? []).map((x) => [x.id, `[${x.tag}] ${x.name}`])));
  }, [gid, approved]);
  useEffect(() => { load(); }, [load]);
  useLive(approved ? `transfer:group:${gid}` : null, load);

  const link = token ? `${window.location.origin}/transfer?g=${token}` : "";
  const cols = useMemo<Col<AppRow>[]>(() => [
    { key: "reference", label: "Application #", width: 110, frozen: true, filter: "text" },
    { key: "ingame_name", label: "In-Game Name", width: 140, frozen: true, filter: "text", edit: "text" },
    { key: "player_id", label: "Player ID", width: 110, frozen: true, filter: "text" },
    { key: "created_at", label: "Added (UTC)", width: 140, render: (r) => utc(r.created_at) },
    { key: "origin_state", label: "State", width: 70, edit: "number", missing: (r) => r.origin_state === null },
    { key: "furnace_level", label: "Furnace", width: 80, edit: "text", missing: (r) => !r.furnace_level },
    { key: "power_millions", label: "Power (M)", width: 85, edit: "number", missing: (r) => r.power_millions === null },
    { key: "meets_power_cap", label: "Meets Power Cap?", width: 110, filter: "select", options: ["yes", "no", "pending"], render: (r) => <Elig v={r.meets_power_cap} /> },
    { key: "passes_owned", label: "Passes Owned", width: 90, edit: "number", missing: (r) => r.passes_owned === null },
    { key: "passes_required", label: "Passes Req.", width: 90, edit: "number", missing: (r) => r.passes_required === null },
    { key: "enough_passes", label: "Enough Passes?", width: 105, filter: "select", options: ["yes", "no", "pending"], render: (r) => <Elig v={r.enough_passes} /> },
    { key: "assigned_alliance", label: "Assigned Alliance", width: 140, get: (r) => (r.assigned_alliance_id ? alliances[r.assigned_alliance_id] : "") },
    { key: "status", label: "Status", width: 150, filter: "select", options: ["submitted", "under_review", "approved", "waitlisted", "invitation_sent", "transferred", "denied", "withdrawn"], render: (r) => <Status v={r.status} /> },
    { key: "readiness", label: "Readiness", width: 110, filter: "select", options: Object.keys(READINESS_LABEL), render: (r) => READINESS_LABEL[r.readiness] },
    { key: "contact_person", label: "Contact", width: 110, edit: "text" },
  ], [alliances]);

  const onEdit = async (row: AppRow, key: string, value: string) => { try { await editApplication(row, key, value); } finally { load(); } };

  const preview = async (list: Record<string, unknown>[]) => {
    setErr("");
    try { const report = await rpc<Record<string, unknown>>("transfer_bulk_upload", { p_group_id: gid, p_rows: list, p_dry_run: true }); setUpload({ rows: list, report }); }
    catch (e) { setErr(errText(e)); }
  };
  const confirmUpload = async () => {
    try { await rpc("transfer_bulk_upload", { p_group_id: gid, p_rows: upload!.rows, p_dry_run: false }); setUpload(null); load(); }
    catch (e) { setErr(errText(e)); }
  };
  const exportRoster = async () => {
    const data = rows.map((r) => ({ ...r, created_at: utc(r.created_at), group_name: group?.name,
      applied_alliance: r.applied_alliance_id ? alliances[r.applied_alliance_id] : "", assigned_alliance: r.assigned_alliance_id ? alliances[r.assigned_alliance_id] : "" }));
    downloadCsv(`transfer-${group?.name}-roster-${utcStamp()}.csv`, data, ROSTER_EXPORT_COLUMNS);
    rpc("transfer_log_export", { p_cycle_id: group!.cycle_id, p_scope: "group", p_row_count: rows.length, p_include_notes: false, p_group_id: gid }).catch(() => undefined);
  };
  const register = async () => {
    setErr("");
    try { await rpc("transfer_register_group", { p_name: reg.name, p_original_state: Number(reg.state), p_original_alliance_tag: reg.tag, p_contact_info: reg.contact }); window.location.reload(); }
    catch (e) { setErr(errText(e)); }
  };

  return (
    <Layout wide>
      <h1>My transferring group</h1>
      {groups.length > 1 && <select value={gid} onChange={(e) => setGid(e.target.value)}>{groups.map((g) => <option key={g.id} value={g.id}>{g.name}</option>)}</select>}
      {groups.length === 0 && (
        <div className="card" style={{ maxWidth: 520 }}>
          <h2>Register your group</h2>
          <label>Group name<input value={reg.name} onChange={(e) => setReg({ ...reg, name: e.target.value })} /></label>
          <label>Original state<input inputMode="numeric" value={reg.state} onChange={(e) => setReg({ ...reg, state: e.target.value })} /></label>
          <label>Original alliance tag<input value={reg.tag} onChange={(e) => setReg({ ...reg, tag: e.target.value })} /></label>
          <label>Contact information<input value={reg.contact} onChange={(e) => setReg({ ...reg, contact: e.target.value })} /></label>
          <button onClick={register} style={{ marginTop: 8 }}>Register group</button>
        </div>
      )}
      {group && !approved && <div className="card">Group <b>{group.name}</b> is {group.approval_status}. An administrator must approve it before you can manage members.</div>}
      <ErrorLine e={err} />
      {approved && (
        <>
          <Stats data={summary} labels={[["total", "Members"], ["meets_power_cap_yes", "Meet power cap"], ["meets_power_cap_no", "Over power cap"],
            ["enough_passes_yes", "Enough passes"], ["enough_passes_no", "Missing passes"], ["approved", "Approved"], ["assigned", "Alliance assigned"],
            ["unassigned", "Not assigned"], ["completed", "Transferred"], ["incomplete", "Incomplete info"]]} />
          <div className="card">
            <b>Group application link</b> <span className="muted">— members who apply with it join your group automatically.</span>
            <div className="row"><input readOnly value={link} style={{ flex: 1, minWidth: 240 }} />
              <button className="secondary" onClick={() => navigator.clipboard.writeText(link)}>Copy</button>
              <button className="secondary" onClick={async () => { if (confirm("Replace the link? The old link stops working.")) { await rpc("transfer_rotate_group_link", { p_group_id: gid }); load(); } }}>Replace link</button></div>
          </div>
          <DataGrid rows={rows} cols={cols} rowId={(r) => r.id} viewKey={`group-roster`} onEdit={onEdit}
            toolbar={<>
              <button className="secondary" onClick={exportRoster}>Export CSV</button>
              <button className="secondary" onClick={downloadTemplate}>CSV template</button>
              <label className="row" style={{ flexDirection: "row" }}><span>Upload CSV</span>
                <input type="file" accept=".csv" onChange={async (e) => { const f = e.target.files?.[0]; if (f) preview(parseRoster(await f.text())); e.target.value = ""; }} /></label>
            </>} />
          <div className="card">
            <h2>Add a member</h2>
            <div className="grid2">
              {[["ingame_name", "In-Game Name *"], ["player_id", "Player ID *"], ["origin_state", "State"], ["furnace_level", "Furnace (e.g. FC5)"],
                ["power_millions", "Power (M)"], ["passes_owned", "Passes owned"], ["passes_required", "Passes required"], ["contact_person", "Contact"]].map(([k, l]) => (
                <label key={k}>{l}<input value={add[k] ?? ""} onChange={(e) => setAdd({ ...add, [k]: e.target.value })} /></label>))}
            </div>
            <button style={{ marginTop: 8 }} onClick={() => preview([Object.fromEntries(Object.entries(add).filter(([, v]) => v.trim() !== ""))])}>Check and add</button>
          </div>
        </>
      )}
      {upload && (
        <Modal title="Upload preview" onClose={() => setUpload(null)}>
          <UploadReport report={upload.report} />
          <div className="row" style={{ marginTop: 8 }}>
            <button disabled={!upload.report.ok || upload.report.new === 0 && upload.report.existing_updated === 0} onClick={() => { confirmUpload(); setAdd({}); }}>
              Confirm and save {String(upload.report.new)} new</button>
          </div>
        </Modal>
      )}
    </Layout>
  );
}

export function UploadReport({ report }: { report: Record<string, unknown> }) {
  const rows = (report.rows as { row: number; player_id: string; result: string; errors?: string[]; note?: string; existing_group?: string }[]) ?? [];
  return (
    <>
      <div className="stats">
        {[["total_rows", "Total rows"], ["valid_rows", "Valid"], ["invalid_rows", "Invalid"], ["duplicate_player_ids", "Duplicate Player IDs"],
          ["missing_required", "Missing required"], ["existing_skipped", "Existing (not changed)"], ["new", "New"]].map(([k, l]) =>
          <div key={k} className="stat"><b>{String(report[k] ?? 0)}</b><span>{l}</span></div>)}
      </div>
      {report.group ? <p>Group: <b>{String(report.group)}</b></p> : null}
      <table className="simple"><thead><tr><th>Row</th><th>Player ID</th><th>Result</th><th>Details</th></tr></thead><tbody>
        {rows.filter((r) => r.result !== "new").map((r) => <tr key={r.row}><td>{r.row}</td><td>{r.player_id}</td><td>{r.result}</td>
          <td>{r.errors?.join("; ") ?? r.note ?? ""}{r.existing_group ? ` (${r.existing_group})` : ""}</td></tr>)}
      </tbody></table>
      {!report.ok && <p className="err">Fix the invalid rows and upload again. Nothing has been saved.</p>}
    </>
  );
}
