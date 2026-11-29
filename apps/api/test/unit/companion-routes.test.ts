import { describe, expect, it, vi } from "vitest";
import type { Config } from "../../src/bootstrap/config";
import { buildApp } from "../../src/entrypoints/http";
import { ownerRateRule } from "../../src/entrypoints/security";
import type { MemoryGateway } from "../../src/modules/ai/memory-gateway";
import type { SessionVerifier } from "../../src/modules/auth/verify-session";
import type { FinanceGateway } from "../../src/modules/ledger/ports";
import type { LifeGateway } from "../../src/modules/life/gateway";
import type { Phase2Gateway } from "../../src/modules/life/phase2";
import type { RemindersGateway } from "../../src/modules/reminders/gateway";
import { DomainError } from "../../src/shared/errors";
import { CHAT_SYSTEM, safeSummary } from "../../src/modules/companion/chat";

const OWNER = "11111111-1111-4111-8111-111111111111";
const ACC = "22222222-2222-4222-8222-222222222222";
const CAT = "66666666-6666-4666-8666-666666666666";
const HABIT = "77777777-7777-4777-8777-777777777777";
const cfg: Config = { supabaseUrl: "https://db.test", publishableKey: "pk", serviceRoleKey: "sk", ownerEmail: "o@test", dbTimeoutMs: 1000 };
const headers = { authorization: "Bearer t", "x-device-id": "44444444-4444-4444-4444-444444444444", "content-type": "application/json" };
const env = {} as never;

/** Five earlier days of a 350.000 ₫ hot-pot lunch at 12:00 VN (a learned routine above the confirm threshold). */
function lunchTxs(now: Date) {
  return [1, 2, 3, 4, 5].map((n) => {
    const day = new Date(now.getTime() + 7 * 3_600_000 - n * 86_400_000).toISOString().slice(0, 10);
    return { id: `00000000-0000-4000-8000-00000000010${n}`, kind: "EXPENSE", status: "POSTED", amount: "350000", effective_at: new Date(`${day}T12:00:00+07:00`).toISOString(), account_id: ACC, category_id: CAT, merchant: "Lẩu", note: null, version: 1 };
  });
}

function makeApp(opts: { ai?: unknown; settings?: unknown; failAll?: boolean; txs?: unknown[] } = {}) {
  const fail = async () => {
    throw new Error("down");
  };
  const gw = {
    getOwnerId: vi.fn(async () => OWNER),
    readAccounts: vi.fn(async () => [{ id: ACC, name: "Tiền mặt", kind: "CASH" }]),
    readCategories: vi.fn(async () => []),
    readContacts: vi.fn(async () => []),
    readDebts: vi.fn(async () => []),
    readGoals: vi.fn(async () => ({ goals: [] })),
    readTransactions: vi.fn(async () => opts.txs ?? []),
    readBudgets: vi.fn(opts.failAll ? fail : async () => [{ category_id: null, limit_amount: "8000000", carried: "0", spent: "8300000" }]),
    readRecurring: vi.fn(async () => []),
    readDashboard: vi.fn(opts.failAll ? fail : async () => ({ expense: "120000" })),
    executeCommand: vi.fn(async () => ({ status: "COMMITTED", tx_id: "99999999-9999-4999-8999-999999999999" })),
    aiReserve: vi.fn(async () => ({ id: "r" })),
    aiSettle: vi.fn(async () => ({})),
    aiMarkUnknown: vi.fn(async () => ({})),
  } as unknown as FinanceGateway & Record<string, ReturnType<typeof vi.fn>>;
  const rg = {
    settingsRead: vi.fn(async () => opts.settings ?? null),
    settingsWrite: vi.fn(async (_o: string, s: unknown) => s),
    dayStatus: vi.fn(opts.failAll ? fail : async () => ({ date: "x", skipped: [], done: { breakfast: true, lunch: true, dinner: true } })),
    skipSet: vi.fn(async () => ({ date: "x", skipped: ["lunch"], done: { breakfast: true, lunch: false, dinner: false } })),
  } as unknown as RemindersGateway & Record<string, ReturnType<typeof vi.fn>>;
  const lg = {
    events: vi.fn(opts.failAll ? fail : async () => []),
    habits: vi.fn(opts.failAll ? fail : async () => []),
    checkins: vi.fn(opts.failAll ? fail : async () => []),
    habitCheck: vi.fn(async () => ({ ok: true })),
  } as unknown as LifeGateway & Record<string, ReturnType<typeof vi.fn>>;
  const p2 = {
    health: vi.fn(opts.failAll ? fail : async () => []),
    moods: vi.fn(opts.failAll ? fail : async () => []),
    moodAdd: vi.fn(async (_o: string, p: Record<string, unknown>) => p),
  } as unknown as Phase2Gateway & Record<string, ReturnType<typeof vi.fn>>;
  const mg = { relevant: vi.fn(async () => []), upsert: vi.fn(async () => null), observe: vi.fn(async () => ({ learned: null })) } as unknown as MemoryGateway & Record<string, ReturnType<typeof vi.fn>>;
  const ai = vi.fn(async (_body: Record<string, unknown>) => ({ content: JSON.stringify(opts.ai ?? { reply: "Mình nghe nè." }), usage: { prompt_tokens: 100, completion_tokens: 20 } }));
  const verifier = { verify: vi.fn(async (h?: string) => {
    if (!h) throw new DomainError("UNAUTHENTICATED");
    return { userId: OWNER, sessionId: "33333333-3333-3333-3333-333333333333" };
  }) } as unknown as SessionVerifier;
  const app = buildApp(() => ({ cfg, gw, verifier, mg, ai, rg, lg, p2 }) as never);
  return { app, gw, rg, lg, p2, mg, ai };
}

async function call(app: ReturnType<typeof makeApp>["app"], method: string, path: string, body?: unknown, h: Record<string, string> = headers) {
  const res = await app.request(path, { method, headers: h, ...(body === undefined ? {} : { body: JSON.stringify(body) }) }, env);
  return { status: res.status, json: (await res.json()) as any, res };
}

describe("GET /v1/companion/now", () => {
  it("needs the owner session", async () => {
    const { app } = makeApp();
    expect((await call(app, "GET", "/v1/companion/now", undefined, {})).status).toBe(401);
  });

  it("answers from rules only: no AI call, a state from the 12, 2-3 quick replies, cacheable", async () => {
    const { app, ai } = makeApp();
    const r = await call(app, "GET", "/v1/companion/now?app=moma");
    expect(r.status).toBe(200);
    const d = r.json.data;
    expect(d.enabled).toBe(true);
    expect(["idle", "wave", "thinking", "talking", "celebrate", "sleepy", "concerned", "curious", "proud", "supportive", "listening", "offline"]).toContain(d.mood_state);
    expect(d.quick_replies.length).toBeGreaterThanOrEqual(2);
    expect(d.line).toBe(d.lines.join("\n"));
    expect(r.res.headers.get("cache-control")).toBe("private, max-age=60");
    expect(ai).not.toHaveBeenCalled();
  });

  it("still answers when every data source is down", async () => {
    const { app } = makeApp({ failAll: true });
    const r = await call(app, "GET", "/v1/companion/now?app=lima");
    expect(r.status).toBe(200);
    expect(typeof r.json.data.line).toBe("string");
  });

  it("rejects an unknown app", async () => {
    const { app } = makeApp();
    expect((await call(app, "GET", "/v1/companion/now?app=other")).status).toBe(400);
  });
});

describe("POST /v1/companion/reply", () => {
  it("mood tap writes a mood row (source WIDGET); a low mood offers the vent mode", async () => {
    const { app, p2 } = makeApp();
    const r = await call(app, "POST", "/v1/companion/reply", { app: "lima", action: { type: "mood_log", mood: 2 } });
    expect(r.status).toBe(200);
    expect(p2.moodAdd).toHaveBeenCalledWith(OWNER, expect.objectContaining({ mood: 2, source: "WIDGET" }));
    expect(r.json.data).toMatchObject({ applied: true, mood_state: "supportive" });
    expect(r.json.data.quick_replies[0].action).toEqual({ type: "vent" });
  });

  it("habit check and meal skip go to the owner-checked RPCs", async () => {
    const { app, lg, rg } = makeApp();
    expect((await call(app, "POST", "/v1/companion/reply", { action: { type: "habit_check", habit_id: HABIT } })).json.data.mood_state).toBe("proud");
    expect(lg.habitCheck).toHaveBeenCalledWith(OWNER, HABIT, expect.stringMatching(/^\d{4}-\d{2}-\d{2}$/), 1, null);
    await call(app, "POST", "/v1/companion/reply", { action: { type: "meal_skip", meal: "lunch" } });
    expect(rg.skipSet).toHaveBeenCalledWith(OWNER, "lunch", expect.any(String), true);
  });

  it("navigation actions are acknowledged without writing", async () => {
    const { app, p2, gw } = makeApp();
    const r = await call(app, "POST", "/v1/companion/reply", { action: { type: "open", screen: "budgets" } });
    expect(r.json.data).toMatchObject({ applied: false, client: true });
    expect(p2.moodAdd).not.toHaveBeenCalled();
    expect(gw.executeCommand).not.toHaveBeenCalled();
  });

  it("rejects unknown actions, extra fields, bad ids and writes without a device", async () => {
    const { app } = makeApp();
    expect((await call(app, "POST", "/v1/companion/reply", { action: { type: "delete_all" } })).status).toBe(400);
    expect((await call(app, "POST", "/v1/companion/reply", { action: { type: "mood_log", mood: 9 } })).status).toBe(400);
    expect((await call(app, "POST", "/v1/companion/reply", { action: { type: "dismiss", extra: 1 } })).status).toBe(400);
    expect((await call(app, "POST", "/v1/companion/reply", { action: { type: "habit_check", habit_id: "x" } })).status).toBe(400);
    const noDevice = { authorization: "Bearer t", "content-type": "application/json" };
    expect((await call(app, "POST", "/v1/companion/reply", { action: { type: "mood_log", mood: 3 } }, noDevice)).status).toBe(400);
  });

  it("a routine answer above the threshold needs confirmed=true, and cannot invent an item", async () => {
    const now = new Date();
    const { app, gw } = makeApp({ txs: lunchTxs(now) });
    const ask = await call(app, "POST", "/v1/companion/reply", { action: { type: "routine_record", meal: "lunch", key: "lau" } });
    expect(ask.status).toBe(200);
    expect(ask.json.data).toMatchObject({ applied: false, needs_confirm: true, confirm_text: "Ghi Lẩu 350.000 ₫?" });
    expect(gw.executeCommand).not.toHaveBeenCalled();
    const done = await call(app, "POST", "/v1/companion/reply", { action: { type: "routine_record", meal: "lunch", key: "lau" }, confirmed: true });
    expect(done.json.data.applied).toBe(true);
    expect(gw.executeCommand).toHaveBeenCalledTimes(1);
    expect(done.json.data.recorded[0].undo.ops[0].op).toBe("REVERSE_TX");
    expect((await call(app, "POST", "/v1/companion/reply", { action: { type: "routine_record", meal: "lunch", key: "caviar" }, confirmed: true })).status).toBe(404);
  });
});

describe("POST /v1/companion/chat", () => {
  it("crisis phrases get the fixed card and never reach the AI", async () => {
    const { app, ai, gw, mg } = makeApp();
    const r = await call(app, "POST", "/v1/companion/chat", { mode: "vent", text: "Mình không muốn sống nữa" });
    expect(r.status).toBe(200);
    expect(r.json.data.type).toBe("crisis");
    expect(r.json.data.crisis_card.hotlines.length).toBeGreaterThan(0);
    expect(r.json.data.crisis_card.emergency.phone).toBe("115");
    expect(ai).not.toHaveBeenCalled();
    expect(gw.aiReserve).not.toHaveBeenCalled();
    expect(mg.upsert).not.toHaveBeenCalled();
  });

  it("vent: the text goes to the AI alone in the last message, fixed system prompt; only a summary is stored", async () => {
    const text = "Hôm nay sếp mắng mình trước cả phòng, mình thấy xấu hổ và mệt mỏi lắm";
    const { app, ai, mg } = makeApp({ ai: { reply: "Nghe mệt thật đó. Bạn muốn kể thêm không?", summary: "Bị sếp phê bình trước tập thể, thấy xấu hổ", mood_state: "listening" } });
    const r = await call(app, "POST", "/v1/companion/chat", { mode: "vent", app: "lima", text });
    expect(r.status).toBe(200);
    expect(r.json.data).toMatchObject({ type: "reply", mood_state: "listening", summary_saved: true, ai: true });
    expect(r.json.data.summary).toBeUndefined(); // the summary never goes back to the app
    const body = ai.mock.calls[0]![0] as { messages: { role: string; content: string }[] };
    expect(body.messages[0]!.content).toBe(CHAT_SYSTEM.vent);
    expect(body.messages[2]!.content).toBe(`LỜI CỦA BẠN:\n${text}`);
    expect(body.messages[1]!.content).not.toContain(text);
    expect(mg.upsert).toHaveBeenCalledTimes(1);
    const w = (mg.upsert as unknown as ReturnType<typeof vi.fn>).mock.calls[0]![1] as { kind: string; key: string; value: { text: string } };
    expect(w.kind).toBe("NOTE");
    expect(w.key).toMatch(/^tam su \d{4}-\d{2}-\d{2}$/);
    expect(w.value.text).toContain("Bị sếp phê bình");
    expect(w.value.text).not.toContain("trước cả phòng");
  });

  it('"Không lưu tóm tắt tâm sự" stores nothing at all', async () => {
    const { app, mg } = makeApp({
      ai: { reply: "Mình nghe nè.", summary: "Áp lực công việc", mood_state: "listening" },
      settings: { companion: { save_vent_summary: false } },
    });
    const r = await call(app, "POST", "/v1/companion/chat", { mode: "vent", text: "Dạo này áp lực quá" });
    expect(r.json.data.summary_saved).toBe(false);
    expect(mg.upsert).not.toHaveBeenCalled();
  });

  it("a summary that copies the owner's words is dropped", () => {
    const text = "hôm nay mình cãi nhau với mẹ vì chuyện tiền nhà và mình rất buồn";
    expect(safeSummary("mình cãi nhau với mẹ vì chuyện tiền nhà", text)).toBeNull();
    expect(safeSummary("Mâu thuẫn với mẹ về tiền nhà", text)).toBe("Mâu thuẫn với mẹ về tiền nhà");
    expect(safeSummary("Gọi 0901234567", text)).toBeNull();
    expect(safeSummary("xem https://x.y", text)).toBeNull();
  });

  it("chat: knowledge is fenced as DATA and only facts given this turn can be cited", async () => {
    const { app, ai, mg } = makeApp({ ai: { reply: "Honda VN khuyên thay nhớt mỗi 6.000 km [vehicle.honda.oil_interval]. Còn lại thì [fake.fact.id].", mood_state: "talking" } });
    const r = await call(app, "POST", "/v1/companion/chat", { mode: "chat", app: "lima", text: "bao lâu thì nên thay nhớt xe máy", screen: "vehicle" });
    expect(r.json.data.citations.map((x: { id: string }) => x.id)).toEqual(["vehicle.honda.oil_interval"]);
    expect(r.json.data.reply).not.toContain("fake.fact.id");
    const body = ai.mock.calls[0]![0] as { messages: { content: string }[] };
    expect(body.messages[1]!.content.startsWith("<<DỮ LIỆU>>")).toBe(true);
    expect(body.messages[1]!.content).toContain('"id":"vehicle.honda.oil_interval"');
    expect(body.messages[1]!.content).toContain("Theo Honda VN");
    expect(mg.upsert).not.toHaveBeenCalled(); // plain chat stores no summary
  });

  it("AI off: a fixed fallback, no provider call", async () => {
    const { app } = makeApp();
    const app2 = buildApp(() => ({ cfg, gw: { getOwnerId: async () => OWNER, aiReserve: vi.fn() }, verifier: { verify: async () => ({ userId: OWNER, sessionId: "33333333-3333-3333-3333-333333333333" }) }, rg: { settingsRead: async () => null } }) as never);
    void app;
    const r = await call(app2, "POST", "/v1/companion/chat", { mode: "vent", text: "mệt quá" });
    expect(r.status).toBe(200);
    expect(r.json.data).toMatchObject({ ai: false, mood_state: "listening" });
  });

  it("validates the body strictly", async () => {
    const { app } = makeApp();
    expect((await call(app, "POST", "/v1/companion/chat", { text: "" })).status).toBe(400);
    expect((await call(app, "POST", "/v1/companion/chat", { text: "x".repeat(1001) })).status).toBe(400);
    expect((await call(app, "POST", "/v1/companion/chat", { text: "hi", mode: "admin" })).status).toBe(400);
    expect((await call(app, "POST", "/v1/companion/chat", { text: "hi", system: "x" })).status).toBe(400);
  });
});

describe("settings, knowledge lookup, rate limits", () => {
  it("reads and patches Bơ's settings inside the reminder settings document", async () => {
    const { app, rg } = makeApp();
    expect((await call(app, "GET", "/v1/companion/settings")).json.data).toEqual({ enabled: true, quiet_from: "23:00", quiet_to: "07:00", save_vent_summary: true });
    const put = await call(app, "PUT", "/v1/companion/settings", { save_vent_summary: false, quiet_from: "22:30" });
    expect(put.json.data).toEqual({ enabled: true, quiet_from: "22:30", quiet_to: "07:00", save_vent_summary: false });
    expect(rg.settingsWrite).toHaveBeenCalledWith(OWNER, expect.objectContaining({ meals: expect.any(Object), companion: put.json.data }));
    expect((await call(app, "PUT", "/v1/companion/settings", { quiet_from: "25:00" })).status).toBe(400);
    expect((await call(app, "PUT", "/v1/companion/settings", { other: true })).status).toBe(400);
  });

  it("knowledge lookup returns sourced facts without AI", async () => {
    const { app, ai } = makeApp();
    const r = await call(app, "GET", `/v1/companion/knowledge?q=${encodeURIComponent("thời hạn bằng lái")}`);
    expect(r.status).toBe(200);
    expect(r.json.data.facts.length).toBeGreaterThan(0);
    expect(r.json.data.facts[0]).toEqual(expect.objectContaining({ id: expect.any(String), url: expect.stringMatching(/^https:/), checked: expect.any(String), text: expect.any(String) }));
    expect(ai).not.toHaveBeenCalled();
  });

  it("companion routes are rate limited per owner (chat shares the AI budget)", () => {
    expect(ownerRateRule("POST", "/v1/companion/chat")).toEqual({ group: "ai", limit: 30, windowSeconds: 60 });
    expect(ownerRateRule("GET", "/v1/companion/now")?.group).toBe("companion-read");
    expect(ownerRateRule("POST", "/v1/companion/reply")?.group).toBe("companion");
  });
});
