import type { Context, Hono } from "hono";
import { z } from "zod";
import type { AttachmentBucket } from "./routes-attachments";
import { availability, buildAgenda, densityByDay, parseWhen, rangeSummary, type AgendaInputs } from "../modules/life/agenda";
import {
  addDays,
  defaultTemplates,
  delayFrom,
  generateDay,
  learnTemplates,
  minOf,
  reflowDay,
  reminderSchedule,
  toMin,
  type DayPlan,
  type EventIn,
  type SettingsIn,
  type TemplateIn,
} from "../modules/life/engine";
import { fold, vnNow } from "../modules/life/parse";
import { SupabaseMemoriesGateway, type MemoriesGateway } from "../modules/life/memories";
import { DomainError } from "../shared/errors";
import { lgOf, type LifeDeps } from "./routes-life";

// LiMa schedule engine routes (D-029): every day is generated from its template + recurring rules + one-off events +
// habits + tasks (on read when missing/stale, the evening before at 21:30 and refreshed at 04:30), conflicts come
// with one-tap proposals, late logs re-flow the rest of the day, unfinished tasks carry over. Agenda for any range is
// expanded on demand. Private journal (ciphertext only) and check-ins.

const UUID = z.string().uuid();
const DATE = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const HHMM = z.string().regex(/^([01]\d|2[0-3]):[0-5]\d$/);
const KIND = z.enum(["WORK", "STUDY", "MEAL", "COMMUTE", "REST", "SPORT", "SLEEP", "SOCIAL", "OTHER"]);
const B64 = z.string().regex(/^[A-Za-z0-9+/_=-]+$/);
const ISO = z.string().datetime({ offset: true });

function ok(c: Context<any>, data: unknown, status = 200) {
  return c.json({ data, meta: { request_id: (c as any).get("rid") } }, status as any);
}
function parseOr400<T>(schema: z.ZodType<T>, v: unknown): T {
  const r = schema.safeParse(v);
  if (!r.success) throw new DomainError("VALIDATION_FAILED");
  return r.data;
}
const today = (now = new Date()) => vnNow(now).date;
const vnMinutesNow = (now = new Date()) => vnNow(now).minutes;

// ---------------------------------------------------------------- day materialisation
export interface DayView extends Omit<DayPlan, "events"> {
  events: EventIn[];
  habits: unknown[];
  tasks: unknown[];
  reminders: ReturnType<typeof reminderSchedule>;
  settings: SettingsIn;
  generated: boolean;
}

/** Seeds the default templates the first time (owner edits them later). */
async function ensureTemplates(d: LifeDeps, owner: string, inputs: Record<string, any>): Promise<TemplateIn[]> {
  const tpls = (inputs.templates ?? []) as TemplateIn[];
  if (tpls.length) return tpls;
  const lg = lgOf(d);
  const out: TemplateIn[] = [];
  for (const t of defaultTemplates(owner)) out.push((await lg.templateUpsert(owner, t as unknown as Record<string, unknown>)) as TemplateIn);
  return out;
}

/** Should the day be (re)generated now? Missing, edited, or generated before this morning's refresh. */
function stale(day: string, mat: { generated_at: string; dirty: boolean } | null, now: Date): boolean {
  if (!mat || mat.dirty) return true;
  if (day === today(now)) {
    const refresh = Date.parse(`${day}T04:30:00+07:00`);
    return now.getTime() >= refresh && Date.parse(mat.generated_at) < refresh;
  }
  return false;
}

export async function ensureDay(d: LifeDeps, owner: string, day: string, now = new Date(), force = false): Promise<DayView> {
  const lg = lgOf(d);
  let inputs = await lg.dayInputs(owner, day);
  const templates = await ensureTemplates(d, owner, inputs);
  const settings = inputs.settings as SettingsIn;
  const canGenerate = day >= addDays(today(now), -1) && settings.auto_generate !== false;
  let plan: DayPlan | null = null;
  if (canGenerate && (force || stale(day, inputs.materialised ?? null, now))) {
    plan = generateDay({ day, owner, now, templates, recurring: inputs.recurring, events: inputs.events, tasks: inputs.tasks, habits: inputs.habits, plans: inputs.plans });
    await lg.daySave(owner, day, plan.events, plan.places, now.toISOString());
    inputs = await lg.dayInputs(owner, day);
  }
  // Without a fresh generation, compute the derived parts (conflicts, free slots) from what is stored, no writes.
  const view = plan ?? generateDay({ day, owner, now, templates, recurring: [], events: inputs.events, tasks: [], habits: [], plans: [] });
  const dayEvents = (inputs.events as EventIn[]).filter((e) => minOf(day, e.end_at ?? e.start_at) > 0 && minOf(day, e.start_at) < 1440);
  return {
    day, template: view.template, places: plan?.places ?? [], unplaced: plan?.unplaced ?? [], conflicts: plan?.conflicts ?? [],
    free: view.free, wake: view.wake, sleep: view.sleep, events: dayEvents, habits: inputs.habits, tasks: inputs.tasks,
    reminders: reminderSchedule(day, dayEvents, settings, view.wake, now), settings, generated: Boolean(plan),
  };
}

/** Re-flows the movable blocks of `day` after a late / longer block (from..until minutes) and saves the moves. */
export async function reflow(d: LifeDeps, owner: string, day: string, fromMin: number, untilMin: number) {
  const lg = lgOf(d);
  const inputs = await lg.dayInputs(owner, day);
  const evs = (inputs.events as EventIn[]).filter((e) => minOf(day, e.start_at) >= 0 && minOf(day, e.start_at) < 1440);
  const sleep = evs.find((e) => e.kind === "SLEEP" && minOf(day, e.start_at) > 12 * 60);
  const r = reflowDay(day, evs, fromMin, untilMin, sleep ? minOf(day, sleep.start_at) : 23 * 60);
  for (const m of r.moves) await lg.eventUpsert(owner, { id: m.id, start_at: m.start_at, end_at: m.end_at, locked: false });
  for (const x of r.dropped) await lg.eventUpsert(owner, { id: x.id, status: "SKIPPED", note: "Không còn chỗ hôm nay - sẽ chuyển sang ngày mai", locked: false });
  return r;
}

/** After a quick log: "muộn 30 phút" shifts the rest of today; a logged block running into planned ones re-flows them. */
export async function reflowAfterLog(d: LifeDeps, owner: string, text: string, event: { start_at: string; end_at: string | null } | null, now = new Date()) {
  const day = today(now);
  const delay = delayFrom(text, fold(text));
  const nowMin = vnMinutesNow(now);
  if (delay) return reflow(d, owner, day, nowMin, nowMin + delay);
  if (!event?.end_at) return null;
  const s = minOf(day, event.start_at);
  const e = minOf(day, event.end_at);
  if (e <= nowMin - 5 || s >= 1440 || e <= 0) return null; // history only
  return reflow(d, owner, day, Math.max(0, s), e);
}

// ---------------------------------------------------------------- agenda
export async function agenda(d: LifeDeps, owner: string, from: string, to: string) {
  const inp = (await lgOf(d).agendaInputs(owner, from, to)) as AgendaInputs;
  const items = buildAgenda(from, to, inp);
  return { from, to, items, density: densityByDay(items) };
}

/** "thứ 5 có bận không?" / "tháng sau có việc gì?" → deterministic answer data (no AI). */
export async function answerWhen(d: LifeDeps, owner: string, text: string, now = new Date()) {
  const when = parseWhen(text, today(now));
  if (!when) return null;
  const { items } = await agenda(d, owner, when.from, when.to);
  const days = Math.round((Date.parse(`${when.to}T00:00:00Z`) - Date.parse(`${when.from}T00:00:00Z`)) / 86_400_000) + 1;
  return days <= 3 ? { kind: "AVAILABILITY" as const, ...availability(when, items) } : { kind: "SUMMARY" as const, ...rangeSummary(when, items) };
}

// ---------------------------------------------------------------- cron: evening generation + carry, morning refresh
export async function runLifeSweep(d: LifeDeps, now = new Date()): Promise<{ carried: number; generated: string[] } | null> {
  try {
    const owner = await d.gw.getOwnerId();
    if (!owner) return null;
    const lg = lgOf(d);
    const { date, minutes } = vnNow(now);
    const out = { carried: 0, generated: [] as string[] };
    if (minutes >= toMin("21:30") && minutes < toMin("21:45")) {
      out.carried = (await lg.carry(owner, date)).carried;
      await ensureDay(d, owner, addDays(date, 1), now, true);
      out.generated.push(addDays(date, 1));
    } else if (minutes >= toMin("04:30") && minutes < toMin("04:45")) {
      out.carried = (await lg.carry(owner, addDays(date, -1))).carried; // missed evening run (phone off, cron gap)
      await ensureDay(d, owner, date, now, true);
      out.generated.push(date);
    }
    return out;
  } catch (e) {
    console.log(JSON.stringify({ op: "life_sweep", outcome: "error", detail: String(e).slice(0, 160) }));
    return null;
  }
}

// ---------------------------------------------------------------- schemas
const TemplateBody = z
  .object({
    id: UUID,
    name: z.string().trim().min(1).max(60).optional(),
    days: z.array(z.number().int().min(1).max(7)).min(1).max(7).optional(),
    active: z.boolean().optional(),
    blocks: z
      .array(z.object({ id: UUID.optional(), title: z.string().trim().min(1).max(80), kind: KIND, start: HHMM, end: HHMM, flexible: z.boolean().optional() }).strict())
      .max(30)
      .optional(),
  })
  .strict();
const RecurringBody = z
  .object({
    id: UUID,
    title: z.string().trim().min(1).max(120).optional(),
    kind: KIND.optional(),
    days: z.array(z.number().int().min(1).max(7)).min(1).max(7).optional(),
    start: HHMM.optional(),
    end: HHMM.optional(),
    interval_weeks: z.number().int().min(1).max(8).optional(),
    start_date: DATE.optional(),
    until: DATE.nullable().optional(),
    place: z.string().max(120).nullable().optional(),
    active: z.boolean().optional(),
  })
  .strict();
const SettingsBody = z
  .object({ lead_min: z.number().int().min(0).max(120).optional(), brief_time: HHMM.nullable().optional(), checkin_time: HHMM.optional(), auto_generate: z.boolean().optional() })
  .strict();
// Journal: ciphertext only. Any plaintext field (text, mood, place...) is rejected by .strict().
const JournalBody = z
  .object({
    id: UUID,
    day: DATE,
    ciphertext: B64.min(24).max(400_000),
    alg: z.enum(["AES-256-GCM", "XCHACHA20-POLY1305"]).optional(),
    key_version: z.number().int().min(1).max(1000).optional(),
    photo_keys: z.array(z.string().regex(/^lf\/journal\/[0-9a-f-]{36}\/[0-9a-f-]{36}\/[0-9a-f-]{36}\.bin$/)).max(10).optional(),
    expected_version: z.number().int().positive().optional(),
  })
  .strict();
const JournalKeyBody = z
  .object({
    kdf: z.enum(["PBKDF2-SHA256", "ARGON2ID"]),
    kdf_params: z.record(z.union([z.number(), z.string()])),
    salt: B64.min(16).max(200),
    wrapped_key: B64.min(40).max(400),
    wrapped_key_recovery: B64.min(40).max(400),
    recovery_salt: B64.min(16).max(200),
    verifier: B64.min(20).max(400),
    alg: z.enum(["AES-256-GCM", "XCHACHA20-POLY1305"]).optional(),
    expected_version: z.number().int().positive().optional(),
  })
  .strict();
const CheckinBody = z
  .object({
    id: UUID,
    at: ISO.optional(),
    lat: z.number().min(-90).max(90),
    lon: z.number().min(-180).max(180),
    precise: z.boolean().optional(),
    place_name: z.string().max(160).nullable().optional(),
    place_type: z.string().max(40).nullable().optional(),
    note: z.string().max(300).nullable().optional(),
  })
  .strict();

export const MAX_JOURNAL_PHOTO = 8 * 1024 * 1024;

export function registerLifeScheduleRoutes(
  app: Hono<any>,
  getDeps: (env: any) => LifeDeps,
  auth: (c: Context<any>, next: () => Promise<void>) => Promise<unknown>,
  getBucket: (env: any) => AttachmentBucket | undefined,
) {
  const owner = (c: Context<any>) => (c as any).get("owner") as string;
  const dateQ = (c: Context<any>, k = "date") => (c.req.query(k) ? parseOr400(DATE, c.req.query(k)) : today());

  // The whole day (24 h, generated when missing/stale): blocks, free slots, conflicts with one-tap proposals,
  // unplaced tasks, habits, open tasks and the local reminder schedule for the app.
  app.get("/v1/life/day", auth, async (c) => ok(c, await ensureDay(getDeps(c.env), owner(c), dateQ(c))));
  app.post("/v1/life/day/generate", auth, async (c) => {
    const body = parseOr400(z.object({ date: DATE.optional() }).strict(), await c.req.json().catch(() => ({})));
    return ok(c, await ensureDay(getDeps(c.env), owner(c), body.date ?? today(), new Date(), true));
  });
  app.post("/v1/life/reflow", auth, async (c) => {
    const body = parseOr400(
      z.object({ date: DATE.optional(), delay_min: z.number().int().min(1).max(600).optional(), from: HHMM.optional(), until: HHMM.optional() }).strict(),
      await c.req.json().catch(() => ({})),
    );
    const day = body.date ?? today();
    const from = body.from ? toMin(body.from) : vnMinutesNow();
    const until = body.until ? toMin(body.until) : body.delay_min ? from + body.delay_min : null;
    if (until === null || until <= from) throw new DomainError("VALIDATION_FAILED");
    return ok(c, await reflow(getDeps(c.env), owner(c), day, from, until));
  });
  app.post("/v1/life/carry", auth, async (c) => {
    const body = parseOr400(z.object({ date: DATE.optional() }).strict(), await c.req.json().catch(() => ({})));
    return ok(c, await lgOf(getDeps(c.env)).carry(owner(c), body.date ?? today()));
  });

  app.get("/v1/life/templates", auth, async (c) => ok(c, await lgOf(getDeps(c.env)).templates(owner(c))));
  app.post("/v1/life/templates", auth, async (c) => {
    const body = parseOr400(TemplateBody, await c.req.json().catch(() => null));
    return ok(c, await lgOf(getDeps(c.env)).templateUpsert(owner(c), body));
  });
  app.delete("/v1/life/templates/:id", auth, async (c) => ok(c, await lgOf(getDeps(c.env)).templateDelete(owner(c), parseOr400(UUID, c.req.param("id")))));
  // Suggestions from the last 4 weeks of real sleep / meal times (owner applies with one tap).
  app.post("/v1/life/templates/learn", auth, async (c) => {
    const d = getDeps(c.env);
    const lg = lgOf(d);
    const t = today();
    const from = new Date(`${addDays(t, -28)}T00:00:00+07:00`).toISOString();
    const to = new Date(`${t}T00:00:00+07:00`).toISOString();
    const [templates, history] = await Promise.all([lg.templates(owner(c)), lg.events(owner(c), from, to)]);
    return ok(c, learnTemplates(templates as TemplateIn[], history as EventIn[]));
  });

  app.get("/v1/life/recurring", auth, async (c) => ok(c, await lgOf(getDeps(c.env)).recurrings(owner(c))));
  app.post("/v1/life/recurring", auth, async (c) => {
    const body = parseOr400(RecurringBody, await c.req.json().catch(() => null));
    return ok(c, await lgOf(getDeps(c.env)).recurringUpsert(owner(c), body));
  });
  app.delete("/v1/life/recurring/:id", auth, async (c) => ok(c, await lgOf(getDeps(c.env)).recurringDelete(owner(c), parseOr400(UUID, c.req.param("id")))));

  app.get("/v1/life/settings", auth, async (c) => ok(c, await lgOf(getDeps(c.env)).settings(owner(c), {})));
  app.post("/v1/life/settings", auth, async (c) => {
    const body = parseOr400(SettingsBody, await c.req.json().catch(() => null));
    return ok(c, await lgOf(getDeps(c.env)).settings(owner(c), body));
  });
  // LiMa-only app preferences (theme, lock, notification choices): separate from MoMa's settings.
  app.get("/v1/life/prefs", auth, async (c) => ok(c, await lgOf(getDeps(c.env)).prefs(owner(c), {})));
  app.post("/v1/life/prefs", auth, async (c) => {
    const body = parseOr400(z.record(z.union([z.string().max(200), z.number(), z.boolean(), z.null()])), await c.req.json().catch(() => null));
    if (Object.keys(body).length > 40) throw new DomainError("VALIDATION_FAILED");
    return ok(c, await lgOf(getDeps(c.env)).prefs(owner(c), body));
  });

  // Any range up to ~1 year: merged items + per-day density for the month grid.
  app.get("/v1/life/agenda", auth, async (c) => {
    const q = parseOr400(z.object({ from: DATE, to: DATE }), c.req.query());
    const days = (Date.parse(`${q.to}T00:00:00Z`) - Date.parse(`${q.from}T00:00:00Z`)) / 86_400_000;
    if (days < 0 || days > 400) throw new DomainError("VALIDATION_FAILED");
    return ok(c, await agenda(getDeps(c.env), owner(c), q.from, q.to));
  });
  app.post("/v1/life/availability", auth, async (c) => {
    const body = parseOr400(z.object({ text: z.string().trim().min(2).max(200) }).strict(), await c.req.json().catch(() => null));
    const r = await answerWhen(getDeps(c.env), owner(c), body.text);
    if (!r) throw new DomainError("VALIDATION_FAILED");
    return ok(c, r);
  });
  app.get("/v1/life/search", auth, async (c) => {
    const q = parseOr400(z.string().trim().min(2).max(80), c.req.query("q"));
    return ok(c, await lgOf(getDeps(c.env)).search(owner(c), q));
  });

  // ---- private journal: ciphertext only
  app.get("/v1/life/journal/key", auth, async (c) => ok(c, await lgOf(getDeps(c.env)).journalKeyGet(owner(c))));
  app.put("/v1/life/journal/key", auth, async (c) => {
    const body = parseOr400(JournalKeyBody, await c.req.json().catch(() => null));
    return ok(c, await lgOf(getDeps(c.env)).journalKeyPut(owner(c), body));
  });
  app.post("/v1/life/journal", auth, async (c) => {
    const body = parseOr400(JournalBody, await c.req.json().catch(() => null));
    for (const k of body.photo_keys ?? []) if (!k.startsWith(`lf/journal/${owner(c)}/${body.id}/`)) throw new DomainError("VALIDATION_FAILED");
    return ok(c, await lgOf(getDeps(c.env)).journalPut(owner(c), body));
  });
  app.get("/v1/life/journal", auth, async (c) => {
    const q = parseOr400(z.object({ from: DATE, to: DATE }), c.req.query());
    return ok(c, await lgOf(getDeps(c.env)).journalList(owner(c), q.from, q.to));
  });
  app.delete("/v1/life/journal/:id", auth, async (c) => {
    const r = await lgOf(getDeps(c.env)).journalDelete(owner(c), parseOr400(UUID, c.req.param("id")));
    const bucket = getBucket(c.env);
    if (bucket) for (const k of r.photo_keys ?? []) await bucket.delete(k).catch(() => undefined);
    return ok(c, { deleted: r.deleted });
  });
  // Encrypted photo bytes (sealed on the device): stored as-is under lf/journal/<owner>/<entry>/<uuid>.bin.
  app.post("/v1/life/journal/:id/photos", auth, async (c) => {
    const id = parseOr400(UUID, c.req.param("id"));
    const bucket = getBucket(c.env);
    if (!bucket) throw new DomainError("STORAGE_UNAVAILABLE");
    const buf = await c.req.arrayBuffer();
    if (buf.byteLength < 28) throw new DomainError("VALIDATION_FAILED");
    if (buf.byteLength > MAX_JOURNAL_PHOTO) throw new DomainError("ATTACHMENT_TOO_LARGE");
    const key = `lf/journal/${owner(c)}/${id}/${crypto.randomUUID()}.bin`;
    await bucket.put(key, buf, { httpMetadata: { contentType: "application/octet-stream" } });
    return ok(c, { key, size: buf.byteLength }, 201);
  });
  app.get("/v1/life/journal/photo", auth, async (c) => {
    const key = parseOr400(z.string().regex(/^lf\/journal\/[0-9a-f-]{36}\/[0-9a-f-]{36}\/[0-9a-f-]{36}\.bin$/), c.req.query("key"));
    if (!key.startsWith(`lf/journal/${owner(c)}/`)) throw new DomainError("NOT_FOUND");
    const obj = await getBucket(c.env)?.get(key);
    if (!obj) throw new DomainError("NOT_FOUND");
    return new Response(obj.body, { headers: { "content-type": "application/octet-stream", "cache-control": "private, max-age=31536000, immutable" } });
  });

  // ---- check-ins (coordinates rounded to ~100 m unless precise=true)
  app.post("/v1/life/checkins", auth, async (c) => {
    const body = parseOr400(CheckinBody, await c.req.json().catch(() => null));
    const d = getDeps(c.env);
    const r = await lgOf(d).checkinAdd(owner(c), body);
    // D-035: the place list updates right away (bounded sync; the nightly maintenance catches anything missed).
    await ((d as { memg?: MemoriesGateway }).memg ?? new SupabaseMemoriesGateway(d.cfg)).sync(owner(c)).catch(() => undefined);
    return ok(c, r, 201);
  });
  app.get("/v1/life/checkins", auth, async (c) => {
    const day = dateQ(c);
    const from = new Date(`${day}T00:00:00+07:00`).toISOString();
    return ok(c, await lgOf(getDeps(c.env)).checkins(owner(c), from, new Date(Date.parse(from) + 86_400_000).toISOString()));
  });
  app.delete("/v1/life/checkins/:id", auth, async (c) => ok(c, await lgOf(getDeps(c.env)).checkinDelete(owner(c), parseOr400(UUID, c.req.param("id")))));
}
