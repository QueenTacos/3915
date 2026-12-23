import { useEffect, useRef, useState } from "react";
import { Link, useNavigate, useSearchParams } from "react-router-dom";
import { supabase, rpc, errText, FUNCTIONS_URL } from "../../lib/supabase";
import { getPublicConfig, loginEmail, useAuth, type PublicConfig } from "../../lib/auth";
import { Layout, ErrorLine, utc, PATREON_URL } from "../../components/ui";

export function Home() {
  const [page, setPage] = useState<{ title: string; body: string } | null>(null);
  const [news, setNews] = useState<{ id: string; title: string; body: string; published_at: string | null }[]>([]);
  useEffect(() => {
    supabase.from("core_public_pages").select("title, body").eq("slug", "state-info").maybeSingle().then(({ data }) => setPage(data));
    supabase.from("core_announcements").select("id, title, body, published_at").eq("published", true)
      .order("published_at", { ascending: false }).limit(20).then(({ data }) => setNews(data ?? []));
  }, []);
  return (
    <Layout hideSupportFooter>
      <div className="ops-hero">
        <div className="ops-hero-scene" style={{ ["--art" as string]: "url('/art/hero.jpg')" }}><span className="snowfall" /><span className="vignette" /></div>
        <div className="ops-hero-content">
          <span className="ops-hero-bar" />
          <div>
            <div className="ops-hero-eyebrow">WHITEOUT SURVIVAL · STATE OPERATIONS</div>
            <h1 className="ops-hero-title">{(page?.title ?? "State 3915").toUpperCase()}</h1>
            {page?.body && <p className="ops-hero-desc" style={{ whiteSpace: "pre-wrap" }}>{page.body}</p>}
          </div>
          <div className="ops-hero-strap">"UNITED WE ENDURE THE FROST"</div>
        </div>
      </div>
      <div className="home-cards">
        {([["/svs/schedule", "#ff2e92", "01", "SVS Schedule", "State vs State events, preparation and battle days.", "svs_prep"],
           ["/transfer", "#22d3ee", "02", "Transfer", "Transfer information and applications for State 3915.", "rookie_off"],
           ["/svs", "#ffb020", "03", "My SVS", "Enter and review your alliance's SVS scores.", "championship"],
           ["/bear-trap.html", "#ad89ff", "04", "Bear Trap", "Plan your rally, joining squads and hero assignments.", "hero"],
           ["/canyon-clash.html", "#7cc7f5", "05", "Canyon Clash", "Balance two legions, assign three teams and plan the battlefield.", "championship"],
           ["/foundry-battle.html", "#f4b759", "06", "Foundry Battle", "Assign building garrisons, Snipers and Looters across two legions.", "championship"]] as const).map(([to, c, n, t, d, art]) => (
          <Link key={to} to={to} reloadDocument={to === "/bear-trap.html" || to === "/canyon-clash.html" || to === "/foundry-battle.html"} className="card op-card clickable" style={{ ["--accent" as string]: c, ["--art" as string]: `url('/art/${art}.jpg')` }}>
            <div className="op-card-top"><span className="op-card-num">{n}</span><span className="op-card-arrow">›</span></div>
            <div className="op-card-body"><h3>{t}</h3><p>{d}</p></div>
          </Link>
        ))}
      </div>
      <h2>Announcements</h2>
      {news.length === 0 && <p className="muted">No announcements yet.</p>}
      {news.map((n) => (
        <div key={n.id} className="card news-item"><b>{n.title}</b> <span className="muted">{utc(n.published_at)}</span>
          <div style={{ whiteSpace: "pre-wrap", marginTop: 6 }}>{n.body}</div></div>
      ))}
      <div className="card support-card">
        <div>
          <h2>Support State 3915</h2>
          <p className="muted">This website and its calculators are free for everyone. If they help you, you can support hosting and development on Patreon.</p>
        </div>
        <a className="button" href={PATREON_URL} target="_blank" rel="noopener noreferrer">♥ Support on Patreon</a>
      </div>
    </Layout>
  );
}

type SvsEvent = { id: string; title: string; opponent_state: number | null; prep_starts_at: string | null; battle_starts_at: string | null;
  ends_at: string | null; status: string; public_notes: string | null; score_entry_open: boolean };
type SvsDay = { id: string; event_id: string; day_number: number; title: string; starts_at: string | null; ends_at: string | null };

export function SvsSchedule() {
  const [events, setEvents] = useState<SvsEvent[]>([]); const [days, setDays] = useState<SvsDay[]>([]);
  useEffect(() => {
    supabase.from("svs_events").select("*").order("prep_starts_at", { ascending: false }).then(({ data }) => setEvents((data as SvsEvent[]) ?? []));
    supabase.from("svs_event_days").select("*").order("day_number").then(({ data }) => setDays((data as SvsDay[]) ?? []));
  }, []);
  return (
    <Layout>
      <h1>SVS Schedule</h1>
      {events.length === 0 && <p className="muted">No SVS events scheduled.</p>}
      {events.map((e) => (
        <div className="card" key={e.id}>
          <b>{e.title}</b> {e.opponent_state && <span className="muted">vs State {e.opponent_state}</span>} <span className="badge b-status">{e.status}</span>
          <div className="muted">Preparation {utc(e.prep_starts_at)} · Battle {utc(e.battle_starts_at)} · Ends {utc(e.ends_at)}</div>
          {e.public_notes && <p style={{ whiteSpace: "pre-wrap" }}>{e.public_notes}</p>}
          <table className="simple"><thead><tr><th>Day</th><th>Event</th><th>Starts (UTC)</th><th>Ends (UTC)</th></tr></thead>
            <tbody>{days.filter((d) => d.event_id === e.id).map((d) => (
              <tr key={d.id}><td>{d.day_number === 0 ? "Battle" : d.day_number}</td><td>{d.title}</td><td>{utc(d.starts_at)}</td><td>{utc(d.ends_at)}</td></tr>))}
            </tbody></table>
        </div>
      ))}
    </Layout>
  );
}

type PublicInfo = { cycle_id: string | null; cycle_name?: string; destination_state?: number; power_cap_millions?: number | null;
  opens_at?: string | null; closes_at?: string | null; application_deadline?: string | null; applications_open?: boolean;
  furnace_levels?: { code: string; label: string }[]; receiving_alliances?: { id: string; name: string; tag: string; accepting: boolean }[] };

declare global { interface Window { turnstile?: { render: (el: HTMLElement, o: Record<string, unknown>) => string; reset: (id?: string) => void } } }

function Turnstile({ onToken }: { onToken: (t: string) => void }) {
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const draw = () => { if (ref.current && window.turnstile && !ref.current.hasChildNodes())
      window.turnstile.render(ref.current, { sitekey: import.meta.env.VITE_TURNSTILE_SITE_KEY, callback: onToken }); };
    if (window.turnstile) { draw(); return; }
    const s = document.createElement("script");
    s.src = "https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit"; s.async = true; s.onload = draw;
    document.head.appendChild(s);
  }, [onToken]);
  return <div ref={ref} />;
}

export function Transfer() {
  const [params] = useSearchParams();
  const token = params.get("g");
  const [info, setInfo] = useState<PublicInfo | null>(null);
  const [group, setGroup] = useState<string | null>(null);
  const [f, setF] = useState<Record<string, string>>({});
  const [captcha, setCaptcha] = useState(""); const [honey, setHoney] = useState("");
  const [err, setErr] = useState(""); const [busy, setBusy] = useState(false);
  const [done, setDone] = useState<{ reference: string; submitted_at_utc: string; group: string | null } | null>(null);

  useEffect(() => {
    rpc<PublicInfo>("transfer_public_info").then(setInfo).catch((e) => setErr(errText(e)));
    if (token) rpc<{ group_name: string }[]>("transfer_resolve_group_link", { p_token: token })
      .then((r) => setGroup(r[0]?.group_name ?? "")).catch(() => setGroup(""));
  }, [token]);

  const set = (k: string) => (e: { target: { value: string } }) => setF({ ...f, [k]: e.target.value });
  const submit = async () => {
    setBusy(true); setErr("");
    const fields: Record<string, unknown> = {};
    for (const [k, v] of Object.entries(f)) if (v.trim() !== "") fields[k] = ["origin_state", "passes_owned", "passes_required"].includes(k) ? Number(v)
      : k === "power_millions" ? Number(v) : v.trim();
    try {
      const res = await fetch(`${FUNCTIONS_URL}/submit-transfer-application`, {
        method: "POST", headers: { "Content-Type": "application/json", apikey: import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY },
        body: JSON.stringify({ fields, groupToken: token, turnstileToken: captcha, website: honey }),
      });
      const body = await res.json();
      if (!res.ok) throw new Error(body.error ?? "Submission failed");
      setDone(body);
    } catch (e) { setErr(errText(e)); window.turnstile?.reset(); setCaptcha(""); }
    setBusy(false);
  };

  if (done) return (
    <Layout><div className="card">
      <h1>Application received</h1>
      <p>Reference: <b>{done.reference}</b><br />Submitted: <b>{done.submitted_at_utc}</b>{done.group && <><br />Group: <b>{done.group}</b></>}</p>
      <p>Applications cannot be edited after submission. To correct anything, contact a State 3915 administrator or your group leader and quote your reference.</p>
    </div></Layout>
  );

  return (
    <Layout>
      <h1>Transfer to State {info?.destination_state ?? 3915}</h1>
      {info?.cycle_id ? (
        <div className="card">
          <b>{info.cycle_name}</b>
          <div className="muted">Power cap: {info.power_cap_millions ?? "—"}M · Opens {utc(info.opens_at)} · Closes {utc(info.closes_at)} · Deadline {utc(info.application_deadline)}</div>
          {info.receiving_alliances && info.receiving_alliances.length > 0 &&
            <div className="muted">Receiving alliances: {info.receiving_alliances.map((a) => `[${a.tag}] ${a.name}`).join(", ")}</div>}
        </div>
      ) : <p className="muted">There is no open transfer cycle right now.</p>}
      {token && group === "" && <p className="err">This group application link is not valid or has been replaced.</p>}
      {group && <p>Applying with group <b>{group}</b>.</p>}
      {info?.applications_open ? (
        <div className="card">
          <p className="muted">No account needed. Applications cannot be edited after submission.</p>
          <div className="grid2">
            <label>In-Game Name *<input value={f.ingame_name ?? ""} onChange={set("ingame_name")} maxLength={40} /></label>
            <label>Player ID *<input inputMode="numeric" value={f.player_id ?? ""} onChange={set("player_id")} maxLength={20} /></label>
            <label>Current State<input inputMode="numeric" value={f.origin_state ?? ""} onChange={set("origin_state")} /></label>
            <label>Furnace Level<select value={f.furnace_level ?? ""} onChange={set("furnace_level")}><option value="" />
              {info.furnace_levels?.map((l) => <option key={l.code} value={l.code}>{l.label}</option>)}</select></label>
            <label>Power (Million) *<input inputMode="decimal" value={f.power_millions ?? ""} onChange={set("power_millions")} /></label>
            <label>Transfer passes you own *<input inputMode="numeric" value={f.passes_owned ?? ""} onChange={set("passes_owned")} /></label>
            <label>Transfer passes required *<input inputMode="numeric" value={f.passes_required ?? ""} onChange={set("passes_required")} /></label>
            <label>Applied Alliance<select value={f.applied_alliance_id ?? ""} onChange={set("applied_alliance_id")}><option value="" />
              {info.receiving_alliances?.filter((a) => a.accepting).map((a) => <option key={a.id} value={a.id}>[{a.tag}] {a.name}</option>)}</select></label>
            <label>Contact Person<input value={f.contact_person ?? ""} onChange={set("contact_person")} maxLength={60} /></label>
          </div>
          <input tabIndex={-1} autoComplete="off" value={honey} onChange={(e) => setHoney(e.target.value)} aria-hidden="true"
            style={{ position: "absolute", left: -9999 }} placeholder="website" />
          <div style={{ margin: "10px 0" }}><Turnstile onToken={setCaptcha} /></div>
          <ErrorLine e={err} />
          <button disabled={busy || !captcha} onClick={submit}>Submit application</button>
        </div>
      ) : info?.cycle_id ? <p className="muted">Transfer applications are currently closed.</p> : null}
      <p className="muted">Submitting a Transfer application does not require an account.</p>
      <p className="muted">Transferring to State 3915? <Link to="/register?kind=transfer">Create a Transfer Account</Link> — for individual players, group members and group leaders.</p>
    </Layout>
  );
}

export function Login() {
  const { loginDomain } = useAuth(); const nav = useNavigate();
  const [gid, setGid] = useState(""); const [pw, setPw] = useState(""); const [err, setErr] = useState("");
  const go = async () => {
    setErr("");
    if (!loginDomain) { setErr("Sign-in is not available yet."); return; }
    const { error } = await supabase.auth.signInWithPassword({ email: loginEmail(gid, loginDomain), password: pw });
    if (error) setErr("Gamer ID or password is incorrect."); else nav("/");
  };
  return (
    <Layout><div className="card" style={{ maxWidth: 380 }}>
      <h1>Sign in</h1>
      <label>Gamer ID<input inputMode="numeric" value={gid} onChange={(e) => setGid(e.target.value)} /></label>
      <label>Password<input type="password" value={pw} onChange={(e) => setPw(e.target.value)} onKeyDown={(e) => e.key === "Enter" && go()} /></label>
      <ErrorLine e={err} /><button onClick={go} style={{ marginTop: 8 }}>Sign in</button>
      <p className="muted">Forgot your password? Ask a State 3915 administrator to reset it.</p>
    </div></Layout>
  );
}

export function Register() {
  const [params] = useSearchParams();
  const [cfg, setCfg] = useState<PublicConfig | null>(null);
  // Two separate account types. Internally a Transfer Account keeps its existing
  // classification (signup_kind "leader"); group leadership is never granted by
  // registering — it needs an administrator-approved group.
  const [kind, setKind] = useState(["transfer", "leader"].includes(params.get("kind") ?? "") ? "leader" : "member");
  const [f, setF] = useState({ gid: "", name: "", state: "3915", alliance: "", allianceText: "", rank: "", farm: "", pw: "", pw2: "" });
  const [err, setErr] = useState(""); const [ok, setOk] = useState(false);
  useEffect(() => { getPublicConfig().then(setCfg).catch((e) => setErr(errText(e))); }, []);
  const go = async () => {
    setErr("");
    if (!/^[0-9]{1,20}$/.test(f.gid)) return setErr("Gamer ID must be digits only.");
    if (!f.name.trim()) return setErr("Enter your in-game name.");
    if (kind === "member" && !f.alliance) return setErr("Choose your alliance.");
    if (kind === "member" && !f.rank) return setErr("Choose your in-game rank.");
    if (kind === "member" && !f.farm) return setErr("Choose whether this is a farm account.");
    if (f.pw.length < 10) return setErr("Password must be at least 10 characters.");
    if (f.pw !== f.pw2) return setErr("Passwords do not match.");
    const { error } = await supabase.auth.signUp({ email: loginEmail(f.gid, cfg!.login_domain!), password: f.pw, options: { data: {
      gamer_id: f.gid, signup_kind: kind, ingame_name: f.name.trim(), current_state: Number(f.state),
      alliance_id: kind === "member" && f.alliance ? f.alliance : undefined, alliance_text: kind === "leader" ? f.allianceText : undefined,
      game_rank: kind === "member" ? f.rank : undefined, farm_account: kind === "member" ? f.farm : undefined } } });
    if (error) setErr(error.message.includes("closed") || error.message.includes("disabled") ? "Registration is currently closed." : error.message);
    else setOk(true);
  };
  if (!cfg) return <Layout><ErrorLine e={err} /></Layout>;
  if (!cfg.registration_open) return <Layout><div className="card">Website registration is currently closed.</div></Layout>;
  if (ok) return <Layout><div className="card">Account created. {kind === "member" ? "An administrator must approve your membership before private features are available." : "You can now sign in. If you lead a transferring group, register it after signing in; an administrator approves group leadership."} <Link to="/login">Sign in</Link></div></Layout>;
  return (
    <Layout><div className="card" style={{ maxWidth: 480 }}>
      <h1>Register</h1>
      <div className="account-types" role="radiogroup" aria-label="Account type">
        <button type="button" role="radio" aria-checked={kind === "member"} className={kind === "member" ? "acct-type active" : "acct-type"} onClick={() => setKind("member")}>
          <b>State 3915 Member</b><span>For current State 3915 players. Approved by an administrator or your alliance's verified R5.</span></button>
        <button type="button" role="radio" aria-checked={kind === "leader"} className={kind === "leader" ? "acct-type active" : "acct-type"} onClick={() => setKind("leader")}>
          <b>Transfer Account</b><span>For players transferring to State 3915 — individual players, group members and group leaders. No group required.</span></button>
      </div>
      <p className="muted">{kind === "leader" ? "Group leadership is approved separately by an administrator. " : ""}Submitting a Transfer application does not require an account — use the <Link to="/transfer">Transfer page</Link>.</p>
      <label>Gamer ID<input inputMode="numeric" value={f.gid} onChange={(e) => setF({ ...f, gid: e.target.value })} /></label>
      <label>In-Game Name<input value={f.name} maxLength={40} onChange={(e) => setF({ ...f, name: e.target.value })} /></label>
      <label>Current State<input inputMode="numeric" value={f.state} onChange={(e) => setF({ ...f, state: e.target.value })} /></label>
      {kind === "member" ? (
        <>
        <label>Alliance tag (verified by an administrator)<select value={f.alliance} onChange={(e) => setF({ ...f, alliance: e.target.value })}>
          <option value="">Choose your alliance…</option>{cfg.alliances.map((a) => <option key={a.id} value={a.id}>[{a.tag}] {a.name}</option>)}</select></label>
        <label>Rank<select value={f.rank} onChange={(e) => setF({ ...f, rank: e.target.value })}>
          <option value="">Choose your rank…</option>{["R5", "R4", "R3", "R2", "R1"].map((r) => <option key={r}>{r}</option>)}</select></label>
        <label>Farm account<select value={f.farm} onChange={(e) => setF({ ...f, farm: e.target.value })}>
          <option value="">Choose…</option><option value="false">No</option><option value="true">Yes</option></select></label>
        </>
      ) : (
        <label>Your current alliance tag<input value={f.allianceText} maxLength={40} onChange={(e) => setF({ ...f, allianceText: e.target.value })} /></label>
      )}
      <label>Password (10+ characters)<input type="password" value={f.pw} onChange={(e) => setF({ ...f, pw: e.target.value })} /></label>
      <label>Confirm password<input type="password" value={f.pw2} onChange={(e) => setF({ ...f, pw2: e.target.value })} /></label>
      <ErrorLine e={err} /><button onClick={go} style={{ marginTop: 8 }}>Create account</button>
    </div></Layout>
  );
}

export function Account() {
  const { profile, refresh } = useAuth(); const [params] = useSearchParams();
  const [pw, setPw] = useState(""); const [pw2, setPw2] = useState(""); const [msg, setMsg] = useState(""); const [err, setErr] = useState("");
  const [name, setName] = useState(profile?.ingame_name ?? "");
  useEffect(() => setName(profile?.ingame_name ?? ""), [profile]);
  const changePw = async () => {
    setErr(""); setMsg("");
    if (pw.length < 10 || pw !== pw2) return setErr("Use at least 10 characters and type it twice.");
    const { error } = await supabase.auth.updateUser({ password: pw });
    if (error) return setErr(error.message);
    await supabase.rpc("core_clear_password_change_flag"); await refresh(); setPw(""); setPw2(""); setMsg("Password changed.");
  };
  const saveName = async () => {
    setErr(""); setMsg("");
    const { error } = await supabase.from("core_profiles").update({ ingame_name: name, version: profile!.version }).eq("user_id", profile!.user_id);
    if (error) setErr(error.message); else { await refresh(); setMsg("Saved."); }
  };
  if (!profile) return <Layout><p className="muted">No profile.</p></Layout>;
  return (
    <Layout>
      <h1>My account</h1>
      {(params.get("change") || profile.must_change_password) && <p className="err">Please set a new password before continuing.</p>}
      <div className="card">
        <div className="muted">Gamer ID {profile.gamer_id} · {profile.account_class === "state_member" ? "State 3915 member" : "Transfer Account"} · {profile.account_status}</div>
        <label>In-Game Name<input value={name} onChange={(e) => setName(e.target.value)} /></label>
        <button onClick={saveName} style={{ marginTop: 6 }}>Save name</button>
        {profile.account_class === "state_member" && <>
          <p className="muted">Rank: {profile.game_rank ?? "—"} (managed by your alliance leadership)</p>
          <label className="row"><input type="checkbox" checked={profile.farm_account} onChange={async (e) => {
            setErr(""); setMsg("");
            const { error } = await supabase.from("core_profiles").update({ farm_account: e.target.checked, version: profile.version }).eq("user_id", profile.user_id);
            if (error) setErr(error.message); else { await refresh(); setMsg("Saved."); } }} /> This is a farm account</label></>}
        <p className="muted">Alliance and state are verified by administrators.</p>
      </div>
      <div className="card">
        <h2>Change password</h2>
        <label>New password<input type="password" value={pw} onChange={(e) => setPw(e.target.value)} /></label>
        <label>Confirm<input type="password" value={pw2} onChange={(e) => setPw2(e.target.value)} /></label>
        <button onClick={changePw} style={{ marginTop: 6 }}>Change password</button>
      </div>
      <ErrorLine e={err} />{msg && <p className="ok">{msg}</p>}
    </Layout>
  );
}
