import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { Config } from "../../src/bootstrap/config";
import { mergePushes, resolveAfterCommand, resolveMoneyEvent, transferPush } from "../../src/entrypoints/resolve";
import { monthDays } from "../../src/entrypoints/routes-review";
import { isUrgentPush, sendPush } from "../../src/modules/push/onesignal";
import type { BankEvent } from "../../src/modules/bank/sepay";
import { implementedCommand } from "../../src/modules/ledger/command-schemas";

// The money-event resolver (AUTO-02 / AUTO-05, D-034): fixed order, one push per event, transfer short-circuit.
const OWNER = "11111111-1111-4111-8111-111111111111";
const TX = "22222222-2222-4222-8222-222222222222";
const KEEP = "33333333-3333-4333-8333-333333333333";
const REPAY = "44444444-4444-4444-8444-444444444444";
const TRANSFER = "55555555-5555-4555-8555-555555555555";
const DEBT = "66666666-6666-4666-8666-666666666666";
const cfg = { supabaseUrl: "https://db.test", publishableKey: "pk", serviceRoleKey: "sk", ownerEmail: "o@test", dbTimeoutMs: 1000, onesignalRestKey: "rk" } as Config;
const NOON = new Date("2026-12-05T05:00:00Z"); // 12:00 in Vietnam
const ev: BankEvent = { externalId: "1", accountNumber: "1017588888", direction: "out", amount: 45_000, atIso: NOON.toISOString(), content: "MBVCB.123.MOMO", bankName: "Vietcombank" } as BankEvent;

let pushes: { title: string; body: string; data: Record<string, unknown> }[] = [];
let allowCalls: { p_urgent: boolean }[] = [];
let allow = true;
const pushFetch = vi.fn(async (_u: string, init: RequestInit) => {
  const b = JSON.parse(String(init.body));
  pushes.push({ title: b.headings.vi, body: b.contents.vi, data: b.data });
  return new Response("{}", { status: 200 });
}) as unknown as typeof fetch;

beforeEach(() => {
  pushes = [];
  allowCalls = [];
  allow = true;
  // Supabase RPCs made by sendPush (inbox, hide amounts, daily cap)
  vi.stubGlobal(
    "fetch",
    vi.fn(async (url: string, init: RequestInit) => {
      if (url.endsWith("/pf_push_allow")) {
        allowCalls.push(JSON.parse(String(init.body)));
        return new Response(JSON.stringify(allow), { status: 200 });
      }
      if (url.endsWith("/pf_push_pref_get")) return new Response(JSON.stringify({ hide_amounts: false }), { status: 200 });
      return new Response("{}", { status: 200 });
    }),
  );
});
afterEach(() => vi.unstubAllGlobals());

function deps(over: { pair?: any; collect?: any; split?: any } = {}) {
  const tg = { tryPair: vi.fn(async () => over.pair ?? { status: "NONE" }) };
  const cog = {
    tryTx: vi.fn(async () => over.collect ?? { status: "NONE" }),
    forTx: vi.fn(async () => ({ id: "s1", debt: { contact_alias: "Nam", direction: "RECEIVABLE", note: null }, amount: "45000" })),
    suggestions: vi.fn(async () => []),
    pushClaim: vi.fn(async () => true),
    incomeFacts: vi.fn(async () => null),
  };
  const sg = { context: vi.fn(async () => over.split ?? null), syncOccurrences: vi.fn(async () => 0) };
  const gw = { getOwnerId: vi.fn(async () => OWNER) };
  const cg = {};
  return { d: { cfg, gw, tg, cog, sg, cg, pushFetch } as any, tg, cog, sg };
}

describe("resolveMoneyEvent", () => {
  it("an own-account transfer stops there: no debt, no split, one 'Chuyển giữa tài khoản' push", async () => {
    const { d, cog, sg } = deps({ pair: { status: "AUTO", pair_id: "p", transfer_tx_id: TRANSFER } });
    const r = await resolveMoneyEvent(null, d, OWNER, TX, "webhook", { bank: ev, now: NOON });
    expect(r).toMatchObject({ pair: "AUTO", collect: "SKIP", split: "SKIP", pushed: "transfer" });
    expect(cog.tryTx).not.toHaveBeenCalled();
    expect(sg.context).not.toHaveBeenCalled();
    expect(pushes).toHaveLength(1);
    expect(pushes[0]).toMatchObject({ title: "Chuyển giữa tài khoản của bạn", body: "45.000 ₫ - Vietcombank" });
    expect(pushes[0]!.data.route).toBe(`/tx/${TRANSFER}`);
  });

  it("a debt settled automatically replaces the bank push (one push, with the final result)", async () => {
    const { d, sg } = deps({ collect: { status: "AUTO", settle_id: "s1", repay_tx_id: REPAY, debt_id: DEBT } });
    const r = await resolveMoneyEvent(null, d, OWNER, TX, "webhook", { bank: { ...ev, direction: "in" }, now: NOON });
    expect(r).toMatchObject({ collect: "AUTO", split: "SKIP", pushed: "automation" });
    expect(sg.context).not.toHaveBeenCalled();
    expect(pushes).toHaveLength(1);
    expect(pushes[0]!.title).toContain("Nam đã trả");
    expect(pushes[0]!.data.route).toBe(`/tx/${REPAY}`);
  });

  it("captured money in its pairing window: collect waits, the plain bank push goes out once", async () => {
    const { d } = deps({ collect: { status: "WAIT" } });
    const r = await resolveMoneyEvent(null, d, OWNER, TX, "webhook", { bank: ev, now: NOON });
    expect(r).toMatchObject({ collect: "WAIT", pushed: "bank" });
    expect(pushes).toHaveLength(1);
    expect(pushes[0]!.title).toContain("45.000");
  });

  it("a merged duplicate continues on the kept transaction", async () => {
    const { d, cog } = deps({ pair: { status: "AUTO", kind: "SAME_PAYMENT", same_id: "x", keep_tx_id: KEEP } });
    const r = await resolveMoneyEvent(null, d, OWNER, TX, "webhook", { bank: ev, now: NOON });
    expect(r).toMatchObject({ pair: "SAME_AUTO", txId: KEEP, pushed: "bank" });
    expect(cog.tryTx).toHaveBeenCalledWith(OWNER, KEEP);
    expect(pushes).toHaveLength(1);
    expect(pushes[0]!.data.route).toBe(`/tx/${KEEP}`);
  });

  it("a failing pairing never stops the other steps", async () => {
    const log = vi.spyOn(console, "log").mockImplementation(() => undefined);
    const { d, tg, cog } = deps();
    tg.tryPair.mockRejectedValueOnce(new Error("boom"));
    const r = await resolveMoneyEvent(null, d, OWNER, TX, "webhook", { bank: ev, now: NOON });
    expect(r).toMatchObject({ pair: "ERROR", collect: "NONE", pushed: "bank" });
    expect(cog.tryTx).toHaveBeenCalled();
    log.mockRestore();
  });

  it("commands: typed money is not paired, a captured notification is; no bank push for commands", async () => {
    const typed = deps();
    await resolveAfterCommand(null, typed.d, OWNER, { command_type: "TX_CREATE", payload: { kind: "EXPENSE", source: "MANUAL" } }, { status: "COMMITTED", tx_id: TX });
    expect(typed.tg.tryPair).not.toHaveBeenCalled();
    expect(typed.cog.tryTx).toHaveBeenCalledWith(OWNER, TX);
    const captured = deps();
    await resolveAfterCommand(null, captured.d, OWNER, { command_type: "TX_CREATE", payload: { kind: "EXPENSE", source: "NOTIFICATION" } }, { status: "COMMITTED", tx_id: TX });
    expect(captured.tg.tryPair).toHaveBeenCalledWith(OWNER, TX);
    expect(pushes).toEqual([]);
    expect(await resolveAfterCommand(null, captured.d, OWNER, { command_type: "TX_REVERSE", payload: {} }, { status: "COMMITTED" })).toBeNull();
  });
});

describe("push helpers", () => {
  it("mergePushes: first result leads, the others are extra lines", () => {
    expect(mergePushes(OWNER, [])).toBeNull();
    const m = mergePushes(OWNER, [
      { title: "A", body: "a", route: "/tx/1", type: "split" },
      { title: "B", body: "b", route: "/x", type: "collect" },
    ]);
    expect(m).toMatchObject({ title: "A", body: "a\nB", data: { type: "split", route: "/tx/1" } });
    expect(transferPush(OWNER, { amount: 1_600_000, bankName: "" }).body).toBe("1.600.000 ₫ - Ngân hàng");
  });

  it("AUTO-06: money events are never capped; reminders ask pf_push_allow and stay in the inbox when refused", async () => {
    expect(isUrgentPush({ data: { type: "bank_tx" } })).toBe(true);
    expect(isUrgentPush({ data: { type: "reminder" } })).toBe(false);
    expect(await sendPush(cfg, pushFetch, { ownerId: OWNER, title: "Tiền ra", body: "x", data: { type: "bank_tx" } })).toBe(true);
    expect(allowCalls).toEqual([]);
    allow = false;
    expect(await sendPush(cfg, pushFetch, { ownerId: OWNER, title: "Bạn ăn trưa chưa?", body: "x", data: { type: "reminder" } })).toBe(false);
    expect(allowCalls).toEqual([{ p_owner: OWNER, p_urgent: false, p_at: expect.any(String) }]);
    expect(pushes.map((p) => p.title)).toEqual(["Tiền ra"]);
    const inbox = (fetch as unknown as { mock: { calls: [string][] } }).mock.calls.filter(([u]) => u.endsWith("/pf_notification_add"));
    expect(inbox).toHaveLength(2); // both saved to the bell
  });
});

describe("review routes helpers and schemas", () => {
  it("monthDays gives the first and last day", () => {
    expect(monthDays("2026-02")).toEqual({ from: "2026-02-01", to: "2026-02-28" });
    expect(monthDays("2026-12")).toEqual({ from: "2026-12-01", to: "2026-12-31" });
    expect(() => monthDays("2026-13")).toThrow();
  });

  it("AUTO-03: DEBT_CREATE / DEBT_REPAY accept from_tx_id", () => {
    const cmd = (type: string, payload: unknown) => ({ command_id: TX, command_type: type, schema_version: 1, payload });
    const base = { direction: "RECEIVABLE", contact_id: DEBT, principal: "500000", originated_at: NOON.toISOString() };
    expect(implementedCommand.safeParse(cmd("DEBT_CREATE", { ...base, from_tx_id: KEEP })).success).toBe(true);
    expect(implementedCommand.safeParse(cmd("DEBT_CREATE", base)).success).toBe(false); // account or transaction needed
    expect(implementedCommand.safeParse(cmd("DEBT_CREATE", { ...base, historical: true, from_tx_id: KEEP })).success).toBe(false);
    const repay = { debt_id: DEBT, principal: "500000", effective_at: NOON.toISOString(), expected_version: 1 };
    expect(implementedCommand.safeParse(cmd("DEBT_REPAY", { ...repay, from_tx_id: KEEP })).success).toBe(true);
    expect(implementedCommand.safeParse(cmd("DEBT_REPAY", repay)).success).toBe(false);
    expect(implementedCommand.safeParse(cmd("DEBT_REPAY", { ...repay, account_id: KEEP })).success).toBe(true);
  });
});
