import { useCallback, useEffect, useMemo, useState } from "react";
import { supabase, rpc, errText } from "../../lib/supabase";
import { ErrorLine, Elig, Status, STATUS_LABEL, READINESS_LABEL, utc, Modal, useReason } from "../../components/ui";
import { DataGrid, type Col } from "../../components/DataGrid";
import { editApplication, useLive, ROSTER_EXPORT_COLUMNS, type AppRow } from "../../lib/transfer";
import { downloadCsv, downloadTemplate, parseRoster, utcStamp } from "../../lib/csv";
import { AdminShell, activeCycle } from "./Admin";
import { UploadReport } from "../leader/Group";

type Alliance = { id: string; name: string; tag: string };
type Grp = { id: string; name: string };
type Preview = { title: string; fn: string; args: Record<string, unknown>; report: Record<string, unknown>; count: number; typed: boolean };

export function Roster() {
  const [cycle, setCycle] = useState<{ id: string; name: string; code: string } | null>(null);
  const [rows, setRows] = useState<AppRow[]>([]); const [al, setAl] = useState<Alliance[]>([]); const [groups, setGroups] = useState<Grp[]>([]);
  const [sel, setSel] = useState<AppRow[]>([]); const [err, setErr] = useState("");
  const [preview, setPreview] = useState<Preview | null>(null); const [typed, setTyped] = useState(""); const [reasonText, setReasonText] = useState("");
  const [notesFor, setNotesFor] = useState<AppRow | null>(null); const [upload, setUpload] = useState<{ rows: Record<string, unknown>[]; report: Record<string, unknown> } | null>(null);
  const reason = useReason();

  const load = useCallback(async () => {
    const c = cycle ?? await activeCycle(); if (!c) return; setCycle(c);
    const r = await supabase.from("transfer_application_readiness").select("*").eq("cycle_id", c.id).order("application_number").limit(5000);
    setRows((r.data as AppRow[]) ?? []);
    setAl(((await supabase.from("transfer_alliances").select("id,name,tag").eq("cycle_id", c.id)).data as Alliance[]) ?? []);
    setGroups(((await supabase.from("transfer_groups").select("id,name").eq("cycle_id", c.id)).data as Grp[]) ?? []);
  }, [cycle]);
  useEffect(() => { load(); }, [load]);
  useLive(cycle ? `transfer:cycle:${cycle.id}` : null, load);

  const alName = (id: string | null) => { const a = al.find((x) => x.id === id); return a ? `[${a.tag}] ${a.name}` : ""; };
  const grName = (id: string | null) => groups.find((g) => g.id === id)?.name ?? "";
  const cols = useMemo<Col<AppRow>[]>(() => [
    { key: "application_number", label: "App #", width: 70, frozen: true, get: (r) => r.application_number, filter: "text" },
    { key: "ingame_name", label: "In-Game Name", width: 140, frozen: true, filter: "text", edit: "text" },
    { key: "player_id", label: "Player ID", width: 110, frozen: true, filter: "text", render: (r) => <>{r.player_id}{r.player_id_corrected && <span className="badge b-missing" title="Corrected by an admin"> corrected</span>}</> },
    { key: "created_at", label: "Added (UTC)", width: 140, render: (r) => utc(r.created_at), filter: "text" },
    { key: "origin_state", label: "State", width: 70, edit: "number", filter: "text", missing: (r) => r.origin_state === null },
    { key: "furnace_level", label: "Furnace", width: 80, edit: "text", filter: "text", missing: (r) => !r.furnace_level },
    { key: "power_millions", label: "Power (M)", width: 85, edit: "number", missing: (r) => r.power_millions === null },
    { key: "meets_power_cap", label: "Meets Power Cap?", width: 110, filter: "select", options: ["yes", "no", "pending"], render: (r) => <Elig v={r.meets_power_cap} /> },
    { key: "passes_owned", label: "Passes Owned", width: 90, edit: "number", missing: (r) => r.passes_owned === null },
    { key: "passes_required", label: "Passes Req.", width: 90, edit: "number", missing: (r) => r.passes_required === null },
    { key: "enough_passes", label: "Enough Passes?", width: 105, filter: "select", options: ["yes", "no", "pending"], render: (r) => <Elig v={r.enough_passes} /> },
    { key: "applied_alliance", label: "Applied Alliance", width: 130, get: (r) => alName(r.applied_alliance_id), filter: "select", options: al.map((a) => `[${a.tag}] ${a.name}`) },
    { key: "assigned_alliance", label: "Assigned Alliance", width: 130, get: (r) => alName(r.assigned_alliance_id), filter: "select", options: ["", ...al.map((a) => `[${a.tag}] ${a.name}`)] },
    { key: "contact_person", label: "Contact", width: 110, edit: "text", filter: "text" },
    { key: "group_name", label: "Group", width: 120, get: (r) => grName(r.group_id), filter: "select", options: ["", ...groups.map((g) => g.name)] },
    { key: "status", label: "Status", width: 150, filter: "select", options: Object.keys(STATUS_LABEL), render: (r) => <Status v={r.status} /> },
    { key: "invitation_stage", label: "Invitation", width: 90, filter: "select", options: ["none", "requested", "approved", "reserved", "sent", "used"] },
    { key: "readiness", label: "Readiness", width: 110, filter: "select", options: Object.keys(READINESS_LABEL), render: (r) => READINESS_LABEL[r.readiness] },
    { key: "submission_source", label: "Source", width: 100, filter: "select", options: ["public_form", "group_link", "leader_add", "leader_upload", "admin_add", "admin_upload"] },
    { key: "updated_at", label: "Last Updated", width: 140, render: (r) => utc(r.updated_at) },
    { key: "notes", label: "Notes", width: 70, render: (r) => <button className="secondary" style={{ padding: "0 6px" }} onClick={(e) => { e.stopPropagation(); setNotesFor(r); }}>Notes</button> },
  ], [al, groups]);

  const items = sel.map((r) => ({ id: r.id, version: r.version }));
  const doPreview = async (title: string, fn: string, args: Record<string, unknown>, needsReason: boolean, risky = false) => {
    setErr(""); setTyped(""); setReasonText("");
    try {
      const report = await rpc<Record<string, unknown>>(fn, { ...args, p_dry_run: true, ...(needsReason ? { p_reason: "Preview only — not saved" } : {}) });
      setPreview({ title, fn, args: { ...args, _needsReason: needsReason }, report, count: sel.length, typed: risky || sel.length >= 25 });
    } catch (e) { setErr(errText(e)); }
  };
  const confirm = async () => {
    const p = preview!; const { _needsReason, ...args } = p.args;
    try { await rpc(p.fn, { ...args, p_dry_run: false, ...(_needsReason || reasonText ? { p_reason: reasonText || null } : {}) }); setPreview(null); load(); }
    catch (e) { setErr(errText(e)); setPreview(null); load(); }
  };
  const exportCsv = async (withNotes: boolean) => {
    const notes: Record<string, string> = {};
    if (withNotes) (await supabase.from("transfer_admin_notes").select("application_id,body,created_at").eq("cycle_id", cycle!.id)).data
      ?.forEach((n) => (notes[n.application_id] = (notes[n.application_id] ? notes[n.application_id] + " | " : "") + n.body));
    const data = rows.map((r) => ({ ...r, created_at: utc(r.created_at), applied_alliance: alName(r.applied_alliance_id), assigned_alliance: alName(r.assigned_alliance_id),
      group_name: grName(r.group_id), status: STATUS_LABEL[r.status], notes: notes[r.id] ?? "" }));
    downloadCsv(`transfer-${cycle!.code}-roster${withNotes ? "-with-notes" : ""}-${utcStamp()}.csv`, data,
      withNotes ? [...ROSTER_EXPORT_COLUMNS, { key: "notes", label: "Notes (confidential)" }] : ROSTER_EXPORT_COLUMNS);
    rpc("transfer_log_export", { p_cycle_id: cycle!.id, p_scope: "master", p_row_count: rows.length, p_include_notes: withNotes }).catch(() => undefined);
  };
  const onEdit = async (row: AppRow, key: string, value: string) => { try { await editApplication(row, key, value); } finally { load(); } };

  if (!cycle) return <AdminShell><p className="muted">Create a transfer cycle first (Cycles & Settings).</p></AdminShell>;
  return (
    <AdminShell wide>
      <h1>Master transfer roster — {cycle.name}</h1>
      <ErrorLine e={err} />
      <div className="toolbar">
        <b>{sel.length} selected:</b>
        <select disabled={!sel.length} value="" onChange={(e) => { const s = e.target.value; if (s) doPreview(`Set status: ${STATUS_LABEL[s]}`, "transfer_set_status", { p_items: items, p_status: s }, ["denied", "withdrawn"].includes(s), ["denied", "withdrawn"].includes(s)); }}>
          <option value="">Set status…</option>{Object.entries(STATUS_LABEL).filter(([k]) => k !== "transferred").map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select>
        <select disabled={!sel.length} value="" onChange={(e) => { const v = e.target.value; if (v) doPreview(`Assign alliance`, "transfer_assign_alliance", { p_items: items, p_alliance_id: v === "none" ? null : v }, false); }}>
          <option value="">Assign alliance…</option><option value="none">— Unassign —</option>{al.map((a) => <option key={a.id} value={a.id}>[{a.tag}] {a.name}</option>)}</select>
        <select disabled={!sel.length} value="" onChange={(e) => { const v = e.target.value; if (v) doPreview(`Request ${v} invitations`, "transfer_invitation_action", { p_items: items.map((i) => ({ id: i.id })), p_action: "request", p_invite_type: v }, false); }}>
          <option value="">Invitation…</option><option value="regular">Request regular</option><option value="special">Request special</option></select>
        <select disabled={!sel.length} value="" onChange={(e) => { const v = e.target.value; if (v) doPreview("Move to group", "transfer_move_group", { p_items: items, p_group_id: v === "none" ? null : v }, true); }}>
          <option value="">Move to group…</option><option value="none">— Individual —</option>{groups.map((g) => <option key={g.id} value={g.id}>{g.name}</option>)}</select>
        <button disabled={!sel.length} onClick={() => doPreview("Complete transfers", "transfer_complete_transfers", { p_items: items }, false, true)}>Complete transfers</button>
        {sel.length === 1 && <button className="secondary" onClick={() => reason.ask(`Correct Player ID of ${sel[0].ingame_name}`, async (r) => {
          const v = prompt("New Player ID (digits only)"); if (!v) return;
          await rpc("transfer_correct_player_id", { p_application_id: sel[0].id, p_expected_version: sel[0].version, p_new_player_id: v, p_reason: r }); load(); })}>Correct Player ID</button>}
      </div>
      <DataGrid rows={rows} cols={cols} rowId={(r) => r.id} viewKey="master-roster" onEdit={onEdit} selectable onSelection={setSel}
        toolbar={<>
          <button className="secondary" onClick={() => exportCsv(false)}>Export CSV</button>
          <button className="secondary" onClick={() => exportCsv(true)}>Export with notes</button>
          <button className="secondary" onClick={downloadTemplate}>CSV template</button>
          <label className="row" style={{ flexDirection: "row" }}><span>Upload CSV</span>
            <input type="file" accept=".csv" onChange={async (e) => { const f = e.target.files?.[0]; if (!f) return; const list = parseRoster(await f.text()); e.target.value = "";
              try { setUpload({ rows: list, report: await rpc("transfer_bulk_upload", { p_group_id: null, p_rows: list, p_cycle_id: cycle.id, p_dry_run: true }) }); } catch (x) { setErr(errText(x)); } }} /></label>
        </>} />
      {preview && (
        <Modal title={`Preview: ${preview.title}`} onClose={() => setPreview(null)}>
          {preview.report.ok === false ? <p className="err">{String(preview.report.error)}</p> : (
            <>
              <p>Selected <b>{String(preview.report.selected ?? preview.count)}</b> · will change <b>{String(preview.report.will_change ?? preview.report.completed ?? "")}</b>
                {preview.report.unchanged !== undefined && <> · already in that state {String(preview.report.unchanged)}</>}</p>
              {Array.isArray(preview.report.capacity_after) && (
                <table className="simple"><thead><tr><th>Alliance</th><th>Members</th><th>Pending</th><th>Open after</th></tr></thead><tbody>
                  {(preview.report.capacity_after as { tag: string; current_members: number; pending_incoming: number; open_spaces: number }[]).map((c) =>
                    <tr key={c.tag}><td>{c.tag}</td><td>{c.current_members}</td><td>{c.pending_incoming}</td><td>{c.open_spaces}</td></tr>)}</tbody></table>)}
              {preview.report.slots ? <p className="muted">Invitation slots: {JSON.stringify(preview.report.slots)}</p> : null}
              {Boolean(preview.args._needsReason) && <label>Reason (required)<textarea value={reasonText} onChange={(e) => setReasonText(e.target.value)} /></label>}
              {preview.typed && <label>Type {preview.count} to confirm<input value={typed} onChange={(e) => setTyped(e.target.value)} /></label>}
              <button style={{ marginTop: 8 }} disabled={(preview.typed && typed !== String(preview.count)) || (Boolean(preview.args._needsReason) && reasonText.trim().length < 10)}
                onClick={confirm}>Confirm</button>
            </>)}
        </Modal>)}
      {notesFor && <Notes app={notesFor} cycleId={cycle.id} onClose={() => setNotesFor(null)} />}
      {upload && <Modal title="Upload preview" onClose={() => setUpload(null)}>
        <UploadReport report={upload.report} />
        <button disabled={!upload.report.ok} style={{ marginTop: 8 }} onClick={async () => { try { await rpc("transfer_bulk_upload", { p_group_id: null, p_rows: upload.rows, p_cycle_id: cycle.id, p_dry_run: false }); setUpload(null); load(); } catch (e) { setErr(errText(e)); } }}>Confirm and save</button>
      </Modal>}
      {reason.node}
    </AdminShell>
  );
}

function Notes({ app, cycleId, onClose }: { app: AppRow; cycleId: string; onClose: () => void }) {
  const [notes, setNotes] = useState<{ id: string; body: string; created_at: string; version: number }[]>([]); const [body, setBody] = useState(""); const [err, setErr] = useState("");
  const load = useCallback(() => supabase.from("transfer_admin_notes").select("*").eq("application_id", app.id).order("created_at").then(({ data }) => setNotes(data ?? [])), [app.id]);
  useEffect(() => { load(); }, [load]);
  return (
    <Modal title={`Confidential notes — ${app.ingame_name}`} onClose={onClose}>
      {notes.map((n) => <div key={n.id} className="card"><span className="muted">{utc(n.created_at)}</span><div style={{ whiteSpace: "pre-wrap" }}>{n.body}</div></div>)}
      <textarea value={body} onChange={(e) => setBody(e.target.value)} placeholder="Add a note (administrators only)" />
      <ErrorLine e={err} />
      <button onClick={async () => { const { error } = await supabase.from("transfer_admin_notes").insert({ cycle_id: cycleId, application_id: app.id, body }); if (error) setErr(error.message); else { setBody(""); load(); } }}>Add note</button>
    </Modal>
  );
}

export function Groups() {
  const [rows, setRows] = useState<{ id: string; name: string; original_state: number; original_alliance_tag: string | null; contact_info: string | null; approval_status: string; registered_at: string; version: number }[]>([]);
  const [leaders, setLeaders] = useState<{ group_id: string; user_id: string; leader_type: string; status: string }[]>([]);
  const [names, setNames] = useState<Record<string, string>>({}); const [err, setErr] = useState(""); const reason = useReason();
  const load = useCallback(async () => {
    setRows((await supabase.from("transfer_groups").select("*").order("registered_at", { ascending: false })).data ?? []);
    setLeaders((await supabase.from("transfer_group_leaders").select("*")).data ?? []);
    setNames(Object.fromEntries(((await supabase.from("core_profiles").select("user_id,ingame_name,gamer_id")).data ?? []).map((p) => [p.user_id, `${p.ingame_name} (${p.gamer_id})`])));
  }, []);
  useEffect(() => { load(); }, [load]);
  const go = (p: Promise<unknown>) => p.then(load).catch((e) => setErr(errText(e)));
  return (
    <AdminShell>
      <h1>Transferring groups</h1><ErrorLine e={err} />
      {rows.map((g) => (
        <div className="card" key={g.id}>
          <b>{g.name}</b> <span className="badge b-status">{g.approval_status}</span> <span className="muted">State {g.original_state} · {g.original_alliance_tag} · {g.contact_info} · {utc(g.registered_at)}</span>
          <div className="row" style={{ marginTop: 6 }}>
            {g.approval_status !== "approved" && <button onClick={() => go(rpc("transfer_decide_group", { p_group_id: g.id, p_expected_version: g.version, p_status: "approved" }))}>Approve group</button>}
            {g.approval_status === "pending" && <button className="danger" onClick={() => reason.ask(`Reject ${g.name}`, (r) => go(rpc("transfer_decide_group", { p_group_id: g.id, p_expected_version: g.version, p_status: "rejected", p_reason: r })) as Promise<void>)}>Reject</button>}
            {g.approval_status === "approved" && <button className="secondary" onClick={() => reason.ask(`Close ${g.name}`, (r) => go(rpc("transfer_decide_group", { p_group_id: g.id, p_expected_version: g.version, p_status: "closed", p_reason: r })) as Promise<void>)}>Close group</button>}
            <button className="secondary" onClick={() => go(rpc("transfer_rotate_group_link", { p_group_id: g.id }))}>Replace link</button>
          </div>
          <table className="simple" style={{ marginTop: 6 }}><tbody>
            {leaders.filter((l) => l.group_id === g.id).map((l) => (
              <tr key={l.user_id}><td>{names[l.user_id]}</td><td>{l.leader_type}</td><td>{l.status}</td><td className="row">
                {l.status === "pending" && <><button onClick={() => go(rpc("transfer_decide_leader", { p_group_id: g.id, p_user_id: l.user_id, p_action: "approve" }))}>Approve leader</button>
                  <button className="danger" onClick={() => reason.ask("Reject leader", (r) => go(rpc("transfer_decide_leader", { p_group_id: g.id, p_user_id: l.user_id, p_action: "reject", p_reason: r })) as Promise<void>)}>Reject</button></>}
                {l.status === "active" && <button className="secondary" onClick={() => reason.ask("Revoke leader", (r) => go(rpc("transfer_decide_leader", { p_group_id: g.id, p_user_id: l.user_id, p_action: "revoke", p_reason: r })) as Promise<void>)}>Revoke</button>}
              </td></tr>))}
          </tbody></table>
        </div>))}
      {reason.node}
    </AdminShell>
  );
}

type Cap = { alliance_id: string; name: string; tag: string; accepting: boolean; contact_person: string | null; version: number; current_members: number;
  max_capacity: number; pending_incoming: number; group_reserved: number; general_reserved: number; held_for_incoming: number; open_spaces: number };

export function Capacity() {
  const [cycle, setCycle] = useState<{ id: string } | null>(null); const [rows, setRows] = useState<Cap[]>([]); const [groups, setGroups] = useState<Grp[]>([]);
  const [f, setF] = useState({ name: "", tag: "", current: "0", max: "100", contact: "" }); const [res, setRes] = useState({ alliance: "", group: "", spaces: "" });
  const [err, setErr] = useState("");
  const load = useCallback(async () => {
    const c = await activeCycle(); setCycle(c); if (!c) return;
    setRows(await rpc<Cap[]>("transfer_alliance_overview", { p_cycle_id: c.id }).catch((e) => { setErr(errText(e)); return []; }));
    setGroups(((await supabase.from("transfer_groups").select("id,name").eq("cycle_id", c.id).eq("approval_status", "approved")).data as Grp[]) ?? []);
  }, []);
  useEffect(() => { load(); }, [load]);
  const go = (p: Promise<unknown>) => p.then(() => { setErr(""); load(); }).catch((e) => setErr(errText(e)));
  if (!cycle) return <AdminShell><p className="muted">No transfer cycle yet.</p></AdminShell>;
  return (
    <AdminShell>
      <h1>Receiving alliance capacity</h1><ErrorLine e={err} />
      <table className="simple"><thead><tr><th>Alliance</th><th>Members</th><th>Max</th><th>Pending incoming</th><th>Group reserved</th><th>General reserved</th><th>Held</th><th>Open</th><th>Accepting</th><th /></tr></thead><tbody>
        {rows.map((r) => <CapRow key={r.alliance_id} r={r} cycleId={cycle.id} go={go} />)}
      </tbody></table>
      <div className="card row">
        <b>Add alliance</b>
        <input placeholder="Name" value={f.name} onChange={(e) => setF({ ...f, name: e.target.value })} />
        <input placeholder="Tag" value={f.tag} onChange={(e) => setF({ ...f, tag: e.target.value })} />
        <label>Members<input type="number" value={f.current} onChange={(e) => setF({ ...f, current: e.target.value })} /></label>
        <label>Max (≤100)<input type="number" value={f.max} onChange={(e) => setF({ ...f, max: e.target.value })} /></label>
        <input placeholder="Contact person" value={f.contact} onChange={(e) => setF({ ...f, contact: e.target.value })} />
        <button onClick={() => go(rpc("transfer_save_alliance", { p_cycle_id: cycle.id, p_alliance_id: null, p_expected_version: null, p_name: f.name, p_tag: f.tag,
          p_current_members: Number(f.current), p_max_capacity: Number(f.max), p_contact_person: f.contact || null, p_accepting: true }))}>Add</button>
      </div>
      <div className="card row">
        <b>Reserve spaces</b>
        <select value={res.alliance} onChange={(e) => setRes({ ...res, alliance: e.target.value })}><option value="">Alliance…</option>{rows.map((r) => <option key={r.alliance_id} value={r.alliance_id}>{r.tag}</option>)}</select>
        <select value={res.group} onChange={(e) => setRes({ ...res, group: e.target.value })}><option value="">General (any incoming)</option>{groups.map((g) => <option key={g.id} value={g.id}>{g.name}</option>)}</select>
        <input type="number" placeholder="Spaces" value={res.spaces} onChange={(e) => setRes({ ...res, spaces: e.target.value })} />
        <button disabled={!res.alliance} onClick={() => go(rpc("transfer_set_reservation", { p_alliance_id: res.alliance, p_group_id: res.group || null, p_spaces: Number(res.spaces) }))}>Save reservation</button>
      </div>
      <p className="muted">Completing transfers (Master Roster → Complete transfers) moves players from pending to members once and reduces the reservation they used.</p>
    </AdminShell>
  );
}

function CapRow({ r, cycleId, go }: { r: Cap; cycleId: string; go: (p: Promise<unknown>) => void }) {
  const [cur, setCur] = useState(String(r.current_members)); const [max, setMax] = useState(String(r.max_capacity)); const [acc, setAcc] = useState(r.accepting);
  useEffect(() => { setCur(String(r.current_members)); setMax(String(r.max_capacity)); setAcc(r.accepting); }, [r]);
  return <tr><td>[{r.tag}] {r.name}</td><td><input type="number" value={cur} onChange={(e) => setCur(e.target.value)} style={{ width: 70 }} /></td>
    <td><input type="number" value={max} max={100} onChange={(e) => setMax(e.target.value)} style={{ width: 70 }} /></td>
    <td>{r.pending_incoming}</td><td>{r.group_reserved}</td><td>{r.general_reserved}</td><td>{r.held_for_incoming}</td><td><b>{r.open_spaces}</b></td>
    <td><input type="checkbox" checked={acc} onChange={(e) => setAcc(e.target.checked)} /></td>
    <td><button className="secondary" onClick={() => go(rpc("transfer_save_alliance", { p_cycle_id: cycleId, p_alliance_id: r.alliance_id, p_expected_version: r.version, p_name: r.name,
      p_tag: r.tag, p_current_members: Number(cur), p_max_capacity: Number(max), p_contact_person: r.contact_person, p_accepting: acc }))}>Save</button></td></tr>;
}

export function Invitations() {
  const [rows, setRows] = useState<{ id: string; application_id: string; invite_type: string; status: string; needs_review: boolean; version: number; status_changed_at: string; reason: string | null }[]>([]);
  const [apps, setApps] = useState<Record<string, string>>({}); const [sel, setSel] = useState<string[]>([]); const [err, setErr] = useState("");
  const [preview, setPreview] = useState<{ action: string; report: Record<string, unknown> } | null>(null); const [reason, setReason] = useState("");
  const load = useCallback(async () => {
    const c = await activeCycle(); if (!c) return;
    setRows((await supabase.from("transfer_invitation_allocations").select("*").eq("cycle_id", c.id).order("created_at", { ascending: false })).data ?? []);
    setApps(Object.fromEntries(((await supabase.from("transfer_applications").select("id,ingame_name,application_number").eq("cycle_id", c.id)).data ?? []).map((a) => [a.id, `#${a.application_number} ${a.ingame_name}`])));
  }, []);
  useEffect(() => { load(); }, [load]);
  const items = rows.filter((r) => sel.includes(r.id)).map((r) => ({ id: r.id, version: r.version }));
  const needsReason = (a: string) => ["revoke", "expire", "release"].includes(a);
  const prev = async (action: string) => { setErr(""); setReason("");
    try { setPreview({ action, report: await rpc("transfer_invitation_action", { p_items: items, p_action: action, p_dry_run: true, p_reason: needsReason(action) ? "Preview only — not saved" : null }) }); }
    catch (e) { setErr(errText(e)); } };
  return (
    <AdminShell>
      <h1>Invitations</h1><ErrorLine e={err} />
      <div className="toolbar"><b>{sel.length} selected:</b>
        {["approve", "reserve", "send", "use", "revoke", "expire", "release"].map((a) => <button key={a} className="secondary" disabled={!sel.length} onClick={() => prev(a)}>{a}</button>)}</div>
      <table className="simple"><thead><tr><th /><th>Applicant</th><th>Type</th><th>Status</th><th>Review</th><th>Changed (UTC)</th><th>Reason</th></tr></thead><tbody>
        {rows.map((r) => <tr key={r.id}><td><input type="checkbox" checked={sel.includes(r.id)} onChange={(e) => setSel(e.target.checked ? [...sel, r.id] : sel.filter((x) => x !== r.id))} /></td>
          <td>{apps[r.application_id]}</td><td>{r.invite_type}</td><td>{r.status}</td><td>{r.needs_review ? <span className="badge b-no">Needs review</span> : ""}</td><td>{utc(r.status_changed_at)}</td><td>{r.reason}</td></tr>)}
      </tbody></table>
      <p className="muted">Request invitations from the Master Roster. Sent and used invitations are never released automatically.</p>
      {preview && <Modal title={`Preview: ${preview.action}`} onClose={() => setPreview(null)}>
        {preview.report.ok === false ? <p className="err">{String(preview.report.error)}</p> : <>
          <p>Will change <b>{String(preview.report.will_change)}</b> invitation(s).</p>
          <p className="muted">Slots after: {JSON.stringify(preview.report.slots)}</p>
          {needsReason(preview.action) && <label>Reason (required)<textarea value={reason} onChange={(e) => setReason(e.target.value)} /></label>}
          <button disabled={needsReason(preview.action) && reason.trim().length < 10} onClick={async () => {
            try { await rpc("transfer_invitation_action", { p_items: items, p_action: preview.action, p_dry_run: false, p_reason: reason || null }); setPreview(null); setSel([]); load(); }
            catch (e) { setErr(errText(e)); setPreview(null); } }}>Confirm</button></>}
      </Modal>}
    </AdminShell>
  );
}

export function Cycles() {
  const [cycles, setCycles] = useState<{ id: string; name: string; code: string; status: string; version: number; created_at: string }[]>([]);
  const [settings, setSettings] = useState<Record<string, unknown> | null>(null); const [cur, setCur] = useState("");
  const [n, setN] = useState({ name: "", code: "", copy: "" }); const [err, setErr] = useState(""); const [msg, setMsg] = useState(""); const reason = useReason();
  const load = useCallback(async () => {
    const c = (await supabase.from("transfer_cycles").select("*").order("created_at", { ascending: false })).data ?? []; setCycles(c);
    const id = cur || c.find((x) => x.status === "active")?.id || c[0]?.id || ""; setCur(id);
    if (id) setSettings((await supabase.from("transfer_settings").select("*").eq("cycle_id", id).maybeSingle()).data);
  }, [cur]);
  useEffect(() => { load(); }, [load]);
  const cycle = cycles.find((c) => c.id === cur);
  const go = (p: Promise<unknown>) => p.then(() => { setErr(""); setMsg("Saved"); load(); }).catch((e) => { setMsg(""); setErr(errText(e)); });
  const fields: [string, string, "number" | "datetime" | "bool" | "text"][] = [
    ["power_cap_millions", "Power cap (M)", "number"], ["max_incoming", "Maximum incoming players", "number"],
    ["max_regular_invites", "Regular invitations", "number"], ["max_special_invites", "Special invitations", "number"],
    ["opens_at", "Opens (UTC)", "datetime"], ["closes_at", "Closes (UTC)", "datetime"], ["application_deadline", "Deadline (UTC)", "datetime"],
    ["max_furnace_code", "Maximum furnace level (e.g. FC10)", "text"],
    ["accepting_applications", "Accepting transfer applications", "bool"], ["accepting_group_registrations", "Accepting group registrations", "bool"],
    ["leader_edits_enabled", "Group leader editing", "bool"], ["admin_processing_enabled", "Administrative processing", "bool"],
    ["public_limit_per_ip_hour", "Public limit per connection per hour", "number"], ["public_limit_per_10min", "Public limit overall per 10 minutes", "number"]];
  const [draft, setDraft] = useState<Record<string, unknown>>({});
  useEffect(() => setDraft(settings ?? {}), [settings]);
  return (
    <AdminShell>
      <h1>Transfer cycles and settings</h1><ErrorLine e={err} />{msg && <p className="ok">{msg}</p>}
      <div className="card row">
        <b>New cycle</b><input placeholder="Name (e.g. December 2026)" value={n.name} onChange={(e) => setN({ ...n, name: e.target.value })} />
        <input placeholder="Code (e.g. DEC26)" value={n.code} onChange={(e) => setN({ ...n, code: e.target.value.toUpperCase() })} />
        <select value={n.copy} onChange={(e) => setN({ ...n, copy: e.target.value })}><option value="">Don't copy alliances</option>{cycles.map((c) => <option key={c.id} value={c.id}>Copy alliances from {c.name}</option>)}</select>
        <button onClick={() => go(rpc("transfer_create_cycle", { p_name: n.name, p_code: n.code, p_destination_state: 3915, p_copy_alliances_from: n.copy || null }))}>Create</button>
      </div>
      <div className="row"><label>Cycle<select value={cur} onChange={(e) => setCur(e.target.value)}>{cycles.map((c) => <option key={c.id} value={c.id}>{c.name} ({c.status})</option>)}</select></label>
        {cycle && cycle.status === "draft" && <button onClick={() => go(rpc("transfer_set_cycle_status", { p_cycle_id: cycle.id, p_expected_version: cycle.version, p_status: "active" }))}>Make active</button>}
        {cycle && cycle.status === "active" && <button className="secondary" onClick={() => go(rpc("transfer_set_cycle_status", { p_cycle_id: cycle.id, p_expected_version: cycle.version, p_status: "closed" }))}>Close cycle</button>}
        {cycle && cycle.status === "closed" && <button className="secondary" onClick={() => go(rpc("transfer_set_cycle_status", { p_cycle_id: cycle.id, p_expected_version: cycle.version, p_status: "archived" }))}>Archive</button>}
        {cycle && cycle.status === "archived" && <button className="secondary" onClick={() => reason.ask("Reopen archived cycle (Owner only)", (r) => rpc("transfer_set_cycle_status", { p_cycle_id: cycle.id, p_expected_version: cycle.version, p_status: "closed", p_reason: r }).then(load))}>Reopen (Owner)</button>}
      </div>
      {settings && cycle?.status !== "archived" && (
        <div className="card grid2">
          {fields.map(([k, label, t]) => t === "bool" ? (
            <label key={k} className="row" style={{ flexDirection: "row" }}><input type="checkbox" checked={Boolean(draft[k])} onChange={(e) => setDraft({ ...draft, [k]: e.target.checked })} />{label}</label>
          ) : (
            <label key={k}>{label}<input type={t === "datetime" ? "datetime-local" : t} value={draft[k] === null || draft[k] === undefined ? "" : t === "datetime" ? String(draft[k]).slice(0, 16) : String(draft[k])}
              onChange={(e) => setDraft({ ...draft, [k]: e.target.value === "" ? null : t === "datetime" ? e.target.value + ":00Z" : t === "number" ? Number(e.target.value) : e.target.value })} /></label>))}
          <div><button onClick={() => { const p: Record<string, unknown> = {}; fields.forEach(([k]) => { if (draft[k] !== settings[k]) p[k] = draft[k]; });
            go(rpc("transfer_update_settings", { p_cycle_id: cur, p_expected_version: settings.version, p: p })); }}>Save settings</button></div>
        </div>)}
      {reason.node}
    </AdminShell>
  );
}
