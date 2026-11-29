import { afterAll, beforeAll, describe, expect, it } from "vitest";
import type { Config } from "../../src/bootstrap/config";
import { buildApp } from "../../src/entrypoints/http";
import { SessionVerifier } from "../../src/modules/auth/verify-session";
import { SupabaseFinanceGateway } from "../../src/modules/ledger/supabase-gateway";
import { startHarness, type Harness } from "./harness";

// Migration 030 against the real API code, PostgREST and Postgres: server-side search with ledger totals (TX-01/02),
// one transaction by id (TX-04) and "Khoản này sai?" (AUTO-04): no plain cancel of a paired transfer or a merge,
// owner-picked transfer / merge with their undo, "Không tính vào thu chi" that keeps the balance.
const DEVICE = "44444444-4444-4444-4444-444444444444";
const SESSION = "33333333-3333-3333-3333-333333333333";

let h: Harness;
let cfg: Config;
let app: ReturnType<typeof buildApp>;
let jwt = "";
const env = {} as never;
const acc: Record<string, string> = {};
const expected: Record<string, number> = {};
let food = "";
let salary = "";

async function call(method: string, path: string, body?: unknown, headers: Record<string, string> = {}) {
  const all: Record<string, string> = { "content-type": "application/json", "x-device-id": DEVICE, authorization: `Bearer ${jwt}`, ...headers };
  const res = await app.request(path, { method, headers: all, body: body === undefined ? null : JSON.stringify(body) }, env);
  return { status: res.status, json: (await res.json()) as { data?: any; meta?: any; error?: { code: string } } };
}
async function cmdRaw(type: string, payload: unknown) {
  const id = crypto.randomUUID();
  return call("POST", "/v1/commands", { command_id: id, command_type: type, schema_version: 1, payload }, { "idempotency-key": id });
}
async function cmd(type: string, payload: unknown) {
  const r = await cmdRaw(type, payload);
  expect(r.status, JSON.stringify(r.json)).toBe(200);
  return r.json.data;
}
const hoursAgo = (n: number) => new Date(Date.now() - n * 3_600_000).toISOString();
async function create(kind: string, account: string, amount: number, at: string, extra: Record<string, unknown> = {}) {
  return (await cmd("TX_CREATE", { kind, account_id: acc[account], amount: String(amount), effective_at: at, ...extra })).tx_id as string;
}
async function list(query = ""): Promise<{ items: any[]; meta: any }> {
  const r = await call("GET", `/v1/transactions${query}`);
  expect(r.status, JSON.stringify(r.json)).toBe(200);
  return { items: r.json.data, meta: r.json.meta };
}
async function txOf(id: string) {
  return (await call("GET", `/v1/transactions/${id}`)).json.data.tx;
}
async function expectBalances() {
  const accounts = (await call("GET", "/v1/accounts")).json.data as any[];
  for (const [name, id] of Object.entries(acc)) expect([name, Number(accounts.find((a) => a.id === id).balance)]).toEqual([name, expected[name]]);
  const ledger = await h.db.query("select coalesce(sum(signed_amount::numeric), 0)::text as s from pf_entry");
  expect(ledger.rows[0].s).toBe("0");
}
async function monthExpense() {
  return Number((await call("GET", "/v1/reports/summary")).json.data.expense);
}

beforeAll(async () => {
  h = await startHarness();
  cfg = { supabaseUrl: h.baseUrl, publishableKey: "pk", serviceRoleKey: "sb_secret_e2e", ownerEmail: "owner@example.test", dbTimeoutMs: 10_000 } as Config;
  app = buildApp(() => ({ cfg, gw: new SupabaseFinanceGateway(cfg), verifier: new SessionVerifier(cfg) }));
  const start = await app.request("/v1/setup/start", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ email: "owner@example.test" }) }, env);
  expect(start.status).toBe(200);
  const owner = (await h.db.query("select id from auth.users where email = 'owner@example.test'")).rows[0].id;
  jwt = await h.mintUserJwt(owner, SESSION);
  expect((await call("POST", "/v1/setup/claim", { display_name: "Chủ app" })).status).toBe(200);
  expect((await call("POST", "/v1/devices/register", { device_id: DEVICE, label: "E2E" })).status).toBe(200);
  const baseline = new Date(Date.now() - 10 * 86_400_000).toISOString();
  for (const [name, kind, institution, opening] of [
    ["VCB", "BANK", "Vietcombank", 5_000_000],
    ["MoMo", "WALLET", "MoMo", 300_000],
  ] as const) {
    acc[name] = (await cmd("ACCOUNT_CREATE", { kind, institution, name, opening_amount: String(opening), baseline_at: baseline })).account_id;
    expected[name] = opening;
  }
  const cats = (await call("GET", "/v1/categories")).json.data as any[];
  food = cats.find((c) => c.name === "Ăn uống" && c.type === "EXPENSE").id;
  salary = cats.find((c) => c.type === "INCOME").id;
}, 240_000);

afterAll(async () => {
  await h?.stop();
}, 60_000);

describe("transaction search, by id, Khoản này sai?", () => {
  let lunch = "";
  let lunchFixed = "";

  it("filters, search, paging and totals run on the server; cancelled rows never count", async () => {
    lunch = await create("EXPENSE", "VCB", 65_000, hoursAgo(5), { category_id: food, merchant: "Cơm tấm Thuận Kiều" });
    await create("INCOME", "VCB", 15_000_000, hoursAgo(6), { category_id: salary, note: "Lương T11" });
    const rent = await create("UNKNOWN_DEBIT", "MoMo", 535_000, hoursAgo(7), { note: "Tien nha thang 11" }); // the classifier may categorise it
    await create("TRANSFER", "VCB", 100_000, hoursAgo(8), { to_account_id: acc.MoMo });
    expected.VCB! += -65_000 + 15_000_000 - 100_000;
    expected.MoMo! += -535_000 + 100_000;
    // an edit voids the original: hidden by default and never counted
    lunchFixed = (await cmd("TX_CORRECT", { tx_id: lunch, expected_version: 2, reason: "Sửa trên ứng dụng", replacement: { kind: "EXPENSE", account_id: acc.VCB, amount: "70000", effective_at: hoursAgo(5), category_id: food, merchant: "Cơm tấm Thuận Kiều" } })).tx_id;
    expected.VCB! += 65_000 - 70_000;
    await expectBalances();

    const all = await list("?include_void=0");
    expect(all.meta).toMatchObject({ server_filter: true, totals: { income: "15000000", expense: "605000", count: 4 }, counts: { all: 4, expense: 2, income: 1, transfer: 1 } });
    expect(all.items.map((t) => t.id)).not.toContain(lunch);
    expect(all.items.find((t) => t.id === lunchFixed)).toMatchObject({ amount: "70000", related_tx_id: lunch, pair_id: null, merge_id: null });

    const withVoid = await list("?include_void=1");
    expect(withVoid.items.find((t) => t.id === lunch)).toMatchObject({ status: "VOID" });
    expect(withVoid.meta.totals).toEqual(all.meta.totals); // shown, not counted
    expect(withVoid.meta.counts.all).toBe(5);

    // "Chi tiêu" includes unclassified money-out; totals follow the same rule as the dashboard
    const spend = await list("?kinds=EXPENSE");
    expect(spend.items.map((t) => t.id).sort()).toEqual([lunchFixed, rent].sort());
    expect(spend.meta.totals).toMatchObject({ expense: "605000", income: "0" });
    expect(Number(spend.meta.totals.expense)).toBe(await monthExpense());

    // diacritic-free text, account name, amount digits
    expect((await list("?q=com%20tam")).items.map((t) => t.id)).toEqual([lunchFixed]);
    expect((await list("?q=535000")).items.map((t) => t.id)).toEqual([rent]);
    expect((await list("?q=momo&kinds=EXPENSE")).items.map((t) => t.id)).toEqual([rent]);
    expect((await list(`?accounts=${acc.MoMo}`)).meta.counts).toMatchObject({ all: 2, transfer: 1 }); // either side
    expect((await list(`?categories=${food}`)).items.map((t) => t.id)).toEqual([lunchFixed]);
    const from = encodeURIComponent(new Date(Date.now() - 6.5 * 3_600_000).toISOString());
    expect((await list(`?from=${from}`)).meta.counts.all).toBe(2);

    // keyset paging in both orders
    const p1 = await list("?include_void=0&limit=3");
    expect(p1.items).toHaveLength(3);
    const p2 = await list(`?include_void=0&limit=3&cursor=${p1.meta.next_cursor}`);
    expect(p2.items).toHaveLength(1);
    expect(p2.meta.next_cursor).toBeUndefined();
    expect([...p1.items, ...p2.items].map((t) => t.id)).toEqual(all.items.map((t) => t.id));
    const old = await list("?include_void=0&oldest_first=1&limit=2");
    expect(old.items[0].kind).toBe("TRANSFER");
    const old2 = await list(`?include_void=0&oldest_first=1&limit=2&cursor=${old.meta.next_cursor}`);
    expect([...old.items, ...old2.items].map((t) => t.id)).toEqual([...all.items].reverse().map((t) => t.id));

    // no filter -> the plain list as before; bad filters -> 400
    expect((await list("")).meta.server_filter).toBeUndefined();
    expect((await call("GET", "/v1/transactions?kinds=expense!")).status).toBe(400);
    expect((await call("GET", "/v1/transactions?from=yesterday")).status).toBe(400);
  });

  it("one transaction by id follows an edit to the one in effect", async () => {
    const r = await call("GET", `/v1/transactions/${lunch}`);
    expect(r.status).toBe(200);
    expect(r.json.data.tx).toMatchObject({ id: lunch, status: "VOID" });
    expect(r.json.data.current).toMatchObject({ id: lunchFixed, status: "POSTED", amount: "70000" });
    expect((await call("GET", `/v1/transactions/${lunchFixed}`)).json.data.current.id).toBe(lunchFixed);
    expect((await call("GET", `/v1/transactions/${crypto.randomUUID()}`)).status).toBe(404);
    expect((await call("GET", "/v1/transactions/not-a-uuid")).status).toBe(400);
  });

  it("Chuyển giữa tài khoản của tôi: owner-picked pair; plain cancel refused; Tách ra still works", async () => {
    const out = await create("UNKNOWN_DEBIT", "VCB", 300_000, hoursAgo(30), { note: "Nap vi" });
    const inn = await create("UNKNOWN_CREDIT", "MoMo", 300_000, hoursAgo(29));
    expected.VCB! -= 300_000;
    expected.MoMo! += 300_000;
    const cands = (await call("GET", `/v1/transactions/${out}/transfer-candidates`)).json.data as any[];
    expect(cands.map((t) => t.id)).toContain(inn);
    const before = await monthExpense();
    const r = await call("POST", `/v1/transactions/${out}/transfer`, { other_tx_id: inn });
    expect(r.status, JSON.stringify(r.json)).toBe(200);
    expect(r.json.data).toMatchObject({ state: "CONFIRMED" });
    const tr = await txOf(r.json.data.transfer_tx_id);
    expect(tr).toMatchObject({ kind: "TRANSFER", account_id: acc.VCB, to_account_id: acc.MoMo, pair_id: r.json.data.pair_id });
    expect(await monthExpense()).toBe(before - 300_000); // no longer spending
    await expectBalances();
    // opening the old money-out leads to the transfer
    expect((await call("GET", `/v1/transactions/${out}`)).json.data.current.id).toBe(tr.id);

    const rev = await cmdRaw("TX_REVERSE", { tx_id: tr.id, reason: "Nhập nhầm", expected_version: tr.version });
    expect([rev.status, rev.json.error?.code]).toEqual([422, "TRANSFER_PAIRED"]);
    const cor = await cmdRaw("TX_CORRECT", { tx_id: tr.id, expected_version: tr.version, reason: "Sửa", replacement: { kind: "TRANSFER", account_id: acc.VCB, to_account_id: acc.MoMo, amount: "1", effective_at: hoursAgo(30) } });
    expect([cor.status, cor.json.error?.code]).toEqual([422, "TRANSFER_PAIRED"]);
    await expectBalances();

    const undo = await call("POST", `/v1/transfers/${r.json.data.pair_id}/undo`);
    expect(undo.status, JSON.stringify(undo.json)).toBe(200);
    expect((await txOf(tr.id)).status).toBe("VOID");
    await expectBalances();
    expect(await monthExpense()).toBe(before);

    // only one side recorded: the other is just the own account
    const topup = await create("UNKNOWN_DEBIT", "VCB", 40_000, hoursAgo(28));
    const one = await call("POST", `/v1/transactions/${topup}/transfer`, { account_id: acc.MoMo });
    expect(one.status, JSON.stringify(one.json)).toBe(200);
    expected.VCB! -= 40_000;
    expected.MoMo! += 40_000;
    await expectBalances();
    expect((await call("POST", `/v1/transactions/${topup}/transfer`, { account_id: acc.MoMo })).status).toBe(422); // already booked
    expect((await call("POST", `/v1/transactions/${topup}/transfer`, { account_id: acc.MoMo, other_tx_id: inn })).status).toBe(400);
  });

  it("Trùng với khoản khác: owner-picked merge; plain cancel refused; Tách ra brings the copy back", async () => {
    const a = await create("EXPENSE", "VCB", 77_000, hoursAgo(50), { category_id: food, merchant: "Highlands" });
    const b = await create("UNKNOWN_DEBIT", "MoMo", 77_000, hoursAgo(10), { note: "Highlands Coffee" });
    expected.VCB! -= 77_000;
    expected.MoMo! -= 77_000;
    const cands = (await call("GET", `/v1/transactions/${b}/same-candidates`)).json.data as any[];
    expect(cands.map((t) => t.id)).toContain(a);
    const m = await call("POST", `/v1/transactions/${b}/same-merge`, { other_tx_id: a });
    expect(m.status, JSON.stringify(m.json)).toBe(200);
    expect(m.json.data).toMatchObject({ state: "CONFIRMED", keep_tx_id: a, dup_tx_id: b }); // the bank one stays
    expected.MoMo! += 77_000;
    await expectBalances();
    const keep = await txOf(a);
    expect(keep.merge_id).toBe(m.json.data.id);
    expect((await call("GET", `/v1/transactions/${b}`)).json.data.current.id).toBe(a);

    const rev = await cmdRaw("TX_REVERSE", { tx_id: a, reason: "Nhập nhầm", expected_version: keep.version });
    expect([rev.status, rev.json.error?.code]).toEqual([422, "SAME_PAYMENT_MERGED"]);
    expect((await call("POST", `/v1/transactions/${a}/same-merge`, { other_tx_id: a })).status).toBe(400);

    expect((await call("POST", `/v1/duplicates/${m.json.data.id}/undo`, {})).status).toBe(200);
    expected.MoMo! -= 77_000;
    await expectBalances();
    expect((await txOf(a)).merge_id).toBeNull();
  });

  it("Không tính vào thu chi: balance stays as the bank has it, every total leaves it out, and it can be counted again", async () => {
    const t = await create("EXPENSE", "VCB", 200_000, hoursAgo(3), { category_id: food, note: "Trả hộ bạn" });
    expected.VCB! -= 200_000;
    const before = await monthExpense();
    expect((await call("POST", `/v1/transactions/${t}/exclude`, { expected_version: 1 })).status).toBe(409);
    const r = await call("POST", `/v1/transactions/${t}/exclude`, { expected_version: 2 });
    expect(r.status, JSON.stringify(r.json)).toBe(200);
    await expectBalances(); // the money really left VCB
    expect(await monthExpense()).toBe(before - 200_000);
    const adj = await txOf(r.json.data.tx_id);
    expect(adj).toMatchObject({ kind: "ADJUSTMENT", excluded: true, flow: "out", related_tx_id: t, note: "Trả hộ bạn", amount: "200000" });
    const s = await list("?include_void=0");
    expect(s.items.map((x) => x.id)).toContain(adj.id);
    expect(Number(s.meta.totals.expense)).toBe(await monthExpense());
    expect((await call("GET", `/v1/transactions/${t}`)).json.data.current.id).toBe(adj.id);

    // "Tính lại vào thu chi"
    await cmd("TX_CORRECT", { tx_id: adj.id, expected_version: adj.version, reason: "Tính lại vào thu chi", replacement: { kind: "UNKNOWN_DEBIT", account_id: acc.VCB, amount: "200000", effective_at: hoursAgo(3), note: "Trả hộ bạn" } });
    await expectBalances();
    expect(await monthExpense()).toBe(before);
    // a transfer is never "excluded"
    const tr = (await list("?kinds=TRANSFER")).items[0];
    expect((await call("POST", `/v1/transactions/${tr.id}/exclude`, { expected_version: tr.version })).status).toBe(422);
  });
});
