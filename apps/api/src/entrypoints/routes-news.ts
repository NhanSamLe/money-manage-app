import type { Context, Hono } from "hono";
import { z } from "zod";
import { internalSecret, type Config } from "../bootstrap/config";
import { MODEL, MONTHLY_CAP_MICRO, actualMicro, estimateMicro, type ProviderCall } from "../modules/ai/assistant";
import { SupabaseKnowledgeGateway, type KnowledgeGateway } from "../modules/knowledge/gateway";
import {
  MARKET_DISCLAIMER,
  SYMBOL_LABEL,
  buildRows,
  formatValue,
  indicators,
  significantMoves,
  sjcPremium,
  type Indicators,
  type MarketIngest,
} from "../modules/knowledge/market";
import { applyDigest, digestRequest, type Digest, type DigestItem, type MarketMove } from "../modules/news/digest";
import { SLOT_PLAN, TOPICS, isSlot, isTopic, slotFor, type Slot } from "../modules/news/sources";
import { adaptInterests, interestsFrom, scoreAndSelect, tokens, type Candidate } from "../modules/news/select";
import type { FinanceGateway } from "../modules/ledger/ports";
import { DomainError } from "../shared/errors";
import { secretEquals } from "./routes-insights";

// Daily news + market knowledge (D-030). News NEVER goes to Postgres: each run is one Workers KV key (48 h TTL), plus
// a small index and a "seen" set. Postgres keeps only market rows (kn_price / kn_macro), the owner's watchlist, items
// they tapped "Lưu" and the learned interest profile. Fetching, parsing and the heavy lifting run in GitHub Actions
// (scripts/news-collect.ts) which posts compact results here with the cron secret; the Worker only scores, makes one
// DeepSeek call per run and serves reads, so every request stays far under the 10 ms CPU limit.

/** The subset of a Workers KV namespace used here (tests pass a Map-backed fake). */
export interface NewsKv {
  get(key: string): Promise<string | null>;
  put(key: string, value: string, options?: { expirationTtl?: number }): Promise<void>;
}

export interface NewsDeps {
  cfg: Config;
  gw: FinanceGateway;
  ai?: ProviderCall;
  /** Injectable for tests; defaults to the Supabase RPC gateway. */
  kn?: KnowledgeGateway;
}

export const RUN_TTL_S = 48 * 3600;
const SEEN_TTL_S = 72 * 3600;
const SEEN_MAX = 600;
const INDEX_KEY = "news:index";
const SEEN_KEY = "news:seen";

const knOf = (d: NewsDeps): KnowledgeGateway => d.kn ?? new SupabaseKnowledgeGateway(d.cfg);

/** Request validation: any schema failure is a 400 VALIDATION_FAILED (never an unexpected 503). */
function valid<T>(schema: z.ZodType<T, z.ZodTypeDef, unknown>, v: unknown): T {
  const r = schema.safeParse(v);
  if (!r.success) throw new DomainError("VALIDATION_FAILED");
  return r.data;
}

async function jsonBody(c: Context<any>): Promise<unknown> {
  return c.req.json().catch(() => {
    throw new DomainError("VALIDATION_FAILED");
  });
}

function ok(c: Context<any>, data: unknown) {
  return c.json({ data, meta: { request_id: (c as any).get("rid") } });
}

async function internalOwner(c: Context<any>, d: NewsDeps): Promise<string | null> {
  const secret = internalSecret(d.cfg, "news"); // audit M-06: per-purpose secret
  if (!secret) throw new DomainError("NOT_FOUND");
  if (!(await secretEquals(c.req.header("x-cron-secret") ?? "", secret))) throw new DomainError("UNAUTHENTICATED");
  return (await d.gw.getOwnerId()) ?? null;
}

async function kvJson<T>(kv: NewsKv | undefined, key: string): Promise<T | null> {
  if (!kv) return null;
  try {
    const raw = await kv.get(key);
    return raw ? (JSON.parse(raw) as T) : null;
  } catch {
    return null;
  }
}

export function runKey(slot: Slot, at: Date): string {
  const vn = new Date(at.getTime() + 7 * 3_600_000).toISOString().slice(0, 10);
  return `news:run:${vn}:${slot}`;
}

// ------------------------------------------------------------------ market helpers
const MARKET_SYMBOLS_CORE = ["GOLD_SJC", "GOLD_RING", "XAU", "USDVND", "EURVND", "VNINDEX", "HNX", "UPCOM"];

export async function marketView(kn: KnowledgeGateway, owner: string, days: number) {
  const series = await kn.market(owner, days, null);
  const ind: Indicators[] = [];
  for (const [sym, s] of Object.entries(series)) {
    const i = indicators(sym, s);
    if (i) ind.push(i);
  }
  const get = (s: string) => ind.find((i) => i.symbol === s);
  const usd = series.USDVND?.[series.USDVND.length - 1];
  const premium = sjcPremium(get("GOLD_SJC")?.last, get("XAU")?.last, usd ? Number(usd.sell ?? usd.value) : undefined);
  const order = (s: string) => {
    const k = MARKET_SYMBOLS_CORE.indexOf(s);
    return k < 0 ? 100 : k;
  };
  return {
    indicators: ind
      .sort((a, b) => order(a.symbol) - order(b.symbol) || a.symbol.localeCompare(b.symbol))
      .map((i) => ({ ...i, label: SYMBOL_LABEL[i.symbol] ?? i.symbol, display: formatValue(i.symbol, i.last) })),
    series: Object.fromEntries(Object.entries(series).map(([k, v]) => [k, v.map((p) => ({ day: p.day, value: Number(p.value) }))])),
    sjc_premium: premium,
    disclaimer: MARKET_DISCLAIMER,
  };
}

async function marketMoves(kn: KnowledgeGateway, owner: string): Promise<MarketMove[]> {
  try {
    const series = await kn.market(owner, 10, MARKET_SYMBOLS_CORE);
    const ind = Object.entries(series)
      .map(([s, v]) => indicators(s, v))
      .filter((x): x is Indicators => !!x);
    return significantMoves(ind).map((i) => ({ symbol: i.symbol, label: SYMBOL_LABEL[i.symbol] ?? i.symbol, now: formatValue(i.symbol, i.last), pct: i.change_1d ?? 0 }));
  } catch {
    return [];
  }
}

// ------------------------------------------------------------------ news run
const candidateSchema = z.object({
  src: z.string().min(1).max(40),
  title: z.string().min(1).max(300),
  url: z.string().url().max(600),
  desc: z.string().max(400).default(""),
  at: z.string().max(40).default(""),
});
const ingestSchema = z.object({
  slot: z.string().optional(),
  at: z.string().datetime({ offset: true }).optional(),
  candidates: z.array(candidateSchema).max(120),
});

/** Keywords from what the owner saved recently: words that appear in ≥ 2 saved titles. */
export function savedKeywords(titles: string[]): string[] {
  const n = new Map<string, number>();
  for (const t of titles) for (const w of new Set(tokens(t))) if (w.length >= 3 && !/^\d+$/.test(w)) n.set(w, (n.get(w) ?? 0) + 1);
  return [...n.entries()].filter(([, c]) => c >= 2).sort((a, b) => b[1] - a[1]).slice(0, 20).map(([w]) => w);
}

export interface NewsRunResult {
  slot: Slot;
  key: string;
  read: number;
  shortlisted: number;
  items: number;
  ai: boolean;
  kv: boolean;
  dropped: { seen: number; untrusted: number; stale: number };
  adapted?: number;
}

export async function runNews(d: NewsDeps, kv: NewsKv | undefined, owner: string, input: z.infer<typeof ingestSchema>): Promise<NewsRunResult> {
  const now = input.at ? new Date(input.at) : new Date();
  const slot: Slot = input.slot && isSlot(input.slot) ? input.slot : slotFor(now);
  const kn = knOf(d);
  const [rows, saved] = await Promise.all([kn.interests(owner).catch(() => []), kn.savedList(owner, 30).catch(() => [])]);
  const interests = interestsFrom(rows, savedKeywords(saved.map((s) => s.title)));
  const seenRaw = (await kvJson<string[]>(kv, SEEN_KEY)) ?? [];
  const sel = scoreAndSelect({ candidates: input.candidates as Candidate[], slot, now, interests, seen: new Set(seenRaw) });
  const moves = sel.shortlist.length ? await marketMoves(kn, owner) : [];

  let content: string | null = null;
  if (d.ai && sel.shortlist.length) {
    const { body, bytes, maxTokens } = digestRequest(slot, sel.shortlist, moves);
    let reservation: { id: string } | null = null;
    try {
      reservation = await d.gw.aiReserve(owner, estimateMicro(bytes, maxTokens), MONTHLY_CAP_MICRO, "deepseek", MODEL, "news");
    } catch {
      reservation = null; // budget / DB problem: the digest still goes out with titles only
    }
    if (reservation) {
      try {
        const r = await d.ai(body);
        content = r.content;
        await d.gw.aiSettle(owner, reservation.id, actualMicro(r.usage, now)).catch(() => undefined);
      } catch {
        await d.gw.aiMarkUnknown(owner, reservation.id).catch(() => undefined);
      }
    }
  }
  const digest: Digest = applyDigest(slot, sel.shortlist, content, now, moves.length > 0);
  const key = runKey(slot, now);
  let wrote = false;
  if (kv && digest.items.length) {
    try {
      await kv.put(key, JSON.stringify(digest), { expirationTtl: RUN_TTL_S });
      const index = ((await kvJson<{ key: string; at: string }[]>(kv, INDEX_KEY)) ?? []).filter((e) => e.key !== key && Date.parse(e.at) > now.getTime() - RUN_TTL_S * 1000);
      await kv.put(INDEX_KEY, JSON.stringify([{ key, at: digest.at }, ...index].slice(0, 10)), { expirationTtl: RUN_TTL_S });
      // remember both the link and the event of everything shown, so later runs never repeat it
      const shown = sel.shortlist.filter((s) => digest.items.some((i) => i.id === s.id));
      const seen = [...shown.flatMap((s) => [s.id, s.key]), ...seenRaw];
      await kv.put(SEEN_KEY, JSON.stringify([...new Set(seen)].slice(0, SEEN_MAX)), { expirationTtl: SEEN_TTL_S });
      wrote = true;
    } catch {
      wrote = false;
    }
  }
  const result: NewsRunResult = { slot, key, read: sel.read, shortlisted: sel.shortlist.length, items: digest.items.length, ai: digest.ai, kv: wrote, dropped: sel.dropped };
  // Weekly adaptation of the interest profile: Sunday evening run, deterministic, undoable.
  const vnDow = new Date(now.getTime() + 7 * 3_600_000).getUTCDay();
  if (slot === "wp" && vnDow === 0 && rows.length) {
    const changes = adaptInterests(rows);
    if (changes.length) {
      await kn.applyInterests(owner, changes.map((c) => ({ topic: c.topic, weight: c.weight })), true).catch(() => undefined);
      result.adapted = changes.length;
    }
  }
  return result;
}

/** Items of the runs in the last 24 h (newest run first, no duplicates) + the newest market sentence. */
export async function todayFeed(kv: NewsKv | undefined, now: Date = new Date()) {
  if (!kv) return { available: false, items: [] as DigestItem[], market_note: "", runs: [] as { label: string; at: string }[] };
  const index = (await kvJson<{ key: string; at: string }[]>(kv, INDEX_KEY)) ?? [];
  const recent = index.filter((e) => Date.parse(e.at) > now.getTime() - 24 * 3_600_000).slice(0, 4);
  const runs = (await Promise.all(recent.map((e) => kvJson<Digest>(kv, e.key)))).filter((r): r is Digest => !!r);
  const seen = new Set<string>();
  const items: (DigestItem & { run: string })[] = [];
  for (const r of runs) for (const i of r.items) if (!seen.has(i.id)) {
    seen.add(i.id);
    items.push({ ...i, run: r.label });
  }
  return {
    available: true,
    items,
    market_note: runs.find((r) => r.market_note)?.market_note ?? "",
    runs: runs.map((r) => ({ label: r.label, at: r.at })),
  };
}

// ------------------------------------------------------------------ routes
const signalSchema = z.object({ topic: z.string().max(30), action: z.enum(["open", "save", "skip"]) });
const saveSchema = z.object({
  title: z.string().trim().min(1).max(200),
  summary: z.string().trim().max(400).default(""),
  url: z.string().url().max(500).refine((u) => /^https?:\/\//.test(u)),
  source: z.string().trim().min(1).max(60),
  topic: z.string().max(30),
});
const macroSchema = z.object({
  rows: z
    .array(
      z.object({
        kind: z.enum(["CPI_MOM", "CPI_YOY", "CPI_AVG_YTD", "CORE_INFLATION_YOY", "MORTGAGE_RATE", "DEPOSIT_RATE", "APT_PRICE_M2", "APT_PRICE_YOY"]),
        period: z.string().regex(/^\d{4}(-(0[1-9]|1[0-2])|-Q[1-4])?$/),
        region: z.string().trim().min(1).max(20).default("VN"),
        value: z.number().finite().min(-100).max(1e9),
        unit: z.string().trim().min(1).max(20),
        source: z.string().trim().min(1).max(80).default("Tự nhập"),
        url: z.string().url().max(500).nullable().optional(),
      }),
    )
    .min(1)
    .max(20),
});
const watchSchema = z.object({ symbols: z.array(z.string().trim().toUpperCase().regex(/^[A-Z0-9]{2,10}$/)).max(20) });
const marketIngestSchema = z.object({ at: z.string().datetime({ offset: true }) }).passthrough();

export function registerNewsRoutes(
  app: Hono<any>,
  getDeps: (env: any) => NewsDeps,
  getKv: (env: any) => NewsKv | undefined,
  auth: (c: Context<any>, next: () => Promise<void>) => Promise<unknown>,
) {
  // ---- internal (GitHub Actions collector, x-cron-secret)
  app.get("/v1/internal/news/plan", async (c) => {
    const d = getDeps(c.env);
    const owner = await internalOwner(c, d);
    const slot = slotFor(new Date());
    const watchlist = owner ? await knOf(d).watchList(owner).catch(() => []) : [];
    return ok(c, { slot, plan: SLOT_PLAN[slot], watchlist, kv: !!getKv(c.env) });
  });

  app.post("/v1/internal/knowledge/ingest", async (c) => {
    const d = getDeps(c.env);
    const owner = await internalOwner(c, d);
    if (!owner) return ok(c, { owner: false });
    const body = valid(marketIngestSchema, await jsonBody(c)) as unknown as MarketIngest;
    const rows = buildRows(body);
    const r = rows.length ? await knOf(d).upsertPrices(owner, rows) : { upserted: 0 };
    return ok(c, { upserted: r.upserted, rows: rows.map((x) => ({ symbol: x.symbol, day: x.day, source: x.source, verified: x.verified })) });
  });

  app.post("/v1/internal/news/ingest", async (c) => {
    const d = getDeps(c.env);
    const owner = await internalOwner(c, d);
    if (!owner) return ok(c, { owner: false });
    const input = valid(ingestSchema, await jsonBody(c));
    return ok(c, await runNews(d, getKv(c.env), owner, input));
  });

  // ---- owner reads
  app.get("/v1/news/today", auth, async (c) => ok(c, await todayFeed(getKv(c.env))));

  app.post("/v1/news/signal", auth, async (c) => {
    const b = valid(signalSchema, await jsonBody(c));
    if (!isTopic(b.topic)) throw new DomainError("VALIDATION_FAILED");
    await knOf(getDeps(c.env)).signal((c as any).get("owner"), b.topic, b.action, TOPICS[b.topic].weight);
    return ok(c, { ok: true });
  });

  app.post("/v1/news/save", auth, async (c) => {
    const b = valid(saveSchema, await jsonBody(c));
    if (!isTopic(b.topic)) throw new DomainError("VALIDATION_FAILED");
    const d = getDeps(c.env);
    const owner = (c as any).get("owner") as string;
    const saved = await knOf(d).savedAdd(owner, { title: b.title, summary: b.summary, url: b.url, source: b.source, topic: b.topic });
    await knOf(d).signal(owner, b.topic, "save", TOPICS[b.topic].weight).catch(() => undefined);
    return ok(c, saved);
  });

  app.get("/v1/news/saved", auth, async (c) => {
    const limit = valid(z.coerce.number().int().min(1).max(500).default(100), c.req.query("limit") ?? undefined);
    return ok(c, await knOf(getDeps(c.env)).savedList((c as any).get("owner"), limit));
  });

  app.delete("/v1/news/saved/:id", auth, async (c) => {
    const id = z.string().uuid().safeParse(c.req.param("id"));
    if (!id.success) throw new DomainError("VALIDATION_FAILED");
    return ok(c, await knOf(getDeps(c.env)).savedDelete((c as any).get("owner"), id.data));
  });

  app.get("/v1/news/interests", auth, async (c) => {
    const rows = await knOf(getDeps(c.env)).interests((c as any).get("owner"));
    const by = new Map(rows.map((r) => [r.topic, r]));
    const list = (Object.keys(TOPICS) as (keyof typeof TOPICS)[]).map((t) => {
      const r = by.get(t);
      return {
        topic: t,
        label: TOPICS[t].label,
        it: TOPICS[t].it,
        default: TOPICS[t].weight,
        weight: r ? Number(r.weight) : TOPICS[t].weight,
        prev_weight: r?.prev_weight ?? null,
        changed_at: r?.changed_at ?? null,
        opens: r?.opens ?? 0,
        saves: r?.saves ?? 0,
        skips: r?.skips ?? 0,
      };
    });
    return ok(c, list);
  });

  app.put("/v1/news/interests", auth, async (c) => {
    const b = valid(z.object({ topic: z.string().max(30), weight: z.number().min(0).max(1) }), await jsonBody(c));
    if (!isTopic(b.topic)) throw new DomainError("VALIDATION_FAILED");
    await knOf(getDeps(c.env)).applyInterests((c as any).get("owner"), [{ topic: b.topic, weight: Math.round(b.weight * 100) / 100 }], false);
    return ok(c, { topic: b.topic, weight: b.weight });
  });

  app.post("/v1/news/interests/:topic/undo", auth, async (c) => {
    const t = c.req.param("topic") ?? "";
    if (!isTopic(t)) throw new DomainError("VALIDATION_FAILED");
    return ok(c, await knOf(getDeps(c.env)).undoInterest((c as any).get("owner"), t));
  });

  app.get("/v1/knowledge/market", auth, async (c) => {
    const days = valid(z.coerce.number().int().min(7).max(800).default(120), c.req.query("days") ?? undefined);
    return ok(c, await marketView(knOf(getDeps(c.env)), (c as any).get("owner"), days));
  });

  app.get("/v1/knowledge/macro", auth, async (c) => ok(c, await knOf(getDeps(c.env)).macro((c as any).get("owner"))));

  app.put("/v1/knowledge/macro", auth, async (c) => {
    const b = valid(macroSchema, await jsonBody(c));
    const rows = b.rows.map((r) => ({ ...r, url: r.url ?? null, verified: false, manual: true }));
    return ok(c, await knOf(getDeps(c.env)).upsertMacro((c as any).get("owner"), rows));
  });

  app.get("/v1/knowledge/watchlist", auth, async (c) => ok(c, await knOf(getDeps(c.env)).watchList((c as any).get("owner"))));

  app.put("/v1/knowledge/watchlist", auth, async (c) => {
    const b = valid(watchSchema, await jsonBody(c));
    return ok(c, await knOf(getDeps(c.env)).watchSet((c as any).get("owner"), [...new Set(b.symbols)]));
  });
}
