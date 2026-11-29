import { describe, expect, it, vi } from "vitest";
import type { Config } from "../../src/bootstrap/config";
import { buildApp } from "../../src/entrypoints/http";
import { vnClock } from "../../src/entrypoints/routes-life-phase2";
import type { SessionVerifier } from "../../src/modules/auth/verify-session";
import type { FinanceGateway } from "../../src/modules/ledger/ports";
import type { LifeGateway } from "../../src/modules/life/gateway";
import { healthHabitMatches, usageSummary, type Phase2Gateway, type UsageDay } from "../../src/modules/life/phase2";
import { DomainError } from "../../src/shared/errors";

const OWNER = "11111111-1111-4111-8111-111111111111";
const U = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
const cfg: Config = { supabaseUrl: "https://db.test", publishableKey: "pk", serviceRoleKey: "sk", ownerEmail: "o@test", dbTimeoutMs: 1000 };
const headers = { authorization: "Bearer t", "x-device-id": "44444444-4444-4444-4444-444444444444", "content-type": "application/json" };
const env = {} as never;
const B = (n: number) => "QUJD".repeat(Math.ceil(n / 4)).slice(0, n);

const habit = (id: string, name: string, kind = "OTHER", target = 1, unit: string | null = null, today = 0) => ({ id, name, kind, target, period: "DAY" as const, unit, today });

describe("Health Connect → habit auto-complete", () => {
  const day = { steps: 7200, sleep_min: 450, sleep_start_local: "22:40", exercise_min: 30 };
  it("matches walking, bedtime, sleep duration and exercise habits", () => {
    const m = healthHabitMatches(
      [
        habit(U(1), "Đi bộ 6.000 bước", "SPORT"),
        habit(U(2), "Đi bộ 8k bước", "SPORT"),
        habit(U(3), "Ngủ trước 23:00", "SLEEP"),
        habit(U(4), "Ngủ trước 22h", "SLEEP"),
        habit(U(5), "Ngủ đủ 7 tiếng", "SLEEP"),
        habit(U(6), "Tập thể dục 20 phút", "SPORT"),
        habit(U(7), "Đọc sách", "STUDY"),
        habit(U(8), "Đi bộ", "SPORT", 10, "nghìn bước"),
      ],
      day,
    );
    expect(m.map((x) => [x.habit_id, x.set])).toEqual([[U(1), 1], [U(3), 1], [U(5), 1], [U(6), 1], [U(8), 7]]);
  });
  it("after-midnight bedtimes compare correctly and manual ticks are never lowered", () => {
    expect(healthHabitMatches([habit(U(1), "Ngủ trước 23:00", "SLEEP")], { ...day, sleep_start_local: "00:30" })).toEqual([]);
    expect(healthHabitMatches([habit(U(1), "Ngủ trước 0h30", "SLEEP")], { ...day, sleep_start_local: "23:50" })).toHaveLength(1);
    expect(healthHabitMatches([habit(U(1), "Đi bộ", "SPORT", 10, "nghìn bước", 9)], day)).toEqual([]);
    expect(healthHabitMatches([habit(U(1), "Đi bộ 6.000 bước", "SPORT")], { ...day, steps: 5999 })).toEqual([]);
  });
  it("vnClock converts an instant to Vietnam wall time", () => {
    expect(vnClock("2026-11-28T16:30:00Z")).toBe("23:30");
  });
});

describe("usage summary", () => {
  const d = (day: string, tiktok: number, peak: number, late: number, last: string): UsageDay => ({
    day, minutes: { video: tiktok, social: 30 }, top_apps: [{ label: "TikTok", category: "video", minutes: tiktok, peak_hour: peak }, { label: "Zalo", category: "chat", minutes: 20 }],
    total_min: tiktok + 50, unlocks: 80, late_night_min: late, first_use: "06:40", last_use: last,
  });
  it("weekly totals, top app with its peak hour, late nights, latest use", () => {
    const s = usageSummary([d("2026-11-23", 80, 23, 40, "00:40"), d("2026-11-24", 60, 23, 0, "22:10"), d("2026-11-25", 420, 0, 90, "01:30")]);
    expect(s).toMatchObject({ days: 3, total_min: 710, top_app: { label: "TikTok", minutes: 560, peak_hour: 0 }, late_night_min: 130, late_nights: 2, avg_unlocks: 80, latest_last_use: "01:30" });
    expect(s.by_category[0]).toEqual({ category: "video", minutes: 560 });
    expect(usageSummary([])).toMatchObject({ days: 0, top_app: null, avg_min_per_day: 0 });
  });
});

function fakes(over: Partial<Phase2Gateway> = {}, lgOver: Partial<LifeGateway> = {}) {
  const calls: Record<string, unknown[]> = {};
  const rec = (name: string, ret: unknown) => vi.fn(async (...a: unknown[]) => ((calls[name] ??= []).push(a), ret));
  const p2 = {
    usagePut: rec("usagePut", { saved: true }), usage: rec("usage", []), usageClear: rec("usageClear", { deleted: 3 }),
    healthPut: rec("healthPut", { saved: true }), health: rec("health", []),
    moodAdd: rec("moodAdd", { id: U(1), mood: 4 }), moods: rec("moods", []),
    focusPut: rec("focusPut", { id: U(1) }), focusList: rec("focusList", []),
    goalClarity: rec("goalClarity", { id: U(1) }), goalClarityList: rec("goalClarityList", []),
    energyInputs: rec("energyInputs", { by_hour: [] }),
    vaultKeyGet: rec("vaultKeyGet", null), vaultKeyPut: rec("vaultKeyPut", { version: 1 }),
    vaultItems: rec("vaultItems", []), vaultItemPut: rec("vaultItemPut", { id: U(1), version: 1 }), vaultItemDelete: rec("vaultItemDelete", { deleted: true }),
    ...over,
  } as Phase2Gateway;
  const lg = {
    eventUpsert: rec("eventUpsert", { id: U(9) }),
    habits: rec("habits", [habit(U(20), "Đi bộ 6.000 bước", "SPORT")]),
    habitCheck: rec("habitCheck", {}),
    rateHit: vi.fn(async () => true),
    ...lgOver,
  } as unknown as LifeGateway;
  return { p2, lg, calls };
}
function appWith(p2: Phase2Gateway, lg: LifeGateway, verify: (h: string | undefined) => Promise<{ userId: string; sessionId: string }> = async () => ({ userId: OWNER, sessionId: "s" })) {
  const gw = { getOwnerId: vi.fn(async () => OWNER) } as unknown as FinanceGateway;
  const verifier = { verify: vi.fn(verify) } as unknown as SessionVerifier;
  return buildApp(() => ({ cfg, gw, verifier, lg, p2 }) as any);
}
const req = (app: ReturnType<typeof buildApp>, method: string, path: string, body?: unknown, h: Record<string, string> = headers) =>
  app.request(path, { method, headers: h, ...(body === undefined ? {} : { body: JSON.stringify(body) }) }, env);

const usageDay = { day: "2026-11-28", minutes: { video: 120, social: 30 }, top_apps: [{ label: "TikTok", category: "video", minutes: 120, peak_hour: 23 }], total_min: 150, unlocks: 70, late_night_min: 45, first_use: "06:30", last_use: "00:50" };
const vaultKey = { kdf: "ARGON2ID", kdf_params: { m: 65_536, t: 3, p: 1 }, salt: B(24), wrapped_key: B(80), wrapped_key_recovery: B(80), recovery_salt: B(24), verifier: B(60) };

describe("phase-2 routes", () => {
  it("health sync saves totals, records sessions as HEALTH blocks with stable ids, auto-completes habits", async () => {
    const f = fakes();
    const app = appWith(f.p2, f.lg);
    const body = { day: "2026-11-28", steps: 7000, sleep_min: 420, sleep_start: "2026-11-27T15:50:00Z", exercise_min: 0, sessions: [{ type: "SLEEP", start: "2026-11-27T15:50:00Z", end: "2026-11-27T22:50:00Z" }] };
    const r = await req(app, "POST", "/v1/life/health", body);
    expect(r.status).toBe(200);
    expect(((await r.json()) as any).data).toMatchObject({ events: 1, habits_done: [{ habit_id: U(20), set: 1, why: "steps" }] });
    const ev = (f.calls.eventUpsert![0] as any[])[1];
    expect(ev).toMatchObject({ kind: "SLEEP", source: "HEALTH", status: "DONE", title: "Ngủ" });
    await req(app, "POST", "/v1/life/health", body);
    expect((f.calls.eventUpsert![1] as any[])[1].id).toBe(ev.id); // retry → same block
    expect(f.calls.habitCheck![0]).toEqual([OWNER, U(20), "2026-11-28", null, 1]);
  });
  it("usage: only aggregates are accepted; unknown categories, extra fields and >8 apps are refused", async () => {
    const f = fakes();
    const app = appWith(f.p2, f.lg);
    expect((await req(app, "PUT", "/v1/life/usage", { days: [usageDay] })).status).toBe(200);
    expect((await req(app, "PUT", "/v1/life/usage", { days: [{ ...usageDay, minutes: { porn: 3 } }] })).status).toBe(400);
    expect((await req(app, "PUT", "/v1/life/usage", { days: [{ ...usageDay, events: [{ pkg: "com.zhiliaoapp.musically", t: 1 }] }] })).status).toBe(400);
    expect((await req(app, "PUT", "/v1/life/usage", { days: [{ ...usageDay, top_apps: Array(9).fill(usageDay.top_apps[0]) }] })).status).toBe(400);
    expect((await req(app, "PUT", "/v1/life/usage", { days: [{ ...usageDay, top_apps: [{ ...usageDay.top_apps[0], package: "com.x" }] }] })).status).toBe(400);
    expect(f.calls.usagePut).toHaveLength(1);
    const g = await req(app, "GET", "/v1/life/usage?from=2026-11-22&to=2026-11-28");
    expect(((await g.json()) as any).data.summary).toMatchObject({ days: 0 });
    expect(((await (await req(app, "DELETE", "/v1/life/usage")).json()) as any).data).toEqual({ deleted: 3 });
  });
  it("vault: ciphertext-only payloads; plaintext-looking fields, weak KDF params and oversize blobs are refused", async () => {
    const f = fakes();
    const app = appWith(f.p2, f.lg);
    expect((await req(app, "PUT", "/v1/life/vault/key", vaultKey)).status).toBe(200);
    expect((await req(app, "PUT", "/v1/life/vault/key", { ...vaultKey, master_password: "hunter2" })).status).toBe(400);
    expect((await req(app, "PUT", "/v1/life/vault/key", { ...vaultKey, kdf_params: { m: 1024, t: 1, p: 1 } })).status).toBe(400);
    expect((await req(app, "PUT", "/v1/life/vault/key", { ...vaultKey, kdf: "PBKDF2" })).status).toBe(400);
    expect((await req(app, "PUT", "/v1/life/vault/items", { id: U(1), ciphertext: B(64) })).status).toBe(200);
    expect((await req(app, "PUT", "/v1/life/vault/items", { id: U(1), ciphertext: B(64), title: "Ngân hàng" })).status).toBe(400);
    expect((await req(app, "PUT", "/v1/life/vault/items", { id: U(1), ciphertext: "mật khẩu: 123456 {json}" })).status).toBe(400);
    expect((await req(app, "PUT", "/v1/life/vault/items", { id: U(1), ciphertext: B(65_537) })).status).toBe(400);
    expect((await req(app, "PUT", "/v1/life/vault/items", { id: "not-a-uuid", ciphertext: B(64) })).status).toBe(400);
    expect(f.calls.vaultKeyPut).toHaveLength(1);
    expect(f.calls.vaultItemPut).toHaveLength(1);
    expect((await req(app, "DELETE", `/v1/life/vault/items/${U(1)}`)).status).toBe(200);
  });
  it("vault writes are rate limited (429) and conflicts surface as 409", async () => {
    const limited = fakes({}, { rateHit: vi.fn(async () => false) });
    expect((await req(appWith(limited.p2, limited.lg), "PUT", "/v1/life/vault/items", { id: U(1), ciphertext: B(64) })).status).toBe(429);
    expect(limited.calls.vaultItemPut).toBeUndefined();
    const conflict = fakes({ vaultItemPut: vi.fn(async () => { throw new DomainError("VERSION_CONFLICT"); }) });
    expect((await req(appWith(conflict.p2, conflict.lg), "PUT", "/v1/life/vault/items", { id: U(1), ciphertext: B(64), expected_version: 1 })).status).toBe(409);
  });
  it("mood, focus, clarity, energy: validation", async () => {
    const f = fakes();
    const app = appWith(f.p2, f.lg);
    expect((await req(app, "POST", "/v1/life/mood", { id: U(1), mood: 4, source: "WIDGET" })).status).toBe(200);
    expect((await req(app, "POST", "/v1/life/mood", { id: U(1), mood: 6 })).status).toBe(400);
    expect((await req(app, "POST", "/v1/life/mood", { id: U(1), mood: 3, note: "buồn" })).status).toBe(400); // text never leaves the E2E journal
    expect((await req(app, "POST", "/v1/life/focus", { id: U(2), started_at: "2026-11-28T02:00:00Z", ended_at: "2026-11-28T01:00:00Z" })).status).toBe(400);
    expect((await req(app, "POST", "/v1/life/focus", { id: U(2), started_at: "2026-11-28T02:00:00Z", planned_min: 25, distractions: 2 })).status).toBe(200);
    expect((await req(app, "POST", `/v1/life/goals/${U(3)}/clarity`, { why: "x".repeat(301), next_step: null })).status).toBe(400);
    expect((await req(app, "POST", `/v1/life/goals/${U(3)}/clarity`, { why: "Sức khỏe", next_step: "Mua giày" })).status).toBe(200);
    expect((await req(app, "GET", "/v1/life/energy?date=2026-11-28")).status).toBe(200);
    expect((await req(app, "GET", "/v1/life/energy?date=hôm-nay")).status).toBe(400);
    expect((await req(app, "GET", "/v1/life/mood?from=2026-01-01&to=2026-12-31")).status).toBe(400);
  });
  it("every phase-2 route needs a session (401) of the owner (403)", async () => {
    const routes: [string, string, unknown?][] = [
      ["PUT", "/v1/life/usage", { days: [usageDay] }], ["GET", "/v1/life/usage?from=2026-11-22&to=2026-11-28"], ["DELETE", "/v1/life/usage"],
      ["POST", "/v1/life/health", { day: "2026-11-28", steps: 1, sleep_min: 0, exercise_min: 0 }], ["POST", "/v1/life/mood", { id: U(1), mood: 3 }],
      ["POST", "/v1/life/focus", { id: U(1), started_at: "2026-11-28T02:00:00Z" }], ["GET", "/v1/life/energy?date=2026-11-28"], ["GET", "/v1/life/goals/clarity"],
      ["GET", "/v1/life/vault/key"], ["PUT", "/v1/life/vault/key", vaultKey], ["GET", "/v1/life/vault/items"], ["PUT", "/v1/life/vault/items", { id: U(1), ciphertext: B(64) }],
      ["DELETE", `/v1/life/vault/items/${U(1)}`],
    ];
    const f = fakes();
    const anon = appWith(f.p2, f.lg, async (h) => {
      if (!h) throw new DomainError("UNAUTHENTICATED");
      return { userId: OWNER, sessionId: "s" };
    });
    const stranger = appWith(f.p2, f.lg, async () => ({ userId: U(999), sessionId: "s" }));
    const noAuth = { "content-type": "application/json", "x-device-id": headers["x-device-id"] };
    for (const [m, p, b] of routes) {
      expect([m, p, (await req(anon, m, p, b, noAuth)).status]).toEqual([m, p, 401]);
      expect([m, p, (await req(stranger, m, p, b, { ...noAuth, authorization: "Bearer x" })).status]).toEqual([m, p, 403]);
    }
    expect(Object.keys(f.calls)).toEqual([]); // nothing reached the database
  });
});
