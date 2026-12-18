// LOCAL TESTING ONLY. Runs the real admin-correct-gamer-id/index.ts in Node with
// the Supabase client replaced by a scripted fake, to test its failure handling.
// Run from the repository root: node supabase/tests/edge/gamer_id_edge_tests.mjs
import { build } from "esbuild";
import { fileURLToPath } from "node:url";
import path from "node:path";

const here = path.dirname(fileURLToPath(import.meta.url));
const out = path.join(here, ".edge_bundle.mjs");
await build({
  entryPoints: [path.join(here, "../../functions/admin-correct-gamer-id/index.ts")],
  bundle: true, format: "esm", platform: "node", outfile: out, logLevel: "error",
  plugins: [{ name: "mock-supabase", setup(b) {
    b.onResolve({ filter: /^jsr:@supabase\/supabase-js/ }, () => ({ path: "mock", namespace: "mock" }));
    b.onLoad({ filter: /.*/, namespace: "mock" }, () => ({ contents: "export const createClient = (...a) => globalThis.__makeClient(...a);", loader: "js" }));
  } }],
});

// Time limits and polling waits run instantly in tests.
const realSetTimeout = globalThis.setTimeout;
globalThis.setTimeout = (fn) => realSetTimeout(fn, 0);
globalThis.Deno = {
  env: { get: (k) => ({ SUPABASE_URL: "https://x", SUPABASE_SERVICE_ROLE_KEY: "service", SITE_ORIGIN: "https://state3915.online" })[k] },
  serve: (h) => { globalThis.__handler = h; },
};
let S; // current scenario
globalThis.__makeClient = () => ({
  auth: {
    getUser: async (t) => (t ? { data: { user: { id: "actor" } }, error: null } : { data: null, error: { message: "no token" } }),
    admin: { updateUserById: async (...a) => { S.calls.push("auth.update"); return S.update(...a); } },
  },
  rpc: async (fn, args) => {
    const label = fn === "core_svc_finish_gamer_id" ? `finish:${args.p_outcome}` : fn;
    S.calls.push(label);
    const h = S.rpc[label]; if (!h) return { data: null, error: { code: "XX000", message: "unexpected " + label } };
    const r = Array.isArray(h) ? h.shift() : h; return typeof r === "function" ? r() : r;
  },
});
await import(out);

const T = "11111111-1111-1111-1111-111111111111";
const good = { data: [{ gamer_id: "100", login: "100@d", consistent: true }], error: null };
const denied = { data: null, error: { code: "42501", message: "Not allowed." } };
const unknown = { data: null, error: { code: "XX000", message: "timeout" } };
const ok = { data: null, error: null }, fail = { data: null, error: { code: "P0001", message: "refused" } };
const cas = { data: [{ correction_id: 7, new_login: "200@d" }], error: null };
const never = () => new Promise(() => {});
const base = (o) => ({ calls: [], update: async () => ({ data: {}, error: null }),
  ...o, rpc: { core_svc_gamer_id_state: [good, good], core_svc_correct_gamer_id: cas, ...(o.rpc ?? {}) } });

const cases = [
  ["E1 Re-check unknown: login never changed; rolled back", { rpc: { core_svc_gamer_id_state: [good, unknown], "finish:rollback": ok } },
    (r, c) => r.status === 503 && !c.includes("auth.update") && c.includes("finish:rollback") && /Nothing was changed/.test(r.body.error)],
  ["E2 Re-check unknown and rollback fails: flagged for Owner review", { rpc: { core_svc_gamer_id_state: [good, unknown], "finish:rollback": fail, "finish:needs_review": ok } },
    (r, c) => r.status === 503 && !c.includes("auth.update") && c.includes("finish:needs_review") && /Owner/.test(r.body.error)],
  ["E3 Re-check denied: login never changed; rolled back; Not allowed", { rpc: { core_svc_gamer_id_state: [good, denied], "finish:rollback": ok } },
    (r, c) => r.status === 403 && r.body.error === "Not allowed." && !c.includes("auth.update") && c.includes("finish:rollback")],
  ["E4 Re-check throws (network): fails closed", { rpc: { core_svc_gamer_id_state: [good, () => { throw new Error("network"); }], "finish:rollback": ok } },
    (r, c) => !c.includes("auth.update") && c.includes("finish:rollback") && r.status !== 200],
  ["E5 Re-check returns no data: fails closed", { rpc: { core_svc_gamer_id_state: [good, { data: [], error: null }], "finish:rollback": ok } },
    (r, c) => !c.includes("auth.update") && r.status !== 200],
  ["E6 Auth refuses (4xx), rollback succeeds: restored", { update: async () => ({ error: { status: 422, message: "email exists" } }), rpc: { "finish:rollback": ok } },
    (r, c) => r.status === 500 && /restored/.test(r.body.error) && !c.includes("finish:needs_review")],
  ["E7 Auth refuses (4xx), rollback fails: flagged for Owner review", { update: async () => ({ error: { status: 422 } }), rpc: { "finish:rollback": fail, "finish:needs_review": ok } },
    (r, c) => r.status === 500 && /Owner/.test(r.body.error) && c.includes("finish:needs_review")],
  ["E8 Auth never answers: no rollback; flagged", { update: never, rpc: { "finish:completed": fail, "finish:needs_review": ok } },
    (r, c) => r.status === 500 && !c.includes("finish:rollback") && c.includes("finish:needs_review")],
  ["E9 Auth times out, delayed change confirmed on a later check: success, no rollback", { update: never, rpc: { "finish:completed": [fail, ok] } },
    (r, c) => r.status === 200 && !c.includes("finish:rollback") && !c.includes("finish:needs_review")],
  ["E10 Auth call throws: no rollback; flagged", { update: async () => { throw new Error("reset"); }, rpc: { "finish:completed": fail, "finish:needs_review": ok } },
    (r, c) => r.status === 500 && !c.includes("finish:rollback") && c.includes("finish:needs_review")],
  ["E11 Auth 5xx (ambiguous): no rollback", { update: async () => ({ error: { status: 503 } }), rpc: { "finish:completed": fail, "finish:needs_review": ok } },
    (r, c) => !c.includes("finish:rollback") && c.includes("finish:needs_review")],
  ["E12 Auth succeeds and is confirmed: 200", { rpc: { "finish:completed": ok } },
    (r, c) => r.status === 200 && r.body.gamerId === "200" && c.indexOf("auth.update") < c.indexOf("finish:completed")],
  ["E13 Auth succeeds but confirmation fails: flagged, not rolled back", { rpc: { "finish:completed": fail, "finish:needs_review": ok } },
    (r, c) => r.status === 500 && c.includes("finish:needs_review") && !c.includes("finish:rollback")],
  ["E14 Not authorized at the start: nothing read or changed", { rpc: { core_svc_gamer_id_state: [denied] } },
    (r, c) => r.status === 403 && r.body.error === "Not allowed." && !c.includes("core_svc_correct_gamer_id") && !c.includes("auth.update")],
  ["E15 No sign-in: refused before anything", {}, (r, c) => r.status === 401 && c.length === 0, { noToken: true }],
  ["E16 Database refuses the change (permission): Not allowed, login untouched", { rpc: { core_svc_correct_gamer_id: denied } },
    (r, c) => r.status === 403 && r.body.error === "Not allowed." && !c.includes("auth.update")],
];

let pass = 0, failN = 0;
for (const [name, o, check, opt = {}] of cases) {
  S = base(o);
  const req = new Request("https://x/functions/v1/admin-correct-gamer-id", { method: "POST",
    headers: { "Content-Type": "application/json", ...(opt.noToken ? {} : { Authorization: "Bearer t" }) },
    body: JSON.stringify({ targetUserId: T, newGamerId: "200", reason: "Typo in registration" }) });
  const res = await globalThis.__handler(req);
  const r = { status: res.status, body: await res.json() };
  const passed = !!check(r, S.calls);
  passed ? pass++ : failN++;
  console.log(`${passed ? "  ok  " : "  FAIL"} ${name}${passed ? "" : `  -> ${r.status} ${JSON.stringify(r.body)} calls=${S.calls.join(",")}`}`);
}
console.log(`EDGE FUNCTION: ${pass} passed, ${failN} failed`);
process.exit(failN ? 1 : 0);
