import type { Context, Hono } from "hono";
import { z } from "zod";
import type { Config } from "../bootstrap/config";
import type { CommandContext, FinanceGateway } from "../modules/ledger/ports";
import { THINKING_EXTRA_TOKENS, actualMicro, callJson, estimateMicro, needsThinking, type ProviderCall } from "../modules/ai/assistant";
import type { MemoryGateway } from "../modules/ai/memory-gateway";
import { SupabaseRemindersGateway, type RemindersGateway } from "../modules/reminders/gateway";
import { ReminderSettingsPatch, resolveSettings, type ReminderSettings } from "../modules/reminders/settings";
import { SupabaseLifeGateway, type LifeGateway } from "../modules/life/gateway";
import { SupabasePhase2Gateway, type Phase2Gateway } from "../modules/life/phase2";
import { CONFIRM_AMOUNT, MEALS, OPEN_SCREENS, companionNow, mealDue, type CompanionAction, type CompanionInput, type CompanionNow, type QuickReply } from "../modules/companion/engine";
import { crisisCard, detectCrisis } from "../modules/companion/crisis";
import { CHAT_MAX_HISTORY, CHAT_MAX_HISTORY_CHARS, CHAT_MAX_INPUT, CHAT_MAX_OUTPUT_TOKENS, buildChatMessages, parseChatReply, ventMemoryKey, type ChatMode } from "../modules/companion/chat";
import type { CompanionState } from "../modules/companion/persona";
import { citationOf, retrieve } from "../modules/knowledge/retrieve";
import { PACK } from "../knowledge/pack.generated";
import { formatVnd } from "../shared/money";
import { DomainError } from "../shared/errors";
import { agentMemory, background, mgOf } from "./routes-memory";
import { recordRoutine, routineFor } from "./routes-agent";

// Bơ, the companion shared by MoMa and LiMa (D-036), all under /v1/companion/*. Owner session + device like every
// route; rate limited per owner (security.ts). GET /now and POST /reply never call the AI. POST /chat calls DeepSeek
// once per message, after the deterministic crisis check. Nothing here logs the owner's text.

export interface CompanionDeps {
  cfg: Config;
  gw: FinanceGateway;
  ai?: ProviderCall;
  mg?: MemoryGateway;
  rg?: RemindersGateway;
  lg?: LifeGateway;
  p2?: Phase2Gateway;
}

export interface CompanionHelpers {
  reserveAi(d: any, owner: string, est: number, feature?: string): Promise<string | null>;
  needDevice(c: Context<any>): string;
}

const rgOf = (d: CompanionDeps) => d.rg ?? new SupabaseRemindersGateway(d.cfg);
const lgOf = (d: CompanionDeps) => d.lg ?? new SupabaseLifeGateway(d.cfg);
const p2Of = (d: CompanionDeps) => d.p2 ?? new SupabasePhase2Gateway(d.cfg);

function ok(c: Context<any>, data: unknown, headers: Record<string, string> = {}) {
  for (const [k, v] of Object.entries(headers)) c.header(k, v);
  return c.json({ data, meta: { request_id: (c as any).get("rid") } });
}
function parseOr400<T>(schema: z.ZodType<T, z.ZodTypeDef, unknown>, v: unknown): T {
  const r = schema.safeParse(v);
  if (!r.success) throw new DomainError("VALIDATION_FAILED");
  return r.data;
}
const ownerOf = (c: Context<any>) => (c as any).get("owner") as string;

const APP = z.enum(["moma", "lima"]);
/** /now also accepts "all": the single Bơ widget that speaks for both apps. */
const NOW_APP = z.enum(["moma", "lima", "all"]);
const MEAL = z.enum(MEALS as [string, ...string[]]) as z.ZodType<"breakfast" | "lunch" | "dinner">;

export const ActionSchema: z.ZodType<CompanionAction> = z.discriminatedUnion("type", [
  z.object({ type: z.literal("open"), screen: z.enum(OPEN_SCREENS), meal: MEAL.optional() }).strict(),
  z.object({ type: z.literal("chat"), prefill: z.string().max(200) }).strict(),
  z.object({ type: z.literal("vent") }).strict(),
  z.object({ type: z.literal("dismiss") }).strict(),
  z.object({ type: z.literal("mood_log"), mood: z.union([z.literal(1), z.literal(2), z.literal(3), z.literal(4), z.literal(5)]) }).strict(),
  z.object({ type: z.literal("meal_skip"), meal: MEAL }).strict(),
  z.object({ type: z.literal("habit_check"), habit_id: z.string().uuid() }).strict(),
  z.object({ type: z.literal("routine_record"), meal: MEAL, key: z.string().min(1).max(60) }).strict(),
]) as z.ZodType<CompanionAction>;

const ReplyBody = z.object({ app: APP.default("moma"), action: ActionSchema, confirmed: z.boolean().optional() }).strict();
const ChatBody = z
  .object({
    app: APP.default("lima"),
    mode: z.enum(["chat", "vent"]).default("chat"),
    text: z.string().trim().min(1).max(CHAT_MAX_INPUT),
    screen: z.string().trim().max(40).optional(),
    history: z.array(z.object({ role: z.enum(["user", "bo"]), text: z.string().max(CHAT_MAX_HISTORY_CHARS) }).strict()).max(CHAT_MAX_HISTORY).optional(),
  })
  .strict();
const CompanionSettingsBody = z.object({ enabled: z.boolean(), quiet_from: z.string(), quiet_to: z.string(), save_vent_summary: z.boolean() }).partial().strict();

/** Vietnam local day bounds as instants. */
function vnDay(now: Date) {
  const date = new Date(now.getTime() + 7 * 3_600_000).toISOString().slice(0, 10);
  const from = new Date(`${date}T00:00:00+07:00`).toISOString();
  const to = new Date(Date.parse(from) + 86_400_000).toISOString();
  const yesterday = new Date(Date.parse(`${date}T00:00:00Z`) - 86_400_000).toISOString().slice(0, 10);
  return { date, from, to, yesterday, month: date.slice(0, 7) };
}

/** Each source is optional: a failing RPC (or a LiMa table not migrated yet) just leaves that input out. */
async function opt<T>(p: () => Promise<T>): Promise<T | null> {
  try {
    return await p();
  } catch {
    return null;
  }
}

async function readSettings(d: CompanionDeps, owner: string): Promise<ReminderSettings> {
  return resolveSettings(await opt(() => rgOf(d).settingsRead(owner)));
}

type BudgetJson = { category_id: string | null; limit_amount: string; carried?: string; spent: string };

/** Gathers today's inputs (parallel, bounded) and runs the rule engine. No AI. */
export async function buildNow(d: CompanionDeps, owner: string, app: "moma" | "lima" | "all", now: Date): Promise<CompanionNow & { enabled: boolean }> {
  const day = vnDay(now);
  const settings = await readSettings(d, owner);
  const quiet = { from: settings.companion.quiet_from, to: settings.companion.quiet_to };
  const [status, budgets, dash, events, habits, health, moods, checkins] = await Promise.all([
    opt(() => rgOf(d).dayStatus(owner, day.date)),
    opt(async () => (await d.gw.readBudgets(owner, `${day.month}-01`)) as BudgetJson[] | null),
    opt(async () => (await d.gw.readDashboard(owner, day.from, now.toISOString())) as { expense?: string | number } | null),
    opt(() => lgOf(d).events(owner, day.from, day.to)),
    opt(() => lgOf(d).habits(owner, day.date)),
    opt(() => p2Of(d).health(owner, day.yesterday, day.date)),
    opt(() => p2Of(d).moods(owner, day.from, now.toISOString())),
    opt(() => lgOf(d).checkins(owner, day.from, now.toISOString())),
  ]);
  const meals: CompanionInput["meals"] = status ? { done: { breakfast: Boolean(status.done?.breakfast), lunch: Boolean(status.done?.lunch), dinner: Boolean(status.done?.dinner) }, skipped: status.skipped ?? [] } : null;
  let budget: CompanionInput["budget"] = null;
  if (budgets?.length) {
    const total = budgets.find((b) => b.category_id === null);
    const rows = total ? [total] : budgets;
    const limit = rows.reduce((a, b) => a + Number(b.limit_amount) + Number(b.carried ?? 0), 0);
    const spent = rows.reduce((a, b) => a + Number(b.spent), 0);
    if (limit > 0 && Number.isFinite(spent)) budget = { limit, spent };
  }
  const healthRows = (health ?? []) as { day?: string; sleep_min?: number }[];
  const sleepRow = healthRows.find((h) => h.day === day.date && Number(h.sleep_min) > 0) ?? healthRows.find((h) => h.day === day.yesterday && Number(h.sleep_min) > 0);
  const moodRows = ((moods ?? []) as { mood?: number; at?: string }[]).filter((m) => typeof m.mood === "number" && typeof m.at === "string");
  const lastMood = moodRows.sort((a, b) => Date.parse(b.at!) - Date.parse(a.at!))[0];
  const input: CompanionInput = {
    now,
    app,
    quiet,
    meals,
    budget,
    spentToday: dash && dash.expense !== undefined && Number.isFinite(Number(dash.expense)) ? Math.abs(Number(dash.expense)) : null,
    events: (events ?? []).map((e) => ({ title: e.title, start_at: e.start_at, end_at: e.end_at, status: e.status })),
    habits: (habits ?? []).map((h) => ({ id: h.id, name: h.name, target: h.target, today: h.today, streak: h.streak, period: h.period })),
    sleepMin: sleepRow ? Number(sleepRow.sleep_min) : null,
    mood: lastMood ? { value: lastMood.mood!, at: lastMood.at! } : null,
    places: ((checkins ?? []) as { place_name?: string | null }[]).filter((x) => typeof x.place_name === "string" && x.place_name).map((x) => ({ name: x.place_name! })),
  };
  // The ledger is read for routine answers only when a meal question is actually due now.
  const meal = mealDue(now, meals);
  if (meal) {
    const r = await opt(() => routineFor(d.gw, owner, meal, now));
    if (r) input.mealOptions = { meal, options: r.options.map((o) => ({ key: o.key, label: o.label, amount: o.amount })) };
  }
  return { enabled: settings.companion.enabled, ...companionNow(input) };
}

interface ReplyResult {
  applied: boolean;
  /** true = the app handles it (navigation, open chat / vent); nothing was written. */
  client: boolean;
  needs_confirm?: boolean;
  confirm_text?: string;
  line: string;
  mood_state: CompanionState;
  quick_replies: QuickReply[];
  /** Money writes: what was recorded + how to undo it (POST /v1/ai/undo). */
  recorded?: unknown;
}

export async function applyReply(d: CompanionDeps, owner: string, ctx: CommandContext | null, body: z.output<typeof ReplyBody>, now: Date): Promise<ReplyResult> {
  const a = body.action;
  const day = vnDay(now);
  const done = (line: string, mood_state: CompanionState, extra: Partial<ReplyResult> = {}): ReplyResult => ({ applied: true, client: false, line, mood_state, quick_replies: [], ...extra });
  switch (a.type) {
    case "open":
    case "chat":
    case "vent":
      return { applied: false, client: true, line: "", mood_state: a.type === "vent" ? "listening" : "talking", quick_replies: [] };
    case "dismiss":
      return { applied: false, client: true, line: "Ok nha, Bơ ở đây khi bạn cần.", mood_state: "idle", quick_replies: [] };
    case "mood_log": {
      await p2Of(d).moodAdd(owner, { id: crypto.randomUUID(), mood: a.mood, at: now.toISOString(), source: "WIDGET" });
      if (a.mood <= 2) return done("Mình ghi lại rồi.\nMuốn kể mình nghe chút không?", "supportive", { quick_replies: [{ label: "Tâm sự với Bơ", action: { type: "vent" } }, { label: "Để sau nha", action: { type: "dismiss" } }] });
      return done(a.mood >= 4 ? "Mình ghi lại rồi.\nVui lây luôn á!" : "Mình ghi lại rồi nha.", a.mood >= 4 ? "celebrate" : "idle");
    }
    case "meal_skip":
      await rgOf(d).skipSet(owner, a.meal, day.date, true);
      return done("Ok, bữa này mình không hỏi nữa nha.", "idle");
    case "habit_check":
      await lgOf(d).habitCheck(owner, a.habit_id, day.date, 1, null);
      return done("Xong! Chuỗi vẫn giữ nha.", "proud");
    case "routine_record": {
      if (!ctx) throw new DomainError("VALIDATION_FAILED");
      const r = await routineFor(d.gw, owner, a.meal, now);
      const opt1 = r.options.find((o) => o.key === a.key.replace(/-/g, " "));
      if (!opt1) throw new DomainError("NOT_FOUND");
      if (opt1.amount > CONFIRM_AMOUNT && body.confirmed !== true) {
        return { applied: false, client: false, needs_confirm: true, confirm_text: `Ghi ${opt1.label} ${formatVnd(opt1.amount)}?`, line: "", mood_state: "curious", quick_replies: [] };
      }
      const rec = await recordRoutine(d.gw, ctx, a.meal, [opt1.key], undefined, now);
      return done(`${rec.message}.\nNgon miệng nha!`, "proud", { recorded: rec.recorded });
    }
  }
}

export function registerCompanionRoutes(app: Hono<any>, getDeps: (env: any) => CompanionDeps, auth: (c: Context<any>, next: () => Promise<void>) => Promise<unknown>, h: CompanionHelpers) {
  // Widgets + app: what Bơ says right now. Rules and templates only (0 AI calls). Cached 60 s on the device.
  app.get("/v1/companion/now", auth, async (c) => {
    const appName = parseOr400(NOW_APP.default("moma"), c.req.query("app") ?? undefined);
    return ok(c, await buildNow(getDeps(c.env), ownerOf(c), appName, new Date()), { "cache-control": "private, max-age=60" });
  });

  // Applies a quick reply. Navigation-type actions are acknowledged (the app performs them); writes are owner-scoped
  // RPCs; money (routine answers above CONFIRM_AMOUNT) needs confirmed=true.
  app.post("/v1/companion/reply", auth, async (c) => {
    const d = getDeps(c.env);
    const body = parseOr400(ReplyBody, await c.req.json().catch(() => null));
    const writes = !["open", "chat", "vent", "dismiss"].includes(body.action.type);
    const deviceId = writes ? h.needDevice(c) : null;
    const ctx = deviceId ? { ownerId: ownerOf(c), sessionId: (c as any).get("session").sessionId, deviceId } : null;
    return ok(c, await applyReply(d, ownerOf(c), ctx, body, new Date()));
  });

  // Chat with Bơ / "Tâm sự". Crisis phrases -> fixed card, no AI. Otherwise one DeepSeek call grounded on the pack.
  app.post("/v1/companion/chat", auth, async (c) => {
    const d = getDeps(c.env);
    h.needDevice(c);
    const body = parseOr400(ChatBody, await c.req.json().catch(() => null));
    const owner = ownerOf(c);
    const now = new Date();
    const day = vnDay(now);
    const crisis = detectCrisis(body.text);
    if (crisis) {
      // Category + rule id only: the owner's words are never logged.
      console.log(JSON.stringify({ op: "companion.crisis", via: "chat", category: crisis.category, rule: crisis.rule }));
      const card = crisisCard(crisis.category, now);
      return ok(c, { type: "crisis", reply: card.lines.join("\n"), mood_state: card.mood_state, crisis_card: card, citations: [], summary_saved: false, ai: false });
    }
    const facts = retrieve(body.text, { today: day.date, app: body.app, screen: body.screen ?? (body.mode === "vent" ? "vent" : undefined) }).map((r) => r.fact);
    if (!d.ai) {
      return ok(c, {
        type: "reply",
        reply: body.mode === "vent" ? "Mình đang nghe nè.\nBạn cứ viết tiếp, mình ở đây." : "Mình chưa trả lời được lúc này.\nBạn thử lại sau chút nha.",
        mood_state: body.mode === "vent" ? "listening" : "offline",
        citations: facts.length ? facts.slice(0, 3).map(citationOf) : [],
        summary_saved: false,
        ai: false,
      });
    }
    const memory = await agentMemory(d as never, owner, body.text);
    const { messages, bytes } = buildChatMessages(body.mode as ChatMode, body.text, { facts, memory, history: body.history ?? [], app: body.app, today: day.date });
    const think = needsThinking(body.text);
    const reservation = await h.reserveAi(d, owner, estimateMicro(bytes, CHAT_MAX_OUTPUT_TOKENS + (think ? THINKING_EXTRA_TOKENS : 0)), "companion");
    let out;
    try {
      out = await callJson(d.ai, messages, { maxTokens: CHAT_MAX_OUTPUT_TOKENS, temperature: 0.7, think });
    } catch (e) {
      if (reservation) await d.gw.aiMarkUnknown(owner, reservation).catch(() => undefined);
      throw e instanceof DomainError ? e : new DomainError("AI_UNAVAILABLE");
    }
    if (reservation) await d.gw.aiSettle(owner, reservation, actualMicro(out.usage)).catch(() => undefined);
    const r = parseChatReply(out.parsed, body.mode as ChatMode, body.text, facts);
    let saved = false;
    if (body.mode === "vent" && r.summary) {
      const settings = await readSettings(d, owner);
      if (settings.companion.save_vent_summary) {
        saved = true;
        const summary = r.summary;
        await background(c, mgOf(d).upsert(owner, { kind: "NOTE", key: ventMemoryKey(day.date), value: { text: `Tâm sự ${day.date.slice(8, 10)}/${day.date.slice(5, 7)}: ${summary}`, topic: "vent", day: day.date }, source: "reflection", weight: 0.5 }));
      }
    }
    return ok(c, { type: "reply", reply: r.reply, mood_state: r.mood_state, citations: r.citations, summary_saved: saved, ai: true });
  });

  // Bơ's own settings (stored in the reminder settings document, section "companion").
  app.get("/v1/companion/settings", auth, async (c) => ok(c, (await readSettings(getDeps(c.env), ownerOf(c))).companion));
  app.put("/v1/companion/settings", auth, async (c) => {
    const d = getDeps(c.env);
    const patch = parseOr400(ReminderSettingsPatch, { companion: parseOr400(CompanionSettingsBody, await c.req.json().catch(() => null)) });
    const owner = ownerOf(c);
    const current = await rgOf(d).settingsRead(owner);
    const merged = resolveSettings(current, patch);
    await rgOf(d).settingsWrite(owner, merged);
    return ok(c, merged.companion);
  });

  // Knowledge lookup without AI (source chips, "Bơ biết gì về..."): top facts + citation details.
  app.get("/v1/companion/knowledge", auth, async (c) => {
    const q = parseOr400(z.object({ q: z.string().trim().min(2).max(300), app: APP.optional(), screen: z.string().max(40).optional() }).strict(), c.req.query());
    const today = vnDay(new Date()).date;
    const hits = retrieve(q.q, { today, app: q.app, screen: q.screen, k: 5 });
    return ok(c, { pack_version: PACK.pack_version, facts: hits.map((x) => ({ ...citationOf(x.fact), text: x.fact.text_vi, score: x.score })) });
  });
}
