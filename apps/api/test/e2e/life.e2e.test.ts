import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { Config } from "../../src/bootstrap/config";
import { buildApp } from "../../src/entrypoints/http";
import { SessionVerifier } from "../../src/modules/auth/verify-session";
import { SupabaseFinanceGateway } from "../../src/modules/ledger/supabase-gateway";
import { startHarness, type Harness } from "./harness";

// LiMa (migration 023) against the real API code, PostgREST and Postgres: time blocks, to-dos, habits + streaks,
// quick logs, week stats with the cross-app money signals, reviews, and the retention rows.
const DEVICE = "44444444-4444-4444-4444-444444444444";
const SESSION = "33333333-3333-3333-3333-333333333333";
const U = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;

let h: Harness;
let app: ReturnType<typeof buildApp>;
let jwt = "";
let owner = "";
const env = {} as never;

async function call(method: string, path: string, body?: unknown) {
  const res = await app.request(path, { method, headers: { "content-type": "application/json", "x-device-id": DEVICE, authorization: `Bearer ${jwt}` }, body: body === undefined ? null : JSON.stringify(body) }, env);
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
// VN local date/time → ISO.
const vn = (date: string, time: string) => new Date(`${date}T${time}:00+07:00`).toISOString();
const vnToday = () => new Date(Date.now() + 7 * 3_600_000).toISOString().slice(0, 10);
const addDays = (d: string, n: number) => new Date(Date.parse(`${d}T00:00:00Z`) + n * 86_400_000).toISOString().slice(0, 10);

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

describe("LiMa", () => {
  const today = vnToday();

  it("time blocks: idempotent upsert, edit with version guard, day view, delete", async () => {
    const ev = { id: U(1), title: "Học Flutter", kind: "STUDY", start_at: vn(today, "20:00"), end_at: vn(today, "21:00") };
    const a = await call("POST", "/v1/life/events", ev);
    expect(a.status).toBe(200);
    expect(a.json.data).toMatchObject({ id: U(1), title: "Học Flutter", kind: "STUDY", status: "PLANNED", source: "MANUAL", version: 1 });
    expect((await call("POST", "/v1/life/events", { id: U(1), status: "DONE", expected_version: 1 })).json.data).toMatchObject({ status: "DONE", version: 2, title: "Học Flutter" });
    const stale = await call("POST", "/v1/life/events", { id: U(1), title: "x", expected_version: 1 });
    expect(stale.status).toBe(409);
    const bad = await call("POST", "/v1/life/events", { id: U(2), title: "Ngược", start_at: vn(today, "21:00"), end_at: vn(today, "20:00") });
    expect(bad.status).toBe(400);
    const day = await call("GET", `/v1/life/day?date=${today}`);
    expect(day.json.data.events.filter((e: any) => e.source === "MANUAL").map((e: any) => e.id)).toEqual([U(1)]);
    expect((await call("GET", `/v1/life/events?from=${addDays(today, -1)}&to=${addDays(today, 1)}`)).json.data.filter((e: any) => e.source === "MANUAL")).toHaveLength(1);
    expect((await call("DELETE", `/v1/life/events/${U(1)}`)).json.data).toEqual({ deleted: true });
    expect((await call("GET", `/v1/life/day?date=${today}`)).json.data.events.filter((e: any) => e.source === "MANUAL")).toEqual([]);
  });

  it("quick log creates its block once (retry-safe) and keeps the line", async () => {
    const body = { id: U(10), text: "7h30-11h30 làm việc" };
    const r = await call("POST", "/v1/life/log", body);
    expect(r.status).toBe(201);
    expect(r.json.data.event).toMatchObject({ kind: "WORK", title: "Làm việc", source: "LOG" });
    await call("POST", "/v1/life/log", body);
    const rows = await h.db.query("select count(*)::int n from lf_event where owner_id = $1 and source = 'LOG'", [owner]);
    expect(rows.rows[0].n).toBe(1);
    expect((await h.db.query("select event_id from lf_log where id = $1", [U(10)])).rows[0].event_id).toBe(r.json.data.event.id);
  });

  it("to-dos: open first by due date, then done ones", async () => {
    await call("POST", "/v1/life/tasks", { id: U(20), title: "Nộp báo cáo", due_at: vn(addDays(today, 2), "17:00"), priority: 1 });
    await call("POST", "/v1/life/tasks", { id: U(21), title: "Mua sách", due_at: vn(addDays(today, 1), "17:00") });
    await call("POST", "/v1/life/tasks", { id: U(22), title: "Đã xong", done: true });
    const list = (await call("GET", "/v1/life/tasks")).json.data as any[];
    expect(list.map((t) => t.title)).toEqual(["Mua sách", "Nộp báo cáo", "Đã xong"]);
    expect(list[2]).toMatchObject({ done: true });
    expect((await call("POST", "/v1/life/tasks", { id: U(21), done: true })).json.data).toMatchObject({ done: true, version: 2 });
  });

  it("habits: check-ins, today count and streak across days", async () => {
    await call("POST", "/v1/life/habits", { id: U(30), name: "Đọc sách", kind: "STUDY", target: 1, period: "DAY" });
    for (const d of [addDays(today, -2), addDays(today, -1), today]) {
      expect((await call("POST", `/v1/life/habits/${U(30)}/check`, { day: d })).status).toBe(200);
    }
    const last = await call("POST", `/v1/life/habits/${U(30)}/check`, { day: today, delta: 1 });
    expect(last.json.data).toMatchObject({ count: 2, target: 1, streak: 3 });
    const habits = (await call("GET", `/v1/life/habits?date=${today}`)).json.data as any[];
    expect(habits[0]).toMatchObject({ name: "Đọc sách", today: 2, streak: 3 });
    expect((await call("POST", `/v1/life/habits/${U(99)}/check`, {})).status).toBe(404);
  });

  it("week stats read the life tables and the money signals; review is saved (rule fallback without AI)", async () => {
    const week = (() => {
      const d = new Date(`${today}T00:00:00Z`);
      d.setUTCDate(d.getUTCDate() - ((d.getUTCDay() + 6) % 7));
      return d.toISOString().slice(0, 10);
    })();
    await call("POST", "/v1/life/events", { id: U(40), title: "Ngủ", kind: "SLEEP", start_at: vn(week, "23:00"), end_at: vn(addDays(week, 1), "06:30"), status: "DONE" });
    const account = (await cmd("ACCOUNT_CREATE", { kind: "CASH", institution: "Tiền mặt", name: "Tiền mặt", opening_amount: "1000000", baseline_at: new Date(Date.parse(vn(week, "00:00")) - 86_400_000).toISOString() })).account_id;
    const cat = ((await call("GET", "/v1/categories")).json.data as any[]).find((c) => c.type === "EXPENSE").id;
    await cmd("TX_CREATE", { kind: "EXPENSE", account_id: account, amount: "60000", category_id: cat, effective_at: vn(week, "23:30"), note: "Grab về nhà" });
    const stats = (await h.db.query("select public.pf_life_week($1, $2::date) s", [owner, week])).rows[0].s;
    expect(stats.minutes.SLEEP).toBe(450);
    expect(stats.sleep[0]).toMatchObject({ bed: "23:00", wake: "06:30" });
    expect(stats.money).toMatchObject({ late_night_count: 1, rides: 1, rides_amount: "60000" });
    const r = await call("POST", "/v1/life/review", { week_start: week });
    expect(r.status).toBe(200);
    expect(r.json.data).toMatchObject({ week_start: week, ai: false });
    expect(r.json.data.suggestions.length).toBeGreaterThan(0);
    expect((await call("GET", `/v1/life/review?week_start=${week}`)).json.data).toMatchObject({ week_start: week, summary: r.json.data.summary });
  });

  it("goals and retention rows", async () => {
    expect((await call("POST", "/v1/life/goals", { id: U(50), title: "IELTS 7.0", area: "STUDY", target_date: "2027-06-30" })).json.data).toMatchObject({ area: "STUDY", done: false });
    expect(((await call("GET", "/v1/life/goals")).json.data as any[]).map((g) => g.title)).toEqual(["IELTS 7.0"]);
    const pol = await h.db.query("select tbl, action from pf_private.retention_policy where tbl like 'lf_%' order by tbl");
    expect(pol.rows.map((r: any) => `${r.tbl}:${r.action}`).sort()).toEqual([
      "lf_checkin:DELETE", "lf_day:DELETE", "lf_event:DELETE", "lf_focus:DELETE", "lf_habit_log:DELETE", "lf_health_day:DELETE", "lf_journal:KEEP",
      "lf_log:DELETE", "lf_mood:DELETE", "lf_review:KEEP", "lf_task:DELETE", "lf_task_carry:DELETE", "lf_usage_day:DELETE", "lf_vault_item:DELETE",
      "lf_vault_key:KEEP", // migration 029 (D-033)
      // migration 032 (D-035): memories are compact and kept
      "lf_moment:KEEP", "lf_period_summary:KEEP", "lf_place:KEEP", "lf_place_link:KEEP", "lf_place_month:KEEP", "lf_place_tx:KEEP",
    ].sort());
  });
});

describe("LiMa schedule engine (real database)", () => {
  const today = vnToday();
  const tomorrow = addDays(today, 1);

  it("generates a full day from default templates, idempotently; owner moves lock a block; tasks get placed", async () => {
    await call("POST", "/v1/life/tasks", { id: U(100), title: "Viết báo cáo tuần", estimate_min: 45, energy: "HIGH", priority: 1, due_at: vn(addDays(tomorrow, 1), "17:00") });
    const g1 = await call("POST", "/v1/life/day/generate", { date: tomorrow });
    expect(g1.status).toBe(200);
    expect(g1.json.data.generated).toBe(true);
    expect(g1.json.data.template).toBeTruthy();
    const titles = (g1.json.data.events as any[]).map((e) => e.title);
    expect(titles).toContain("Ăn trưa");
    expect(titles).toContain("Viết báo cáo tuần");
    expect((await call("GET", "/v1/life/templates")).json.data).toHaveLength(3);
    const count = async () => (await h.db.query("select count(*)::int n from lf_event where owner_id = $1 and gen_day = $2", [owner, tomorrow])).rows[0].n;
    const n1 = await count();
    await call("POST", "/v1/life/day/generate", { date: tomorrow });
    expect(await count()).toBe(n1); // regeneration replaces, never duplicates
    const task = (await call("GET", "/v1/life/tasks")).json.data.find((x: any) => x.id === U(100));
    expect(task.placed_event_id).toBeTruthy();
    // Owner drags lunch 30 minutes later: it becomes locked and survives regeneration.
    const lunch = (g1.json.data.events as any[]).find((e) => e.title === "Ăn trưa");
    const moved = await call("POST", "/v1/life/events", { id: lunch.id, start_at: vn(tomorrow, "12:30"), end_at: vn(tomorrow, "13:30") });
    expect(moved.json.data.locked).toBe(true);
    await call("POST", "/v1/life/day/generate", { date: tomorrow });
    const after = (await call("GET", `/v1/life/day?date=${tomorrow}`)).json.data.events.find((e: any) => e.id === lunch.id);
    expect(after.start_at).toBe(new Date(vn(tomorrow, "12:30")).toISOString().replace(".000Z", "+00:00"));
    // Marking the task block done finishes the task.
    await call("POST", "/v1/life/events", { id: task.placed_event_id, status: "DONE" });
    expect((await call("GET", "/v1/life/tasks")).json.data.find((x: any) => x.id === U(100)).done).toBe(true);
  });

  it("carries unfinished task blocks to the next day exactly once", async () => {
    await call("POST", "/v1/life/tasks", { id: U(101), title: "Gọi điện cho mẹ", estimate_min: 15, priority: 2 });
    await call("POST", "/v1/life/day/generate", { date: tomorrow });
    const placed = (await call("GET", "/v1/life/tasks")).json.data.find((x: any) => x.id === U(101)).placed_event_id;
    expect(placed).toBeTruthy();
    const c1 = await call("POST", "/v1/life/carry", { date: tomorrow });
    expect(c1.json.data.tasks).toContainEqual({ task_id: U(101), title: "Gọi điện cho mẹ" }); // with any other open task placed that day
    expect((await call("POST", "/v1/life/carry", { date: tomorrow })).json.data.carried).toBe(0);
    const t = (await call("GET", "/v1/life/tasks")).json.data.find((x: any) => x.id === U(101));
    expect(t).toMatchObject({ carried_count: 1, placed_event_id: null, done: false });
    const ev = (await h.db.query("select status, note from lf_event where id = $1", [placed])).rows[0];
    expect(ev).toMatchObject({ status: "SKIPPED", note: "Chuyển sang ngày mai" });
  });

  it("agenda expands rules for any range and includes MoMa debts due; search finds blocks", async () => {
    await call("POST", "/v1/life/recurring", { id: U(110), title: "Lớp IELTS", kind: "STUDY", days: [2, 4], start: "19:00", end: "21:00", start_date: today });
    const far = addDays(today, 60);
    const ag = await call("GET", `/v1/life/agenda?from=${far}&to=${addDays(far, 13)}`);
    expect(ag.status).toBe(200);
    expect((ag.json.data.items as any[]).filter((i) => i.title === "Lớp IELTS")).toHaveLength(4);
    await call("POST", "/v1/life/events", { id: U(111), title: "Sinh nhật Lan", kind: "SOCIAL", start_at: vn(addDays(today, 3), "18:00"), end_at: vn(addDays(today, 3), "21:00") });
    expect((await call("GET", "/v1/life/search?q=sinh nhật")).json.data.events.map((e: any) => e.title)).toEqual(["Sinh nhật Lan"]);
    const av = await call("POST", "/v1/life/availability", { text: addDays(today, 3).slice(8, 10) + "/" + addDays(today, 3).slice(5, 7) + " có bận không" });
    expect(av.json.data.kind).toBe("AVAILABILITY");
    expect(av.json.data.days[0].busy.map((b: any) => b.title)).toContain("Sinh nhật Lan");
  });

  it("journal stores ciphertext only; check-in coordinates are rounded unless precise", async () => {
    const key = { kdf: "PBKDF2-SHA256", kdf_params: { iterations: 600000 }, salt: "c2FsdHNhbHRzYWx0c2FsdA==", wrapped_key: "d3JhcHBlZGtleXdyYXBwZWRrZXl3cmFwcGVka2V5d3JhcA==", wrapped_key_recovery: "cmVjb3ZlcnlyZWNvdmVyeXJlY292ZXJ5cmVjb3Zlcnk=", recovery_salt: "cmVjc2FsdHJlY3NhbHQxMg==", verifier: "dmVyaWZpZXJ2ZXJpZmllcnY=" };
    expect((await call("PUT", "/v1/life/journal/key", key)).json.data.version).toBe(1);
    expect((await call("PUT", "/v1/life/journal/key", key)).status).toBe(409); // replacing needs the expected version
    expect((await call("PUT", "/v1/life/journal/key", { ...key, expected_version: 1 })).json.data.version).toBe(2);
    const ct = "bm9uY2Vub25jZW5vbmNlY2lwaGVydGV4dGNpcGhlcnRleHQ=";
    expect((await call("POST", "/v1/life/journal", { id: U(120), day: today, ciphertext: ct })).status).toBe(200);
    expect((await call("POST", "/v1/life/journal", { id: U(121), day: today, ciphertext: ct, text: "riêng tư" })).status).toBe(400);
    const row = (await h.db.query("select * from lf_journal where id = $1", [U(120)])).rows[0];
    expect(Object.keys(row).sort()).toEqual(["alg", "ciphertext", "created_at", "day", "id", "key_version", "owner_id", "photo_keys", "updated_at", "version"]);
    expect((await call("GET", `/v1/life/journal?from=${today}&to=${today}`)).json.data[0]).toMatchObject({ id: U(120), ciphertext: ct });
    const c1 = await call("POST", "/v1/life/checkins", { id: U(130), lat: 10.776889, lon: 106.700806, place_name: "Nhà thờ Đức Bà" });
    expect(c1.json.data).toMatchObject({ lat: 10.777, lon: 106.701, precise: false });
    const c2 = await call("POST", "/v1/life/checkins", { id: U(131), lat: 10.776889, lon: 106.700806, precise: true });
    expect(c2.json.data).toMatchObject({ lat: 10.776889, precise: true });
    expect((await call("GET", `/v1/life/checkins?date=${today}`)).json.data).toHaveLength(2);
  });
});