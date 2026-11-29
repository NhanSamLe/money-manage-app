import type { Context, Hono } from "hono";
import { z } from "zod";
import type { Config } from "../bootstrap/config";
import { SupabaseTxGateway, type TxGateway, type TxSearchParams, type TxSearchResult } from "../modules/transactions/gateway";
import { DomainError } from "../shared/errors";

// Transactions beyond the plain list (migration 030): server-side search with ledger totals (GET /v1/transactions
// with filters, review TX-01/TX-02), one transaction by id for pushes and old links (TX-04), and "Khoản này sai?"
// for money MoMa recorded automatically (AUTO-04): merge with a copy, book as an own-account transfer, leave out of
// income / spending. Plain cancelling of a paired transfer or a merge result is refused by the database.

export interface TxDeps {
  cfg: Config;
  /** Injectable for tests; defaults to the Supabase RPC gateway. */
  xg?: TxGateway;
}

export const xgOf = (d: TxDeps): TxGateway => d.xg ?? new SupabaseTxGateway(d.cfg);

function ok(c: Context<any>, data: unknown) {
  return c.json({ data, meta: { request_id: (c as any).get("rid") } });
}
const ownerOf = (c: Context<any>): string => (c as any).get("owner");
const UUID = z.string().uuid();

function parseOr<T>(schema: z.ZodType<T, z.ZodTypeDef, any>, v: unknown): T {
  const r = schema.safeParse(v);
  if (!r.success) throw new DomainError("VALIDATION_FAILED");
  return r.data;
}

const list = (item: z.ZodTypeAny, max: number) =>
  z
    .string()
    .max(4000)
    .transform((s) => s.split(",").map((x) => x.trim()).filter(Boolean))
    .pipe(z.array(item).max(max));
const flag = z.enum(["1", "0", "true", "false"]).transform((v) => v === "1" || v === "true");
const KIND = z.string().regex(/^[A-Z_]{3,20}$/);
const SOURCE = z.enum(["MANUAL", "BANK", "AI", "NOTIFICATION", "IMPORT", "RECURRING", "SYSTEM"]);

/** Query keys that turn GET /v1/transactions into a server-side search. */
export const SEARCH_KEYS = ["from", "to", "kinds", "categories", "accounts", "sources", "q", "include_void", "oldest_first"] as const;

const SearchQuery = z.object({
  from: z.string().datetime({ offset: true }).optional(),
  to: z.string().datetime({ offset: true }).optional(),
  kinds: list(KIND, 20).optional(),
  categories: list(UUID, 50).optional(),
  accounts: list(UUID, 50).optional(),
  sources: list(SOURCE, 7).optional(),
  q: z.string().max(120).optional(),
  include_void: flag.optional(),
  oldest_first: flag.optional(),
});

/** The search filters of a GET /v1/transactions query, or null when none is given (the plain list). */
export function parseTxSearch(query: Record<string, string>): TxSearchParams | null {
  if (!SEARCH_KEYS.some((k) => query[k] !== undefined)) return null;
  const known = Object.fromEntries(SEARCH_KEYS.filter((k) => query[k] !== undefined).map((k) => [k, query[k]]));
  return parseOr(SearchQuery, known);
}

/**
 * Runs the search. Null when the database does not have migration 030 yet: the caller falls back to the plain list
 * and the app filters what it loaded (meta.server_filter absent).
 */
export async function searchTransactions(
  d: TxDeps,
  owner: string,
  p: TxSearchParams,
  limit: number,
  before: { at: string; id: string } | null,
): Promise<TxSearchResult | null> {
  try {
    return await xgOf(d).search(owner, { ...p, limit, ...(before ? { cursor_at: before.at, cursor_id: before.id } : {}) });
  } catch (e) {
    if (e instanceof DomainError && e.code === "DB_ERROR") return null;
    throw e;
  }
}

export function registerTransactionRoutes(
  app: Hono<any>,
  getDeps: (env: any) => TxDeps,
  auth: (c: Context<any>, next: () => Promise<void>) => Promise<unknown>,
) {
  // One transaction and the one in effect now ({tx, current}): opening a push or an old link never dead-ends.
  app.get("/v1/transactions/:id", auth, async (c) => {
    const id = parseOr(UUID, c.req.param("id"));
    const r = await xgOf(getDeps(c.env)).get(ownerOf(c), id);
    if (!r) throw new DomainError("NOT_FOUND");
    return ok(c, r);
  });

  // "Không tính vào thu chi": the balance stays as the bank has it, the money leaves every income / spending total.
  app.post("/v1/transactions/:id/exclude", auth, async (c) => {
    const id = parseOr(UUID, c.req.param("id"));
    const { expected_version } = parseOr(z.object({ expected_version: z.number().int().min(1) }).strict(), await c.req.json().catch(() => null));
    return ok(c, await xgOf(getDeps(c.env)).exclude(ownerOf(c), id, expected_version));
  });

  // "Trùng với khoản khác": other copies to pick, then merge (same undo as an accepted suggestion).
  app.get("/v1/transactions/:id/same-candidates", auth, async (c) => {
    const id = parseOr(UUID, c.req.param("id"));
    return ok(c, await xgOf(getDeps(c.env)).sameCandidates(ownerOf(c), id));
  });
  app.post("/v1/transactions/:id/same-merge", auth, async (c) => {
    const id = parseOr(UUID, c.req.param("id"));
    const { other_tx_id } = parseOr(z.object({ other_tx_id: UUID }).strict(), await c.req.json().catch(() => null));
    if (other_tx_id === id) throw new DomainError("VALIDATION_FAILED");
    return ok(c, await xgOf(getDeps(c.env)).sameMerge(ownerOf(c), id, other_tx_id));
  });

  // "Chuyển giữa tài khoản của tôi": the other side to pick (or just the other own account), booked as a transfer.
  app.get("/v1/transactions/:id/transfer-candidates", auth, async (c) => {
    const id = parseOr(UUID, c.req.param("id"));
    return ok(c, await xgOf(getDeps(c.env)).transferCandidates(ownerOf(c), id));
  });
  app.post("/v1/transactions/:id/transfer", auth, async (c) => {
    const id = parseOr(UUID, c.req.param("id"));
    const body = parseOr(
      z
        .union([z.object({ other_tx_id: UUID }).strict(), z.object({ account_id: UUID }).strict()]),
      await c.req.json().catch(() => null),
    );
    return ok(c, await xgOf(getDeps(c.env)).transferManual(ownerOf(c), id, body));
  });
}
