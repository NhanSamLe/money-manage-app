// MoMa news + market collector (D-030). Runs in GitHub Actions (free, public repo) — never in the 10 ms Worker.
//   npm run news:collect                             (from apps/api; tsx is a pinned devDependency)
// Env: NEWS_INGEST_SECRET (required unless DRY_RUN; legacy CRON_SECRET accepted), BTMC_KEY (optional), MOMA_API (default production), SLOT (m|n|e|wa|wp, default by VN time),
//      DRY_RUN=1 (fetch + parse + print, no POST), WATCHLIST=FPT,VNM (dry run only; otherwise from the API).
// Polite by design: sequential requests with a pause, a clear generic User-Agent, each source read at most once per
// run (Vietcombank asks for ≤ 1 request / 5 minutes; we do 3 a day). Only headline + short description + link leave
// this script; full articles and images are never fetched.
import { readFileSync } from "node:fs";
import { join } from "node:path";
import type { MarketIngest } from "../src/modules/knowledge/market";
import {
  parseBtmc,
  parseErApi,
  parseFeed,
  parseFinfo,
  parseGoldApi,
  parseHnAlgolia,
  parseOhlc,
  parseOsvBatch,
  parsePackageLock,
  parsePnj,
  parsePubspecLock,
  parseVcb,
  type Bar,
  type Dependency,
} from "../src/modules/news/parse";
import type { Candidate } from "../src/modules/news/select";
import { FEEDS, SLOT_PLAN, feedsFor, isSlot, slotFor, type Slot } from "../src/modules/news/sources";

const API = (process.env.MOMA_API ?? "https://moma-api.superaicore.indevs.in").replace(/\/$/, "");
// Audit M-06: its own secret (NEWS_INGEST_SECRET); CRON_SECRET only as a fallback while switching.
const SECRET = process.env.NEWS_INGEST_SECRET ?? process.env.CRON_SECRET ?? "";
const DRY = process.env.DRY_RUN === "1";
/** Dry run only: probe EVERY source once (all feeds, stocks, advisories) to check the parsers against live data. */
const ALL = DRY && process.env.DRY_ALL === "1";
const UA = "MoMa/1.0 (personal finance app; low-rate RSS reader)";
const PAUSE_MS = 400;

type Status = { source: string; ok: boolean; status?: number; items?: number; note?: string };
const report: Status[] = [];
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

async function get(source: string, url: string, init: RequestInit = {}): Promise<Response | null> {
  try {
    const res = await fetch(url, { ...init, headers: { "user-agent": UA, accept: "*/*", ...(init.headers ?? {}) }, signal: AbortSignal.timeout(20_000) });
    if (!res.ok) report.push({ source, ok: false, status: res.status });
    return res.ok ? res : null;
  } catch (e) {
    report.push({ source, ok: false, note: String(e).slice(0, 80) });
    return null;
  } finally {
    await sleep(PAUSE_MS);
  }
}
async function json(source: string, url: string, init?: RequestInit): Promise<unknown> {
  const r = await get(source, url, init);
  if (!r) return null;
  try {
    return await r.json();
  } catch {
    report.push({ source, ok: false, note: "bad json" });
    return null;
  }
}
async function text(source: string, url: string): Promise<string | null> {
  const r = await get(source, url);
  return r ? await r.text() : null;
}
const okIf = (source: string, n: number) => {
  if (n > 0) report.push({ source, ok: true, items: n });
  else if (!report.some((s) => s.source === source)) report.push({ source, ok: false, note: "parsed nothing" });
};

async function api(path: string, body?: unknown): Promise<unknown> {
  const res = await fetch(`${API}${path}`, {
    method: body === undefined ? "GET" : "POST",
    headers: { "x-cron-secret": SECRET, "content-type": "application/json", "user-agent": UA },
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
    signal: AbortSignal.timeout(60_000),
  });
  const j = (await res.json().catch(() => ({}))) as { data?: unknown; error?: { code?: string } };
  if (!res.ok) throw new Error(`${path} → ${res.status} ${j.error?.code ?? ""}`);
  return j.data;
}

// ------------------------------------------------------------------ markets
const INDICES: [string, string][] = [["VNINDEX", "VNINDEX"], ["HNX", "HNX"], ["UPCOM", "UPCOM"]];

async function collectMarkets(withStocks: boolean, watchlist: string[]): Promise<MarketIngest> {
  const m: MarketIngest = { at: new Date().toISOString() };
  const pnj = parsePnj(await json("PNJ", "https://edge-api.pnj.io/ecom-frontend/v1/get-gold-price?zone=00"));
  okIf("PNJ", Number(!!pnj.sjc) + Number(!!pnj.ring));
  // Audit M-06: the BTMC key comes from the Actions secret BTMC_KEY (never in the repo); without it BTMC is skipped.
  const btmcKey = process.env.BTMC_KEY ?? "";
  const btmc = parseBtmc(btmcKey ? await json("BTMC", `https://api.btmc.vn/api/BTMCAPI/getpricebtmc?key=${encodeURIComponent(btmcKey)}`) : null);
  if (btmcKey) okIf("BTMC", Number(!!btmc.sjc) + Number(!!btmc.ring) + Number(!!btmc.world));
  else report.push({ source: "BTMC", ok: false, note: "BTMC_KEY not set" });
  m.gold = { pnj, btmc };
  const xau = parseGoldApi(await json("gold-api.com", "https://api.gold-api.com/price/XAU"));
  okIf("gold-api.com", xau ? 1 : 0);
  if (xau) m.xau = { goldapi: xau };
  const vcbXml = await text("Vietcombank", "https://portal.vietcombank.com.vn/Usercontrols/TVPortal.TyGia/pXML.aspx");
  const vcb = vcbXml ? parseVcb(vcbXml) : {};
  okIf("Vietcombank", Object.keys(vcb).length);
  m.fx = { vcb };
  if (!vcb.USD) {
    const er = parseErApi(await json("open.er-api.com", "https://open.er-api.com/v6/latest/USD"));
    okIf("open.er-api.com", er ? 1 : 0);
    if (er) m.fx.er_usd = er;
  }
  if (withStocks) {
    const to = Math.floor(Date.now() / 1000);
    const from = to - 45 * 86_400;
    const vnd: Record<string, Bar[]> = {};
    const dnse: Record<string, Bar[]> = {};
    for (const [sym, dsym] of INDICES) {
      vnd[sym] = parseOhlc(await json(`VNDirect ${sym}`, `https://dchart-api.vndirect.com.vn/dchart/history?resolution=D&symbol=${sym}&from=${from}&to=${to}`));
      okIf(`VNDirect ${sym}`, vnd[sym].length);
      dnse[sym] = parseOhlc(await json(`DNSE ${sym}`, `https://services.entrade.com.vn/chart-api/v2/ohlcs/index?symbol=${dsym}&resolution=1D&from=${from}&to=${to}`));
      okIf(`DNSE ${sym}`, dnse[sym].length);
    }
    m.index = { vndirect: vnd, dnse };
    const sv: Record<string, Bar[]> = {};
    const sd: Record<string, Bar[]> = {};
    for (const code of watchlist.slice(0, 20)) {
      sv[code] = parseFinfo(await json(`VNDirect ${code}`, `https://api-finfo.vndirect.com.vn/v4/stock_prices?q=code:${code}&sort=date&size=2`));
      okIf(`VNDirect ${code}`, sv[code].length);
      sd[code] = parseOhlc(await json(`DNSE ${code}`, `https://services.entrade.com.vn/chart-api/v2/ohlcs/stock?symbol=${code}&resolution=1D&from=${from}&to=${to}`));
      okIf(`DNSE ${code}`, sd[code].length);
    }
    m.stocks = { vndirect: sv, dnse: sd };
  }
  return m;
}

// ------------------------------------------------------------------ news
async function collectNews(slot: Slot): Promise<Candidate[]> {
  const perFeed: Candidate[][] = [];
  for (const f of ALL ? FEEDS : feedsFor(slot)) {
    const items = f.format === "hn" ? parseHnAlgolia(await json(f.name, f.url), f.take) : await (async () => {
      const xml = await text(f.name, f.url);
      return xml ? parseFeed(xml, f.take) : [];
    })();
    okIf(f.name, items.length);
    perFeed.push(items.map((h) => ({ src: f.id, title: h.title, url: h.url, desc: h.desc, at: h.at })));
  }
  // round-robin across feeds until the run's read budget is used (no single feed crowds the others out)
  const out: Candidate[] = [];
  const budget = ALL ? 200 : SLOT_PLAN[slot].read;
  for (let i = 0; out.length < budget; i++) {
    let any = false;
    for (const list of perFeed) {
      if (list[i] && out.length < budget) {
        out.push(list[i]!);
        any = true;
      }
    }
    if (!any) break;
  }
  return out;
}

/** Morning runs only: OSV (official vulnerability DB) for MoMa's own dependencies. */
async function collectAdvisories(): Promise<Candidate[]> {
  const deps: Dependency[] = [];
  try {
    deps.push(...parsePubspecLock(readFileSync(join(process.cwd(), "..", "android", "pubspec.lock"), "utf8")));
  } catch {
    /* no app lock file in this checkout */
  }
  try {
    deps.push(...parsePackageLock(JSON.parse(readFileSync(join(process.cwd(), "package-lock.json"), "utf8"))));
  } catch {
    /* no api lock file */
  }
  if (!deps.length) return [];
  const queries = deps.slice(0, 900).map((d) => ({ package: { name: d.name, ecosystem: d.ecosystem }, version: d.version }));
  const batch = await json("OSV", "https://api.osv.dev/v1/querybatch", { method: "POST", body: JSON.stringify({ queries }), headers: { "content-type": "application/json" } });
  const hits = parseOsvBatch(batch, deps.slice(0, 900));
  okIf("OSV", hits.length || (batch ? 1 : 0));
  const out: Candidate[] = [];
  for (const h of hits.slice(0, 5)) {
    const id = h.ids[0]!;
    const v = (await json("OSV detail", `https://api.osv.dev/v1/vulns/${encodeURIComponent(id)}`)) as { summary?: string; details?: string; modified?: string } | null;
    out.push({
      src: "osv",
      title: `${id}: lỗ hổng trong ${h.dep.name} ${h.dep.version} (${h.dep.ecosystem === "Pub" ? "app Android" : "API"})`,
      url: `https://osv.dev/vulnerability/${encodeURIComponent(id)}`,
      desc: (v?.summary ?? v?.details ?? "").slice(0, 300),
      at: v?.modified ?? new Date().toISOString(),
    });
  }
  return out;
}

async function main() {
  if (!DRY && !SECRET) throw new Error("NEWS_INGEST_SECRET is required (or DRY_RUN=1)");
  const now = new Date();
  let watchlist = (process.env.WATCHLIST ?? "").split(",").map((s) => s.trim().toUpperCase()).filter(Boolean);
  let slot: Slot = process.env.SLOT && isSlot(process.env.SLOT) ? process.env.SLOT : slotFor(now);
  if (!DRY) {
    const plan = (await api("/v1/internal/news/plan")) as { slot?: string; watchlist?: string[] } | null;
    if (!process.env.SLOT && plan?.slot && isSlot(plan.slot)) slot = plan.slot;
    if (Array.isArray(plan?.watchlist)) watchlist = plan!.watchlist!;
  }
  const markets = await collectMarkets(ALL || SLOT_PLAN[slot].stocks, watchlist);
  const news = await collectNews(slot);
  const advisories = ALL || slot === "m" || slot === "wa" ? await collectAdvisories() : [];
  const candidates = [...advisories, ...news].slice(0, ALL ? 300 : 120);

  const summary: Record<string, unknown> = {
    slot,
    candidates: candidates.length,
    sources_ok: report.filter((s) => s.ok).map((s) => `${s.source} (${s.items})`),
    sources_failed: report.filter((s) => !s.ok).map((s) => `${s.source}${s.status ? ` HTTP ${s.status}` : ""}${s.note ? ` ${s.note}` : ""}`),
  };
  if (DRY) {
    summary.market_sample = { sjc: markets.gold?.pnj?.sjc ?? markets.gold?.btmc?.sjc, xau: markets.xau, usd: markets.fx?.vcb?.USD };
    summary.headline_sample = candidates.slice(0, 5).map((c) => `${c.src}: ${c.title}`);
  } else {
    summary.knowledge = await api("/v1/internal/knowledge/ingest", markets);
    summary.news = await api("/v1/internal/news/ingest", { slot, at: now.toISOString(), candidates });
  }
  console.log(JSON.stringify(summary, null, 2));
}

main().catch((e) => {
  console.error(String(e));
  process.exit(1);
});
