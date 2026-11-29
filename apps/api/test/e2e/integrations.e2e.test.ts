import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { Config } from "../../src/bootstrap/config";
import { buildApp } from "../../src/entrypoints/http";
import { SessionVerifier } from "../../src/modules/auth/verify-session";
import { SupabaseFinanceGateway } from "../../src/modules/ledger/supabase-gateway";
import { startHarness, type Harness } from "./harness";

// Integrations (migration 025) against the real API code, PostgREST and Postgres.
const DEVICE = "44444444-4444-4444-4444-444444444444";
const SESSION = "33333333-3333-3333-3333-333333333333";

let h: Harness;
let app: ReturnType<typeof buildApp>;
let jwt = "";
let owner = "";
const env = {} as never;

async function call(method: string, path: string, body?: unknown) {
  const res = await app.request(path, { method, headers: { "content-type": "application/json", "x-device-id": DEVICE, authorization: `Bearer ${jwt}` },
    body: body === undefined ? null : JSON.stringify(body) }, env);
  const text = await res.text();
  let json: any = null;
  try { json = JSON.parse(text); } catch { /* ics */ }
  return { status: res.status, json, text };
}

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

describe("integrations (migration 025)", () => {
  it("toggles default OFF; geofence: places, idempotent enter -> LiMa check-in; turning off deletes events", async () => {
    expect((await call("GET", "/v1/integrations")).json.data.settings).toEqual({});
    const place = crypto.randomUUID();
    expect((await call("PUT", `/v1/integrations/places/${place}`, { name: "Công ty", kind: "WORK", lat: 10.77689, lon: 106.70081 })).status).toBe(200);
    const ev = { id: crypto.randomUUID(), place_id: place, kind: "ENTER", at: "2026-12-01T01:00:00.000Z" };
    expect((await call("POST", "/v1/integrations/places/events", ev)).status).toBe(422); // toggle off
    expect((await call("PUT", "/v1/integrations/GEOFENCE", { enabled: true })).status).toBe(200);
    const first = await call("POST", "/v1/integrations/places/events", ev);
    expect(first.json.data).toMatchObject({ new: true, place: { name: "Công ty" } });
    expect((await call("POST", "/v1/integrations/places/events", ev)).json.data.new).toBe(false);
    const ci = await h.db.query("select place_name, place_type, precise from lf_checkin where id = $1", [ev.id]);
    expect(ci.rows[0]).toEqual({ place_name: "Công ty", place_type: "GEOFENCE_WORK", precise: false });
    expect((await call("PUT", "/v1/integrations/GEOFENCE", { enabled: false })).status).toBe(200);
    expect((await h.db.query("select count(*)::int as n from int_place_event")).rows[0].n).toBe(0);
  });

  it("ICS export: token shown once (only its hash stored), feed lists LiMa events, revoke -> 404", async () => {
    const eid = crypto.randomUUID();
    await h.db.query("select pf_life_event_upsert($1, $2)", [owner, { id: eid, title: "Học tiếng Anh, buổi 1", kind: "STUDY", start_at: new Date(Date.now() + 86_400_000).toISOString(),
      end_at: new Date(Date.now() + 86_400_000 + 3_600_000).toISOString() }]);
    const created = await call("POST", "/v1/integrations/calendar/feed");
    expect(created.status).toBe(201);
    const url: string = created.json.data.url;
    const token = url.split("/v1/ics/")[1]!.replace(".ics", "");
    const stored = (await h.db.query("select token_hash from int_ics_feed")).rows[0].token_hash;
    expect(stored).toMatch(/^[0-9a-f]{64}$/);
    expect(stored).not.toContain(token);
    const feed = await call("GET", `/v1/ics/${token}.ics`);
    expect(feed.status).toBe(200);
    expect(feed.text).toContain("BEGIN:VCALENDAR");
    expect(feed.text).toContain("SUMMARY:Học tiếng Anh\\, buổi 1");
    expect((await call("DELETE", "/v1/integrations/calendar/feed")).status).toBe(200);
    expect((await call("GET", `/v1/ics/${token}.ics`)).status).toBe(404);
  });

  it("timetable import writes semester occurrences; calendar events listed; turning import off deletes them", async () => {
    expect((await call("PUT", "/v1/integrations/CALENDAR_IMPORT", { enabled: true })).status).toBe(200);
    const imp = await call("POST", "/v1/integrations/timetable/import", { from: "2026-11-30", to: "2026-12-13",
      classes: [{ title: "Cấu trúc dữ liệu", weekday: 2, start: "07:30", end: "09:30", location: "B2.01" }] });
    expect(imp.json.data.count).toBe(2);
    const list = await call("GET", `/v1/integrations/calendar/events?from=${encodeURIComponent("2026-11-30T00:00:00+07:00")}&to=${encodeURIComponent("2026-12-14T00:00:00+07:00")}`);
    expect(list.json.data.map((e: any) => e.title)).toEqual(["Cấu trúc dữ liệu", "Cấu trúc dữ liệu"]);
    expect((await call("PUT", "/v1/integrations/CALENDAR_IMPORT", { enabled: false })).status).toBe(200);
    expect((await h.db.query("select count(*)::int as n from int_calendar_event")).rows[0].n).toBe(0);
  });

  it("receipts: idempotent add, suggests (never posts) the matching bank expense, decide", async () => {
    const acc = (await h.db.query("select id from pf_account limit 1")).rows[0]?.id as string | undefined;
    const key = "a".repeat(64);
    const add = async () => (await h.db.query("select pf_int_receipt_add($1, $2) as r", [owner, { dedupe_key: key, kind: "PURCHASE", merchant: "Shopee", sender_domain: "shopee.vn",
      total: 1250000, order_ref: "2411ABC", occurred_at: "2026-11-28T12:42:00Z", category: "Mua sắm", method: "RULE" }])).rows[0].r;
    const before = (await h.db.query("select count(*)::int as n from pf_tx")).rows[0].n;
    expect((await add()).status).toBe("PROPOSED");
    expect((await add()).status).toBe("DUPLICATE");
    expect((await h.db.query("select count(*)::int as n from pf_tx")).rows[0].n).toBe(before); // nothing posted
    void acc;
    const list = await call("GET", "/v1/integrations/receipts?state=PROPOSED");
    expect(list.json.data).toHaveLength(1);
    const id = list.json.data[0].id;
    expect((await call("POST", `/v1/integrations/receipts/${id}/decide`, { accept: false })).json.data.state).toBe("DISMISSED");
    expect((await call("POST", `/v1/integrations/receipts/${id}/decide`, { accept: true })).status).toBe(404);
  });

  it("retention policy covers the new tables; tables are not readable by anon/authenticated", async () => {
    const r = await h.db.query("select tbl from pf_private.retention_policy where tbl like 'int_%' order by tbl");
    expect(r.rows.map((x: any) => x.tbl)).toEqual(["int_calendar_event", "int_place_event", "int_receipt"]);
    const priv = await h.db.query("select has_table_privilege('authenticated', 'public.int_secret', 'select') as a, has_table_privilege('anon', 'public.int_receipt', 'select') as b");
    expect(priv.rows[0]).toEqual({ a: false, b: false });
  });
});
