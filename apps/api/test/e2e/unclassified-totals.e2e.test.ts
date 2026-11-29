import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { Config } from "../../src/bootstrap/config";
import { buildApp } from "../../src/entrypoints/http";
import { SupabaseBudgetGateway } from "../../src/entrypoints/routes-budgets";
import { SessionVerifier } from "../../src/modules/auth/verify-session";
import { SupabaseFinanceGateway } from "../../src/modules/ledger/supabase-gateway";
import { startHarness, type Harness } from "./harness";

// Migration 028: unclassified money (UNKNOWN_DEBIT / UNKNOWN_CREDIT) counts in every total; cancelled transactions,
// own-account transfers and debt principal do not.
const DEVICE = "44444444-4444-4444-4444-444444444444";
const SESSION = "33333333-3333-3333-3333-333333333333";

let h: Harness;
let cfg: Config;
let app: ReturnType<typeof buildApp>;
let jwt = "";
let owner = "";
const env = {} as never;

async function call(method: string, path: string, body?: unknown, extra: Record<string, string> = {}) {
  const res = await app.request(
    path,
    { method, headers: { "content-type": "application/json", "x-device-id": DEVICE, authorization: `Bearer ${jwt}`, ...extra }, body: body === undefined ? null : JSON.stringify(body) },
    env,
  );
  return { status: res.status, json: (await res.json()) as { data?: any; error?: { code: string } } };
}
async function cmd(type: string, payload: unknown) {
  const id = crypto.randomUUID();
  const r = await call("POST", "/v1/commands", { command_id: id, command_type: type, schema_version: 1, payload }, { "idempotency-key": id });
  expect(r.status, JSON.stringify(r.json)).toBe(200);
  return r.json.data;
}
const now = () => new Date(Date.now() - 60_000).toISOString();
const vnMonth = () => new Date(Date.now() + 7 * 3_600_000).toISOString().slice(0, 7);
const vnToday = () => new Date(Date.now() + 7 * 3_600_000).toISOString().slice(0, 10);
async function summary() {
  const r = await call("GET", "/v1/reports/summary");
  expect(r.status).toBe(200);
  return r.json.data;
}
async function version(tx: string) {
  return ((await call("GET", "/v1/transactions?limit=100")).json.data as any[]).find((t) => t.id === tx).version as number;
}

beforeAll(async () => {
  h = await startHarness();
  cfg = { supabaseUrl: h.baseUrl, publishableKey: "pk", serviceRoleKey: "sb_secret_e2e", ownerEmail: "owner@example.test", dbTimeoutMs: 10_000 } as Config;
  app = buildApp(() => ({ cfg, gw: new SupabaseFinanceGateway(cfg), verifier: new SessionVerifier(cfg) }));
  const start = await app.request("/v1/setup/start", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ email: "owner@example.test" }) }, env);
  expect(start.status).toBe(200);
  owner = (await h.db.query("select id from auth.users where email = 'owner@example.test'")).rows[0].id;
  jwt = await h.mintUserJwt(owner, SESSION);
  expect((await call("POST", "/v1/setup/claim", { display_name: "Chủ sở hữu" })).status).toBe(200);
  expect((await call("POST", "/v1/devices/register", { device_id: DEVICE, label: "E2E" })).status).toBe(200);
}, 240_000);

afterAll(async () => {
  await h?.stop();
}, 60_000);

describe("unclassified money counts in totals", () => {
  let cash = "";
  let bank = "";
  let food = "";
  let salary = "";
  let unknownOut = "";

  it("UNKNOWN_DEBIT counts as spending and shows as 'Chưa phân loại'; UNKNOWN_CREDIT counts as income", async () => {
    const baseline = new Date(Date.now() - 40 * 86_400_000).toISOString();
    cash = (await cmd("ACCOUNT_CREATE", { kind: "CASH", institution: "Tiền mặt", name: "Ví", opening_amount: "5000000", baseline_at: baseline })).account_id;
    bank = (await cmd("ACCOUNT_CREATE", { kind: "BANK", institution: "Vietcombank", name: "VCB", opening_amount: "10000000", baseline_at: baseline })).account_id;
    const cats = (await call("GET", "/v1/categories")).json.data as any[];
    food = cats.find((c) => c.type === "EXPENSE").id;
    salary = cats.find((c) => c.type === "INCOME").id;

    const before = await summary();
    expect(before.expense).toBe("0");
    expect(before.income).toBe("0");

    unknownOut = (await cmd("TX_CREATE", { kind: "UNKNOWN_DEBIT", account_id: bank, amount: "200000", effective_at: now() })).tx_id;
    await cmd("TX_CREATE", { kind: "UNKNOWN_CREDIT", account_id: bank, amount: "300000", effective_at: now() });

    const s = await summary();
    expect(s.expense).toBe("200000");
    expect(s.income).toBe("300000");
    expect(s.unclassified_expense).toBe("200000");
    expect(s.unclassified_expense_count).toBe(1);
    expect(s.unclassified_income).toBe("300000");
    const bucket = (s.expense_by_category as any[]).find((c) => c.unclassified);
    expect(bucket).toMatchObject({ category_id: null, name: "Chưa phân loại", amount: "200000" });
  });

  it("a cancelled expense, an own-account transfer and debt principal count 0", async () => {
    const wrong = (await cmd("TX_CREATE", { kind: "EXPENSE", account_id: cash, amount: "50000", category_id: food, effective_at: now() })).tx_id;
    await cmd("TX_REVERSE", { tx_id: wrong, reason: "nhầm", expected_version: await version(wrong) });
    const wrongUnknown = (await cmd("TX_CREATE", { kind: "UNKNOWN_DEBIT", account_id: bank, amount: "70000", effective_at: now() })).tx_id;
    await cmd("TX_REVERSE", { tx_id: wrongUnknown, reason: "nhầm", expected_version: await version(wrongUnknown) });
    await cmd("TX_CREATE", { kind: "TRANSFER", account_id: bank, to_account_id: cash, amount: "1000000", effective_at: now() });
    const contact = (await cmd("CONTACT_CREATE", { alias: "Nam" })).contact_id;
    await cmd("DEBT_CREATE", { direction: "RECEIVABLE", contact_id: contact, principal: "400000", originated_at: now(), account_id: cash });

    const s = await summary();
    expect(s.expense).toBe("200000");
    expect(s.income).toBe("300000");
    expect(s.unclassified_expense_count).toBe(1);
  });

  it("the overall budget and its history include unclassified money-out; category budgets do not", async () => {
    await cmd("BUDGET_UPSERT", { month: vnMonth(), limit: "1000000", carryover: false });
    await cmd("BUDGET_UPSERT", { month: vnMonth(), limit: "500000", carryover: false, category_id: food });
    const budgets = (await call("GET", "/v1/budgets")).json.data as any[];
    expect(Number(budgets.find((b) => !b.category_id).spent)).toBe(200_000);
    expect(Number(budgets.find((b) => b.category_id === food).spent)).toBe(0);

    const rows = await new SupabaseBudgetGateway(cfg).history(owner, vnToday(), vnToday());
    expect(rows).toEqual([expect.objectContaining({ tx_id: unknownOut, category_id: null, amount: 200_000 })]);

    const pace = (await call("GET", "/v1/budgets/pacing")).json.data;
    expect(pace.overall.spent).toBe(200_000);
    expect(pace.overall.today_spent).toBe(200_000);
  });

  it("monthly stats: total = classified + unclassified, with a separate unclassified row", async () => {
    const month = `${vnMonth()}-01`;
    await h.db.query("select pf_private.lc_month_stat($1, $2::date)", [owner, month]);
    const rows = (await h.db.query("select type, category_id, unclassified, total::text, tx_count from pf_month_stat where owner_id = $1 and month = $2::date", [owner, month])).rows;
    expect(rows.find((r) => r.type === "EXPENSE" && r.unclassified)).toMatchObject({ category_id: null, total: "200000", tx_count: 1 });
    expect(rows.find((r) => r.type === "EXPENSE" && !r.unclassified && r.category_id === null)).toMatchObject({ total: "200000" });
    expect(rows.find((r) => r.type === "INCOME" && !r.unclassified && r.category_id === null)).toMatchObject({ total: "300000" });
  });

  it("classifying later moves the amount to the category; totals stay the same", async () => {
    await cmd("TX_ANNOTATE", { tx_id: unknownOut, category_id: food, expected_version: await version(unknownOut) });
    const s = await summary();
    expect(s.expense).toBe("200000");
    expect(s.unclassified_expense).toBe("0");
    expect((s.expense_by_category as any[]).some((c) => c.unclassified)).toBe(false);
    expect((s.expense_by_category as any[]).find((c) => c.category_id === food).amount).toBe("200000");
    const budgets = (await call("GET", "/v1/budgets")).json.data as any[];
    expect(Number(budgets.find((b) => !b.category_id).spent)).toBe(200_000);
    expect(Number(budgets.find((b) => b.category_id === food).spent)).toBe(200_000);
    const ledger = await h.db.query("select coalesce(sum(signed_amount::numeric), 0)::text as s from pf_entry");
    expect(ledger.rows[0].s).toBe("0");
    expect(salary).toBeTruthy();
  });
});
