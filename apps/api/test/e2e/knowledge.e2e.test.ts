import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { Config } from "../../src/bootstrap/config";
import { buildApp } from "../../src/entrypoints/http";
import { SessionVerifier } from "../../src/modules/auth/verify-session";
import { SupabaseKnowledgeGateway } from "../../src/modules/knowledge/gateway";
import { SupabaseFinanceGateway } from "../../src/modules/ledger/supabase-gateway";
import { startHarness, type Harness } from "./harness";

// Market knowledge + news notebook + interest profile (migration 024) on real Postgres via PostgREST.
const DEVICE = "44444444-4444-4444-4444-444444444444";
const SESSION = "33333333-3333-3333-3333-333333333333";

let h: Harness;
let cfg: Config;
let kn: SupabaseKnowledgeGateway;
let owner = "";
let jwt = "";
let app: ReturnType<typeof buildApp>;
const env = {} as never;

async function call(method: string, path: string, body?: unknown) {
  const res = await app.request(
    path,
    { method, headers: { "content-type": "application/json", "x-device-id": DEVICE, authorization: `Bearer ${jwt}` }, body: body === undefined ? null : JSON.stringify(body) },
    env,
  );
  return { status: res.status, json: (await res.json()) as { data?: any; error?: { code: string } } };
}

beforeAll(async () => {
  h = await startHarness();
  cfg = { supabaseUrl: h.baseUrl, publishableKey: "pk", serviceRoleKey: "sb_secret_e2e", ownerEmail: "owner@example.test", dbTimeoutMs: 10_000, cronSecret: "cron-e2e-secret" } as Config;
  app = buildApp(() => ({ cfg, gw: new SupabaseFinanceGateway(cfg), verifier: new SessionVerifier(cfg) }));
  const start = await app.request("/v1/setup/start", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ email: "owner@example.test" }) }, env);
  expect(start.status).toBe(200);
  owner = (await h.db.query("select id from auth.users where email = 'owner@example.test'")).rows[0].id;
  jwt = await h.mintUserJwt(owner, SESSION);
  expect((await call("POST", "/v1/setup/claim", { display_name: "Chủ sở hữu" })).status).toBe(200);
  expect((await call("POST", "/v1/devices/register", { device_id: DEVICE, label: "E2E" })).status).toBe(200);
  kn = new SupabaseKnowledgeGateway(cfg);
}, 240_000);

afterAll(async () => {
  await h?.stop();
}, 60_000);

const today = () => new Date(Date.now() + 7 * 3_600_000).toISOString().slice(0, 10);

describe("knowledge (migration 024)", () => {
  it("collector ingest → one row per symbol per day (latest wins) → owner market view with indicators", async () => {
    const ingest = (sell: number) =>
      app.request(
        "/v1/internal/knowledge/ingest",
        {
          method: "POST",
          headers: { "content-type": "application/json", "x-cron-secret": "cron-e2e-secret" },
          body: JSON.stringify({ at: new Date().toISOString(), gold: { pnj: { sjc: { buy: sell - 5_000_000, sell } }, btmc: { sjc: { buy: sell - 6_000_000, sell }, world: 3660 } }, xau: { goldapi: 3650 }, fx: { vcb: { USD: { buy: 25620, transfer: 25650, sell: 26030 } } } }),
        },
        env,
      );
    expect((await ingest(135_000_000)).status).toBe(200);
    expect((await ingest(136_000_000)).status).toBe(200);
    const rows = (await h.db.query("select symbol, day::text, value::numeric, verified from kn_price where owner_id = $1 order by symbol", [owner])).rows;
    expect(rows.map((r: any) => r.symbol)).toEqual(["GOLD_SJC", "USDVND", "XAU"]);
    expect(rows.every((r: any) => r.day === today())).toBe(true);
    expect(Number(rows[0].value)).toBe(136_000_000);
    expect(rows.every((r: any) => r.verified)).toBe(true);
    // yesterday's row, to get a day-over-day change
    await h.db.query("insert into kn_price(owner_id, symbol, day, value, unit, source) values ($1, 'GOLD_SJC', $2::date - 1, 134000000, 'VND/luong', 'PNJ')", [owner, today()]);
    const view = await call("GET", "/v1/knowledge/market?days=30");
    expect(view.status).toBe(200);
    const sjc = view.json.data.indicators.find((i: any) => i.symbol === "GOLD_SJC");
    expect(sjc.change_1d).toBeCloseTo(1.49, 2);
    expect(view.json.data.sjc_premium.premium_vnd).toBeGreaterThan(0);
    expect(view.json.data.series.GOLD_SJC).toHaveLength(2);
  });

  it("macro rows: manual entries are never overwritten by automatic ones", async () => {
    expect((await call("PUT", "/v1/knowledge/macro", { rows: [{ kind: "MORTGAGE_RATE", period: "2026-Q4", value: 9.5, unit: "%/năm" }] })).status).toBe(200);
    await kn.upsertMacro(owner, [{ kind: "MORTGAGE_RATE", period: "2026-Q4", value: 11, unit: "%/năm", source: "auto", verified: true, manual: false }]);
    await kn.upsertMacro(owner, [{ kind: "CPI_YOY", period: "2026-10", value: 4.57, unit: "%", source: "Cục Thống kê", verified: true, manual: false }]);
    const list = (await call("GET", "/v1/knowledge/macro")).json.data as any[];
    expect(Number(list.find((r) => r.kind === "MORTGAGE_RATE").value)).toBe(9.5);
    expect(list.find((r) => r.kind === "MORTGAGE_RATE").manual).toBe(true);
    expect(Number(list.find((r) => r.kind === "CPI_YOY").value)).toBe(4.57);
    expect((await call("PUT", "/v1/knowledge/macro", { rows: [{ kind: "BOGUS", period: "2026", value: 1, unit: "%" }] })).status).toBe(400);
  });

  it("watchlist, notebook (Lưu) and interest profile with one-tap undo", async () => {
    expect((await call("PUT", "/v1/knowledge/watchlist", { symbols: ["fpt", "VNM"] })).json.data).toEqual(["FPT", "VNM"]);
    expect((await call("PUT", "/v1/knowledge/watchlist", { symbols: ["VNM"] })).json.data).toEqual(["VNM"]);

    const item = { title: "Học bổng kỹ sư", summary: "Hai câu ngắn.", url: "https://vnexpress.net/hb.html", source: "VnExpress", topic: "giao_duc" };
    const saved = await call("POST", "/v1/news/save", item);
    expect(saved.status).toBe(200);
    expect((await call("POST", "/v1/news/save", { ...item, title: "Học bổng kỹ sư 2027" })).json.data.id).toBe(saved.json.data.id); // same link = same entry
    expect((await call("GET", "/v1/news/saved")).json.data).toHaveLength(1);
    expect((await call("DELETE", `/v1/news/saved/${saved.json.data.id}`)).status).toBe(200);
    expect((await call("DELETE", `/v1/news/saved/${saved.json.data.id}`)).status).toBe(404);

    for (const a of ["open", "open", "skip"]) expect((await call("POST", "/v1/news/signal", { topic: "suc_khoe", action: a })).status).toBe(200);
    let rows = await kn.interests(owner);
    expect(rows.find((r) => r.topic === "suc_khoe")).toMatchObject({ opens: 2, skips: 1 });
    expect(rows.find((r) => r.topic === "giao_duc")).toMatchObject({ saves: 2 }); // saving counts as a "save" signal
    await kn.applyInterests(owner, [{ topic: "suc_khoe", weight: 0.62 }], true);
    rows = await kn.interests(owner);
    expect(rows.find((r) => r.topic === "suc_khoe")).toMatchObject({ weight: 0.62, prev_weight: 0.5, opens: 0, skips: 0 });
    expect((await call("POST", "/v1/news/interests/suc_khoe/undo")).json.data).toMatchObject({ topic: "suc_khoe" });
    expect(Number((await kn.interests(owner)).find((r) => r.topic === "suc_khoe")!.weight)).toBe(0.5);
    expect((await call("POST", "/v1/news/interests/suc_khoe/undo")).status).toBe(404); // nothing left to undo
    const list = (await call("GET", "/v1/news/interests")).json.data as any[];
    expect(list.find((x) => x.topic === "it_flutter")).toMatchObject({ weight: 0.8, default: 0.8 });
  });

  it("retention: daily prices older than 2 years keep only the first day of each month; core rows untouched", async () => {
    await h.db.query(
      `insert into kn_price(owner_id, symbol, day, value, unit, source)
       select $1, 'XAU', d::date, 2000, 'USD/oz', 'test' from generate_series(date '2023-01-01', date '2023-03-31', interval '1 day') d`,
      [owner],
    );
    const before = (await h.db.query("select count(*)::int n from kn_price where owner_id = $1 and symbol = 'XAU' and day < '2024-01-01'", [owner])).rows[0].n;
    expect(before).toBe(90);
    for (let i = 0; i < 5; i++) await h.db.query("select pf_lifecycle_run($1)", [owner]);
    const left = (await h.db.query("select day::text from kn_price where owner_id = $1 and symbol = 'XAU' and day < '2024-01-01' order by day", [owner])).rows.map((r: any) => r.day);
    expect(left).toEqual(["2023-01-01", "2023-02-01", "2023-03-01"]);
    expect((await h.db.query("select count(*)::int n from kn_price where owner_id = $1 and day = $2::date", [owner, today()])).rows[0].n).toBe(3);
    expect((await h.db.query("select count(*)::int n from kn_macro where owner_id = $1", [owner])).rows[0].n).toBe(2);
    const policy = (await h.db.query("select tbl, action from pf_private.retention_policy where tbl in ('kn_price', 'kn_macro', 'kn_watch', 'kn_saved', 'kn_interest') order by tbl")).rows;
    expect(policy).toEqual([
      { tbl: "kn_interest", action: "KEEP" },
      { tbl: "kn_macro", action: "KEEP" },
      { tbl: "kn_price", action: "DELETE" },
      { tbl: "kn_saved", action: "KEEP" },
      { tbl: "kn_watch", action: "KEEP" },
    ]);
  });

  it("the news tables never appear in Postgres (news lives in KV only)", async () => {
    const t = (await h.db.query("select table_name from information_schema.tables where table_schema = 'public' and (table_name like '%news%' or table_name like 'kn\\_%') order by 1")).rows.map((r: any) => r.table_name);
    expect(t).toEqual(["kn_interest", "kn_macro", "kn_price", "kn_saved", "kn_watch"]);
  });
});
