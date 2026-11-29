import type { Context, Hono } from "hono";
import { z } from "zod";
import type { Config } from "../bootstrap/config";
import type { FinanceGateway } from "../modules/ledger/ports";
import { actualMicro, buildRequestBody, estimateMicro, parseModelJson, type ProviderCall } from "../modules/ai/assistant";
import { SupabaseLifeGateway, type LifeGateway } from "../modules/life/gateway";
import { LIFE_KINDS, eventFromParsed, parseLifeLine, vnIso, vnNow, type ParsedLog } from "../modules/life/parse";
import {
  PARSE_MAX_TOKENS,
  REVIEW_MAX_TOKENS,
  SCHEDULE_MAX_TOKENS,
  cleanBlocks,
  cleanReview,
  fallbackReview,
  parseMessages,
  reviewMessages,
  scheduleMessages,
  usualSleep,
  vnTime,
  weekStartOf,
} from "../modules/life/planner";
import { sha256Hex } from "../shared/canonical";
import { DomainError } from "../shared/errors";
import type { AttachmentBucket } from "./routes-attachments";
import { reflowAfterLog, registerLifeScheduleRoutes } from "./routes-life-schedule";

// LiMa (Life Manage) routes, D-029: time blocks, to-dos, habits, quick logs from chat, AI day schedule and weekly
// review. Additive only: everything lives under /v1/life/* and uses the lf_* tables of migration 023. The finance
// ledger is only read (weekly review money signals).

export interface LifeDeps {
  cfg: Config;
  gw: FinanceGateway;
  ai?: ProviderCall;
  lg?: LifeGateway;
}

export interface LifeHelpers {
  reserveAi(d: any, owner: string, est: number, feature?: string): Promise<string | null>;
  /** R2 bucket for encrypted journal photos (same bucket as receipts, prefix lf/journal/). */
  getBucket?: (env: any) => AttachmentBucket | undefined;
}

export const lgOf = (d: LifeDeps): LifeGateway => d.lg ?? new SupabaseLifeGateway(d.cfg);

function ok(c: Context<any>, data: unknown, status = 200) {
  return c.json({ data, meta: { request_id: (c as any).get("rid") } }, status as any);
}

const UUID = z.string().uuid();
const DATE = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const ISO = z.string().datetime({ offset: true });
const KIND = z.enum(LIFE_KINDS as [string, ...string[]]);

export const EventBody = z
  .object({
    id: UUID,
    title: z.string().trim().min(1).max(120).optional(),
    kind: KIND.optional(),
    start_at: ISO.optional(),
    end_at: ISO.nullable().optional(),
    place: z.string().max(120).nullable().optional(),
    note: z.string().max(500).nullable().optional(),
    source: z.enum(["AI", "MANUAL", "ROUTINE", "LOG"]).optional(),
    status: z.enum(["PLANNED", "DONE", "SKIPPED"]).optional(),
    plan_id: UUID.nullable().optional(),
    locked: z.boolean().optional(),
    actual_start: ISO.nullable().optional(),
    actual_end: ISO.nullable().optional(),
    expected_version: z.number().int().positive().optional(),
  })
  .strict();
const TaskBody = z
  .object({
    id: UUID,
    title: z.string().trim().min(1).max(160).optional(),
    note: z.string().max(500).nullable().optional(),
    due_at: ISO.nullable().optional(),
    priority: z.number().int().min(1).max(3).optional(),
    estimate_min: z.number().int().min(5).max(600).optional(),
    energy: z.enum(["HIGH", "LOW", "ANY"]).optional(),
    goal_id: UUID.nullable().optional(),
    done: z.boolean().optional(),
    expected_version: z.number().int().positive().optional(),
  })
  .strict();
const HabitBody = z
  .object({
    id: UUID,
    name: z.string().trim().min(1).max(80).optional(),
    kind: KIND.optional(),
    target: z.number().int().min(1).max(100).optional(),
    period: z.enum(["DAY", "WEEK"]).optional(),
    unit: z.string().max(20).nullable().optional(),
    usual_time: z.string().regex(/^([01]\d|2[0-3]):[0-5]\d$/).nullable().optional(),
    minutes: z.number().int().min(5).max(240).optional(),
    archived: z.boolean().optional(),
  })
  .strict();
const GoalBody = z
  .object({
    id: UUID,
    title: z.string().trim().min(1).max(120).optional(),
    area: z.enum(["STUDY", "HEALTH", "CAREER", "LIFE"]).optional(),
    target_date: DATE.nullable().optional(),
    note: z.string().max(500).nullable().optional(),
    money_goal_id: UUID.nullable().optional(),
    done: z.boolean().optional(),
  })
  .strict();
const LogBody = z.object({ id: UUID, text: z.string().trim().min(1).max(500), at: ISO.optional() }).strict();

/** Strict parse that maps zod failures to VALIDATION_FAILED (400), never an unexpected error. */
function parseOr400<T>(schema: z.ZodType<T>, v: unknown): T {
  const r = schema.safeParse(v);
  if (!r.success) throw new DomainError("VALIDATION_FAILED");
  return r.data;
}
function idParam(c: Context<any>): string {
  return parseOr400(UUID, c.req.param("id"));
}

/** Deterministic uuid from a seed (a retried log creates the same event, not a second one). */
export async function seededUuid(seed: string): Promise<string> {
  const h = await sha256Hex(seed);
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-4${h.slice(13, 16)}-${((parseInt(h[16]!, 16) & 0x3) | 0x8).toString(16)}${h.slice(17, 20)}-${h.slice(20, 32)}`;
}

function vnDayRange(date: string, days = 1): { from: string; to: string } {
  const from = vnIso(date, "00:00");
  return { from, to: new Date(Date.parse(from) + days * 86_400_000).toISOString() };
}

/** AI calls from LiMa routes: at most this many per owner per hour (cost + abuse guard; the agent has its own path). */
export const LIFE_AI_PER_HOUR = 60;

async function callAi(d: LifeDeps, h: LifeHelpers, owner: string, messages: { role: string; content: string }[], maxTokens: number): Promise<unknown | null> {
  if (!d.ai) return null;
  const lg = lgOf(d);
  if (lg.rateHit && !(await lg.rateHit(owner, "life-ai", LIFE_AI_PER_HOUR, 3600))) throw new DomainError("RATE_LIMITED");
  const bytes = new TextEncoder().encode(messages.map((m) => m.content).join("\n")).length;
  const reservation = await h.reserveAi(d, owner, estimateMicro(bytes, maxTokens), "life");
  try {
    const out = await d.ai(buildRequestBody(messages, maxTokens));
    if (reservation) await d.gw.aiSettle(owner, reservation, actualMicro(out.usage)).catch(() => undefined);
    return parseModelJson(out.content);
  } catch {
    if (reservation) await d.gw.aiMarkUnknown(owner, reservation).catch(() => undefined);
    return null;
  }
}

/** Model fallback for a line the rules could not read (no time / no activity). Never throws. */
async function parseWithAi(d: LifeDeps, h: LifeHelpers, owner: string, text: string, base: ParsedLog, now: Date): Promise<ParsedLog> {
  let raw: Record<string, unknown> | null;
  try {
    raw = (await callAi(d, h, owner, parseMessages(text, vnNow(now).date), PARSE_MAX_TOKENS)) as Record<string, unknown> | null;
  } catch {
    return base; // rate-limited: keep the rule-based reading, the log is still saved
  }
  if (!raw) return base;
  const hhmm = (v: unknown) => (typeof v === "string" && /^([01]\d|2[0-3]):[0-5]\d$/.test(v) ? v : null);
  const start = hhmm(raw.start) ?? base.start;
  const end = hhmm(raw.end) ?? base.end;
  const kind = (LIFE_KINDS as string[]).includes(String(raw.kind)) ? (raw.kind as ParsedLog["kind"]) : base.kind;
  const date = typeof raw.date === "string" && /^\d{4}-\d{2}-\d{2}$/.test(raw.date) ? raw.date : base.date;
  const title = typeof raw.title === "string" && raw.title.trim() ? raw.title.trim().slice(0, 120) : base.title;
  const better = start ? { ...base, date, start, end: end ?? base.end, kind, title, confidence: 0.75 } : { ...base, kind, title };
  if (better.start && !better.end) {
    const p = parseLifeLine(`${better.start.replace(":", "h")} ${title}`, now);
    better.end = p.end;
  }
  return better;
}

/** Records one quick log: parse (rules, then AI only if unclear), create its time block, keep the line. */
export async function recordLog(d: LifeDeps, h: LifeHelpers, owner: string, body: z.infer<typeof LogBody>, now = new Date()) {
  let parsed = parseLifeLine(body.text, now);
  if (parsed.confidence < 0.6) parsed = await parseWithAi(d, h, owner, body.text, parsed, now);
  const lg = lgOf(d);
  const eventId = await seededUuid(`lima-log-event|${body.id}`);
  const ev = eventFromParsed(parsed, eventId, "LOG");
  const event = ev ? await lg.eventUpsert(owner, ev) : null;
  const log = await lg.logAdd(owner, { id: body.id, text: body.text, ...(body.at ? { at: body.at } : {}), parsed, ...(event ? { event_id: event.id } : {}) });
  // Late / longer than planned: the rest of today re-flows (best effort, never fails the log).
  const reflowed = await reflowAfterLog(d, owner, body.text, event, now).catch(() => null);
  return { log, event, parsed, reflowed };
}

export async function buildSchedule(d: LifeDeps, h: LifeHelpers, owner: string, date: string, request: string, now = new Date()) {
  const lg = lgOf(d);
  const { from, to } = vnDayRange(date);
  const past = vnDayRange(new Date(Date.parse(`${date}T00:00:00Z`) - 14 * 86_400_000).toISOString().slice(0, 10), 14);
  const [fixed, habits, tasks, recent] = await Promise.all([
    lg.events(owner, from, to),
    lg.habits(owner, vnNow(now).date).catch(() => []),
    lg.tasks(owner).catch(() => []),
    lg.events(owner, past.from, past.to).catch(() => []),
  ]);
  const live = fixed.filter((e) => e.status !== "SKIPPED");
  const raw = await callAi(d, h, owner, scheduleMessages({ date, request, fixed: live, habits, tasks, usual: usualSleep(recent) }), SCHEDULE_MAX_TOKENS);
  if (!raw) throw new DomainError("AI_UNAVAILABLE");
  const blocks = cleanBlocks(raw, live.map((e) => ({ start: vnTime(e.start_at), end: e.end_at ? vnTime(e.end_at) : null })));
  const reply = typeof (raw as { reply?: unknown }).reply === "string" ? String((raw as { reply: string }).reply).slice(0, 300) : "";
  // Proposal only: the owner confirms (POST /v1/life/events/bulk). Ids are fresh so applying twice is idempotent.
  const events = await Promise.all(
    blocks.map(async (b, i) => {
      const start = vnIso(date, b.start);
      let end = vnIso(date, b.end);
      if (Date.parse(end) <= Date.parse(start)) end = new Date(Date.parse(end) + 86_400_000).toISOString();
      return { id: await seededUuid(`lima-schedule|${owner}|${date}|${request}|${i}|${b.start}`), title: b.title, kind: b.kind, start_at: start, end_at: end, note: b.note, source: "AI", status: "PLANNED" };
    }),
  );
  return { date, reply, events, fixed: live };
}

export async function weeklyReview(d: LifeDeps, h: LifeHelpers, owner: string, weekStart: string, allowAi = true) {
  const lg = lgOf(d);
  const stats = await lg.week(owner, weekStart);
  const ai = allowAi ? cleanReview(await callAi(d, h, owner, reviewMessages(stats), REVIEW_MAX_TOKENS)) : null;
  const r = ai && ai.suggestions.length ? ai : fallbackReview(stats as Record<string, any>);
  await lg.reviewSave(owner, weekStart, stats, r.summary, r.suggestions);
  return { week_start: weekStart, stats, summary: r.summary, suggestions: r.suggestions, ai: Boolean(ai) };
}

export function registerLifeRoutes(app: Hono<any>, getDeps: (env: any) => LifeDeps, auth: (c: Context<any>, next: () => Promise<void>) => Promise<unknown>, h: LifeHelpers) {
  const owner = (c: Context<any>) => (c as any).get("owner") as string;

  app.get("/v1/life/events", auth, async (c) => {
    const q = parseOr400(z.object({ from: DATE, to: DATE }), c.req.query());
    const days = Math.round((Date.parse(`${q.to}T00:00:00Z`) - Date.parse(`${q.from}T00:00:00Z`)) / 86_400_000) + 1;
    if (days < 1 || days > 62) throw new DomainError("VALIDATION_FAILED");
    const { from, to } = vnDayRange(q.from, days);
    return ok(c, await lgOf(getDeps(c.env)).events(owner(c), from, to));
  });
  app.post("/v1/life/events", auth, async (c) => {
    const body = parseOr400(EventBody, await c.req.json().catch(() => null));
    return ok(c, await lgOf(getDeps(c.env)).eventUpsert(owner(c), body));
  });
  // Applies a schedule proposal (or several edits) in one call; each event is still an idempotent upsert.
  app.post("/v1/life/events/bulk", auth, async (c) => {
    const body = parseOr400(z.object({ events: z.array(EventBody).min(1).max(20) }).strict(), await c.req.json().catch(() => null));
    const lg = lgOf(getDeps(c.env));
    const out = [];
    for (const e of body.events) out.push(await lg.eventUpsert(owner(c), e));
    return ok(c, out);
  });
  app.delete("/v1/life/events/:id", auth, async (c) => ok(c, await lgOf(getDeps(c.env)).eventDelete(owner(c), idParam(c))));

  app.get("/v1/life/tasks", auth, async (c) => ok(c, await lgOf(getDeps(c.env)).tasks(owner(c))));
  app.post("/v1/life/tasks", auth, async (c) => {
    const body = parseOr400(TaskBody, await c.req.json().catch(() => null));
    return ok(c, await lgOf(getDeps(c.env)).taskUpsert(owner(c), body));
  });
  app.delete("/v1/life/tasks/:id", auth, async (c) => ok(c, await lgOf(getDeps(c.env)).taskDelete(owner(c), idParam(c))));

  app.get("/v1/life/habits", auth, async (c) => {
    const date = c.req.query("date") ? parseOr400(DATE, c.req.query("date")) : vnNow(new Date()).date;
    return ok(c, await lgOf(getDeps(c.env)).habits(owner(c), date));
  });
  app.post("/v1/life/habits", auth, async (c) => {
    const body = parseOr400(HabitBody, await c.req.json().catch(() => null));
    return ok(c, await lgOf(getDeps(c.env)).habitUpsert(owner(c), body));
  });
  app.post("/v1/life/habits/:id/check", auth, async (c) => {
    const id = idParam(c);
    const body = parseOr400(
      z.object({ day: DATE.optional(), delta: z.number().int().min(-100).max(100).optional(), set: z.number().int().min(0).max(1000).optional() }).strict(),
      await c.req.json().catch(() => ({})),
    );
    const day = body.day ?? vnNow(new Date()).date;
    return ok(c, await lgOf(getDeps(c.env)).habitCheck(owner(c), id, day, body.set === undefined ? (body.delta ?? 1) : null, body.set ?? null));
  });

  app.get("/v1/life/goals", auth, async (c) => ok(c, await lgOf(getDeps(c.env)).goals(owner(c))));
  app.post("/v1/life/goals", auth, async (c) => {
    const body = parseOr400(GoalBody, await c.req.json().catch(() => null));
    return ok(c, await lgOf(getDeps(c.env)).goalUpsert(owner(c), body));
  });

  // Quick log from the "Nhắn cho LiMa..." bar: rules first, AI only when unclear; creates the matching time block.
  app.post("/v1/life/log", auth, async (c) => {
    const d = getDeps(c.env);
    const body = parseOr400(LogBody, await c.req.json().catch(() => null));
    return ok(c, await recordLog(d, h, owner(c), body), 201);
  });
  // Preview only (no save, no AI): what a line would become.
  app.post("/v1/life/parse", auth, async (c) => {
    const body = parseOr400(z.object({ text: z.string().trim().min(1).max(500) }).strict(), await c.req.json().catch(() => null));
    return ok(c, parseLifeLine(body.text));
  });

  app.post("/v1/life/schedule", auth, async (c) => {
    const d = getDeps(c.env);
    const body = parseOr400(z.object({ request: z.string().trim().min(1).max(600), date: DATE.optional() }).strict(), await c.req.json().catch(() => null));
    const today = vnNow(new Date()).date;
    const date = body.date ?? today;
    return ok(c, await buildSchedule(d, h, owner(c), date, body.request));
  });

  app.get("/v1/life/review", auth, async (c) => {
    const week = c.req.query("week_start") ? parseOr400(DATE, c.req.query("week_start")) : weekStartOf(vnNow(new Date()).date);
    return ok(c, await lgOf(getDeps(c.env)).reviewGet(owner(c), weekStartOf(week)));
  });
  app.post("/v1/life/review", auth, async (c) => {
    const d = getDeps(c.env);
    const body = parseOr400(z.object({ week_start: DATE.optional() }).strict(), await c.req.json().catch(() => ({})));
    // Default: the week that just ended (Mon..Sun before this week), the usual Sunday-evening / Monday review.
    const thisWeek = weekStartOf(vnNow(new Date()).date);
    const week = body.week_start ? weekStartOf(body.week_start) : new Date(Date.parse(`${thisWeek}T00:00:00Z`) - 7 * 86_400_000).toISOString().slice(0, 10);
    return ok(c, await weeklyReview(d, h, owner(c), week));
  });

  registerLifeScheduleRoutes(app, getDeps, auth, h.getBucket ?? (() => undefined));
}
