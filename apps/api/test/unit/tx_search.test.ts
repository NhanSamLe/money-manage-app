import { describe, expect, it } from "vitest";
import type { Config } from "../../src/bootstrap/config";
import { parseTxSearch, searchTransactions } from "../../src/entrypoints/routes-transactions";
import type { TxGateway } from "../../src/modules/transactions/gateway";
import { DomainError } from "../../src/shared/errors";

const UUID_A = "11111111-1111-4111-8111-111111111111";
const UUID_B = "22222222-2222-4222-8222-222222222222";

describe("GET /v1/transactions filters (migration 030)", () => {
  it("no filter key -> the plain list (null); paging keys alone are not filters", () => {
    expect(parseTxSearch({})).toBeNull();
    expect(parseTxSearch({ limit: "50", cursor: "abc" })).toBeNull();
  });

  it("parses lists, flags and dates", () => {
    expect(
      parseTxSearch({
        kinds: "EXPENSE,TRANSFER",
        categories: `${UUID_A},${UUID_B}`,
        accounts: UUID_A,
        sources: "BANK,NOTIFICATION",
        q: "cơm tấm",
        include_void: "1",
        oldest_first: "false",
        from: "2026-11-01T00:00:00.000Z",
        to: "2026-11-30T17:00:00+07:00",
      }),
    ).toEqual({
      kinds: ["EXPENSE", "TRANSFER"],
      categories: [UUID_A, UUID_B],
      accounts: [UUID_A],
      sources: ["BANK", "NOTIFICATION"],
      q: "cơm tấm",
      include_void: true,
      oldest_first: false,
      from: "2026-11-01T00:00:00.000Z",
      to: "2026-11-30T17:00:00+07:00",
    });
    expect(parseTxSearch({ include_void: "0" })).toEqual({ include_void: false });
  });

  it("rejects bad values", () => {
    for (const q of [{ kinds: "expense" }, { categories: "x" }, { sources: "BOT" }, { include_void: "yes" }, { from: "yesterday" }, { q: "x".repeat(121) }]) {
      expect(() => parseTxSearch(q as Record<string, string>), JSON.stringify(q)).toThrow(DomainError);
    }
  });

  it("passes the page cursor and falls back to the plain list on a database without migration 030", async () => {
    const seen: unknown[] = [];
    const ok: Partial<TxGateway> = {
      search: async (_o, p) => {
        seen.push(p);
        return { items: [], has_more: false, next: null, totals: { income: "0", expense: "0", count: 0 }, counts: { all: 0, expense: 0, income: 0, transfer: 0 } };
      },
    };
    const cfg = {} as Config;
    expect(await searchTransactions({ cfg, xg: ok as TxGateway }, "o", { q: "a" }, 20, { at: "2026-11-01T00:00:00Z", id: UUID_A })).not.toBeNull();
    expect(seen[0]).toEqual({ q: "a", limit: 20, cursor_at: "2026-11-01T00:00:00Z", cursor_id: UUID_A });
    const old: Partial<TxGateway> = { search: async () => { throw new DomainError("DB_ERROR"); } };
    expect(await searchTransactions({ cfg, xg: old as TxGateway }, "o", { q: "a" }, 20, null)).toBeNull();
    const refused: Partial<TxGateway> = { search: async () => { throw new DomainError("VALIDATION_FAILED"); } };
    await expect(searchTransactions({ cfg, xg: refused as TxGateway }, "o", {}, 20, null)).rejects.toThrow("VALIDATION_FAILED");
  });
});
