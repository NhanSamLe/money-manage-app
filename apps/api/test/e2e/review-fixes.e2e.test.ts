import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { Config } from "../../src/bootstrap/config";
import { buildApp } from "../../src/entrypoints/http";
import { SessionVerifier } from "../../src/modules/auth/verify-session";
import { hmacHex } from "../../src/modules/bank/sepay";
import { SupabaseFinanceGateway } from "../../src/modules/ledger/supabase-gateway";
import { startHarness, type Harness } from "./harness";

// Product review 2026-11-29 (migration 031, D-034) against the real API code, PostgREST and Postgres:
// AUTO-01 merge / pair with a linked side, AUTO-02 pairing window for debt settle, AUTO-03 debts from an existing
// transaction, RPT-01 month report from the ledger, AUTO-06 push cap.
const DEVICE = "44444444-4444-4444-4444-444444444444";
const SESSION = "33333333-3333-3333-3333-333333333333";
const KEY = "webhook-shared-key";
const TOKEN = "sepay-token";
const NUM_VCB = "1017588888";

let h: Harness;
let app: ReturnType<typeof buildApp>;
let owner = "";
let jwt = "";
let food = "";
const env = {} as never;
const acc: Record<string, string> = {};
const expected: Record<string, number> = {};

async function call(method: string, path: string, body?: unknown, headers: Record<string, string> = {}) {
  const all: Record<string, string> = { "content-type": "application/json", "x-device-id": DEVICE, authorization: `Bearer ${jwt}`, ...headers };
  const res = await app.request(path, { method, headers: all, body: body === undefined ? null : JSON.stringify(body) }, env);
  return { status: res.status, json: (await res.json()) as { data?: any; error?: { code: string }; success?: boolean } };
}
async function cmd(type: string, payload: unknown) {
  const id = crypto.randomUUID();
  const r = await call("POST", "/v1/commands", { command_id: id, command_type: type, schema_version: 1, payload }, { "idempotency-key": id });
  expect([r.status, r.json.error?.code]).toEqual([200, undefined]);
  return r.json.data;
}
const vn = (d: Date) => new Date(d.getTime() + 7 * 3_600_000).toISOString().slice(0, 19).replace("T", " ");
let refN = 0;
async function vcb(type: "in" | "out", amount: number, at: Date, content: string) {
  refN++;
  const r = await call(
    "POST",
    "/v1/webhooks/sepay",
    { id: 90000 + refN, gateway: "Vietcombank", transactionDate: vn(at), accountNumber: NUM_VCB, content, transferType: type, transferAmount: amount, accumulated: 0, referenceCode: `FT2633R${String(refN).padStart(7, "0")}` },
    { authorization: `Apikey ${KEY}` },
  );
  expect(r.json.success).toBe(true);
  const t = (await txs()).find((x) => x.account_id === acc.VCB && x.amount === String(amount) && Date.parse(x.effective_at) === Math.floor(at.getTime() / 1000) * 1000);
  return t?.id as string;
}
async function notify(account: string, kind: string, amount: number, at: Date, extra: Record<string, unknown> = {}) {
  return (await cmd("TX_CREATE", { kind, account_id: account, amount: String(amount), effective_at: at.toISOString(), source: "NOTIFICATION", ...extra })).tx_id as string;
}
async function txs(): Promise<any[]> {
  return (await call("GET", "/v1/transactions?limit=100")).json.data;
}
async function tx(id: string) {
  return (await txs()).find((t) => t.id === id);
}
async function expectBalances() {
  const accounts = (await call("GET", "/v1/accounts")).json.data as any[];
  for (const [name, id] of Object.entries(acc)) expect([name, Number(accounts.find((a) => a.id === id).balance)]).toEqual([name, expected[name]]);
  const ledger = await h.db.query("select coalesce(sum(signed_amount::numeric), 0)::text as s from pf_entry");
  expect(ledger.rows[0].s).toBe("0");
}
async function occurrenceFor(name: string, account: string, amount: number) {
  const rule = (await cmd("RECURRING_SPLIT_UPSERT", { name, account_id: account, amount: String(amount), category_id: food, next_date: today(), enabled: true, window_start: 1, window_end: 31, auto_apply: false, participants: [] })).recurring_id;
  await h.db.query("select pf_sync_occurrences($1, $2::date)", [owner, today()]);
  return (await h.db.query("select id from pf_occurrence where recurring_id = $1 order by due_date limit 1", [rule])).rows[0].id as string;
}
async function matchOccurrence(occ: string, txId: string) {
  await h.db.query("update pf_occurrence set state = 'MATCHED', matched_tx_id = $2, version = version + 1 where id = $1", [occ, txId]);
}
async function occ(id: string) {
  return (await h.db.query("select state, matched_tx_id from pf_occurrence where id = $1", [id])).rows[0];
}
const today = () => new Date(Date.now() + 7 * 3_600_000).toISOString().slice(0, 10);
const month = () => today().slice(0, 7);
let base = Math.floor(Date.now() / 60_000) * 60_000 - 5 * 3_600_000;
const slot = () => {
  base += 25 * 60_000; // each scenario in its own window so they never see each other
  return (m: number) => new Date(base + m * 60_000);
};
const ageOut = (id: string) => h.db.query("update pf_tx set created_at = created_at - interval '20 minutes' where id = $1", [id]);

beforeAll(async () => {
  h = await startHarness();
  const cfg = { supabaseUrl: h.baseUrl, publishableKey: "pk", serviceRoleKey: "sb_secret_e2e", ownerEmail: "owner@example.test", dbTimeoutMs: 10_000, sepayToken: TOKEN, sepayWebhookKey: KEY } as Config;
  app = buildApp(() => ({ cfg, gw: new SupabaseFinanceGateway(cfg), verifier: new SessionVerifier(cfg) }));
  const start = await app.request("/v1/setup/start", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ email: "owner@example.test" }) }, env);
  expect(start.status).toBe(200);
  owner = (await h.db.query("select id from auth.users where email = 'owner@example.test'")).rows[0].id;
  jwt = await h.mintUserJwt(owner, SESSION);
  expect((await call("POST", "/v1/setup/claim", { display_name: "Lê Đào Nhân Sâm" })).status).toBe(200);
  expect((await call("POST", "/v1/devices/register", { device_id: DEVICE, label: "E2E" })).status).toBe(200);
  const baseline = new Date(Date.now() - 40 * 86_400_000).toISOString();
  for (const [name, kind, institution, opening, last4] of [
    ["VCB", "BANK", "Vietcombank", 10_000_000, "8888"],
    ["MoMo", "WALLET", "MoMo", 2_000_000, undefined],
  ] as const) {
    acc[name] = (await cmd("ACCOUNT_CREATE", { kind, institution, name, opening_amount: String(opening), baseline_at: baseline, ...(last4 ? { last4 } : {}) })).account_id;
    expected[name] = opening;
  }
  await h.db.query("select pf_link_account($1, $2, 'SEPAY', $3, $4, $5, 'LE DAO NHAN SAM', $6, 0)", [owner, acc.VCB, "ext-VCB", await hmacHex(TOKEN, NUM_VCB), NUM_VCB.slice(-4), "Vietcombank"]);
  food = ((await call("GET", "/v1/categories")).json.data as any[]).find((c) => c.type === "EXPENSE" && c.name === "Ăn uống").id;
}, 240_000);

afterAll(async () => {
  await h?.stop();
}, 60_000);

describe("AUTO-01: merge / pair when one side is linked", () => {
  it("the MoMo copy already settled a recurring payment: still merged into the VCB debit, the occurrence moves", async () => {
    const at = slot();
    const occId = await occurrenceFor("Cà phê tháng", acc.MoMo!, 200_000);
    const momo = await notify(acc.MoMo!, "EXPENSE", 200_000, at(0), { category_id: food, merchant: "Highlands Coffee", note: "Thanh toán thành công cho Highlands Coffee" });
    await matchOccurrence(occId, momo);
    const kept = await vcb("out", 200_000, at(1), "MBVCB.7654321.MOMO.1234567890.THANH TOAN");
    expect((await tx(momo)).status).toBe("VOID");
    expect(await tx(kept)).toMatchObject({ status: "POSTED", kind: "EXPENSE", category_id: food });
    expect(await occ(occId)).toEqual({ state: "MATCHED", matched_tx_id: kept });
    expected.VCB! -= 200_000;
    await expectBalances();
  });

  it("the kept VCB debit is a split bill: merged, and the split is re-applied on it (same people and amounts)", async () => {
    const at = slot();
    const kept = await vcb("out", 300_000, at(0), "MBVCB.1111111.MOMO.2222222222.THANH TOAN");
    const ap = await call("POST", "/v1/splits/apply", { tx_id: kept, shares: [{ name: "Nam", amount: 100_000 }], category_id: food });
    expect(ap.status).toBe(200);
    const momo = await notify(acc.MoMo!, "EXPENSE", 300_000, at(1), { category_id: food, merchant: "Bún chả Hương Liên", note: "Thanh toán thành công cho Bún chả Hương Liên" });
    expect((await tx(momo)).status).toBe("VOID");
    const live = await h.db.query("select state, shares from pf_split_application where tx_id = $1 order by created_at", [kept]);
    expect(live.rows.map((r) => r.state)).toEqual(["UNDONE", "APPLIED"]);
    expect(live.rows[1].shares.map((s: any) => [s.name, s.amount])).toEqual([["Nam", "100000"]]);
    const debts = ((await call("GET", "/v1/debts")).json.data as any[]).filter((d) => d.contact_alias === "Nam" && d.state === "OPEN");
    expect(debts.map((d) => d.remaining)).toEqual(["100000"]);
    expected.VCB! -= 300_000;
    await expectBalances();
  });

  it("a transfer leg tied to a recurring payment is only suggested; accepting releases the occurrence", async () => {
    const at = slot();
    const occId = await occurrenceFor("Nạp ví", acc.VCB!, 500_000);
    const out = await vcb("out", 500_000, at(0), "NAP TIEN VI MOMO 0909");
    await matchOccurrence(occId, out);
    const inTx = await notify(acc.MoMo!, "UNKNOWN_CREDIT", 500_000, new Date(at(0).getTime() + 40_000), { note: "Nhận tiền từ Vietcombank" });
    expect((await tx(out)).status).toBe("POSTED");
    expect((await tx(inTx)).status).toBe("POSTED");
    const sug = ((await call("GET", "/v1/transfers/suggestions")).json.data as any[]).find((p) => p.out?.tx_id === out);
    expect(sug).toBeTruthy();
    expect(sug.hints).toContain("recurring");
    const r = await call("POST", `/v1/transfers/suggestions/${sug.id}`, { accept: true });
    expect(r.json.data.state).toBe("CONFIRMED");
    expect(await occ(occId)).toEqual({ state: "EXPECTED", matched_tx_id: null });
    expected.VCB! -= 500_000;
    expected.MoMo! += 500_000;
    await expectBalances();
  });
});

describe("AUTO-02: debt auto-settle waits for the pairing window", () => {
  it("a bank money-in with the debtor's full name and amount is suggested first, booked by the sweep after 15 minutes", async () => {
    const at = slot();
    const contact = (await cmd("CONTACT_CREATE", { alias: "Trần Văn Bình" })).contact_id;
    const d = await cmd("DEBT_CREATE", { direction: "RECEIVABLE", contact_id: contact, principal: "250000", originated_at: new Date(Date.now() - 5 * 86_400_000).toISOString(), account_id: acc.VCB });
    expected.VCB! -= 250_000;
    const money = await vcb("in", 250_000, at(0), "TRAN VAN BINH chuyen tien");
    expect((await tx(money)).status).toBe("POSTED");
    expect(((await call("GET", "/v1/collect/suggestions")).json.data as any[]).filter((s) => s.money.tx_id === money)).toHaveLength(1);
    await ageOut(money);
    const sw = (await h.db.query("select pf_collect_sweep($1, 72) as r", [owner])).rows[0].r;
    expect(sw.auto).toBe(1);
    expect((await tx(money)).status).toBe("VOID");
    expect(((await call("GET", "/v1/debts")).json.data as any[]).find((x) => x.id === d.debt_id).state).toBe("SETTLED");
    expected.VCB! += 250_000;
    await expectBalances();
  });
});

describe("AUTO-03: debts from an existing transaction", () => {
  let debtId = "";
  it("'Dùng giao dịch đã có': the captured MoMo payment becomes the loan, money moves once", async () => {
    const at = slot();
    const sent = await notify(acc.MoMo!, "EXPENSE", 400_000, at(0), { category_id: food, note: "Chuyen tien cho Hoa" });
    const cands = (await call("GET", `/v1/debts/source-candidates?flow=OUT&amount=400000&at=${encodeURIComponent(at(0).toISOString())}`)).json.data as any[];
    expect(cands.map((c) => c.tx_id)).toContain(sent);
    const expenseBefore = Number((await call("GET", "/v1/reports/summary")).json.data.expense);
    const contact = (await cmd("CONTACT_CREATE", { alias: "Hoa" })).contact_id;
    const r = await cmd("DEBT_CREATE", { direction: "RECEIVABLE", contact_id: contact, principal: "400000", originated_at: at(0).toISOString(), from_tx_id: sent });
    debtId = r.debt_id;
    expect(r.from_tx_id).toBe(sent);
    expect((await tx(sent)).status).toBe("VOID");
    expect(await tx(r.tx_id)).toMatchObject({ kind: "LOAN_GIVEN", status: "POSTED", account_id: acc.MoMo, amount: "400000", source: "NOTIFICATION" });
    expect(Number((await call("GET", "/v1/reports/summary")).json.data.expense)).toBe(expenseBefore - 400_000); // a loan is no spending
    expected.MoMo! -= 400_000;
    await expectBalances();
  });

  it("a captured money-in becomes a repayment of that debt (no income, no second movement)", async () => {
    const at = slot();
    const back = await notify(acc.MoMo!, "UNKNOWN_CREDIT", 150_000, at(0), { note: "Nhan tien" });
    const d = ((await call("GET", "/v1/debts")).json.data as any[]).find((x) => x.id === debtId);
    const r = await cmd("DEBT_REPAY", { debt_id: debtId, principal: "150000", effective_at: at(0).toISOString(), expected_version: d.version, from_tx_id: back });
    expect(r).toMatchObject({ state: "PARTIAL", remaining: "250000", from_tx_id: back });
    expect((await tx(back)).status).toBe("VOID");
    expect(((await call("GET", `/v1/transactions/${back}/collect`)).json.data).state).toBe("CONFIRMED");
    expected.MoMo! += 150_000;
    await expectBalances();
  });

  it("refuses a transaction in the wrong direction or a different amount", async () => {
    const at = slot();
    const t = await notify(acc.MoMo!, "UNKNOWN_CREDIT", 90_000, at(0));
    const contact = (await cmd("CONTACT_CREATE", { alias: "Khoa" })).contact_id;
    const id = crypto.randomUUID();
    const wrong = await call("POST", "/v1/commands", { command_id: id, command_type: "DEBT_CREATE", schema_version: 1, payload: { direction: "RECEIVABLE", contact_id: contact, principal: "90000", originated_at: at(0).toISOString(), from_tx_id: t } }, { "idempotency-key": id });
    expect(wrong.json.error?.code).toBe("INVALID_STATE");
    const id2 = crypto.randomUUID();
    const amt = await call("POST", "/v1/commands", { command_id: id2, command_type: "DEBT_CREATE", schema_version: 1, payload: { direction: "PAYABLE", contact_id: contact, principal: "80000", originated_at: at(0).toISOString(), from_tx_id: t } }, { "idempotency-key": id2 });
    expect(amt.json.error?.code).toBe("VALIDATION_FAILED");
    expect((await tx(t)).status).toBe("POSTED");
    expected.MoMo! += 90_000;
    await expectBalances();
  });
});

describe("RPT-01: month report from the ledger", () => {
  it("days, categories and totals agree with the dashboard (split share only, unclassified included)", async () => {
    const r = (await call("GET", `/v1/reports/month?month=${month()}`)).json.data;
    const s = (await call("GET", `/v1/reports/summary?month=${month()}`)).json.data;
    expect(r.expense).toBe(s.expense);
    expect(r.income).toBe(s.income);
    const sum = (xs: any[], k: string) => xs.reduce((a, x) => a + Number(x[k]), 0);
    expect(sum(r.daily, "expense")).toBe(Number(r.expense));
    expect(sum(r.daily, "income")).toBe(Number(r.income));
    expect(sum(r.expense_by_category, "amount")).toBe(Number(r.expense));
    expect(sum(r.income_by_category, "amount")).toBe(Number(r.income));
    // the 300.000 split bill counts 200.000 for the owner (Nam owes 100.000); the 200.000 coffee counts in full
    const foodRow = r.expense_by_category.find((c: any) => c.category_id === food);
    expect(Number(foodRow.amount)).toBe(200_000 + 200_000);
    expect((await call("GET", "/v1/reports/month?month=2026-13")).status).toBe(400);
  });
});

describe("AUTO-06: daily push cap", () => {
  it("non-urgent pushes stop at the cap (and at night); urgent ones always pass", async () => {
    expect((await call("PUT", "/v1/push/cap", { daily_cap: 2 })).json.data.daily_cap).toBe(2);
    const noon = `${today()}T12:00:00+07:00`;
    const night = `${today()}T23:30:00+07:00`;
    const allow = async (urgent: boolean, at = noon) => (await h.db.query("select pf_push_allow($1, $2, $3) as a", [owner, urgent, at])).rows[0].a as boolean;
    expect(await allow(false, night)).toBe(false); // quiet hours: only urgent pushes
    expect(await allow(true, night)).toBe(true);
    expect([await allow(false), await allow(false), await allow(false)]).toEqual([true, true, false]);
    expect(await allow(true)).toBe(true);
    expect((await call("PUT", "/v1/push/cap", { daily_cap: 99 })).status).toBe(400);
  });
});
