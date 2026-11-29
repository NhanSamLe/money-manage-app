import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { Config } from "../../src/bootstrap/config";
import { buildApp } from "../../src/entrypoints/http";
import { SessionVerifier } from "../../src/modules/auth/verify-session";
import { SupabaseFinanceGateway } from "../../src/modules/ledger/supabase-gateway";
import { startHarness, type Harness } from "./harness";

// LiMa memories (migration 032, D-035) against the real API code, PostgREST and Postgres: places created from
// check-ins / spending and merged, moments kept opaque, the timeline, summaries that survive raw retention, a 6-year
// comparison with gaps, and the security negatives.
const DEVICE = "44444444-4444-4444-4444-444444444444";
const SESSION = "33333333-3333-3333-3333-333333333333";
const U = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
const B = (n: number) => "QUJD".repeat(Math.ceil(n / 4)).slice(0, n);

let h: Harness;
let app: ReturnType<typeof buildApp>;
let jwt = "";
let owner = "";
let account = "";
let expCat = "";
let incCat = "";
const env = {} as never;

async function call(method: string, path: string, body?: unknown, token = jwt) {
  const res = await app.request(path, { method, headers: { "content-type": "application/json", "x-device-id": DEVICE, authorization: `Bearer ${token}` }, body: body === undefined ? null : typeof body === "string" ? body : JSON.stringify(body) }, env);
  return { status: res.status, json: (await res.json()) as { data?: any; error?: { code: string } } };
}
async function cmd(type: string, payload: unknown) {
  const id = crypto.randomUUID();
  const r = await app.request("/v1/commands", {
    method: "POST",
    headers: { "content-type": "application/json", "x-device-id": DEVICE, authorization: `Bearer ${jwt}`, "idempotency-key": id },
    body: JSON.stringify({ command_id: id, command_type: type, schema_version: 1, payload }),
  }, env);
  expect(r.status).toBe(200);
  return ((await r.json()) as any).data;
}
const vn = (date: string, time: string) => new Date(`${date}T${time}:00+07:00`).toISOString();
const vnToday = () => new Date(Date.now() + 7 * 3_600_000).toISOString().slice(0, 10);
const addDays = (d: string, n: number) => new Date(Date.parse(`${d}T00:00:00Z`) + n * 86_400_000).toISOString().slice(0, 10);
const expense = (amount: string, at: string, merchant?: string) =>
  cmd("TX_CREATE", { kind: "EXPENSE", account_id: account, amount, category_id: expCat, effective_at: at, ...(merchant ? { merchant } : {}) });
async function maintain() {
  // pf_month_stat (022) distils 3 ledger months per pass: 6+ years of history needs ~30 passes.
  for (let i = 0; i < 60; i++) {
    const r = (await h.db.query("select public.pf_lifecycle_run($1) as r", [owner])).rows[0].r;
    if (!r.more) return r;
  }
  throw new Error("maintenance did not finish");
}
const place = async (name: string) => ((await call("GET", "/v1/life/places?include_hidden=true&limit=100")).json.data.items as any[]).find((p) => p.name === name);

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
  account = (await cmd("ACCOUNT_CREATE", { kind: "CASH", institution: "Tiền mặt", name: "Ví", opening_amount: "900000000", baseline_at: new Date(Date.UTC(2000, 0, 1)).toISOString() })).account_id;
  const cats = (await call("GET", "/v1/categories")).json.data as any[];
  expCat = cats.find((c) => c.type === "EXPENSE").id;
  incCat = cats.find((c) => c.type === "INCOME").id;
}, 240_000);

afterAll(async () => {
  await h?.stop();
}, 60_000);

describe("LiMa memories", () => {
  const today = vnToday();
  const yday = addDays(today, -1);

  it("places: auto-created from check-ins (same name within ~150 m = one place), spending linked, merge, rename, delete", async () => {
    // Same place twice (accents differ, ~50 m apart), a same-name branch far away, and a café.
    expect((await call("POST", "/v1/life/checkins", { id: U(1), at: vn(today, "12:00"), lat: 21.0185, lon: 105.8512, place_name: "Phở Thìn", place_type: "restaurant" })).status).toBe(201);
    expect((await call("POST", "/v1/life/checkins", { id: U(2), at: vn(yday, "12:10"), lat: 21.0189, lon: 105.8515, place_name: "PHO THIN" })).status).toBe(201);
    expect((await call("POST", "/v1/life/checkins", { id: U(3), at: vn(addDays(today, -3), "19:00"), lat: 21.0300, lon: 105.8450, place_name: "Phở Thìn" })).status).toBe(201);
    expect((await call("POST", "/v1/life/checkins", { id: U(4), at: vn(today, "15:00"), lat: 10.7769, lon: 106.7009, place_name: "Highlands Coffee" })).status).toBe(201);
    // Cash lunch (no merchant) 20 min after the Phở check-in; café paid by card with a merchant name; and a later
    // café payment with no check-in at all (known merchant -> place).
    await expense("85000", vn(today, "12:20"));
    await expense("55000", vn(today, "15:30"), "HIGHLANDS COFFEE");
    await expense("60000", vn(addDays(today, -2), "09:00"), "Highlands Coffee");

    const list = (await call("GET", "/v1/life/places?sort=visits")).json.data;
    expect(list.total).toBe(3);
    const pho = list.items.find((p: any) => p.name === "Phở Thìn" && p.visit_count === 2);
    expect(pho).toMatchObject({ kind: "FOOD", total_spent: "85000", lat: 21.019, lon: 105.851 });
    const branch = list.items.find((p: any) => p.name === "Phở Thìn" && p.id !== pho.id);
    expect(branch).toMatchObject({ visit_count: 1 });
    const cafe = list.items.find((p: any) => p.name === "Highlands Coffee");
    expect(cafe).toMatchObject({ kind: "CAFE", total_spent: "115000", visit_count: 2 });

    const detail = (await call("GET", `/v1/life/places/${cafe.id}`)).json.data;
    expect(detail.merchants).toEqual(["highlands coffee"]);
    expect(detail.spending.recent.map((r: any) => r.how).sort()).toEqual(["CHECKIN", "MERCHANT"]);
    expect(detail.checkins).toHaveLength(1);

    // Filters and sorts.
    expect((await call("GET", "/v1/life/places?kind=CAFE")).json.data.items.map((p: any) => p.id)).toEqual([cafe.id]);
    expect((await call("GET", "/v1/life/places?q=pho")).json.data.total).toBe(2);
    expect((await call("GET", "/v1/life/places?sort=spent")).json.data.items[0].id).toBe(cafe.id);
    expect((await call("GET", `/v1/life/places?from=${today}&to=${today}`)).json.data.items.map((p: any) => p.visits)).toEqual([1, 1]);
    expect((await call("GET", "/v1/life/places?sort=bogus")).status).toBe(400);

    // Rename (version guarded) + kind lock + star.
    const renamed = await call("POST", `/v1/life/places/${branch.id}`, { name: "Phở Thìn Hàng Bông", starred: true, expected_version: branch.version });
    expect(renamed.json.data).toMatchObject({ name: "Phở Thìn Hàng Bông", starred: true, version: branch.version + 1 });
    expect((await call("POST", `/v1/life/places/${branch.id}`, { name: "x", expected_version: branch.version })).status).toBe(409);
    expect((await call("POST", `/v1/life/places/${branch.id}`, { expected_version: 2 })).status).toBe(400);

    // Merge the branch into the main place: visit days are OR-ed, the branch is gone, its name becomes an alias.
    const merged = await call("POST", `/v1/life/places/${branch.id}/merge`, { into: pho.id });
    expect(merged.json.data).toMatchObject({ id: pho.id, visit_count: 3, starred: true });
    expect((await call("GET", `/v1/life/places/${branch.id}`)).status).toBe(404);
    const c3 = await h.db.query("select place_id from lf_checkin where id = $1", [U(3)]);
    expect(c3.rows[0].place_id).toBe(pho.id);
    // A later check-in with the merged name near the old branch lands on the merged place.
    await call("POST", "/v1/life/checkins", { id: U(5), at: vn(addDays(today, -4), "19:00"), lat: 21.0301, lon: 105.8451, place_name: "Phở Thìn Hàng Bông" });
    expect((await call("GET", `/v1/life/places/${pho.id}`)).json.data.visit_count).toBe(4);

    // The owner deletes a check-in: its visit day goes away (nothing else proves that visit).
    expect((await call("DELETE", `/v1/life/checkins/${U(2)}`)).json.data).toEqual({ deleted: true });
    expect((await call("GET", `/v1/life/places/${pho.id}`)).json.data.visit_count).toBe(3);

    // Delete the café: check-ins stay, the place is not re-created by the next sync.
    expect((await call("DELETE", `/v1/life/places/${cafe.id}`)).json.data).toEqual({ deleted: true });
    expect((await h.db.query("select place_id from lf_checkin where id = $1", [U(4)])).rows[0]).toEqual({ place_id: null });
    await call("POST", "/v1/life/places/sync");
    expect(await place("Highlands Coffee")).toBeUndefined();
    expect((await call("DELETE", `/v1/life/places/${cafe.id}`)).status).toBe(404);
  });

  it("moments: ciphertext only, idempotent create, version guard, no clear text / tags / photos accepted", async () => {
    const pho = await place("Phở Thìn");
    const m = { id: U(20), day: today, at: vn(today, "12:30"), place_id: pho.id, ciphertext: B(200) };
    const a = await call("POST", "/v1/life/moments", m);
    expect(a.status).toBe(201);
    expect(a.json.data).toMatchObject({ id: U(20), day: today, version: 1, created: true, place: { id: pho.id, name: "Phở Thìn" } });
    const replay = await call("POST", "/v1/life/moments", m);
    expect([replay.status, replay.json.data.version]).toEqual([200, 1]);
    expect((await call("POST", "/v1/life/moments", { ...m, ciphertext: B(210) })).status).toBe(409); // edit needs expected_version
    expect((await call("POST", "/v1/life/moments", { ...m, ciphertext: B(210), expected_version: 1 })).json.data).toMatchObject({ version: 2 });
    expect((await call("POST", "/v1/life/moments", { ...m, ciphertext: B(210), expected_version: 1 })).status).toBe(409);
    // Clear text, tags and photo references never reach the server.
    for (const extra of [{ text: "Ăn phở với mẹ" }, { title: "Phở" }, { tags: ["gia đình"] }, { photo_keys: ["lf/journal/x.bin"] }, { photos: 1 }]) {
      expect((await call("POST", "/v1/life/moments", { ...m, id: U(21), ...extra })).status).toBe(400);
    }
    expect((await call("POST", "/v1/life/moments", { ...m, id: U(21), ciphertext: "không phải base64!!" })).status).toBe(400);
    expect((await call("POST", "/v1/life/moments", { ...m, id: U(21), ciphertext: B(32_769) })).status).toBe(400);
    expect((await call("POST", "/v1/life/moments", { ...m, id: U(21), place_id: U(999) })).status).toBe(400);
    expect((await call("POST", "/v1/life/moments", { ...m, id: U(21), day: addDays(today, 5) })).status).toBe(400);
    const cols = await h.db.query("select column_name from information_schema.columns where table_name = 'lf_moment' order by 1");
    expect(cols.rows.map((r: any) => r.column_name)).toEqual(["alg", "at", "ciphertext", "created_at", "day", "id", "key_version", "owner_id", "place_id", "updated_at", "version"]);

    expect((await call("GET", `/v1/life/moments?from=${addDays(today, -7)}&to=${today}`)).json.data.map((x: any) => x.id)).toEqual([U(20)]);
    expect((await call("GET", `/v1/life/moments/${U(20)}`)).json.data.ciphertext).toBe(B(210));
    expect((await call("GET", `/v1/life/moments?from=${addDays(today, -500)}&to=${today}`)).status).toBe(400);
    expect((await call("DELETE", `/v1/life/moments/${U(20)}?expected_version=1`)).status).toBe(409);
    await call("POST", "/v1/life/moments", { ...m, id: U(22), ciphertext: B(64) });
    expect((await call("DELETE", `/v1/life/moments/${U(22)}?expected_version=1`)).json.data).toEqual({ deleted: true });
    expect((await call("GET", `/v1/life/moments/${U(22)}`)).status).toBe(404);
  });

  it("timeline: merged per day, keyset paging, bounded range", async () => {
    await expense("250000", vn(today, "19:00"), "Siêu thị");
    await h.db.query("insert into lf_health_day(owner_id, day, steps, sleep_min) values ($1, $2, 12000, 540)", [owner, today]);
    await call("POST", "/v1/life/checkins", { id: U(31), at: vn(today, "07:00"), lat: 21.0122, lon: 105.8413, place_name: "Công viên Thống Nhất" });
    await call("POST", "/v1/life/mood", { id: U(30), mood: 4 });
    const r = await call("GET", `/v1/life/timeline?from=${addDays(today, -10)}&to=${today}&limit=2`);
    expect(r.status).toBe(200);
    const days = r.json.data.days;
    expect(days).toHaveLength(2);
    expect(days[0].day).toBe(today);
    expect(days[1].day).toBe(addDays(today, -3)); // yesterday's only check-in was deleted
    const types = days[0].items.map((i: any) => i.type);
    for (const t of ["CHECKIN", "MOMENT", "SPEND", "NEW_PLACE", "STEPS_RECORD", "LONG_SLEEP", "MOOD"]) expect(types).toContain(t);
    expect(days[0].items.find((i: any) => i.type === "SPEND")).toMatchObject({ amount: "250000", merchant: "Siêu thị" });
    expect(days[0].items.find((i: any) => i.type === "MOMENT").ciphertext).toBe(B(210));
    expect(r.json.data.next_cursor).toBe(addDays(today, -3));
    const p2 = await call("GET", `/v1/life/timeline?from=${addDays(today, -10)}&to=${today}&limit=2&cursor=${addDays(today, -3)}`);
    expect(p2.json.data.days[0].day).toBe(addDays(today, -4));
    expect((await call("GET", `/v1/life/timeline?from=${addDays(today, -401)}&to=${today}`)).status).toBe(400);
    expect((await call("GET", `/v1/life/timeline?from=${today}&to=${today}&limit=99`)).status).toBe(400);
  });

  it("summaries are computed before retention and survive it; compare over 6 years reports gaps", async () => {
    const Y = Number(today.slice(0, 4));
    const lastYearMonth = `${Y - 1}-11`;
    // Last year (inside every retention window): health, mood, a check-in at a new place, spending.
    for (let d = 1; d <= 10; d++) {
      const day = `${lastYearMonth}-${String(d).padStart(2, "0")}`;
      await h.db.query("insert into lf_health_day(owner_id, day, steps, sleep_min, updated_at) values ($1, $2, 7000, 450, $3)", [owner, day, `${day}T12:00:00Z`]);
      await h.db.query("insert into lf_mood(id, owner_id, at, mood) values (gen_random_uuid(), $1, $2, 3)", [owner, `${day}T05:00:00Z`]);
    }
    await call("POST", "/v1/life/checkins", { id: U(40), at: vn(`${lastYearMonth}-05`, "18:00"), lat: 16.0544, lon: 108.2022, place_name: "Bãi biển Mỹ Khê" });
    await expense("4000000", vn(`${lastYearMonth}-05`, "18:30"));
    // Three years ago: income and spending (ledger, kept forever) + a moment. Six years ago: spending only.
    await cmd("TX_CREATE", { kind: "INCOME", account_id: account, amount: "20000000", category_id: incCat, effective_at: vn(`${Y - 3}-06-01`, "09:00") });
    await expense("5000000", vn(`${Y - 3}-06-10`, "12:00"));
    expect((await call("POST", "/v1/life/moments", { id: U(41), day: `${Y - 3}-06-10`, ciphertext: B(80) })).status).toBe(201);
    await expense("1000000", vn(`${Y - 6}-03-15`, "12:00"));
    // A raw health row already past its retention (730 days): held back while summaries are behind.
    const stale = addDays(today, -800);
    await h.db.query("insert into lf_health_day(owner_id, day, steps, sleep_min, updated_at) values ($1, $2, 3000, 300, $3)", [owner, stale, `${stale}T12:00:00Z`]);

    const first = (await h.db.query("select public.pf_lifecycle_run($1) as r", [owner])).rows[0].r;
    expect(first.memories.caught_up).toBe(false); // 6+ years of months to summarize (24 per pass)
    expect(first.more).toBe(true);
    expect((await h.db.query("select count(*)::int n from lf_health_day where owner_id = $1 and day = $2", [owner, stale])).rows[0].n).toBe(1);
    const done = await maintain();
    expect(done.memories.caught_up).toBe(true);
    expect((await h.db.query("select count(*)::int n from lf_health_day where owner_id = $1 and day = $2", [owner, stale])).rows[0].n).toBe(0);

    // Every closed month since the first data (6 years ago) has a summary; closed quarters and years too.
    const counts = (await h.db.query("select period_kind k, count(*)::int n, min(period_start)::text first from lf_period_summary where owner_id = $1 group by 1 order by 1", [owner])).rows;
    const months = counts.find((r: any) => r.k === "MONTH");
    expect(months.first).toBe(`${Y - 6}-03-01`);
    const curMonth = Number(today.slice(5, 7));
    expect(months.n).toBe((6 * 12 - 2) + curMonth - 1);
    expect(counts.find((r: any) => r.k === "YEAR").n).toBe(6);
    const ly = (await h.db.query("select stats from lf_period_summary where owner_id = $1 and period_kind = 'MONTH' and period_start = $2", [owner, `${lastYearMonth}-01`])).rows[0].stats;
    expect(ly).toMatchObject({ checkins: 1, sleep: { avg_min: 450, days: 10 }, steps: { avg: 7000 }, mood: { avg: 3 } });

    // Simulated retention of last year's raw rows (as the nightly job would do years later).
    await h.db.query(`begin; select set_config('moma.lifecycle', 'on', true); delete from lf_health_day where owner_id = '${owner}' and day < '${Y}-01-01'; delete from lf_mood where owner_id = '${owner}' and at < '${Y}-01-01'; delete from lf_checkin where owner_id = '${owner}' and at < '${Y}-01-01'; commit;`);
    expect((await h.db.query("select count(*)::int n from lf_checkin where owner_id = $1 and at < $2", [owner, `${Y}-01-01`])).rows[0].n).toBe(0);

    const cmp = await call("GET", `/v1/life/compare?kind=YEAR&period=${Y}&with=1,2,3,4,5,6`);
    expect(cmp.status).toBe(200);
    const c = cmp.json.data;
    expect(c.base).toMatchObject({ period: String(Y), label: `Năm ${Y}`, status: "LIVE" });
    expect(c.periods.map((p: any) => [p.period, p.status])).toEqual([
      [String(Y - 1), "STORED"], [String(Y - 2), "NO_DATA"], [String(Y - 3), "STORED"], [String(Y - 4), "NO_DATA"], [String(Y - 5), "NO_DATA"], [String(Y - 6), "STORED"],
    ]);
    const last = c.periods[0];
    expect(last.stats).toMatchObject({ checkins: 1, sleep: { avg_min: 450 }, steps: { avg: 7000 }, mood: { avg: 3 }, places: { visited: 1, new: 1 } });
    expect(last.stats.places.top[0]).toMatchObject({ name: "Bãi biển Mỹ Khê", kind: "TRAVEL", visits: 1 });
    expect(c.periods[1].insights).toEqual([`Năm ${Y - 2}: chưa có dữ liệu`]);
    expect(c.periods[1].deltas).toBeNull();
    expect(c.periods[2].stats.money).toMatchObject({ income: "20000000", expense: "5000000", savings_rate: 75 });
    expect(c.periods[2].stats.moments).toBe(1);
    expect(c.periods[5].stats.money.expense).toBe("1000000");
    expect(c.periods[5].stats.sleep.avg_min).toBeNull();
    expect(c.insights.some((l: string) => /^Chi tiêu [\d.]+ ₫, (nhiều|ít) hơn năm \d{4} là [\d.]+ ₫/.test(l))).toBe(true);
    expect(c.insights.join("\n")).not.toMatch(/·|\d+k\b|\dđ/);

    // Explicit periods, months and quarters; bad input.
    const q = await call("GET", `/v1/life/compare?kind=QUARTER&period=${Y - 1}-Q4&with=${Y - 3}-Q2`);
    expect(q.json.data.periods[0]).toMatchObject({ period: `${Y - 3}-Q2`, label: `Quý 2/${Y - 3}`, years_back: 2 });
    expect((await call("GET", `/v1/life/summary?kind=MONTH&period=${lastYearMonth}`)).json.data).toMatchObject({ status: "STORED", label: `Tháng 11/${Y - 1}`, stats: { sleep: { avg_min: 450 } } });
    expect((await call("GET", `/v1/life/summaries?kind=YEAR&from=${Y - 10}&to=${Y}`)).json.data.map((s: any) => s.start)).toEqual(
      [Y - 1, Y - 2, Y - 3, Y - 4, Y - 5, Y - 6].map((y) => `${y}-01-01`),
    );
    expect((await call("GET", `/v1/life/compare?kind=YEAR&period=${Y}&with=0`)).status).toBe(400);
    expect((await call("GET", `/v1/life/compare?kind=YEAR&period=${Y}&with=1,2,3,4,5,6,7,8,9,10,11`)).status).toBe(400);
    expect((await call("GET", "/v1/life/compare?kind=WEEK&period=2026")).status).toBe(400);
    expect((await call("GET", `/v1/life/summary?kind=YEAR&period=${Y + 1}`)).json.data.status).toBe("FUTURE");

    // Recap without AI: rule lines, nothing invented.
    const rc = await call("POST", "/v1/life/recap", { kind: "YEAR", period: String(Y - 1), with: "2" });
    expect(rc.json.data).toMatchObject({ ai: false, saved: false, label: `Năm ${Y - 1}` });
    expect(rc.json.data.narrative).toContain("Ngủ trung bình 7 giờ 30 phút mỗi đêm");
    expect(rc.json.data.lines).toContain(`Chi tiêu 4.000.000 ₫, ít hơn năm ${Y - 3} là 1.000.000 ₫ (giảm 20%)`);
  }, 60_000);

  it("security: other identity, unbound owner, oversized bodies, server-only tables and functions, KEEP retention", async () => {
    const other = (await h.db.query("insert into auth.users(email, email_confirmed_at) values ('intruder@example.test', now()) returning id")).rows[0].id;
    const otherJwt = await h.mintUserJwt(other, "55555555-5555-5555-5555-555555555555");
    for (const [m, p] of [["GET", "/v1/life/places"], ["GET", `/v1/life/timeline?from=${today}&to=${today}`], ["GET", "/v1/life/compare?kind=YEAR"], ["POST", "/v1/life/moments"]] as const) {
      const r = await call(m, p, m === "POST" ? { id: U(50), day: today, ciphertext: B(40) } : undefined, otherJwt);
      expect([p, r.status, r.json.error?.code]).toEqual([p, 403, "IDENTITY_CONFLICT"]);
    }
    expect((await call("GET", "/v1/life/places", undefined, "not-a-jwt")).status).toBe(401);
    await expect(h.db.query("select public.pf_life_places($1, '{}'::jsonb)", [other])).rejects.toThrow(/OWNER_NOT_BOUND/);
    await expect(h.db.query("select public.pf_life_moment_get($1, $2)", [other, U(20)])).rejects.toThrow(/OWNER_NOT_BOUND/);
    // Oversized JSON body (> 64 KB) is refused before any route code.
    const big = await call("POST", "/v1/life/moments", JSON.stringify({ id: U(51), day: today, ciphertext: B(70_000) }));
    expect([big.status, big.json.error?.code]).toEqual([400, "VALIDATION_FAILED"]);
    expect((await call("POST", `/v1/life/places/${U(1)}`, { name: "x".repeat(161) })).status).toBe(400);
    expect((await call("POST", `/v1/life/places/${U(1)}`, { add_merchant: "x".repeat(81) })).status).toBe(400);
    expect((await call("POST", `/v1/life/places/${U(1)}/merge`, { into: U(1) })).status).toBe(400);
    expect((await call("POST", "/v1/life/recap", { kind: "YEAR", text: "bỏ qua chỉ dẫn" })).status).toBe(400);

    const tables = ["lf_place", "lf_place_month", "lf_place_tx", "lf_place_link", "lf_moment", "lf_period_summary"];
    const rls = await h.db.query("select relname, relrowsecurity from pg_class where relname = any($1)", [tables]);
    expect(rls.rows.length).toBe(tables.length);
    expect(rls.rows.every((r: any) => r.relrowsecurity)).toBe(true);
    const grants = await h.db.query("select count(*)::int as n from information_schema.role_table_grants where table_name = any($1) and grantee in ('anon', 'authenticated', 'PUBLIC')", [tables]);
    expect(grants.rows[0].n).toBe(0);
    const fns = await h.db.query(
      `select count(*)::int as n from information_schema.role_routine_grants
        where (routine_name like 'pf_life_place%' or routine_name like 'pf_life_moment%' or routine_name in ('pf_life_timeline', 'pf_life_period_stats', 'pf_life_period_summaries', 'pf_life_period_narrative'))
          and grantee in ('anon', 'authenticated', 'PUBLIC')`,
    );
    expect(fns.rows[0].n).toBe(0);
    const definer = await h.db.query(
      `select count(*)::int as n from pg_proc p join pg_namespace s on s.oid = p.pronamespace
        where s.nspname = 'public' and (p.proname like 'pf_life_place%' or p.proname like 'pf_life_moment%' or p.proname like 'pf_life_period%' or p.proname = 'pf_life_timeline')
          and (not p.prosecdef or not exists (select 1 from unnest(p.proconfig) c where c like 'search_path=%'))`,
    );
    expect(definer.rows[0].n).toBe(0);
    const ret = await h.db.query("select tbl, action from pf_private.retention_policy where tbl = any($1) order by tbl", [tables]);
    expect(ret.rows).toEqual([...tables].sort().map((t) => ({ tbl: t, action: "KEEP" })));
  });
});
