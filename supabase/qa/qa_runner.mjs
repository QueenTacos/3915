// State 3915 runtime tests against the LIVE site's API, using the disposable QA
// accounts from qa_setup.sql. Requires Node 18+ (built-in fetch). No installs.
//
//   node qa_runner.mjs phase1 qa_accounts.json      (after qa_setup.sql)
//   node qa_runner.mjs phase2 qa_accounts.json      (after qa_interrupt.sql)
//
// Optional Owner checks (read-only, no credential changes): set OWNER_GAMER_ID
// and OWNER_PASSWORD in the environment; otherwise they are listed as manual.
// Never changes the Owner's credentials. Registration stays closed throughout.
import { readFileSync, writeFileSync } from "node:fs";

const URL = process.env.SUPABASE_URL ?? "https://nlbjzekqvkwoyozepalv.supabase.co";
const KEY = process.env.SUPABASE_KEY ?? "sb_publishable_kKtPFgu7jgPwTW-TP1qXdA_mxyw9hx3";
const phase = process.argv[2];
const acc = JSON.parse(readFileSync(process.argv[3] ?? "qa_accounts.json", "utf8")).accounts;
const results = [];
const ok = (name, pass, detail = "") => { results.push({ name, pass: !!pass, detail: String(detail ?? "") }); console.log(`${pass ? "  ok  " : "  FAIL"} ${name}${detail && !pass ? "  -> " + detail : ""}`); };

const H = (t) => ({ apikey: KEY, "Content-Type": "application/json", ...(t ? { Authorization: `Bearer ${t}` } : {}) });
async function req(method, path, token, body, extra = {}) {
  const r = await fetch(URL + path, { method, headers: { ...H(token), ...extra }, body: body === undefined ? undefined : JSON.stringify(body) });
  const text = await r.text(); let json = null; try { json = text ? JSON.parse(text) : null; } catch { json = text; }
  return { status: r.status, body: json };
}
const rpc = (t, fn, args = {}) => req("POST", `/rest/v1/rpc/${fn}`, t, args);
const sel = async (t, q) => { const r = await req("GET", `/rest/v1/${q}`, t); return Array.isArray(r.body) ? r.body : []; };
const edge = (t, body) => req("POST", "/functions/v1/admin-correct-gamer-id", t, body);
const msg = (r) => (r.body && (r.body.message || r.body.error || r.body.msg)) || JSON.stringify(r.body);
const refused = (r) => r.status >= 400;

let domain;
async function login(gid, pw) {
  const r = await req("POST", "/auth/v1/token?grant_type=password", null, { email: `${gid}@${domain}`, password: pw });
  return r.status === 200 ? r.body.access_token : null;
}

async function main() {
  const cfg = await rpc(null, "core_public_config");
  domain = cfg.body?.login_domain;
  ok("Setup: public config reachable, registration closed", cfg.status === 200 && domain && cfg.body.registration_open === false, JSON.stringify(cfg.body)?.slice(0, 120));
  if (!domain) return;

  const T = {};
  for (const [gid, a] of Object.entries(acc)) {
    if (phase === "phase2" && gid !== "99159101" && gid !== "99159115") continue;
    if (phase === "phase1" && gid === "99159114") continue;   // logged in during the Gamer ID tests
    T[gid] = await login(gid, a.password);
  }
  const admin = T["99159101"];
  ok("Site administrator signs in", !!admin);
  const prof = Object.fromEntries((await sel(admin, "core_profiles?select=user_id,gamer_id,version,alliance_id,account_status,game_rank,farm_account&gamer_id=like.991591*"))
    .map((p) => [p.gamer_id, p]));
  const owner = (await sel(admin, "core_profiles?select=user_id&gamer_id=eq.672856265"))[0];   // administrators can read profiles
  const uid = (g) => prof[g]?.user_id;
  const ver = async (g) => (await sel(admin, `core_profiles?select=version&gamer_id=eq.${g}`))[0]?.version;
  const al = Object.fromEntries((await sel(admin, "core_alliances?select=id,tag&tag=in.(QA1,QA2)")).map((a) => [a.tag, a.id]));
  const ev = (await sel(admin, "svs_events?select=id&title=eq.QA%20TEST%20EVENT%20(temporary,%20removed%20after%20testing)"))[0]?.id;

  if (phase === "phase1") {
    // ---- Sign-in -------------------------------------------------------------
    for (const g of Object.keys(acc).filter((g) => g !== "99159114"))
      ok(`Sign-in works: ${acc[g].name}`, !!T[g]);
    ok("Wrong password is rejected", !(await login("99159107", "wrong-password-123")));
    ok("Fixtures: QA alliances, event and profiles visible to the site administrator", al.QA1 && al.QA2 && ev && Object.keys(prof).length === 15);

    // ---- Members submit their own bags (as the website does) ------------------
    const bag = (g, v) => req("POST", "/rest/v1/svs_bags", T[g], { event_id: ev, user_id: uid(g), submitted: { values: v } }, { Prefer: "return=minimal" });
    ok("R3 submits own bag", !refused(await bag("99159105", { d5_mithril: 1 })));
    ok("R2 submits own bag", !refused(await bag("99159106", { d1_charm_guide: 10 })));
    ok("Other-alliance R3 submits own bag", !refused(await bag("99159111", { d5_widgets: 3 })));
    ok("Pending member cannot submit a bag", refused(await bag("99159108", { d5_mithril: 1 })));
    ok("Suspended member cannot submit a bag", refused(await bag("99159109", { d5_mithril: 1 })));
    ok("Transfer leader cannot submit a bag", refused(await req("POST", "/rest/v1/svs_bags", T["99159110"], { event_id: ev, user_id: uid("99159110"), submitted: { values: {} } })));

    const bagsOf = async (t, g) => (await sel(t, `svs_bags?select=user_id&event_id=eq.${ev}&user_id=eq.${uid(g)}`)).length;
    const overview = (t, a) => rpc(t, "alliance_overview", { p_alliance_id: al[a], p_event_id: ev });
    const stats = (t, a) => rpc(t, "alliance_stats", { p_alliance_id: al[a], p_event_id: ev });
    const full = (r) => r.status === 200 && r.body.some((x) => x.gamer_id !== null);

    // ---- Site administrator ---------------------------------------------------
    ok("Admin: full roster of any alliance", full(await overview(admin, "QA1")));
    ok("Admin: no individual bags (R3)", (await bagsOf(admin, "99159105")) === 0);
    const st = await rpc(admin, "svs_bag_status", { p_event_id: ev });
    ok("Admin: submission status only", st.status === 200 && st.body.some((x) => x.user_id === uid("99159105") && x.bag_status === "submitted") && !("submitted" in (st.body[0] ?? {})));
    ok("Admin: cannot edit another player's bag", refused(await rpc(admin, "svs_admin_save_bag", { p_event_id: ev, p_user_id: uid("99159105"), p_submitted: { values: {} }, p_expected_version: 1, p_reason: "QA admin edit attempt" })));
    const s1 = await stats(admin, "QA1"); const s = s1.body?.[0] ?? {};
    ok("Statistics: 8 active, 3 pending, 2 submitted, 25% (pending excluded)", s.active_members === 8 && s.pending_members === 3 && s.bags_submitted === 2 && s.completion_pct === 25, JSON.stringify(s));

    // ---- Verified R5 -----------------------------------------------------------
    const r5 = T["99159102"];
    ok("R5: full roster of own alliance", full(await overview(r5, "QA1")));
    ok("R5: sees own-alliance member bag", (await bagsOf(r5, "99159105")) === 1);
    ok("R5: cannot see other-alliance bag", (await bagsOf(r5, "99159111")) === 0);
    ok("R5: cannot see other alliance's roster", refused(await overview(r5, "QA2")));
    ok("R5: cannot see other alliance's statistics", refused(await stats(r5, "QA2")));
    ok("R5: same statistics as everyone", JSON.stringify((await stats(r5, "QA1")).body) === JSON.stringify(s1.body));
    ok("R5: approves a registration for own alliance", !refused(await rpc(r5, "core_decide_member", { p_user_id: uid("99159112"), p_approve: true, p_expected_version: await ver("99159112") })));
    ok("R5: rejects a registration with a reason", !refused(await rpc(r5, "core_decide_member", { p_user_id: uid("99159113"), p_approve: false, p_expected_version: await ver("99159113"), p_reason: "QA rejection test" })));
    const approved = (await sel(admin, `core_profiles?select=account_status,alliance_id&gamer_id=eq.99159112`))[0];
    ok("Approved member is active in the R5's alliance", approved?.account_status === "active" && approved?.alliance_id === al.QA1);
    ok("Approval granted no privilege", (await sel(admin, `core_alliance_roles?select=role&user_id=eq.${uid("99159112")}`)).length === 0);
    ok("R5: authorizes an R4", !refused(await rpc(r5, "core_set_alliance_role", { p_user_id: uid("99159104"), p_role: "officer" })));
    ok("R5: revokes that R4", !refused(await rpc(r5, "core_set_alliance_role", { p_user_id: uid("99159104"), p_role: null })));
    ok("R5: changes an R3's rank", !refused(await rpc(r5, "core_manage_member", { p_user_id: uid("99159105"), p_expected_version: await ver("99159105"), p_changes: { game_rank: "R2" } })));
    await rpc(r5, "core_manage_member", { p_user_id: uid("99159105"), p_expected_version: await ver("99159105"), p_changes: { game_rank: "R3" } });
    ok("R5: cannot create another R5", refused(await rpc(r5, "core_manage_member", { p_user_id: uid("99159106"), p_expected_version: await ver("99159106"), p_changes: { game_rank: "R5" } })));
    ok("R5: cannot list state-wide bag status", refused(await rpc(r5, "svs_bag_status", { p_event_id: ev })));
    ok("R5: cannot edit a bag", refused(await rpc(r5, "svs_admin_save_bag", { p_event_id: ev, p_user_id: uid("99159105"), p_submitted: { values: {} }, p_expected_version: 1, p_reason: "QA leader edit attempt" })));

    // ---- Authorized R4 ---------------------------------------------------------
    const r4a = T["99159103"];
    ok("Authorized R4: full roster of own alliance", full(await overview(r4a, "QA1")));
    ok("Authorized R4: sees own-alliance member bag", (await bagsOf(r4a, "99159106")) === 1);
    ok("Authorized R4: cannot see other-alliance bag", (await bagsOf(r4a, "99159111")) === 0);
    await rpc(r4a, "core_manage_member", { p_user_id: uid("99159106"), p_expected_version: await ver("99159106"), p_changes: { farm_account: true } });
    ok("Authorized R4: edits an R2's details", (await sel(admin, "core_profiles?select=farm_account&gamer_id=eq.99159106"))[0]?.farm_account === true);
    ok("Authorized R4: cannot remove a member", refused(await rpc(r4a, "core_manage_member", { p_user_id: uid("99159107"), p_expected_version: await ver("99159107"), p_changes: { alliance_id: null } })));
    ok("Authorized R4: cannot approve registrations", refused(await rpc(r4a, "core_decide_member", { p_user_id: uid("99159108"), p_approve: true, p_expected_version: await ver("99159108") })));
    ok("Authorized R4: cannot grant privileges", refused(await rpc(r4a, "core_set_alliance_role", { p_user_id: uid("99159104"), p_role: "officer" })));
    ok("Authorized R4: cannot manage another R4", refused(await rpc(r4a, "core_manage_member", { p_user_id: uid("99159104"), p_expected_version: await ver("99159104"), p_changes: { farm_account: true } })));

    // ---- Unauthorized R4, R3, R2, R1 -------------------------------------------
    for (const [g, label] of [["99159104", "Unauthorized R4"], ["99159105", "R3"], ["99159106", "R2"], ["99159107", "R1"]]) {
      const t = T[g]; const ov = await overview(t, "QA1");
      ok(`${label}: roster without Gamer IDs or pending members`, ov.status === 200 && ov.body.every((x) => x.gamer_id === null && x.account_status === null) && !ov.body.some((x) => x.ingame_name === "QA-Pending"));
      ok(`${label}: same alliance statistics as the site administrator`, JSON.stringify((await stats(t, "QA1")).body) === JSON.stringify((await stats(admin, "QA1")).body));
      ok(`${label}: cannot see another member's bag`, (await bagsOf(t, g === "99159105" ? "99159106" : "99159105")) === 0);
      const tg = g === "99159107" ? "99159106" : "99159107";
      ok(`${label}: cannot manage another member`, refused(await rpc(t, "core_manage_member", { p_user_id: uid(tg), p_expected_version: await ver(tg), p_changes: { ingame_name: "QA-Hijacked" } }))
        && (await sel(admin, `core_profiles?select=ingame_name&gamer_id=eq.${tg}`))[0]?.ingame_name !== "QA-Hijacked");
      ok(`${label}: cannot approve registrations`, refused(await rpc(t, "core_decide_member", { p_user_id: uid("99159108"), p_approve: true, p_expected_version: await ver("99159108") })));
      ok(`${label}: cannot change own rank`, refused(await rpc(t, "core_manage_member", { p_user_id: uid(g), p_expected_version: await ver(g), p_changes: { game_rank: "R5" } })));
    }
    ok("R3: sees own bag", (await bagsOf(T["99159105"], "99159105")) === 1);
    await req("PATCH", `/rest/v1/core_profiles?user_id=eq.${uid("99159107")}`, T["99159107"], { farm_account: true, version: await ver("99159107") });
    ok("R1: changes own farm status", (await sel(admin, "core_profiles?select=farm_account&gamer_id=eq.99159107"))[0]?.farm_account === true);

    // ---- Pending, suspended, transfer leader ----------------------------------
    for (const [g, label] of [["99159108", "Pending member"], ["99159109", "Suspended member"], ["99159110", "Transfer leader"]]) {
      ok(`${label}: no alliance roster`, refused(await overview(T[g], "QA1")));
      ok(`${label}: no alliance statistics`, refused(await stats(T[g], "QA1")));
      ok(`${label}: no bags`, (await sel(T[g], `svs_bags?select=user_id&event_id=eq.${ev}`)).length === 0);
      ok(`${label}: cannot approve`, refused(await rpc(T[g], "core_decide_member", { p_user_id: uid("99159108"), p_approve: true, p_expected_version: await ver("99159108") })));
    }

    // ---- Gamer ID correction (Edge Function) -----------------------------------
    const body = (target, id, reason = "QA runtime Gamer ID correction test") => ({ targetUserId: target, newGamerId: id, reason });
    const noTok = await req("POST", "/functions/v1/admin-correct-gamer-id", null, body(uid("99159114"), "99159194"));
    ok("Edge: no sign-in -> refused", noTok.status === 401, noTok.status);
    const asR1 = await edge(T["99159107"], body(uid("99159114"), "99159194"));
    ok("Edge: R1 -> Not allowed", asR1.status === 403 && msg(asR1) === "Not allowed.", `${asR1.status} ${msg(asR1)}`);
    const asR5 = await edge(r5, body(uid("99159114"), "99159194"));
    ok("Edge: verified R5 -> Not allowed", asR5.status === 403 && msg(asR5) === "Not allowed.", `${asR5.status} ${msg(asR5)}`);
    const asPend = await edge(T["99159108"], body(uid("99159114"), "99159194"));
    ok("Edge: pending member -> Not allowed", asPend.status === 403 && msg(asPend) === "Not allowed.", `${asPend.status} ${msg(asPend)}`);
    const unknown = await edge(T["99159107"], body("00000000-0000-0000-0000-000000000000", "99159194"));
    ok("Edge: unknown account gives the same answer to a non-admin", unknown.status === asR1.status && msg(unknown) === msg(asR1));
    const adminUnknown = await edge(admin, body("00000000-0000-0000-0000-000000000000", "99159194"));
    ok("Edge: admin, unknown account -> Not allowed", adminUnknown.status === 403 && msg(adminUnknown) === "Not allowed.", `${adminUnknown.status} ${msg(adminUnknown)}`);
    if (owner) {
      const own = await edge(admin, body(owner.user_id, "99159199"));
      ok("Edge: admin cannot change the Owner -> Not allowed", own.status === 403 && msg(own) === "Not allowed.", `${own.status} ${msg(own)}`);
    }
    const dup = await edge(admin, body(uid("99159114"), "99159105"));
    ok("Failed correction: duplicate Gamer ID refused", dup.status >= 400 && /already registered/i.test(msg(dup)), `${dup.status} ${msg(dup)}`);
    const bad = await edge(admin, body(uid("99159114"), "12ab"));
    ok("Failed correction: invalid Gamer ID refused", bad.status === 400, `${bad.status} ${msg(bad)}`);
    const short = await edge(admin, body(uid("99159114"), "99159194", "short"));
    ok("Failed correction: reason required", short.status >= 400 && /reason/i.test(msg(short)), `${short.status} ${msg(short)}`);
    ok("Failed corrections changed nothing (old Gamer ID still signs in)", !!(await login("99159114", acc["99159114"].password)));
    const good = await edge(admin, body(uid("99159114"), "99159194"));
    ok("Correction succeeds", good.status === 200 && good.body?.gamerId === "99159194", `${good.status} ${msg(good)}`);
    ok("Sign-in with the corrected Gamer ID works", !!(await login("99159194", acc["99159114"].password)));
    ok("Sign-in with the old Gamer ID no longer works", !(await login("99159114", acc["99159114"].password)));
    const again = await edge(admin, body(uid("99159114"), "99159194"));
    ok("Repeating the same correction is refused", again.status >= 400, `${again.status} ${msg(again)}`);
  }

  if (phase === "phase2") {
    ok("After Owner recovery, sign-in with the original Gamer ID works", !!T["99159115"]);
    const fix = await edge(admin, { targetUserId: uid("99159115"), newGamerId: "99159196", reason: "QA correction after recovery" });
    ok("After recovery, a correction succeeds again", fix.status === 200, `${fix.status} ${msg(fix)}`);
    ok("Sign-in with the new Gamer ID works", !!(await login("99159196", acc["99159115"].password)));
  }

  // ---- Owner (optional, read-only) ---------------------------------------------
  if (process.env.OWNER_GAMER_ID && process.env.OWNER_PASSWORD && phase === "phase1") {
    const ot = await login(process.env.OWNER_GAMER_ID, process.env.OWNER_PASSWORD);
    ok("Owner signs in (credentials unchanged)", !!ot);
    if (ot) {
      ok("Owner: full roster of any alliance", (await rpc(ot, "alliance_overview", { p_alliance_id: al.QA2, p_event_id: ev })).body?.some?.((x) => x.gamer_id));
      ok("Owner: sees every QA bag", (await sel(ot, `svs_bags?select=user_id&event_id=eq.${ev}`)).length === 3);
      ok("Owner: state-wide bag status", (await rpc(ot, "svs_bag_status", { p_event_id: ev })).status === 200);
      ok("Owner: login consistency check", (await rpc(ot, "core_login_mismatches")).status === 200);
    }
  } else if (phase === "phase1") {
    console.log("  (Owner checks not run: set OWNER_GAMER_ID and OWNER_PASSWORD to include them, or check in the browser.)");
  }

  const failed = results.filter((r) => !r.pass);
  console.log(`\n${phase}: ${results.length - failed.length} passed, ${failed.length} failed`);
  writeFileSync(`qa_results_${phase}.json`, JSON.stringify(results, null, 1));
}
main().catch((e) => { console.error(e); process.exit(1); });
