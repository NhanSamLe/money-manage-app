import type { Context, Hono } from "hono";
import { z } from "zod";
import { serviceHeaders, type Config } from "../bootstrap/config";
import { DomainError } from "../shared/errors";

// Product review 2026-11-29 (migration 031, D-034):
//   GET  /v1/reports/month?month=YYYY-MM          RPT-01 per-day totals + income / spending by category, from the ledger
//   GET  /v1/debts/source-candidates              AUTO-03 "Dùng giao dịch đã có" (?flow=OUT|IN&amount=&at=)
//   GET / PUT /v1/push/cap                        AUTO-06 daily push cap for reminders and suggestions

export interface ReviewDeps {
  cfg: Config;
}

const UUID = z.string().uuid();
const ownerOf = (c: Context<any>): string => (c as any).get("owner");

function ok(c: Context<any>, data: unknown) {
  return c.json({ data, meta: { request_id: (c as any).get("rid") } });
}

function parseOr<T>(schema: z.ZodType<T>, v: unknown): T {
  const r = schema.safeParse(v);
  if (!r.success) throw new DomainError("VALIDATION_FAILED");
  return r.data;
}

async function rpc<T>(cfg: Config, name: string, args: Record<string, unknown>): Promise<T> {
  const res = await fetch(`${cfg.supabaseUrl}/rest/v1/rpc/${name}`, {
    method: "POST",
    headers: serviceHeaders(cfg),
    body: JSON.stringify(args),
    signal: AbortSignal.timeout(cfg.dbTimeoutMs),
  });
  if (!res.ok) {
    const body = (await res.json().catch(() => ({}))) as { code?: string; message?: string };
    if (body.code !== "P0001") console.log(JSON.stringify({ op: "rpc_failed", rpc: name, status: res.status, pg: body.code ?? null }));
    throw new DomainError(body.code === "P0001" && body.message ? body.message : "DB_ERROR");
  }
  return (await res.json()) as T;
}

/** First and last calendar day of YYYY-MM. */
export function monthDays(month: string): { from: string; to: string } {
  const m = /^(\d{4})-(0[1-9]|1[0-2])$/.exec(month);
  if (!m) throw new DomainError("VALIDATION_FAILED");
  const y = Number(m[1]);
  const mo = Number(m[2]);
  const last = new Date(Date.UTC(y, mo, 0)).getUTCDate();
  return { from: `${month}-01`, to: `${month}-${String(last).padStart(2, "0")}` };
}

export function registerReviewRoutes(app: Hono<any>, getDeps: (env: any) => ReviewDeps, auth: (c: Context<any>, next: () => Promise<void>) => Promise<unknown>) {
  app.get("/v1/reports/month", auth, async (c) => {
    const vnNow = new Date(Date.now() + 7 * 3_600_000).toISOString().slice(0, 7);
    const month = c.req.query("month") ?? vnNow;
    const { from, to } = monthDays(month);
    return ok(c, await rpc(getDeps(c.env).cfg, "pf_report_period", { p_owner: ownerOf(c), p_from: from, p_to: to }));
  });

  app.get("/v1/debts/source-candidates", auth, async (c) => {
    const q = parseOr(
      z.object({
        flow: z.enum(["OUT", "IN"]),
        amount: z.string().regex(/^[1-9][0-9]{0,14}$/).optional(),
        at: z.string().datetime({ offset: true }).optional(),
      }),
      c.req.query(),
    );
    return ok(
      c,
      await rpc(getDeps(c.env).cfg, "pf_debt_source_candidates", { p_owner: ownerOf(c), p_flow: q.flow, p_amount: q.amount ? Number(q.amount) : null, p_at: q.at ?? null }),
    );
  });

  app.get("/v1/push/cap", auth, async (c) => ok(c, await rpc(getDeps(c.env).cfg, "pf_push_cap_get", { p_owner: ownerOf(c) })));
  app.put("/v1/push/cap", auth, async (c) => {
    const b = parseOr(z.object({ daily_cap: z.number().int().min(0).max(30) }).strict(), await c.req.json().catch(() => null));
    return ok(c, await rpc(getDeps(c.env).cfg, "pf_push_cap_set", { p_owner: ownerOf(c), p_cap: b.daily_cap }));
  });
}
