import type { Context, Hono } from "hono";
import { z } from "zod";
import { SupabasePhase2Gateway, USAGE_CATEGORIES, healthHabitMatches, usageSummary, type Phase2Gateway } from "../modules/life/phase2";
import { vnIso } from "../modules/life/parse";
import { DomainError } from "../shared/errors";
import { lgOf, seededUuid, type LifeDeps } from "./routes-life";

// LiMa phase 2 routes (D-033), all under /v1/life/*: usage aggregates, Health Connect, mood, focus, goal clarity, energy
// inputs and the password vault. Every route: session auth (owner), strict zod bodies with size limits, owner-checked
// security-definer RPCs. The vault only ever carries opaque base64 ciphertext; nothing here can decrypt it.

export interface Phase2Deps extends LifeDeps {
  p2?: Phase2Gateway;
}
export const p2Of = (d: Phase2Deps): Phase2Gateway => d.p2 ?? new SupabasePhase2Gateway(d.cfg);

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
const HHMM = z.string().regex(/^([01]\d|2[0-3]):[0-5]\d$/);
const B64 = (max: number) => z.string().min(16).max(max).regex(/^[A-Za-z0-9+/_=-]+$/);
const CAT = z.enum(USAGE_CATEGORIES);

const UsageDayBody = z
  .object({
    day: DATE,
    minutes: z.record(CAT, z.number().int().min(0).max(1440)),
    top_apps: z
      .array(z.object({ label: z.string().trim().min(1).max(40), category: CAT, minutes: z.number().int().min(0).max(1440), peak_hour: z.number().int().min(0).max(23).nullable().optional() }).strict())
      .max(8),
    total_min: z.number().int().min(0).max(1440),
    unlocks: z.number().int().min(0).max(2000),
    late_night_min: z.number().int().min(0).max(1440),
    first_use: HHMM.nullable(),
    last_use: HHMM.nullable(),
  })
  .strict();
const UsageBody = z.object({ days: z.array(UsageDayBody).min(1).max(14) }).strict();

const HealthSession = z
  .object({ type: z.enum(["SLEEP", "EXERCISE"]), start: ISO, end: ISO, title: z.string().trim().min(1).max(60).optional() })
  .strict()
  .refine((s) => Date.parse(s.end) > Date.parse(s.start) && Date.parse(s.end) - Date.parse(s.start) <= 16 * 3_600_000);
const HealthBody = z
  .object({
    day: DATE,
    steps: z.number().int().min(0).max(200_000),
    sleep_min: z.number().int().min(0).max(1440),
    sleep_start: ISO.nullable().optional(),
    sleep_end: ISO.nullable().optional(),
    exercise_min: z.number().int().min(0).max(1440),
    sessions: z.array(HealthSession).max(12).default([]),
    auto_habits: z.boolean().default(true),
  })
  .strict();

const MoodBody = z.object({ id: UUID, mood: z.number().int().min(1).max(5), at: ISO.optional(), source: z.enum(["APP", "WIDGET", "JOURNAL"]).optional() }).strict();
const FocusBody = z
  .object({
    id: UUID,
    label: z.string().trim().max(120).nullable().optional(),
    task_id: UUID.nullable().optional(),
    started_at: ISO,
    ended_at: ISO.nullable().optional(),
    planned_min: z.number().int().min(5).max(240).optional(),
    actual_min: z.number().int().min(0).max(600).nullable().optional(),
    distractions: z.number().int().min(0).max(200).optional(),
  })
  .strict();
const ClarityBody = z.object({ why: z.string().trim().max(300).nullable(), next_step: z.string().trim().max(160).nullable() }).strict();

const VaultKeyBody = z
  .object({
    kdf: z.literal("ARGON2ID"),
    kdf_params: z.object({ m: z.number().int().min(19_456).max(1_048_576), t: z.number().int().min(2).max(20), p: z.number().int().min(1).max(8) }).strict(),
    salt: B64(200),
    wrapped_key: B64(400),
    wrapped_key_recovery: B64(400),
    recovery_salt: B64(200),
    verifier: B64(400),
    alg: z.literal("AES-256-GCM").optional(),
    expected_version: z.number().int().positive().optional(),
  })
  .strict();
const VaultItemBody = z.object({ id: UUID, ciphertext: B64(65_536), expected_version: z.number().int().positive().optional() }).strict();

const VAULT_WRITES_PER_HOUR = 300;
const VAULT_KEY_WRITES_PER_HOUR = 10;
const P2_WRITES_PER_HOUR = 600;

/** "HH:MM" in Vietnam time for an ISO instant. */
export function vnClock(iso: string): string {
  const d = new Date(Date.parse(iso) + 7 * 3_600_000);
  return `${String(d.getUTCHours()).padStart(2, "0")}:${String(d.getUTCMinutes()).padStart(2, "0")}`;
}

export function registerLifePhase2Routes(app: Hono<any>, getDeps: (env: any) => Phase2Deps, auth: (c: Context<any>, next: () => Promise<void>) => Promise<unknown>) {
  const owner = (c: Context<any>) => (c as any).get("owner") as string;
  const limit = async (c: Context<any>, bucket: string, n: number) => {
    const lg = lgOf(getDeps(c.env));
    if (lg.rateHit && !(await lg.rateHit(owner(c), bucket, n, 3600))) throw new DomainError("RATE_LIMITED");
  };
  const range = (c: Context<any>, maxDays: number) => {
    const q = parseOr400(z.object({ from: DATE, to: DATE }), c.req.query());
    const days = Math.round((Date.parse(`${q.to}T00:00:00Z`) - Date.parse(`${q.from}T00:00:00Z`)) / 86_400_000) + 1;
    if (days < 1 || days > maxDays) throw new DomainError("VALIDATION_FAILED");
    return { ...q, days, fromTs: vnIso(q.from, "00:00"), toTs: new Date(Date.parse(vnIso(q.to, "00:00")) + 86_400_000).toISOString() };
  };

  // ---- phone usage: aggregates only (per category minutes, ≤8 well-known apps, unlocks, late-night minutes)
  app.put("/v1/life/usage", auth, async (c) => {
    const body = parseOr400(UsageBody, await c.req.json().catch(() => null));
    await limit(c, "life-p2", P2_WRITES_PER_HOUR);
    const p2 = p2Of(getDeps(c.env));
    for (const d of body.days) await p2.usagePut(owner(c), d);
    return ok(c, { saved: body.days.length });
  });
  app.get("/v1/life/usage", auth, async (c) => {
    const r = range(c, 400);
    const days = await p2Of(getDeps(c.env)).usage(owner(c), r.from, r.to);
    return ok(c, { days, summary: usageSummary(days) });
  });
  app.delete("/v1/life/usage", auth, async (c) => ok(c, await p2Of(getDeps(c.env)).usageClear(owner(c))));

  // ---- Health Connect: daily totals, sleep / exercise sessions as actual blocks, habit auto-complete
  app.post("/v1/life/health", auth, async (c) => {
    const body = parseOr400(HealthBody, await c.req.json().catch(() => null));
    await limit(c, "life-p2", P2_WRITES_PER_HOUR);
    const d = getDeps(c.env);
    const p2 = p2Of(d);
    const lg = lgOf(d);
    const me = owner(c);
    await p2.healthPut(me, { day: body.day, steps: body.steps, sleep_min: body.sleep_min, sleep_start: body.sleep_start ?? null, sleep_end: body.sleep_end ?? null, exercise_min: body.exercise_min });
    const events = [];
    for (const s of body.sessions ?? []) {
      const id = await seededUuid(`health:${me}:${s.type}:${s.start}`);
      events.push(
        await lg.eventUpsert(me, {
          id,
          title: s.title ?? (s.type === "SLEEP" ? "Ngủ" : "Vận động"),
          kind: s.type === "SLEEP" ? "SLEEP" : "SPORT",
          start_at: s.start,
          end_at: s.end,
          source: "HEALTH",
          status: "DONE",
          actual_start: s.start,
          actual_end: s.end,
        }),
      );
    }
    const done: { habit_id: string; set: number; why: string }[] = [];
    if (body.auto_habits) {
      const habits = await lg.habits(me, body.day);
      const matches = healthHabitMatches(habits, {
        steps: body.steps,
        sleep_min: body.sleep_min,
        sleep_start_local: body.sleep_start ? vnClock(body.sleep_start) : null,
        exercise_min: body.exercise_min,
      });
      for (const m of matches) {
        await lg.habitCheck(me, m.habit_id, body.day, null, m.set);
        done.push(m);
      }
    }
    return ok(c, { day: body.day, events: events.length, habits_done: done });
  });
  app.get("/v1/life/health", auth, async (c) => {
    const r = range(c, 400);
    return ok(c, await p2Of(getDeps(c.env)).health(owner(c), r.from, r.to));
  });

  // ---- mood check-in (value only; the journal text stays end-to-end encrypted elsewhere)
  app.post("/v1/life/mood", auth, async (c) => {
    const body = parseOr400(MoodBody, await c.req.json().catch(() => null));
    await limit(c, "life-p2", P2_WRITES_PER_HOUR);
    return ok(c, await p2Of(getDeps(c.env)).moodAdd(owner(c), body));
  });
  app.get("/v1/life/mood", auth, async (c) => {
    const r = range(c, 92);
    return ok(c, await p2Of(getDeps(c.env)).moods(owner(c), r.fromTs, r.toTs));
  });

  // ---- focus sessions
  app.post("/v1/life/focus", auth, async (c) => {
    const body = parseOr400(FocusBody, await c.req.json().catch(() => null));
    if (body.ended_at && Date.parse(body.ended_at) < Date.parse(body.started_at)) throw new DomainError("VALIDATION_FAILED");
    await limit(c, "life-p2", P2_WRITES_PER_HOUR);
    return ok(c, await p2Of(getDeps(c.env)).focusPut(owner(c), body));
  });
  app.get("/v1/life/focus", auth, async (c) => {
    const r = range(c, 92);
    return ok(c, await p2Of(getDeps(c.env)).focusList(owner(c), r.fromTs, r.toTs));
  });

  // ---- goal clarity (why it matters, next small step)
  app.get("/v1/life/goals/clarity", auth, async (c) => ok(c, await p2Of(getDeps(c.env)).goalClarityList(owner(c))));
  app.post("/v1/life/goals/:id/clarity", auth, async (c) => {
    const id = parseOr400(UUID, c.req.param("id"));
    const body = parseOr400(ClarityBody, await c.req.json().catch(() => null));
    return ok(c, await p2Of(getDeps(c.env)).goalClarity(owner(c), id, body.why, body.next_step));
  });

  // ---- energy model inputs (the model runs on the phone)
  app.get("/v1/life/energy", auth, async (c) => {
    const q = parseOr400(z.object({ date: DATE }).strict(), c.req.query());
    return ok(c, await p2Of(getDeps(c.env)).energyInputs(owner(c), q.date));
  });

  // ---- password vault: zero-knowledge, ciphertext only
  app.get("/v1/life/vault/key", auth, async (c) => ok(c, await p2Of(getDeps(c.env)).vaultKeyGet(owner(c))));
  app.put("/v1/life/vault/key", auth, async (c) => {
    const body = parseOr400(VaultKeyBody, await c.req.json().catch(() => null));
    await limit(c, "life-vault-key", VAULT_KEY_WRITES_PER_HOUR);
    return ok(c, await p2Of(getDeps(c.env)).vaultKeyPut(owner(c), body));
  });
  app.get("/v1/life/vault/items", auth, async (c) => {
    const q = parseOr400(z.object({ since: ISO.optional() }).strict(), c.req.query());
    return ok(c, await p2Of(getDeps(c.env)).vaultItems(owner(c), q.since ?? null));
  });
  app.put("/v1/life/vault/items", auth, async (c) => {
    const body = parseOr400(VaultItemBody, await c.req.json().catch(() => null));
    await limit(c, "life-vault", VAULT_WRITES_PER_HOUR);
    return ok(c, await p2Of(getDeps(c.env)).vaultItemPut(owner(c), body));
  });
  app.delete("/v1/life/vault/items/:id", auth, async (c) => {
    const id = parseOr400(UUID, c.req.param("id"));
    await limit(c, "life-vault", VAULT_WRITES_PER_HOUR);
    return ok(c, await p2Of(getDeps(c.env)).vaultItemDelete(owner(c), id));
  });
}
