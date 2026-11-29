import type { Context, Hono } from "hono";
import { z } from "zod";
import { actualMicro, buildRequestBody, estimateMicro, parseModelJson } from "../modules/ai/assistant";
import {
  PERIOD_KINDS,
  PLACE_KINDS,
  RECAP_MAX_TOKENS,
  SupabaseMemoriesGateway,
  cleanRecap,
  compare,
  currentPeriod,
  parsePeriod,
  periodLabel,
  recapMessages,
  summary,
  summaryLines,
  type MemoriesGateway,
  type PeriodKind,
} from "../modules/life/memories";
import { vnNow } from "../modules/life/parse";
import { DomainError } from "../shared/errors";
import { LIFE_AI_PER_HOUR, lgOf, type LifeDeps, type LifeHelpers } from "./routes-life";

// LiMa memories (D-035, migration 032), all under /v1/life/*: places visited (auto from check-ins, geofence enters and
// MoMa spending), the per-day memory timeline, moments (end-to-end encrypted ciphertext only; photos stay on the phone
// and are never uploaded), and month / quarter / year summaries compared with earlier periods. Every route: session auth,
// strict zod bodies with size limits, owner-checked SECURITY DEFINER RPCs. Only /v1/life/recap may call the AI.

export interface MemoriesDeps extends LifeDeps {
  memg?: MemoriesGateway;
}
export const mgOf = (d: MemoriesDeps): MemoriesGateway => d.memg ?? new SupabaseMemoriesGateway(d.cfg);

function ok(c: Context<any>, data: unknown, status = 200) {
  return c.json({ data, meta: { request_id: (c as any).get("rid") } }, status as any);
}
function parseOr400<T>(schema: z.ZodType<T>, v: unknown): T {
  const r = schema.safeParse(v);
  if (!r.success) throw new DomainError("VALIDATION_FAILED");
  return r.data;
}

const UUID = z.string().uuid();
const DATE = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const ISO = z.string().datetime({ offset: true });
const B64 = z.string().regex(/^[A-Za-z0-9+/_=-]+$/);
const KIND = z.enum(PERIOD_KINDS);
const PLACE_KIND = z.enum(PLACE_KINDS);
const days = (from: string, to: string) => Math.round((Date.parse(`${to}T00:00:00Z`) - Date.parse(`${from}T00:00:00Z`)) / 86_400_000);

export const MOMENT_MAX_CIPHERTEXT = 32_768;

// Moments: ciphertext only. Title, text, tags and local photo ids are sealed on the device; any clear text field
// (text, title, tags, photo...) is rejected by .strict().
export const MomentBody = z
  .object({
    id: UUID,
    day: DATE,
    at: ISO.nullable().optional(),
    place_id: UUID.nullable().optional(),
    ciphertext: B64.min(24).max(MOMENT_MAX_CIPHERTEXT),
    alg: z.enum(["AES-256-GCM", "XCHACHA20-POLY1305"]).optional(),
    key_version: z.number().int().min(1).max(1000).optional(),
    expected_version: z.number().int().positive().optional(),
  })
  .strict();

export const PlacePatchBody = z
  .object({
    name: z.string().trim().min(1).max(160).optional(),
    kind: PLACE_KIND.optional(),
    starred: z.boolean().optional(),
    hidden: z.boolean().optional(),
    add_merchant: z.string().trim().min(2).max(80).optional(),
    expected_version: z.number().int().positive().optional(),
  })
  .strict()
  .refine((b) => Object.keys(b).some((k) => k !== "expected_version"));

const PlacesQuery = z
  .object({
    kind: PLACE_KIND.optional(),
    from: DATE.optional(),
    to: DATE.optional(),
    q: z.string().trim().min(1).max(80).optional(),
    sort: z.enum(["visits", "last", "spent", "name"]).optional(),
    include_hidden: z.enum(["true", "false"]).optional(),
    limit: z.coerce.number().int().min(1).max(100).optional(),
    offset: z.coerce.number().int().min(0).max(5000).optional(),
  })
  .strict()
  .refine((q) => (q.from === undefined) === (q.to === undefined) && (!q.from || !q.to || (days(q.from, q.to) >= 0 && days(q.from, q.to) <= 3700)));

const PeriodQuery = z.object({ kind: KIND, period: z.string().max(10).optional() }).strict();

/** The requested period start ("2026", "2026-Q4", "2026-11"), default the current one. */
function periodStart(kind: PeriodKind, period: string | undefined, now = new Date()): string {
  if (!period) return currentPeriod(kind, vnNow(now).date);
  const s = parsePeriod(kind, period);
  if (!s) throw new DomainError("VALIDATION_FAILED");
  return s;
}

/** Best-effort place sync after a check-in (the nightly job catches anything missed). */
export async function syncPlaces(d: MemoriesDeps, owner: string): Promise<void> {
  await mgOf(d).sync(owner).catch(() => undefined);
}

/** Optional AI recap: aggregated numbers only, rate limited, feature tag life_recap. Falls back to rule lines. */
export async function recap(d: MemoriesDeps, h: LifeHelpers, owner: string, kind: PeriodKind, start: string, withParam: string | undefined) {
  const mg = mgOf(d);
  const cmp = await compare(mg, owner, kind, start, withParam ?? "1");
  const base = cmp.base;
  const lines = base.stats && base.status !== "NO_DATA" && base.status !== "FUTURE" ? [...summaryLines(kind, base), ...cmp.insights] : [`${periodLabel(kind, start)}: chưa có dữ liệu`];
  let text: string | null = null;
  if (d.ai && base.stats && base.status !== "NO_DATA" && base.status !== "FUTURE") {
    const lg = lgOf(d);
    if (lg.rateHit && !(await lg.rateHit(owner, "life-ai", LIFE_AI_PER_HOUR, 3600))) throw new DomainError("RATE_LIMITED");
    const messages = recapMessages(kind, base, cmp.periods, cmp.insights);
    const bytes = new TextEncoder().encode(messages.map((m) => m.content).join("\n")).length;
    const reservation = await h.reserveAi(d, owner, estimateMicro(bytes, RECAP_MAX_TOKENS), "life_recap");
    try {
      const out = await d.ai(buildRequestBody(messages, RECAP_MAX_TOKENS));
      if (reservation) await d.gw.aiSettle(owner, reservation, actualMicro(out.usage)).catch(() => undefined);
      text = cleanRecap(parseModelJson(out.content));
    } catch {
      if (reservation) await d.gw.aiMarkUnknown(owner, reservation).catch(() => undefined);
    }
  }
  const narrative = text ?? lines.slice(0, 8).join("\n");
  const saved = text && base.status === "STORED" ? await mg.saveNarrative(owner, kind, start, text).catch(() => false) : false;
  return { kind, period: base.period, label: base.label, narrative, ai: Boolean(text), saved, lines, compare: cmp };
}

export function registerLifeMemoriesRoutes(
  app: Hono<any>,
  getDeps: (env: any) => MemoriesDeps,
  auth: (c: Context<any>, next: () => Promise<void>) => Promise<unknown>,
  h: LifeHelpers,
) {
  const owner = (c: Context<any>) => (c as any).get("owner") as string;

  // ---- places
  app.get("/v1/life/places", auth, async (c) => {
    const q = parseOr400(PlacesQuery, c.req.query());
    const d = getDeps(c.env);
    await syncPlaces(d, owner(c)); // bounded; list is current right after a check-in or a payment
    return ok(c, await mgOf(d).places(owner(c), { ...q, include_hidden: q.include_hidden === "true" }));
  });
  app.post("/v1/life/places/sync", auth, async (c) => ok(c, await mgOf(getDeps(c.env)).sync(owner(c))));
  app.get("/v1/life/places/:id", auth, async (c) => ok(c, await mgOf(getDeps(c.env)).place(owner(c), parseOr400(UUID, c.req.param("id")))));
  // Edit (POST: the LiMa client has no PATCH). Fields left out stay as they are.
  app.post("/v1/life/places/:id", auth, async (c) => {
    const id = parseOr400(UUID, c.req.param("id"));
    const body = parseOr400(PlacePatchBody, await c.req.json().catch(() => null));
    return ok(c, await mgOf(getDeps(c.env)).placePatch(owner(c), id, body));
  });
  app.post("/v1/life/places/:id/merge", auth, async (c) => {
    const id = parseOr400(UUID, c.req.param("id"));
    const body = parseOr400(z.object({ into: UUID }).strict(), await c.req.json().catch(() => null));
    if (body.into === id) throw new DomainError("VALIDATION_FAILED");
    return ok(c, await mgOf(getDeps(c.env)).placeMerge(owner(c), id, body.into));
  });
  app.delete("/v1/life/places/:id", auth, async (c) => ok(c, await mgOf(getDeps(c.env)).placeDelete(owner(c), parseOr400(UUID, c.req.param("id")))));

  // ---- timeline (keyset by day, newest first, <= 400 days per call)
  app.get("/v1/life/timeline", auth, async (c) => {
    const q = parseOr400(
      z.object({ from: DATE, to: DATE, cursor: DATE.optional(), limit: z.coerce.number().int().min(1).max(31).optional() }).strict(),
      c.req.query(),
    );
    const n = days(q.from, q.to);
    if (n < 0 || n > 400) throw new DomainError("VALIDATION_FAILED");
    return ok(c, await mgOf(getDeps(c.env)).timeline(owner(c), q.from, q.to, q.cursor ?? null, q.limit ?? 14));
  });

  // ---- moments (ciphertext only)
  app.post("/v1/life/moments", auth, async (c) => {
    const body = parseOr400(MomentBody, await c.req.json().catch(() => null));
    const r = await mgOf(getDeps(c.env)).momentPut(owner(c), body);
    return ok(c, r, r.created ? 201 : 200);
  });
  app.get("/v1/life/moments", auth, async (c) => {
    const q = parseOr400(z.object({ from: DATE, to: DATE }).strict(), c.req.query());
    const n = days(q.from, q.to);
    if (n < 0 || n > 400) throw new DomainError("VALIDATION_FAILED");
    return ok(c, await mgOf(getDeps(c.env)).moments(owner(c), q.from, q.to));
  });
  app.get("/v1/life/moments/:id", auth, async (c) => ok(c, await mgOf(getDeps(c.env)).moment(owner(c), parseOr400(UUID, c.req.param("id")))));
  app.delete("/v1/life/moments/:id", auth, async (c) => {
    const id = parseOr400(UUID, c.req.param("id"));
    const q = parseOr400(z.object({ expected_version: z.coerce.number().int().positive().optional() }).strict(), c.req.query());
    return ok(c, await mgOf(getDeps(c.env)).momentDelete(owner(c), id, q.expected_version ?? null));
  });

  // ---- summaries and comparison (rules only, no AI)
  app.get("/v1/life/summary", auth, async (c) => {
    const q = parseOr400(PeriodQuery, c.req.query());
    const kind = q.kind as PeriodKind;
    return ok(c, await summary(mgOf(getDeps(c.env)), owner(c), kind, periodStart(kind, q.period)));
  });
  app.get("/v1/life/summaries", auth, async (c) => {
    const q = parseOr400(z.object({ kind: KIND, from: z.string().max(10), to: z.string().max(10) }).strict(), c.req.query());
    const kind = q.kind as PeriodKind;
    const from = parsePeriod(kind, q.from);
    const to = parsePeriod(kind, q.to);
    if (!from || !to || to < from) throw new DomainError("VALIDATION_FAILED");
    return ok(c, await mgOf(getDeps(c.env)).summaries(owner(c), kind, from, to));
  });
  app.get("/v1/life/compare", auth, async (c) => {
    const q = parseOr400(z.object({ kind: KIND, period: z.string().max(10).optional(), with: z.string().max(120).optional() }).strict(), c.req.query());
    const kind = q.kind as PeriodKind;
    return ok(c, await compare(mgOf(getDeps(c.env)), owner(c), kind, periodStart(kind, q.period), q.with));
  });
  // Optional AI narrative (rate limited: "ai" group + LiMa hourly AI budget). Works without AI (rule lines).
  app.post("/v1/life/recap", auth, async (c) => {
    const body = parseOr400(
      z.object({ kind: KIND, period: z.string().max(10).optional(), with: z.string().max(120).optional() }).strict(),
      await c.req.json().catch(() => null),
    );
    const kind = body.kind as PeriodKind;
    return ok(c, await recap(getDeps(c.env), h, owner(c), kind, periodStart(kind, body.period), body.with));
  });
}
