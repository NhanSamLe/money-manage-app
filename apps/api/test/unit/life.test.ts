import { describe, expect, it, vi } from "vitest";
import type { Config } from "../../src/bootstrap/config";
import { buildApp } from "../../src/entrypoints/http";
import { resolveAgentOutput, buildAgentMessages, type AgentContext } from "../../src/modules/ai/agent";
import { lifeAction } from "../../src/modules/life/agent-life";
import type { LifeEventJson, LifeGateway } from "../../src/modules/life/gateway";
import { detectKind, eventFromParsed, fold, parseLifeLine } from "../../src/modules/life/parse";
import { REVIEW_SYSTEM, SCHEDULE_SYSTEM, cleanBlocks, cleanReview, fallbackReview, reviewMessages, scheduleMessages, usualSleep, weekStartOf } from "../../src/modules/life/planner";
import type { SessionVerifier } from "../../src/modules/auth/verify-session";
import type { FinanceGateway } from "../../src/modules/ledger/ports";

// Sunday 2026-11-29 10:00 in Vietnam.
const NOW = new Date("2026-11-29T03:00:00Z");
const OWNER = "11111111-1111-4111-8111-111111111111";
const U = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;

describe("quick-log parser (no AI)", () => {
  it("12h ăn cơm → lunch block today", () => {
    expect(parseLifeLine("12h ăn cơm", NOW)).toMatchObject({ date: "2026-11-29", start: "12:00", end: "12:30", kind: "MEAL", title: "Ăn cơm", past: false });
  });
  it("7h30-11h30 làm việc → explicit range", () => {
    expect(parseLifeLine("7h30-11h30 làm việc", NOW)).toMatchObject({ start: "07:30", end: "11:30", kind: "WORK", title: "Làm việc" });
  });
  it("tối nay 8h học tiếng Anh 1 tiếng → 20:00–21:00 study", () => {
    const p = parseLifeLine("tối nay 8h học tiếng Anh 1 tiếng", NOW);
    expect(p).toMatchObject({ date: "2026-11-29", start: "20:00", end: "21:00", kind: "STUDY", title: "Học tiếng Anh", past: false });
    expect(p.confidence).toBeGreaterThanOrEqual(0.6);
  });
  it("mai 6h chạy bộ → tomorrow sport, default 45 minutes", () => {
    expect(parseLifeLine("mai 6h chạy bộ", NOW)).toMatchObject({ date: "2026-11-30", start: "06:00", end: "06:45", kind: "SPORT", title: "Chạy bộ", past: false });
  });
  it("về nhà 18h học tiếng Anh 1 tiếng → the activity wins over the commute", () => {
    expect(parseLifeLine("về nhà 18h học tiếng Anh 1 tiếng", NOW)).toMatchObject({ start: "18:00", end: "19:00", kind: "STUDY" });
  });
  it("past blocks, periods, weekdays and midnight crossings", () => {
    expect(parseLifeLine("8h sáng ăn sáng", NOW)).toMatchObject({ start: "08:00", kind: "MEAL", past: true, title: "Ăn sáng" });
    expect(parseLifeLine("ăn tối 7h", NOW)).toMatchObject({ start: "19:00", kind: "MEAL" });
    expect(parseLifeLine("hôm qua 9h họp", NOW)).toMatchObject({ date: "2026-11-28", start: "09:00", kind: "WORK", past: true });
    expect(parseLifeLine("thứ 2 9h họp", NOW)).toMatchObject({ date: "2026-11-30", start: "09:00" });
    const sleep = parseLifeLine("đi ngủ 23h", NOW);
    expect(sleep).toMatchObject({ kind: "SLEEP", start: "23:00", end: "07:00", past: false });
    const ev = eventFromParsed(sleep, U(1))!;
    expect(Date.parse(ev.end_at as string) - Date.parse(ev.start_at as string)).toBe(8 * 3_600_000);
  });
  it("no time → low confidence (route may ask the model), no event", () => {
    const p = parseLifeLine("học bài", NOW);
    expect(p.start).toBeNull();
    expect(p.confidence).toBeLessThan(0.6);
    expect(eventFromParsed(p, U(2))).toBeNull();
  });
  it("detects kinds on folded text", () => {
    expect(fold("Đi ngủ")).toBe("di ngu");
    expect(detectKind(fold("đá bóng với bạn"))).toBe("SPORT");
    expect(detectKind(fold("xem phim"))).toBe("REST");
    expect(detectKind(fold("đi nhậu"))).toBe("SOCIAL");
  });
});

describe("planner", () => {
  const fixed = [{ start: "09:00", end: "11:00" }];
  it("cleans model blocks: kind, times, overlaps, order, sleep across midnight", () => {
    const out = cleanBlocks(
      {
        blocks: [
          { title: "Học", kind: "STUDY", start: "20:00", end: "21:00" },
          { title: "Đè lịch cố định", kind: "WORK", start: "10:00", end: "12:00" },
          { title: "Ăn trưa", kind: "MEAL", start: "12:00" },
          { title: "Sai giờ", kind: "WORK", start: "25:00", end: "26:00" },
          { title: "Ngủ", kind: "SLEEP", start: "23:00", end: "07:00" },
          { title: "Lạ", kind: "XYZ", start: "15:00", end: "15:30" },
          { title: "Đè lẫn nhau", kind: "REST", start: "20:30", end: "21:30" },
        ],
      },
      fixed,
    );
    expect(out.map((b) => `${b.start} ${b.title} ${b.kind}`)).toEqual(["12:00 Ăn trưa MEAL", "15:00 Lạ OTHER", "20:00 Học STUDY", "23:00 Ngủ SLEEP"]);
    expect(out[0]!.end).toBe("12:30");
    expect(cleanBlocks(null, [])).toEqual([]);
  });
  it("prompts keep a constant system prefix (cache) and put data last", () => {
    const a = scheduleMessages({ date: "2026-11-30", request: "xếp lịch học", fixed: [], habits: [], tasks: [], usual: {} });
    const b = scheduleMessages({ date: "2026-12-01", request: "khác", fixed: [], habits: [], tasks: [], usual: {} });
    expect(a[0]).toEqual({ role: "system", content: SCHEDULE_SYSTEM });
    expect(b[0]!.content).toBe(a[0]!.content);
    expect(a[1]!.content.endsWith('"request":"xếp lịch học"}')).toBe(true);
    expect(reviewMessages({ x: 1 })[0]!.content).toBe(REVIEW_SYSTEM);
  });
  it("weekly review: model output cleaned, rule-based fallback never invents numbers", () => {
    expect(cleanReview({ summary: "  Tốt ", suggestions: ["a", 3, "", "b", "c", "d"] })).toEqual({ summary: "Tốt", suggestions: ["a", "b", "c"] });
    expect(cleanReview({ suggestions: [] })).toBeNull();
    const r = fallbackReview({
      minutes: { WORK: 2400, STUDY: 60, SPORT: 0 },
      sleep: [{ hours: 6 }, { hours: 6.5 }],
      habits: [{ name: "Đọc sách", target: 1, period: "DAY", done: 7 }, { name: "Gym", target: 3, period: "WEEK", done: 1 }],
      money: { late_night_count: 4 },
    });
    expect(r.summary).toContain("làm việc 40 giờ");
    expect(r.summary).toContain("Ngủ trung bình 6.3 giờ");
    expect(r.summary).toContain("1/2 thói quen");
    expect(r.suggestions).toHaveLength(3);
    expect(r.suggestions[0]).toContain("ngủ");
  });
  it("usual sleep and week start", () => {
    const ev = (s: string, e: string): LifeEventJson => ({ id: s, title: "Ngủ", kind: "SLEEP", start_at: s, end_at: e, place: null, note: null, source: "LOG", status: "DONE", plan_id: null, version: 1 });
    expect(usualSleep([ev("2026-11-26T16:00:00Z", "2026-11-26T23:30:00Z"), ev("2026-11-27T16:30:00Z", "2026-11-28T00:00:00Z"), ev("2026-11-28T17:00:00Z", "2026-11-28T23:00:00Z")]))
      .toEqual({ sleep: "23:30", wake: "06:30" });
    expect(weekStartOf("2026-11-29")).toBe("2026-11-23");
    expect(weekStartOf("2026-11-30")).toBe("2026-11-30");
  });
});

describe("assistant LIFE step", () => {
  const base: AgentContext = { today: "2026-11-29", nowIso: NOW.toISOString(), accounts: [], categories: [], contacts: [], debts: [], goals: [] };
  const lifeCtx = {
    ...base,
    app: "life" as const,
    life: {
      events: [{ id: U(10), title: "Họp nhóm", kind: "WORK", start_at: "2026-11-29T07:00:00Z", end_at: "2026-11-29T08:00:00Z", place: null, note: null, source: "MANUAL", status: "PLANNED" as const, plan_id: null, version: 1 }],
      tasks: [{ id: U(11), title: "Nộp báo cáo", note: null, due_at: null, priority: 1, goal_id: null, done_at: null, done: false, version: 1 }],
      habits: [{ id: U(12), name: "Uống nước", kind: "OTHER", target: 8, period: "DAY" as const, unit: "ly", version: 1, today: 3, this_week: 20, streak: 4, last14: [] }],
    },
  };
  let n = 100;
  const nid = () => U(n++);

  it("creates an event with a one-tap undo, and only from LiMa", () => {
    const a = lifeAction({ op: "EVENT", title: "Học tiếng Anh", kind: "STUDY", date: "2026-11-29", start: "20:00", end: "21:00" }, "s1", lifeCtx, nid) as any;
    expect(a.type).toBe("CALL");
    expect(a.call).toMatchObject({ method: "POST", path: "/life/events", body: { title: "Học tiếng Anh", kind: "STUDY", start_at: "2026-11-29T13:00:00.000Z", end_at: "2026-11-29T14:00:00.000Z", source: "AI" } });
    expect(a.undo_call).toEqual({ method: "DELETE", path: `/life/events/${a.call.body.id}` });
    expect(lifeAction({ op: "EVENT", title: "x", start: "20:00" }, "s1", { ...base, app: "money" }, nid).type).toBe("ASK");
  });
  it("acts on real ids only: move, done, task done, habit check; unknown ids ask", () => {
    const mv = lifeAction({ op: "MOVE", event: U(10), start: "15:00" }, "s1", lifeCtx, nid) as any;
    expect(mv.call.body).toEqual({ id: U(10), start_at: "2026-11-29T08:00:00.000Z", end_at: "2026-11-29T09:00:00.000Z" });
    expect(mv.undo_call.body).toEqual({ id: U(10), start_at: "2026-11-29T07:00:00Z", end_at: "2026-11-29T08:00:00Z" });
    expect((lifeAction({ op: "DONE", event: U(10) }, "s1", lifeCtx, nid) as any).call.body).toEqual({ id: U(10), status: "DONE" });
    expect((lifeAction({ op: "TASK_DONE", task: U(11) }, "s1", lifeCtx, nid) as any).undo_call.body).toEqual({ id: U(11), done: false });
    const hc = lifeAction({ op: "HABIT_CHECK", habit: U(12), count: 2 }, "s1", lifeCtx, nid) as any;
    expect(hc.call).toMatchObject({ path: `/life/habits/${U(12)}/check`, body: { delta: 2 } });
    expect(hc.lines).toEqual(["Thêm 2 lần", "Hôm nay 5/8"]);
    expect(lifeAction({ op: "DONE", event: U(99) }, "s1", lifeCtx, nid).type).toBe("ASK");
    expect((lifeAction({ op: "SCHEDULE", text: "xếp lịch mai", date: "2026-11-30" }, "s1", lifeCtx, nid) as any).call).toMatchObject({ path: "/life/schedule", body: { request: "xếp lịch mai", date: "2026-11-30" } });
    expect((lifeAction({ op: "LOG", text: "12h ăn cơm" }, "s1", lifeCtx, nid) as any).call.path).toBe("/life/log");
  });
  it("flows through resolveAgentOutput and shows LiMa data to the model only from LiMa", () => {
    const r = resolveAgentOutput({ reply: "ok", steps: [{ do: "LIFE", op: "TASK", title: "Mua sách", due: "2026-12-01", priority: 1 }] }, lifeCtx as AgentContext);
    expect(r.actions[0]).toMatchObject({ type: "CALL", call: { path: "/life/tasks", body: { title: "Mua sách", priority: 1, due_at: "2026-12-01T16:59:00.000Z" } } });
    const life = buildAgentMessages("xếp lịch", [], lifeCtx as AgentContext).messages[1]!.content;
    expect(life).toContain('"app":"life"');
    expect(life).toContain("Nộp báo cáo");
    const money = buildAgentMessages("xếp lịch", [], base).messages[1]!.content;
    expect(money).not.toContain('"app":"life"');
    // System prompt identical for both apps (one cached prefix).
    expect(buildAgentMessages("a", [], lifeCtx as AgentContext).messages[0]!.content).toBe(buildAgentMessages("b", [], base).messages[0]!.content);
  });
});

// ---------------------------------------------------------------- routes with a fake gateway and a fake model
function fakeLg() {
  const events = new Map<string, any>();
  const logs: any[] = [];
  const reviews: any[] = [];
  const journal: any[] = [];
  const lg: LifeGateway = {
    eventUpsert: vi.fn(async (_o, p: any) => {
      const prev = events.get(p.id);
      const e = { ...(prev ?? { status: "PLANNED", source: "MANUAL", version: 0, place: null, note: null, plan_id: null, end_at: null, kind: "OTHER" }), ...p, version: (prev?.version ?? 0) + 1 };
      events.set(p.id, e);
      return e;
    }),
    eventDelete: vi.fn(async (_o, id) => ({ deleted: events.delete(id) })),
    events: vi.fn(async (_o, from, to) => [...events.values()].filter((e) => e.start_at >= from && e.start_at < to)),
    taskUpsert: vi.fn(async (_o, p: any) => ({ ...p, done: Boolean(p.done), version: 1 })),
    taskDelete: vi.fn(async () => ({ deleted: true })),
    tasks: vi.fn(async () => []),
    habitUpsert: vi.fn(async (_o, p: any) => p),
    habitCheck: vi.fn(async (_o, habit, day, delta, set) => ({ habit_id: habit, day, delta, set })),
    habits: vi.fn(async () => []),
    logAdd: vi.fn(async (_o, p: any) => {
      logs.push(p);
      return p;
    }),
    goalUpsert: vi.fn(async (_o, p: any) => p),
    goals: vi.fn(async () => []),
    week: vi.fn(async (_o, w) => ({ week_start: w, minutes: { WORK: 600 }, sleep: [], habits: [], money: { late_night_count: 0 } })),
    reviewSave: vi.fn(async (_o, w, stats, summary, suggestions) => {
      reviews.push({ w, stats, summary, suggestions });
      return { saved: true };
    }),
    reviewGet: vi.fn(async () => null),
    dayInputs: vi.fn(async (_o, day) => ({ day, settings: { lead_min: 10, brief_time: null, checkin_time: "21:30", auto_generate: true }, templates: [], recurring: [], events: [...events.values()], tasks: [], habits: [], plans: [], materialised: null })),
    daySave: vi.fn(async () => ({})),
    carry: vi.fn(async (_o, day) => ({ day, carried: 0, tasks: [] })),
    templateUpsert: vi.fn(async (_o, p: any) => p),
    templateDelete: vi.fn(async () => ({ deleted: true })),
    templates: vi.fn(async () => []),
    recurringUpsert: vi.fn(async (_o, p: any) => p),
    recurringDelete: vi.fn(async () => ({ deleted: true })),
    recurrings: vi.fn(async () => []),
    settings: vi.fn(async () => ({ lead_min: 10, brief_time: null, checkin_time: "21:30", auto_generate: true })),
    prefs: vi.fn(async (_o, p: any) => p),
    agendaInputs: vi.fn(async () => ({ templates: [], recurring: [], events: [...events.values()], materialised: [], tasks: [], plans: [], debts: [], bills: [] })),
    search: vi.fn(async () => ({ events: [], recurring: [], tasks: [] })),
    journalKeyGet: vi.fn(async () => null),
    journalKeyPut: vi.fn(async () => ({ version: 1 })),
    journalPut: vi.fn(async (_o, p: any) => {
      journal.push(p);
      return { id: p.id, day: p.day, version: 1 };
    }),
    journalList: vi.fn(async () => journal),
    journalDelete: vi.fn(async () => ({ deleted: true, photo_keys: [] })),
    checkinAdd: vi.fn(async (_o, p: any) => p),
    checkins: vi.fn(async () => []),
    checkinDelete: vi.fn(async () => ({ deleted: true })),
  };
  return { lg, events, logs, reviews, journal };
}

const cfg: Config = { supabaseUrl: "https://db.test", publishableKey: "pk", serviceRoleKey: "sk", ownerEmail: "o@test", dbTimeoutMs: 1000 };
const headers = { authorization: "Bearer t", "x-device-id": "44444444-4444-4444-4444-444444444444", "content-type": "application/json" };
const env = {} as never;

function makeApp(ai?: (body: Record<string, unknown>) => Promise<{ content: string; usage: { prompt_tokens: number; completion_tokens: number } }>) {
  const f = fakeLg();
  const gw = {
    getOwnerId: vi.fn(async () => OWNER),
    aiReserve: vi.fn(async () => ({ id: "r1" })),
    aiSettle: vi.fn(async () => ({})),
    aiMarkUnknown: vi.fn(async () => ({})),
  } as unknown as FinanceGateway;
  const verifier = { verify: vi.fn(async () => ({ userId: OWNER, sessionId: "s" })) } as unknown as SessionVerifier;
  const app = buildApp(() => ({ cfg, gw, verifier, lg: f.lg, ...(ai ? { ai } : {}) }) as any);
  return { app, gw, ...f };
}
const usage = { prompt_tokens: 900, completion_tokens: 120 };

describe("life routes", () => {
  it("quick log: rules only (no AI), creates the block once per log id", async () => {
    const ai = vi.fn();
    const { app, events, logs } = makeApp(ai as never);
    const body = JSON.stringify({ id: U(1), text: "tối nay 8h học tiếng Anh 1 tiếng" });
    const r1 = await app.request("/v1/life/log", { method: "POST", headers, body }, env);
    expect(r1.status).toBe(201);
    const d1 = ((await r1.json()) as any).data;
    expect(d1.event).toMatchObject({ kind: "STUDY", title: "Học tiếng Anh", source: "LOG" });
    expect(logs[0]).toMatchObject({ id: U(1), event_id: d1.event.id, parsed: { kind: "STUDY" } });
    await app.request("/v1/life/log", { method: "POST", headers, body }, env);
    expect(events.size).toBe(1); // same log id → same event id (retry safe)
    expect(ai).not.toHaveBeenCalled();
  });
  it("quick log: unclear line asks the model once, with the life feature tag", async () => {
    const ai = vi.fn(async () => ({ content: JSON.stringify({ date: "2026-11-29", start: "15:00", end: "16:00", kind: "SPORT", title: "Đá cầu" }), usage }));
    const { app, gw, events } = makeApp(ai);
    const r = await app.request("/v1/life/log", { method: "POST", headers, body: JSON.stringify({ id: U(2), text: "chiều đá cầu với hội" }) }, env);
    expect(r.status).toBe(201);
    expect(ai).toHaveBeenCalledTimes(1);
    expect(((ai.mock.calls[0] as any)[0] as any).thinking).toEqual({ type: "disabled" });
    expect((gw.aiReserve as any).mock.calls[0][5]).toBe("life");
    expect([...events.values()][0]).toMatchObject({ kind: "SPORT", title: "Đá cầu" });
  });
  it("schedule: model blocks are validated against fixed blocks; proposal only (nothing saved)", async () => {
    const ai = vi.fn(async () => ({
      content: JSON.stringify({ reply: "Mình xếp xong rồi", blocks: [{ title: "Học Flutter", kind: "STUDY", start: "09:30", end: "10:30" }, { title: "Chạy bộ", kind: "SPORT", start: "17:00", end: "17:45" }] }),
      usage,
    }));
    const { app, lg } = makeApp(ai);
    await lg.eventUpsert(OWNER, { id: U(20), title: "Đi làm", kind: "WORK", start_at: "2026-12-01T02:00:00.000Z", end_at: "2026-12-01T04:00:00.000Z" });
    const r = await app.request("/v1/life/schedule", { method: "POST", headers, body: JSON.stringify({ request: "xếp lịch học và tập", date: "2026-12-01" }) }, env);
    expect(r.status).toBe(200);
    const d = ((await r.json()) as any).data;
    expect(d.reply).toBe("Mình xếp xong rồi");
    expect(d.events.map((e: any) => e.title)).toEqual(["Chạy bộ"]); // 09:30 overlaps the fixed 09:00–11:00
    expect(d.events[0]).toMatchObject({ start_at: "2026-12-01T10:00:00.000Z", end_at: "2026-12-01T10:45:00.000Z", source: "AI" });
    expect((lg.eventUpsert as any).mock.calls).toHaveLength(1); // only the fixed block we inserted
    const prompt = ((ai.mock.calls[0] as any)[0] as any).messages[1].content as string;
    expect(prompt).toContain('"fixed":[{"title":"Đi làm","kind":"WORK","start":"09:00","end":"11:00"}]');
  });
  it("schedule without AI → 503 retryable; review falls back to rules and is saved", async () => {
    const { app, reviews } = makeApp();
    expect((await app.request("/v1/life/schedule", { method: "POST", headers, body: JSON.stringify({ request: "x" }) }, env)).status).toBe(503);
    const r = await app.request("/v1/life/review", { method: "POST", headers, body: JSON.stringify({ week_start: "2026-11-25" }) }, env);
    const d = ((await r.json()) as any).data;
    expect(d).toMatchObject({ week_start: "2026-11-23", ai: false });
    expect(d.summary).toContain("làm việc 10 giờ");
    expect(reviews[0].suggestions).toHaveLength(3);
  });
  it("validation: bad bodies, ids and ranges are 400, bulk applies each event", async () => {
    const { app, events } = makeApp();
    expect((await app.request("/v1/life/events", { method: "POST", headers, body: JSON.stringify({ id: "x", title: "a" }) }, env)).status).toBe(400);
    expect((await app.request("/v1/life/events", { method: "POST", headers, body: JSON.stringify({ id: U(30), title: "a", evil: 1 }) }, env)).status).toBe(400);
    expect((await app.request("/v1/life/events/nope", { method: "DELETE", headers }, env)).status).toBe(400);
    expect((await app.request("/v1/life/events?from=2026-01-01&to=2026-06-01", { headers }, env)).status).toBe(400);
    const bulk = await app.request("/v1/life/events/bulk", {
      method: "POST", headers,
      body: JSON.stringify({ events: [{ id: U(31), title: "A", kind: "STUDY", start_at: "2026-12-01T13:00:00Z" }, { id: U(32), title: "B", kind: "REST", start_at: "2026-12-01T14:00:00Z" }] }),
    }, env);
    expect(bulk.status).toBe(200);
    expect(events.size).toBe(2);
    const chk = await app.request(`/v1/life/habits/${U(40)}/check`, { method: "POST", headers, body: JSON.stringify({ day: "2026-11-29" }) }, env);
    expect(((await chk.json()) as any).data).toMatchObject({ day: "2026-11-29", delta: 1, set: null });
  });
});

describe("journal, agenda and availability routes", () => {
  it("journal accepts ciphertext only: plaintext fields and foreign photo keys are rejected", async () => {
    const { app, journal } = makeApp();
    const ct = "QUJDREVGR0hJSktMTU5PUFFSU1RVVldYWVo0NTY3OA==";
    const okRes = await app.request("/v1/life/journal", { method: "POST", headers, body: JSON.stringify({ id: U(60), day: "2026-11-29", ciphertext: ct }) }, env);
    expect(okRes.status).toBe(200);
    expect(Object.keys(journal[0]).sort()).toEqual(["ciphertext", "day", "id"]);
    for (const extra of [{ text: "hôm nay buồn" }, { mood: 2 }, { place: "Quận 1" }]) {
      const r = await app.request("/v1/life/journal", { method: "POST", headers, body: JSON.stringify({ id: U(61), day: "2026-11-29", ciphertext: ct, ...extra }) }, env);
      expect(r.status).toBe(400);
    }
    const foreign = `lf/journal/${U(99)}/${U(60)}/${U(70)}.bin`;
    expect((await app.request("/v1/life/journal", { method: "POST", headers, body: JSON.stringify({ id: U(60), day: "2026-11-29", ciphertext: ct, photo_keys: [foreign] }) }, env)).status).toBe(400);
    expect((await app.request("/v1/life/journal", { method: "POST", headers, body: JSON.stringify({ id: U(62), day: "2026-11-29", ciphertext: "không phải base64!" }) }, env)).status).toBe(400);
  });
  it("availability answers from the agenda without AI; agenda range is bounded", async () => {
    const ai = vi.fn();
    const { app, lg } = makeApp(ai as never);
    await lg.eventUpsert(OWNER, { id: U(80), title: "Họp dự án", kind: "WORK", start_at: "2026-12-03T08:00:00.000Z", end_at: "2026-12-03T09:00:00.000Z" });
    const r = await app.request("/v1/life/availability", { method: "POST", headers, body: JSON.stringify({ text: "15/12 có bận không" }) }, env);
    expect(r.status).toBe(200);
    expect(((await r.json()) as any).data).toMatchObject({ kind: "AVAILABILITY" });
    expect((await app.request("/v1/life/availability", { method: "POST", headers, body: JSON.stringify({ text: "ăn gì đây" }) }, env)).status).toBe(400);
    const ag = await app.request("/v1/life/agenda?from=2026-12-01&to=2026-12-31", { headers }, env);
    expect(((await ag.json()) as any).data.items.map((i: any) => i.title)).toContain("Họp dự án");
    expect((await app.request("/v1/life/agenda?from=2026-01-01&to=2027-12-31", { headers }, env)).status).toBe(400);
    expect(ai).not.toHaveBeenCalled();
  });
  it("assistant AGENDA step only from LiMa, answered by the server", () => {
    const base: AgentContext = { today: "2026-11-29", nowIso: NOW.toISOString(), accounts: [], categories: [], contacts: [], debts: [], goals: [] };
    const r = resolveAgentOutput({ reply: "", steps: [{ do: "LIFE", op: "AGENDA", when: "thứ 5" }] }, { ...base, app: "life", life: { events: [], tasks: [], habits: [] } } as AgentContext);
    expect(r.actions[0]).toMatchObject({ type: "ANSWER", what: "AGENDA", when: "thứ 5" });
    expect(resolveAgentOutput({ reply: "", steps: [{ do: "LIFE", op: "AGENDA", when: "thứ 5" }] }, base).actions[0]!.type).toBe("ASK");
  });
});
describe("LiMa security", () => {
  function appWith(verify: (h: string | undefined) => Promise<{ userId: string; sessionId: string }>, lg?: Partial<LifeGateway>) {
    const f = fakeLg();
    const gw = { getOwnerId: vi.fn(async () => OWNER), aiReserve: vi.fn(async () => ({ id: "r" })), aiSettle: vi.fn(async () => ({})), aiMarkUnknown: vi.fn(async () => ({})) } as unknown as FinanceGateway;
    const verifier = { verify: vi.fn(verify) } as unknown as SessionVerifier;
    const ai = vi.fn(async () => ({ content: JSON.stringify({ reply: "", blocks: [] }), usage }));
    return { app: buildApp(() => ({ cfg, gw, verifier, lg: { ...f.lg, ...lg }, ai }) as any), ai };
  }
  const routes: [string, string, unknown?][] = [
    ["GET", "/v1/life/day"], ["GET", "/v1/life/tasks"], ["POST", "/v1/life/events", { id: U(1), title: "x" }], ["POST", "/v1/life/log", { id: U(1), text: "12h ăn" }],
    ["GET", "/v1/life/journal/key"], ["POST", "/v1/life/journal", { id: U(1), day: "2026-11-29", ciphertext: "QUJDREVGR0hJSktMTU5PUFFSU1RVVldY" }],
    ["GET", "/v1/life/agenda?from=2026-12-01&to=2026-12-31"], ["POST", "/v1/life/checkins", { id: U(1), lat: 10, lon: 106 }], ["POST", "/v1/life/schedule", { request: "x" }],
  ];
  it("every /v1/life route needs a valid session (401) of the owner (403)", async () => {
    const { DomainError } = await import("../../src/shared/errors");
    const anon = appWith(async (h) => {
      if (!h) throw new DomainError("UNAUTHENTICATED");
      return { userId: OWNER, sessionId: "s" };
    });
    const stranger = appWith(async () => ({ userId: U(999), sessionId: "s" }));
    for (const [method, path, body] of routes) {
      const init = { method, headers: { "content-type": "application/json", "x-device-id": "44444444-4444-4444-4444-444444444444" }, ...(body ? { body: JSON.stringify(body) } : {}) };
      expect([method, path, (await anon.app.request(path, init, env)).status]).toEqual([method, path, 401]);
      expect([method, path, (await stranger.app.request(path, { ...init, headers: { ...init.headers, authorization: "Bearer x" } }, env)).status]).toEqual([method, path, 403]);
    }
  });
  it("oversized or malformed inputs are refused before any database call", async () => {
    const { app } = appWith(async () => ({ userId: OWNER, sessionId: "s" }));
    const post = (path: string, body: unknown) => app.request(path, { method: "POST", headers, body: JSON.stringify(body) }, env);
    expect((await post("/v1/life/events", { id: U(1), title: "x".repeat(121) })).status).toBe(400);
    expect((await post("/v1/life/log", { id: U(1), text: "x".repeat(501) })).status).toBe(400);
    expect((await post("/v1/life/journal", { id: U(1), day: "2026-11-29", ciphertext: "A".repeat(400_001) })).status).toBe(400);
    expect((await post("/v1/life/schedule", { request: "x".repeat(601) })).status).toBe(400);
    expect((await post("/v1/life/prefs", Object.fromEntries(Array.from({ length: 41 }, (_, i) => [`k${i}`, 1])))).status).toBe(400);
    expect((await app.request("/v1/life/search?q=a", { headers }, env)).status).toBe(400);
  });
  it("AI-calling routes are rate limited per owner (429), quick logs still save by rules", async () => {
    const { app, ai } = appWith(async () => ({ userId: OWNER, sessionId: "s" }), { rateHit: vi.fn(async () => false) });
    const r = await app.request("/v1/life/schedule", { method: "POST", headers, body: JSON.stringify({ request: "xếp lịch" }) }, env);
    expect(r.status).toBe(429);
    const log = await app.request("/v1/life/log", { method: "POST", headers, body: JSON.stringify({ id: U(5), text: "chiều đá cầu" }) }, env);
    expect(log.status).toBe(201);
    expect(ai).not.toHaveBeenCalled();
  });
});