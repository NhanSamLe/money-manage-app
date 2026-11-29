import type { Context } from "hono";
import { sha256Hex } from "../shared/canonical";
import type { FinanceGateway } from "../modules/ledger/ports";

// Request-level security controls shared by every route (audit 2026-11-29: M-02, M-04, L-07).

// ------------------------------------------------------------------ L-07: body size, also for streamed bodies
export const MAX_JSON_BYTES = 64 * 1024;

export class BodyTooLarge extends Error {}

/**
 * Enforces `max` on the request body even when the client sends no content-length (chunked upload): the body is read
 * up to `max` bytes and the request is rebuilt from the buffered copy so routes read it as usual. Bodies that declare
 * a length are already checked against the header (the Workers runtime refuses a body longer than its header).
 */
export async function capStreamedBody(c: Context<any>, max: number): Promise<void> {
  const raw = c.req.raw;
  if (!raw.body || raw.headers.has("content-length")) return;
  const reader = raw.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > max) {
      await reader.cancel().catch(() => undefined);
      throw new BodyTooLarge();
    }
    chunks.push(value);
  }
  const buf = new Uint8Array(total);
  let at = 0;
  for (const ch of chunks) {
    buf.set(ch, at);
    at += ch.byteLength;
  }
  const headers = new Headers(raw.headers);
  headers.set("content-length", String(total));
  c.req.raw = new Request(raw.url, { method: raw.method, headers, body: buf });
}

// ------------------------------------------------------------------ M-04: rate limits (fixed window in pf_rate_limit)
export interface RateRule {
  group: string;
  limit: number;
  windowSeconds: number;
}

/** Public routes, keyed by the client IP (hashed, never stored raw). */
export function publicRateRule(method: string, path: string): RateRule | null {
  if (path.startsWith("/v1/webhooks/")) return { group: "webhook", limit: 120, windowSeconds: 60 };
  if (path.startsWith("/v1/ics/")) return { group: "ics", limit: 30, windowSeconds: 60 };
  if (path.startsWith("/v1/internal/")) return { group: "internal", limit: 30, windowSeconds: 60 };
  if (path.startsWith("/v1/setup/") && method !== "GET") return { group: "setup", limit: 10, windowSeconds: 60 };
  return null;
}

/** Owner routes, keyed by the owner id (checked after authentication). */
export function ownerRateRule(method: string, path: string): RateRule | null {
  if (method === "POST" && /^\/v1\/transactions\/[^/]+\/attachments\/?$/.test(path)) return { group: "upload", limit: 20, windowSeconds: 60 };
  // Pre-release audit PR-M-01: LiMa journal photos share the upload budget; AI-calling LiMa/integration routes share the AI one.
  if (method === "POST" && /^\/v1\/life\/journal\/[^/]+\/photos\/?$/.test(path)) return { group: "upload", limit: 20, windowSeconds: 60 };
  // The shared profile photo (routes-profile-avatar.ts): replacing or removing it uses the upload budget.
  if ((method === "PUT" || method === "DELETE") && /^\/v1\/profile\/avatar\/?$/.test(path)) return { group: "upload", limit: 20, windowSeconds: 60 };
  if (method === "POST" && (path === "/v1/life/log" || path === "/v1/life/review" || path === "/v1/life/recap" || path === "/v1/integrations/timetable/parse" || path === "/v1/integrations/reply/suggest")) {
    return { group: "ai", limit: 30, windowSeconds: 60 };
  }
  if (path === "/v1/commands") return { group: "commands", limit: 120, windowSeconds: 60 };
  // D-035: multi-year comparisons and timeline pages are the heaviest reads of LiMa (bounded per call, limited per owner).
  if (/^\/v1\/life\/(compare|summary|summaries|timeline|places\/sync)\/?$/.test(path)) return { group: "life-heavy", limit: 60, windowSeconds: 60 };
  // D-036 Bơ: chat calls the AI (shares the AI budget); the daily line and quick replies are cheap reads / log writes.
  if (path === "/v1/companion/chat") return { group: "ai", limit: 30, windowSeconds: 60 };
  if (path.startsWith("/v1/companion/")) return method === "GET" ? { group: "companion-read", limit: 60, windowSeconds: 60 } : { group: "companion", limit: 60, windowSeconds: 60 };
  if (path.startsWith("/v1/ai/") || path === "/v1/life/agent" || path === "/v1/life/schedule") {
    return method === "GET" ? { group: "ai-read", limit: 120, windowSeconds: 60 } : { group: "ai", limit: 30, windowSeconds: 60 };
  }
  return null;
}

export class RateLimited extends Error {
  constructor(readonly retryAfter: number) {
    super("RATE_LIMITED");
  }
}

/** Counts one hit; throws RateLimited when over. Fails open (logged) when the counter is unavailable. */
export async function hitRate(gw: FinanceGateway, rule: RateRule, key: string): Promise<void> {
  if (!gw.rateHit) return;
  const bucket = await sha256Hex(`moma-rate:${rule.group}:${key}`);
  let r: { allowed: boolean; retry_after: number };
  try {
    r = await gw.rateHit(bucket, rule.windowSeconds, rule.limit);
  } catch {
    console.log(JSON.stringify({ op: "rate_limit_unavailable", group: rule.group }));
    return;
  }
  if (!r.allowed) throw new RateLimited(Math.max(1, Math.min(rule.windowSeconds, Number(r.retry_after) || rule.windowSeconds)));
}

export function clientIp(c: Context<any>): string {
  return c.req.header("cf-connecting-ip") ?? c.req.header("x-real-ip") ?? "unknown";
}

// ------------------------------------------------------------------ M-02: revoked devices / sessions
const DEVICE_TTL_MS = 60_000;
const deviceCache = new Map<string, { status: string; until: number }>();

/** Paths a freshly signed-in device must reach before it is registered. */
export function deviceCheckExempt(path: string): boolean {
  return path === "/v1/devices/register";
}

/**
 * Returns false when this session or device was revoked. Results are cached per isolate for 60 s (revocation takes
 * effect within a minute everywhere, immediately in the isolate that ran it). Fails open only when the check itself is
 * unavailable (e.g. migration 026 not applied yet), logged.
 */
export async function deviceAllowed(gw: FinanceGateway, owner: string, deviceId: string | null, sessionId: string, now = Date.now()): Promise<boolean> {
  if (!gw.checkDevice) return true;
  const key = `${sessionId}:${deviceId ?? "-"}`;
  const hit = deviceCache.get(key);
  if (hit && hit.until > now) return hit.status !== "REVOKED";
  let status: string;
  try {
    status = await gw.checkDevice(owner, deviceId, sessionId);
  } catch {
    console.log(JSON.stringify({ op: "device_check_unavailable" }));
    return true;
  }
  if (deviceCache.size > 500) deviceCache.clear();
  deviceCache.set(key, { status, until: now + DEVICE_TTL_MS });
  return status !== "REVOKED";
}

export function forgetDeviceChecks(): void {
  deviceCache.clear();
}

// ------------------------------------------------------------------ M-03: AI spend anomaly (no cap, D-015)
/**
 * Pushes once a day when today's AI spend is above 5x the 30-day daily average (and at least 0.20 USD). Never blocks
 * anything: the only hard stop is the owner's optional fuse. Never throws.
 */
export async function runAiAnomalyCheck(
  gw: FinanceGateway,
  send: (msg: { ownerId: string; title: string; body: string; data: Record<string, unknown> }) => Promise<unknown>,
): Promise<boolean> {
  try {
    if (!gw.aiAnomalyCheck) return false;
    const owner = await gw.getOwnerId();
    if (!owner) return false;
    const r = await gw.aiAnomalyCheck(owner);
    if (!r.alert) return false;
    const usd = (m: number) => (m / 1_000_000).toFixed(2).replace(".", ",");
    await send({
      ownerId: owner,
      title: "Chi phí AI hôm nay tăng bất thường",
      body: `Hôm nay ${usd(r.today_micro)} USD\nTrung bình ${usd(r.avg_micro)} USD mỗi ngày\nBạn có thể bật cầu chì AI trong Cài đặt.`,
      data: { type: "ai_cost_anomaly", route: "/settings/ai" },
    });
    return true;
  } catch (e) {
    console.log(JSON.stringify({ op: "ai_anomaly_check", outcome: "error", err: (e as Error)?.name ?? "Error" }));
    return false;
  }
}

// ------------------------------------------------------------------ M-06: secret strength
/** Shared secrets compared against request headers must be long and random (>= 32 chars). */
export function strongSecret(v: string | undefined): string | undefined {
  return v && v.length >= 32 ? v : undefined;
}
