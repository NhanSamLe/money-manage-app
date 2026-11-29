import { describe, expect, it, vi } from "vitest";
import { internalSecret, loadConfig, type Config, type Env } from "../../src/bootstrap/config";
import { buildApp } from "../../src/entrypoints/http";
import { forgetDeviceChecks, ownerRateRule, publicRateRule, runAiAnomalyCheck } from "../../src/entrypoints/security";
import type { SessionVerifier } from "../../src/modules/auth/verify-session";
import type { FinanceGateway } from "../../src/modules/ledger/ports";
import { privatePush } from "../../src/modules/push/onesignal";

// Audit 2026-11-29: M-02 (revoked devices), M-03 (AI anomaly), M-04 (rate limits), M-06 (secrets), L-07 (body cap),
// OneSignal residual risk (private pushes).

const OWNER = "11111111-1111-4111-8111-111111111111";
const DEVICE = "44444444-4444-4444-4444-444444444444";
const cfg: Config = { supabaseUrl: "https://db.test", publishableKey: "pk", serviceRoleKey: "sk", ownerEmail: "o@test", dbTimeoutMs: 1000 };
const headers = { authorization: "Bearer t", "x-device-id": DEVICE };

function makeApp(gwExtra: Partial<FinanceGateway> = {}) {
  forgetDeviceChecks();
  const gw = {
    getOwnerId: vi.fn(async () => OWNER),
    readProfile: vi.fn(async () => ({ display_name: "Chủ" })),
    registerDevice: vi.fn(async () => ({ ok: true })),
    ...gwExtra,
  } as unknown as FinanceGateway;
  const verifier = { verify: vi.fn(async () => ({ userId: OWNER, sessionId: "55555555-5555-4555-8555-555555555555" })) } as unknown as SessionVerifier;
  return { app: buildApp(() => ({ cfg, gw, verifier }) as any), gw };
}

describe("M-02 revoked devices", () => {
  it("a revoked device gets 403 DEVICE_REVOKED on every owner route, MoMa and LiMa alike", async () => {
    const checkDevice = vi.fn(async () => "REVOKED" as const);
    const { app } = makeApp({ checkDevice });
    for (const path of ["/v1/profile", "/v1/life/events", "/v1/ai/memory", "/v1/devices"]) {
      const res = await app.request(path, { headers });
      expect(res.status, path).toBe(403);
      expect(((await res.json()) as any).error.code).toBe("DEVICE_REVOKED");
    }
    expect(checkDevice).toHaveBeenCalledWith(OWNER, DEVICE, "55555555-5555-4555-8555-555555555555");
  });

  it("a revoked session is refused even without a device header", async () => {
    const { app } = makeApp({ checkDevice: vi.fn(async (_o: string, d: string | null) => (d === null ? "REVOKED" : "OK")) as any });
    expect((await app.request("/v1/profile", { headers: { authorization: "Bearer t" } })).status).toBe(403);
  });

  it("active and not-yet-registered devices pass; registration itself is never blocked by the check", async () => {
    const checkDevice = vi.fn(async () => "UNKNOWN" as const);
    const { app } = makeApp({ checkDevice });
    expect((await app.request("/v1/profile", { headers })).status).toBe(200);
    const revoked = makeApp({ checkDevice: vi.fn(async () => "REVOKED" as const) });
    const reg = await revoked.app.request("/v1/devices/register", { method: "POST", headers: { ...headers, "content-type": "application/json" }, body: JSON.stringify({ device_id: DEVICE, label: "LiMa" }) });
    expect(reg.status).toBe(200); // the database refuses a revoked session (pf_device_register -> DEVICE_REVOKED)
  });

  it("checks are cached per session for a minute, and an unavailable check does not lock the owner out", async () => {
    const checkDevice = vi.fn(async () => "OK" as const);
    const { app } = makeApp({ checkDevice });
    await app.request("/v1/profile", { headers });
    await app.request("/v1/profile", { headers });
    expect(checkDevice).toHaveBeenCalledTimes(1);
    const down = makeApp({ checkDevice: vi.fn(async () => { throw new Error("DB_ERROR"); }) as any });
    expect((await down.app.request("/v1/profile", { headers })).status).toBe(200);
  });
});

describe("M-04 rate limits", () => {
  it("answers 429 with Retry-After when the owner's window is full", async () => {
    const rateHit = vi.fn(async () => ({ allowed: false, count: 31, retry_after: 17 }));
    const { app } = makeApp({ rateHit, checkDevice: vi.fn(async () => "OK" as const) });
    const res = await app.request("/v1/ai/memory", { method: "POST", headers: { ...headers, "content-type": "application/json" }, body: "{}" });
    expect(res.status).toBe(429);
    expect(res.headers.get("retry-after")).toBe("17");
    expect(((await res.json()) as any).error.code).toBe("RATE_LIMITED");
    const [bucket, window, limit] = rateHit.mock.calls[0]! as unknown as [string, number, number];
    expect(bucket).toMatch(/^[0-9a-f]{64}$/); // hashed, never the raw owner id or IP
    expect([window, limit]).toEqual([60, 30]);
  });

  it("limits public endpoints per client IP (webhooks, iCal feed, cron, setup)", async () => {
    const rateHit = vi.fn(async () => ({ allowed: false, count: 121, retry_after: 5 }));
    const { app } = makeApp({ rateHit });
    for (const path of ["/v1/webhooks/sepay", "/v1/internal/tick"]) {
      const res = await app.request(path, { method: "POST", headers: { "cf-connecting-ip": "203.0.113.9" }, body: "{}" });
      expect(res.status, path).toBe(429);
      expect(res.headers.get("retry-after")).toBe("5");
    }
    expect((await app.request("/v1/ics/abc", { headers: { "cf-connecting-ip": "203.0.113.9" } })).status).toBe(429);
  });

  it("fails open when the counter is unavailable, and leaves ordinary reads alone", async () => {
    const rateHit = vi.fn(async () => { throw new Error("DB_ERROR"); });
    const { app } = makeApp({ rateHit: rateHit as any });
    expect((await app.request("/v1/profile", { headers })).status).toBe(200);
    expect(rateHit).not.toHaveBeenCalled();
    expect(ownerRateRule("GET", "/v1/profile")).toBeNull();
    expect(ownerRateRule("POST", "/v1/commands")).toMatchObject({ limit: 120 });
    // PR-M-01
    expect(ownerRateRule("POST", "/v1/life/journal/abc/photos")).toMatchObject({ group: "upload", limit: 20 });
    for (const p of ["/v1/life/log", "/v1/life/review", "/v1/integrations/timetable/parse", "/v1/integrations/reply/suggest"]) {
      expect(ownerRateRule("POST", p)).toMatchObject({ group: "ai", limit: 30 });
    }
    expect(ownerRateRule("POST", "/v1/transactions/x/attachments")).toMatchObject({ group: "upload" });
    expect(publicRateRule("GET", "/v1/health")).toBeNull();
  });
});

describe("L-07 body size", () => {
  const stream = (bytes: number) =>
    new ReadableStream<Uint8Array>({
      start(ctl) {
        for (let left = bytes; left > 0; left -= 16 * 1024) ctl.enqueue(new Uint8Array(Math.min(16 * 1024, left)).fill(0x20));
        ctl.close();
      },
    });

  it("counts a streamed (chunked) JSON body and refuses it past 64 KiB without a content-length", async () => {
    const { app } = makeApp();
    const res = await app.request("/v1/commands", { method: "POST", headers: { ...headers, "content-type": "application/json" }, body: stream(70 * 1024), duplex: "half" } as RequestInit);
    expect(res.status).toBe(400);
    expect(((await res.json()) as any).error.code).toBe("VALIDATION_FAILED");
  });

  it("still lets a small streamed body through to the route, readable as usual", async () => {
    const { app } = makeApp();
    const body = new TextEncoder().encode(JSON.stringify({ device_id: DEVICE, label: "Pixel" }));
    const res = await app.request(
      "/v1/devices/register",
      { method: "POST", headers: { ...headers, "content-type": "application/json" }, body: new ReadableStream({ start: (c) => (c.enqueue(body), c.close()) }), duplex: "half" } as RequestInit,
    );
    expect(res.status).toBe(200);
  });

  it("keeps the per-route photo exception: a streamed 300 KB picture is not cut by the 64 KiB rule", async () => {
    const { app } = makeApp();
    // No R2 bucket bound in this app, so the route answers 503; the point is that the body cap did not refuse it.
    const res = await app.request("/v1/transactions/22222222-2222-4222-8222-222222222222/attachments", { method: "POST", headers, body: stream(300 * 1024), duplex: "half" } as RequestInit, {} as never);
    expect(res.status).not.toBe(400);
    expect(((await res.json()) as any).error.code).not.toBe("ATTACHMENT_TOO_LARGE");
  });
});

describe("M-06 secrets", () => {
  const base = { SUPABASE_URL: "https://x.supabase.co", SUPABASE_PUBLISHABLE_KEY: "pk", SUPABASE_SERVICE_ROLE_KEY: "sk", OWNER_EMAIL: "o@test" } as Env;
  const long = (c: string) => c.repeat(40);

  it("ignores header secrets shorter than 32 characters (endpoint stays 404)", () => {
    const c = loadConfig({ ...base, CRON_SECRET: "short", CRON_TICK_SECRET: "also-short" });
    expect(c.cronSecret).toBeUndefined();
    expect(internalSecret(c, "tick")).toBeUndefined();
  });

  it("uses one secret per purpose, the old shared one only as a fallback", () => {
    const c = loadConfig({ ...base, CRON_SECRET: long("c"), CRON_TICK_SECRET: long("t"), MAINT_SECRET: long("m") });
    expect(internalSecret(c, "tick")).toBe(long("t"));
    expect(internalSecret(c, "maint")).toBe(long("m"));
    expect(internalSecret(c, "news")).toBe(long("c"));
  });
});

describe("M-03 AI spend anomaly", () => {
  it("pushes once when today's spend is far above the average, without blocking anything", async () => {
    const send = vi.fn(async () => true);
    const gw = { getOwnerId: async () => OWNER, aiAnomalyCheck: vi.fn(async () => ({ alert: true, today_micro: 1_250_000, avg_micro: 90_000 })) } as unknown as FinanceGateway;
    expect(await runAiAnomalyCheck(gw, send)).toBe(true);
    const msg = (send.mock.calls[0] as unknown as [{ title: string; body: string }])[0];
    expect(msg.title).toBe("Chi phí AI hôm nay tăng bất thường");
    expect(msg.body).toContain("Hôm nay 1,25 USD");
    const quiet = { getOwnerId: async () => OWNER, aiAnomalyCheck: async () => ({ alert: false, today_micro: 1, avg_micro: 1 }) } as unknown as FinanceGateway;
    expect(await runAiAnomalyCheck(quiet, send)).toBe(false);
    const broken = { getOwnerId: async () => { throw new Error("x"); }, aiAnomalyCheck: async () => ({}) } as unknown as FinanceGateway;
    expect(await runAiAnomalyCheck(broken, send)).toBe(false);
    expect(send).toHaveBeenCalledTimes(1);
  });
});

describe("OneSignal residual risk: private pushes", () => {
  it("drops amounts, merchants and memos but keeps the route", () => {
    const p = privatePush({ ownerId: OWNER, title: "Tiền vào +1.500.000 đ", body: "Vietcombank • CHUYEN TIEN NHA", data: { type: "bank_tx", amount: "1500000", direction: "in", tx_id: "t1", route: "/tx/t1" } });
    expect(p.title).toBe("Có giao dịch mới");
    expect(p.body).toBe("Mở MoMa để xem chi tiết.");
    expect(p.data).toEqual({ type: "bank_tx", tx_id: "t1", route: "/tx/t1" });
    const other = privatePush({ ownerId: OWNER, title: "Vượt ngân sách Ăn uống 120%", body: "Đã chi 3.600.000 đ" });
    expect(other.title).not.toMatch(/\d/);
    expect(other.body).not.toMatch(/\d/);
  });
});
