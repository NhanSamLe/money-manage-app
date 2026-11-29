import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { Config } from "../../src/bootstrap/config";
import { buildApp } from "../../src/entrypoints/http";
import { MONTHLY_CAP_MICRO } from "../../src/modules/ai/assistant";
import { SessionVerifier } from "../../src/modules/auth/verify-session";
import { SupabaseFinanceGateway } from "../../src/modules/ledger/supabase-gateway";
import { startHarness, type Harness } from "./harness";

// Security audit 2026-11-29 (migration 026) against the real API code, PostgREST and Postgres:
// L-05 grants, M-02 device revocation, M-04 rate counter, M-03 AI fuse, private pushes.
const PHONE = "44444444-4444-4444-4444-444444444444";
const OLD_PHONE = "55555555-5555-4555-8555-555555555555";
const S_PHONE = "33333333-3333-4333-8333-333333333333";
const S_OLD = "66666666-6666-4666-8666-666666666666";
const S_OLD_NEW = "77777777-7777-4777-8777-777777777777";
const CAP = MONTHLY_CAP_MICRO; // what the API passes (D-015: effectively no monthly cap)

let h: Harness;
let cfg: Config;
let app: ReturnType<typeof buildApp>;
let gw: SupabaseFinanceGateway;
let owner = "";
const jwt: Record<string, string> = {};
const env = {} as never;

async function call(session: string, device: string, method: string, path: string, body?: unknown, headers: Record<string, string> = {}) {
  const all: Record<string, string> = { "content-type": "application/json", "x-device-id": device, authorization: `Bearer ${jwt[session]}`, ...headers };
  const res = await app.request(path, { method, headers: all, body: body === undefined ? null : JSON.stringify(body) }, env);
  return { status: res.status, json: (await res.json()) as { data?: any; error?: { code: string } } };
}
async function cmd(session: string, device: string, type: string, payload: unknown) {
  const id = crypto.randomUUID();
  return call(session, device, "POST", "/v1/commands", { command_id: id, command_type: type, schema_version: 1, payload }, { "idempotency-key": id });
}

beforeAll(async () => {
  h = await startHarness();
  cfg = { supabaseUrl: h.baseUrl, publishableKey: "pk", serviceRoleKey: "sb_secret_e2e", ownerEmail: "owner@example.test", dbTimeoutMs: 10_000 } as Config;
  gw = new SupabaseFinanceGateway(cfg);
  app = buildApp(() => ({ cfg, gw, verifier: new SessionVerifier(cfg) }));
  const start = await app.request("/v1/setup/start", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ email: "owner@example.test" }) }, env);
  expect(start.status).toBe(200);
  owner = (await h.db.query("select id from auth.users where email = 'owner@example.test'")).rows[0].id;
  for (const s of [S_PHONE, S_OLD, S_OLD_NEW]) jwt[s] = await h.mintUserJwt(owner, s);
  expect((await call(S_PHONE, PHONE, "POST", "/v1/setup/claim", { display_name: "Chủ" })).status).toBe(200);
  expect((await call(S_PHONE, PHONE, "POST", "/v1/devices/register", { device_id: PHONE, label: "Android" })).status).toBe(200);
  expect((await call(S_OLD, OLD_PHONE, "POST", "/v1/devices/register", { device_id: OLD_PHONE, label: "LiMa" })).status).toBe(200);
}, 240_000);

afterAll(async () => {
  await h?.stop();
}, 60_000);

describe("L-05: nothing is reachable with the anon key or a user JWT", () => {
  it("anon and authenticated hold no table, sequence or function privilege in public / pf_private", async () => {
    const roles = await h.db.query("select rolname from pg_roles where rolname in ('anon', 'authenticated') order by 1");
    expect(roles.rows.map((r) => r.rolname)).toEqual(["anon", "authenticated"]);
    const tables = await h.db.query(`
      select n.nspname || '.' || c.relname as name from pg_class c join pg_namespace n on n.oid = c.relnamespace
      where n.nspname in ('public', 'pf_private') and c.relkind in ('r', 'v', 'm', 'p', 'f')
        and (has_table_privilege('anon', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER')
          or has_table_privilege('authenticated', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER'))`);
    expect(tables.rows).toEqual([]);
    const seqs = await h.db.query(`
      select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
      where n.nspname in ('public', 'pf_private') and c.relkind = 'S'
        and (has_sequence_privilege('anon', c.oid, 'USAGE, SELECT, UPDATE') or has_sequence_privilege('authenticated', c.oid, 'USAGE, SELECT, UPDATE'))`);
    expect(seqs.rows).toEqual([]);
    const fns = await h.db.query(`
      select n.nspname || '.' || p.proname as name from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname in ('public', 'pf_private')
        and (has_function_privilege('anon', p.oid, 'EXECUTE') or has_function_privilege('authenticated', p.oid, 'EXECUTE'))`);
    expect(fns.rows).toEqual([]);
  });

  it("objects created later inherit the same rule (default privileges)", async () => {
    await h.db.query("create table public.l05_probe(x int); create function public.l05_probe_fn() returns int language sql as 'select 1'");
    const r = await h.db.query(
      "select has_table_privilege('anon', 'public.l05_probe', 'SELECT') as t, has_function_privilege('authenticated', 'public.l05_probe_fn()', 'EXECUTE') as f",
    );
    expect(r.rows[0]).toEqual({ t: false, f: false });
    await h.db.query("drop table public.l05_probe; drop function public.l05_probe_fn()");
  });
});

describe("M-02: revoking a device", () => {
  it("lists devices, revokes the old phone, which then gets 403 everywhere and cannot re-register", async () => {
    const list = await call(S_PHONE, PHONE, "GET", "/v1/devices");
    expect(list.status).toBe(200);
    const old = (list.json.data as any[]).find((d) => d.id === OLD_PHONE);
    expect(old).toMatchObject({ label: "LiMa", active: true, current: false });
    expect((list.json.data as any[])[0]).toMatchObject({ id: PHONE, current: true });

    expect((await call(S_OLD, OLD_PHONE, "GET", "/v1/profile")).status).toBe(200);
    const revoke = await cmd(S_PHONE, PHONE, "DEVICE_REVOKE", { device_id: OLD_PHONE, expected_version: old.version });
    expect(revoke.status).toBe(200);

    for (const path of ["/v1/profile", "/v1/accounts", "/v1/life/events", "/v1/ai/memory"]) {
      const r = await call(S_OLD, OLD_PHONE, "GET", path);
      expect([path, r.status, r.json.error?.code]).toEqual([path, 403, "DEVICE_REVOKED"]);
    }
    // Leaving the header out does not help: the session itself is revoked.
    const bare = await app.request("/v1/profile", { headers: { authorization: `Bearer ${jwt[S_OLD]}` } }, env);
    expect(bare.status).toBe(403);
    // The revoked session cannot register again (under this or any device id).
    for (const id of [OLD_PHONE, crypto.randomUUID()]) {
      const reg = await call(S_OLD, id, "POST", "/v1/devices/register", { device_id: id, label: "LiMa" });
      expect([reg.status, reg.json.error?.code]).toEqual([403, "DEVICE_REVOKED"]);
    }
    expect((await call(S_PHONE, PHONE, "GET", "/v1/profile")).status).toBe(200);
    const audit = await h.db.query("select count(*)::int as n from pf_audit where action = 'DEVICE_REVOKE' and target_id = $1", [OLD_PHONE]);
    expect(audit.rows[0].n).toBe(1);
  });

  it("a fresh password sign-in (new session) on that phone works again", async () => {
    const reg = await call(S_OLD_NEW, OLD_PHONE, "POST", "/v1/devices/register", { device_id: OLD_PHONE, label: "LiMa" });
    expect(reg.status).toBe(200);
    expect((await call(S_OLD_NEW, OLD_PHONE, "GET", "/v1/profile")).status).toBe(200);
  });
});

describe("M-04: rate counter", () => {
  it("allows up to the limit in a window, then answers with a retry time", async () => {
    const bucket = "ab".repeat(32);
    const hits = [];
    for (let i = 0; i < 3; i++) hits.push(await gw.rateHit(bucket, 60, 2));
    expect(hits.map((x) => x.allowed)).toEqual([true, true, false]);
    expect(hits[2]!.retry_after).toBeGreaterThan(0);
    expect(hits[2]!.retry_after).toBeLessThanOrEqual(60);
    await expect(gw.rateHit("not-hex", 60, 2)).rejects.toThrow();
  });
});

describe("M-03: AI fuse and anomaly", () => {
  it("is off by default; when on, a reservation over the daily cap is refused", async () => {
    const g = await call(S_PHONE, PHONE, "GET", "/v1/ai/guard");
    expect(g.json.data).toMatchObject({ fuse_enabled: false, daily_cap_micro: 2_000_000, today_micro: 0 });
    // D-015: without the fuse there is no cap at all.
    const big = await gw.aiReserve(owner, 5_000_000, CAP, "deepseek", "deepseek-chat", "agent");
    expect(big.id).toBeTruthy();
    await gw.aiSettle(owner, big.id, 4_000_000);

    const set = await call(S_PHONE, PHONE, "PUT", "/v1/ai/guard", { enabled: true, daily_cap_micro: 4_500_000 });
    expect(set.json.data).toMatchObject({ fuse_enabled: true, daily_cap_micro: 4_500_000 });
    await expect(gw.aiReserve(owner, 1_000_000, CAP, "deepseek", "deepseek-chat", "agent")).rejects.toThrow("AI_BUDGET_EXCEEDED");
    await call(S_PHONE, PHONE, "PUT", "/v1/ai/guard", { enabled: false, daily_cap_micro: 4_500_000 });
    expect((await gw.aiReserve(owner, 1_000_000, CAP, "deepseek", "deepseek-chat", "agent")).id).toBeTruthy();
  });

  it("flags a day far above the 30-day average once", async () => {
    const first = await gw.aiAnomalyCheck(owner);
    expect(first.alert).toBe(true); // 4-5 USD today against no history
    expect((await gw.aiAnomalyCheck(owner)).alert).toBe(false); // once a day
  });
});

describe("private pushes", () => {
  it("stores the owner's choice", async () => {
    expect((await call(S_PHONE, PHONE, "GET", "/v1/push/privacy")).json.data).toEqual({ hide_amounts: false });
    expect((await call(S_PHONE, PHONE, "PUT", "/v1/push/privacy", { hide_amounts: true })).json.data).toEqual({ hide_amounts: true });
  });
});
