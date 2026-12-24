import { useEffect, useState, type ReactNode } from "react";
import { NavLink, Navigate, Link } from "react-router-dom";
import { useAuth } from "../lib/auth";
import { supabase } from "../lib/supabase";

function Clock() {
  const [now, setNow] = useState(new Date());
  useEffect(() => { const t = setInterval(() => setNow(new Date()), 1000); return () => clearInterval(t); }, []);
  const iso = now.toISOString();
  return <div className="clock">{iso.slice(11, 19)} <span className="tz">UTC</span><span className="date">{iso.slice(0, 10)}</span></div>;
}

export const PATREON_URL = "https://www.patreon.com/17370759/join";

export function Layout({ children, wide, hideSupportFooter }: { children: ReactNode; wide?: boolean; hideSupportFooter?: boolean }) {
  const { session, profile, isAdmin, isOwner, isMember, isLeader, hasAnalytics } = useAuth();
  const links: [string, string, string][] = [["/", "◆", "Home"], ["/svs/schedule", "▶", "SVS"], ["/transfer", "⇄", "Transfer"]];
  if (isMember || isAdmin) links.push(["/calendar", "▦", "Calendar"]);
  if (isMember) links.push(["/svs", "◈", "My SVS"]);
  if (isMember) links.push(["/alliance", "⛨", "Alliance"]);
  if (isLeader) links.push(["/group", "⚑", "Group"]);
  if (hasAnalytics && !isAdmin) links.push(["/admin/state-analytics", "▥", "Analytics"]);
  if (isAdmin) links.push(["/admin", "⚙", "Admin"]);
  if (isOwner) links.push(["/owner", "♛", "Owner"]);
  return (
    <>
      <div className="devbar">STATE 3915 · DEVELOPMENT MODE</div>
      <div className="topbar">
        <div className="topbar-group">
          <Link to="/" className="brand">
            <span className="brand-mark" />
            <span className="brand-text">
              <span><span className="name">STATE-3915</span></span>
              <span className="brand-sub">STATE OPERATIONS HUB</span>
            </span>
          </Link>
          {isAdmin && <Link to="/admin" className="admin-chip">⚙ ADMIN<span className="sub">{isOwner ? "OWNER" : "OPERATOR"}</span></Link>}
          <nav className="nav-links">{links.map(([to, , l]) => <NavLink key={to} to={to} end={to === "/" || to === "/svs"}>{l.toUpperCase()}</NavLink>)}</nav>
        </div>
        <Clock />
        <div className="topbar-group">
          {session ? (
            <div className="who">
              <Link to="/account" className="user-chip">◇ {profile?.ingame_name ?? "ACCOUNT"}</Link>
              <button onClick={() => supabase.auth.signOut()}>SIGN OUT</button>
            </div>
          ) : (
            <div className="who"><Link to="/register" className="register-btn">REGISTER</Link><Link to="/login" className="signin">◇ SIGN IN</Link></div>
          )}
        </div>
      </div>
      <main className={wide ? "wide" : ""}>{children}</main>
      {!hideSupportFooter && <footer className="site-footer">
        <a href={PATREON_URL} target="_blank" rel="noopener noreferrer">♥ Support State 3915 on Patreon</a>
      </footer>}
      <nav className="bottom-nav">
        {links.map(([to, ico, l]) => <NavLink key={to} to={to} end={to === "/" || to === "/svs"}><span className="ico">{ico}</span><br />{l}</NavLink>)}
      </nav>
    </>
  );
}

type Need = "calendar" | "signedIn" | "member" | "leader" | "admin" | "owner" | "analytics";
export function Guard({ need, children }: { need: Need; children: ReactNode }) {
  const a = useAuth();
  if (a.loading || (need === "analytics" && a.analyticsLoading)) return <Layout><p className="muted">Loading…</p></Layout>;
  if (!a.session) return <Navigate to="/login" replace />;
  if (a.profile?.must_change_password) return <Navigate to="/account?change=1" replace />;
  const ok = (need === "calendar" && (a.isMember || a.isAdmin)) || need === "signedIn" || (need === "member" && a.isMember) || (need === "leader" && a.isLeader)
    || (need === "admin" && a.isAdmin) || (need === "owner" && a.isOwner) || (need === "analytics" && a.hasAnalytics);
  if (!ok) return <Layout><div className="card">You do not have access to this page.</div></Layout>;
  return <>{children}</>;
}

/** Yes (green) / No (red) / Pending for the calculated eligibility fields. */
export function Elig({ v }: { v: string | null | undefined }) {
  const k = v === "yes" ? "yes" : v === "no" ? "no" : "pending";
  return <span className={`badge b-${k}`}>{k === "yes" ? "Yes" : k === "no" ? "No" : "Pending"}</span>;
}

export const STATUS_LABEL: Record<string, string> = {
  submitted: "Submitted", under_review: "Under Review", action_required: "Action Required",
  power_reduction_required: "Power Reduction Required", passes_required: "Passes Required",
  special_invite_required: "Special Invite Required", approved: "Approved", waitlisted: "Waitlisted",
  invitation_sent: "Invitation Sent", transferred: "Transferred", denied: "Denied", withdrawn: "Withdrawn",
};
export const Status = ({ v }: { v: string }) => <span className="badge b-status">{STATUS_LABEL[v] ?? v}</span>;

export const READINESS_LABEL: Record<string, string> = {
  done: "✓ Transferred", ready: "● Ready", nearly_ready: "◐ Nearly ready", in_progress: "○ In progress", blocked: "✕ Blocked",
};

export const utc = (iso: string | null | undefined) =>
  iso ? new Date(iso).toISOString().replace("T", " ").slice(0, 16) + " UTC" : "";

export function Stats({ data, labels, onPick }: { data: Record<string, unknown> | null; labels: [string, string][]; onPick?: (k: string) => void }) {
  if (!data) return null;
  return (
    <div className="stats">
      {labels.map(([k, label]) => (
        <div key={k} className="stat" onClick={() => onPick?.(k)} style={{ cursor: onPick ? "pointer" : "default" }}>
          <b>{data[k] === null || data[k] === undefined ? "—" : String(data[k])}</b><span>{label}</span>
        </div>
      ))}
    </div>
  );
}

export function Modal({ title, children, onClose }: { title: string; children: ReactNode; onClose: () => void }) {
  return (
    <div className="modal-bg" onClick={onClose}>
      <div className="modal" onClick={(e) => e.stopPropagation()}>
        <div className="row" style={{ justifyContent: "space-between" }}><h2 style={{ margin: 0 }}>{title}</h2>
          <button className="secondary" onClick={onClose}>Close</button></div>
        {children}
      </div>
    </div>
  );
}

/** Asks for a reason (10+ characters) before running an action. */
export function useReason() {
  const [state, setState] = useState<{ title: string; run: (r: string) => Promise<void> } | null>(null);
  const [reason, setReason] = useState(""); const [err, setErr] = useState(""); const [busy, setBusy] = useState(false);
  const ask = (title: string, run: (r: string) => Promise<void>) => { setReason(""); setErr(""); setState({ title, run }); };
  const node = state && (
    <Modal title={state.title} onClose={() => setState(null)}>
      <label>Reason (required, at least 10 characters)<textarea value={reason} onChange={(e) => setReason(e.target.value)} /></label>
      {err && <p className="err">{err}</p>}
      <div className="row" style={{ marginTop: 8 }}>
        <button disabled={busy || reason.trim().length < 10} onClick={async () => {
          setBusy(true); setErr("");
          try { await state.run(reason.trim()); setState(null); } catch (e) { setErr(e instanceof Error ? e.message : String(e)); }
          setBusy(false);
        }}>Confirm</button>
      </div>
    </Modal>
  );
  return { ask, node };
}

export function ErrorLine({ e }: { e: string }) { return e ? <p className="err">{e}</p> : null; }
