import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { Config } from "../../src/bootstrap/config";
import { buildApp } from "../../src/entrypoints/http";
import { SessionVerifier } from "../../src/modules/auth/verify-session";
import { SupabaseFinanceGateway } from "../../src/modules/ledger/supabase-gateway";
import { startHarness, type Harness } from "./harness";

// LiMa phase 2 (migration 029) against the real API code, PostgREST and Postgres.
const DEVICE = "44444444-4444-4444-4444-444444444444";
const SESSION = "33333333-3333-3333-3333-333333333333";
const U = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
const B = (n: number) => "QUJD".repeat(Math.ceil(n / 4)).slice(0, n);

let h: Harness;
let app: ReturnType<typeof buildApp>;
let jwt = "";
let owner = "";
const env = {} as never;

async function call(method: string, path: string, body?: unknown) {
  const res = await app.request(path, { method, headers: { "content-type": "application/json", "x-device-id": DEVICE, authorization: `Bearer ${jwt}` }, body: body === undefined ? null : JSON.stringify(body) }, env);
  return { status: res.status, json: (await res.json()) as { data?: any; error?: { code: string } } };
}
const vnToday = () => new Date(Date.now() + 7 * 3_600_000).toISOString().slice(0, 10);
const addDays = (d: string, n: number) => new Date(Date.parse(`${d}T00:00:00Z`) + n * 86_400_000).toISOString().slice(0, 10);
const vn = (date: string, time: string) => new Date(`${date}T${time}:00+07:00`).toISOString();

beforeAll(async () => {
  h = await startHarness();
  const cfg = { supabaseUrl: h.baseUrl, publishableKey: "pk", serviceRoleKey: "sb_secret_e2e", ownerEmail: "owner@example.test", dbTimeoutMs: 10_000 } as Config;
  app = buildApp(() => ({ cfg, gw: new SupabaseFinanceGateway(cfg), verifier: new SessionVerifier(cfg) }));
  const start = await app.request("/v1/setup/start", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ email: "owner@example.test" }) }, env);
  expect(start.status).toBe(200);
  owner = (await h.db.query("select id from auth.users where email = 'owner@example.test'")).rows[0].id;
  jwt = await h.mintUserJwt(owner, SESSION);
  expect((await call("POST", "/v1/setup/claim", { display_name: "Chủ sở hữu" })).status).toBe(200);
  expect((await call("POST", "/v1/devices/register", { device_id: DEVICE, label: "E2E" })).status).toBe(200);
}, 240_000);

afterAll(async () => {
  await h?.stop();
}, 60_000);

describe("LiMa phase 2", () => {
  const today = vnToday();
  const yday = addDays(today, -1);

  it("usage aggregates: upsert per day, summary, delete history", async () => {
    const day = { day: yday, minutes: { video: 140, chat: 25 }, top_apps: [{ label: "TikTok", category: "video", minutes: 140, peak_hour: 23 }], total_min: 165, unlocks: 64, late_night_min: 50, first_use: "06:45", last_use: "00:40" };
    expect((await call("PUT", "/v1/life/usage", { days: [day, { ...day, day: today, late_night_min: 0, last_use: "22:00" }] })).status).toBe(200);
    expect((await call("PUT", "/v1/life/usage", { days: [{ ...day, unlocks: 70 }] })).status).toBe(200); // same day → replaced
    const g = await call("GET", `/v1/life/usage?from=${addDays(today, -6)}&to=${today}`);
    expect(g.json.data.days).toHaveLength(2);
    expect(g.json.data.days[0]).toMatchObject({ day: yday, unlocks: 70, first_use: "06:45", last_use: "00:40" });
    expect(g.json.data.summary).toMatchObject({ top_app: { label: "TikTok", minutes: 280, peak_hour: 23 }, late_nights: 1, latest_last_use: "00:40" });
    const tooOld = await call("PUT", "/v1/life/usage", { days: [{ ...day, day: addDays(today, -90) }] });
    expect(tooOld.status).toBe(400);
    expect((await call("DELETE", "/v1/life/usage")).json.data).toEqual({ deleted: 2 });
    expect((await call("GET", `/v1/life/usage?from=${addDays(today, -6)}&to=${today}`)).json.data.days).toEqual([]);
  });

  it("health sync: totals, HEALTH blocks (retry-safe), habit auto-complete", async () => {
    expect((await call("POST", "/v1/life/habits", { id: U(1), name: "Đi bộ 6.000 bước", kind: "SPORT" })).status).toBe(200);
    expect((await call("POST", "/v1/life/habits", { id: U(2), name: "Ngủ trước 23:00", kind: "SLEEP" })).status).toBe(200);
    const body = {
      day: today, steps: 6500, sleep_min: 430, sleep_start: vn(yday, "22:45"), sleep_end: vn(today, "05:55"), exercise_min: 0,
      sessions: [{ type: "SLEEP", start: vn(yday, "22:45"), end: vn(today, "05:55") }],
    };
    const r = await call("POST", "/v1/life/health", body);
    expect(r.status).toBe(200);
    expect(r.json.data.habits_done.map((x: any) => x.habit_id).sort()).toEqual([U(1), U(2)]);
    await call("POST", "/v1/life/health", body);
    const ev = await h.db.query("select kind, status, source from lf_event where owner_id = $1 and source = 'HEALTH'", [owner]);
    expect(ev.rows).toEqual([{ kind: "SLEEP", status: "DONE", source: "HEALTH" }]);
    const habits = (await call("GET", `/v1/life/habits?today=${today}`)).json.data;
    expect(habits.filter((x: any) => [U(1), U(2)].includes(x.id)).map((x: any) => x.today)).toEqual([1, 1]);
    const hd = await call("GET", `/v1/life/health?from=${today}&to=${today}`);
    expect(hd.json.data[0]).toMatchObject({ steps: 6500, sleep_min: 430 });
  });

  it("mood, focus, goal clarity, energy inputs", async () => {
    expect((await call("POST", "/v1/life/mood", { id: U(10), mood: 4, source: "WIDGET" })).json.data).toMatchObject({ mood: 4, source: "WIDGET" });
    expect((await call("POST", "/v1/life/mood", { id: U(10), mood: 4 })).status).toBe(200); // idempotent
    expect((await call("GET", `/v1/life/mood?from=${today}&to=${today}`)).json.data).toHaveLength(1);
    const f = await call("POST", "/v1/life/focus", { id: U(11), label: "Viết báo cáo", started_at: vn(today, "09:00"), planned_min: 25 });
    expect(f.json.data).toMatchObject({ planned_min: 25, actual_min: null });
    expect((await call("POST", "/v1/life/focus", { id: U(11), started_at: vn(today, "09:00"), ended_at: vn(today, "09:27"), actual_min: 27, distractions: 2 })).json.data).toMatchObject({ actual_min: 27, distractions: 2, label: "Viết báo cáo" });
    expect((await call("POST", "/v1/life/goals", { id: U(12), title: "Chạy 10 km", area: "HEALTH" })).status).toBe(200);
    expect((await call("POST", `/v1/life/goals/${U(12)}/clarity`, { why: "Khỏe để đi chơi với con", next_step: "Chạy 2 km sáng mai" })).json.data).toMatchObject({ why: "Khỏe để đi chơi với con", next_step: "Chạy 2 km sáng mai" });
    expect((await call("POST", `/v1/life/goals/${U(99)}/clarity`, { why: "x", next_step: null })).status).toBe(404);
    expect((await call("GET", "/v1/life/goals/clarity")).json.data[0]).toMatchObject({ id: U(12), next_step: "Chạy 2 km sáng mai" });
    const e = await call("GET", `/v1/life/energy?date=${today}`);
    expect(Object.keys(e.json.data).sort()).toEqual(["by_hour", "focus_by_hour", "health", "moods", "usage"]);
    expect(e.json.data.moods).toHaveLength(1);
  });

  it("vault: ciphertext only, version guard on re-wrap and items, tombstones", async () => {
    expect((await call("GET", "/v1/life/vault/key")).json.data).toBeNull();
    const key = { kdf: "ARGON2ID", kdf_params: { m: 65_536, t: 3, p: 1 }, salt: B(24), wrapped_key: B(80), wrapped_key_recovery: B(80), recovery_salt: B(24), verifier: B(60) };
    expect((await call("PUT", "/v1/life/vault/key", key)).json.data).toMatchObject({ version: 1, alg: "AES-256-GCM" });
    expect((await call("PUT", "/v1/life/vault/key", key)).status).toBe(409); // existing vault: re-wrap needs expected_version
    expect((await call("PUT", "/v1/life/vault/key", { ...key, wrapped_key: B(84), expected_version: 1 })).json.data).toMatchObject({ version: 2 });
    expect((await call("PUT", "/v1/life/vault/items", { id: U(20), ciphertext: B(120) })).json.data).toMatchObject({ version: 1 });
    expect((await call("PUT", "/v1/life/vault/items", { id: U(20), ciphertext: B(124), expected_version: 1 })).json.data).toMatchObject({ version: 2 });
    expect((await call("PUT", "/v1/life/vault/items", { id: U(20), ciphertext: B(124), expected_version: 1 })).status).toBe(409);
    const since = new Date().toISOString();
    expect((await call("DELETE", `/v1/life/vault/items/${U(20)}`)).json.data).toEqual({ deleted: true });
    const items = (await call("GET", `/v1/life/vault/items?since=${encodeURIComponent(since)}`)).json.data;
    expect(items).toEqual([expect.objectContaining({ id: U(20), deleted: true, ciphertext: null })]);
    // Only opaque blobs reach the database.
    const cols = await h.db.query("select column_name from information_schema.columns where table_name = 'lf_vault_item' order by 1");
    expect(cols.rows.map((r: any) => r.column_name)).toEqual(["ciphertext", "deleted", "id", "owner_id", "updated_at", "version"]);
  });

  it("phase-2 tables are server-only (RLS on, no anon/authenticated grants) and have retention rows", async () => {
    const tables = ["lf_usage_day", "lf_health_day", "lf_mood", "lf_focus", "lf_vault_key", "lf_vault_item"];
    const rls = await h.db.query("select relname, relrowsecurity from pg_class where relname = any($1) order by relname", [tables]);
    expect(rls.rows.every((r: any) => r.relrowsecurity)).toBe(true);
    const grants = await h.db.query("select count(*)::int as n from information_schema.role_table_grants where table_name = any($1) and grantee in ('anon', 'authenticated')", [tables]);
    expect(grants.rows[0].n).toBe(0);
    const fn = await h.db.query("select count(*)::int as n from information_schema.role_routine_grants where routine_name like 'pf_life_vault%' and grantee in ('anon', 'authenticated', 'PUBLIC')");
    expect(fn.rows[0].n).toBe(0);
    const ret = await h.db.query("select tbl from pf_private.retention_policy where tbl = any($1) order by tbl", [tables]);
    expect(ret.rows.map((r: any) => r.tbl)).toEqual([...tables].sort());
  });
});
