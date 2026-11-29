import type { Context, Hono } from "hono";
import type { Config } from "../bootstrap/config";
import type { FinanceGateway } from "../modules/ledger/ports";
import { actualMicro, buildRequestBody, estimateMicro, parseModelJson, type ProviderCall } from "../modules/ai/assistant";
import type { MemoryGateway } from "../modules/ai/memory-gateway";
import { requestTerms } from "../modules/ai/memory";
import { FILL_MAX_OUTPUT_TOKENS, FillBody, buildFillMessages, ctxOf, fillRules, formOf, mergeFill, needsAi, validateFields, type FillResult } from "../modules/ai/fill";
import { DomainError } from "../shared/errors";
import { mgOf } from "./routes-memory";

// POST /v1/ai/fill - "Bơ điền giúp": one sentence -> the fields of one form, as a proposal (never a write).
// Rules first (modules/ai/fill.ts); DeepSeek only when the rules are unsure, the form allows it and the app did not ask
// for rules only. Rate limited with the AI group (security.ts: every POST /v1/ai/* is "ai", 30/min per owner).
// Every AI call is reserved/settled in pf_ai_usage with feature "fill". Nothing here logs the owner's text.

export interface FillDeps {
  cfg: Config;
  gw: FinanceGateway;
  ai?: ProviderCall;
  mg?: MemoryGateway;
}

export interface FillHelpers {
  reserveAi(d: any, owner: string, est: number, feature?: string): Promise<string | null>;
}

const ownerOf = (c: Context<any>) => (c as any).get("owner") as string;

/** Vietnam local date (UTC+7). */
export function vnToday(now: Date): string {
  return new Date(now.getTime() + 7 * 3_600_000).toISOString().slice(0, 10);
}

/** The owner's own abbreviations (memory ALIAS rows relevant to the sentence). A failing memory read just skips them. */
async function aliasesFor(d: FillDeps, owner: string, text: string): Promise<{ from: string; to: string }[]> {
  try {
    const rows = await mgOf(d as never).relevant(owner, requestTerms(text), 24);
    const out: { from: string; to: string }[] = [];
    for (const r of rows) {
      if (r.kind !== "ALIAS") continue;
      const from = typeof r.value?.from === "string" ? r.value.from : r.key;
      const to = typeof r.value?.to === "string" ? r.value.to : "";
      if (from && to) out.push({ from, to });
    }
    return out.slice(0, 20);
  } catch {
    return [];
  }
}

export interface FillResponse extends FillResult {
  form: string;
  ai: boolean;
}

export async function runFill(d: FillDeps, h: FillHelpers, owner: string, body: unknown, now: Date = new Date()): Promise<FillResponse> {
  const parsed = FillBody.safeParse(body);
  if (!parsed.success) throw new DomainError("VALIDATION_FAILED");
  const form = formOf(parsed.data.form);
  if (!form) throw new DomainError("VALIDATION_FAILED");
  const serverToday = vnToday(now);
  // The phone's date wins only when it is within a day of the server's (time zone edge), never further.
  const today = parsed.data.context?.today && Math.abs(Date.parse(parsed.data.context.today) - Date.parse(serverToday)) <= 86_400_000 ? parsed.data.context.today : serverToday;
  const ctx = ctxOf(parsed.data.context, today, await aliasesFor(d, owner, parsed.data.text));
  const rules = fillRules(form, parsed.data.text, ctx);
  if (!d.ai || parsed.data.allow_ai === false || !needsAi(form, rules, ctx)) return { form: form.id, ai: false, ...rules };

  const { messages, bytes } = buildFillMessages(form, parsed.data.text, ctx, rules);
  const reservation = await h.reserveAi(d, owner, estimateMicro(bytes, FILL_MAX_OUTPUT_TOKENS), "fill");
  let out;
  try {
    out = await d.ai(buildRequestBody(messages, FILL_MAX_OUTPUT_TOKENS));
  } catch {
    // The rules answer still stands: the owner gets a partial form instead of an error.
    if (reservation) await d.gw.aiMarkUnknown(owner, reservation).catch(() => undefined);
    return { form: form.id, ai: false, ...rules };
  }
  if (reservation) await d.gw.aiSettle(owner, reservation, actualMicro(out.usage, now)).catch(() => undefined);
  let raw: unknown;
  try {
    raw = parseModelJson(out.content);
  } catch {
    return { form: form.id, ai: false, ...rules };
  }
  // Model output: schema-validated, unknown / invalid fields dropped, confidence capped below "sure".
  const ai = validateFields(form, (raw && typeof raw === "object" ? raw : {}) as Record<string, unknown>, ctx, 0.85);
  return { form: form.id, ai: true, ...mergeFill(rules, ai) };
}

export function registerAiFillRoutes(app: Hono<any>, getDeps: (env: any) => FillDeps, auth: (c: Context<any>, next: () => Promise<void>) => Promise<unknown>, h: FillHelpers) {
  app.post("/v1/ai/fill", auth, async (c) => {
    const d = getDeps(c.env);
    const body = await c.req.json().catch(() => null);
    const data = await runFill(d, h, ownerOf(c), body);
    // Form id, path and whether AI ran: never the sentence, never field values (PII).
    console.log(JSON.stringify({ op: "ai.fill", form: data.form, ai: data.ai, fields: Object.keys(data.fields).length }));
    return c.json({ data, meta: { request_id: (c as any).get("rid") } });
  });
}
