// Light, dependency-free parsers used by the GitHub Actions collector (scripts/news-collect.ts). Regex-based on purpose:
// no DOM/XML library, small and fast. Every parser takes a raw string / parsed JSON and returns plain values or [],
// never throws on bad input (sources are unofficial and may change shape at any time).

export interface Headline {
  title: string;
  url: string;
  /** Short plain-text description (≤ 240 chars), only used for scoring and the AI summary — never stored. */
  desc: string;
  /** ISO time or "" when the feed gives none. */
  at: string;
}

const ENTITIES: Record<string, string> = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: " " };

export function decodeEntities(s: string): string {
  return s.replace(/&(#x?[0-9a-f]+|[a-z]+);/gi, (m, e: string) => {
    if (e[0] === "#") {
      const n = e[1] === "x" || e[1] === "X" ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10);
      return Number.isFinite(n) && n > 0 && n < 0x110000 ? String.fromCodePoint(n) : "";
    }
    return ENTITIES[e.toLowerCase()] ?? m;
  });
}

/** CDATA unwrapped, tags removed, entities decoded, whitespace collapsed. */
export function plainText(raw: string, max = 240): string {
  let s = raw.replace(/<!\[CDATA\[([\s\S]*?)\]\]>/g, "$1");
  s = decodeEntities(s); // descriptions are often entity-encoded HTML: decode first, then strip the tags
  s = s.replace(/<[^>]*>/g, " ");
  s = decodeEntities(s);
  s = s.replace(/\s+/g, " ").trim();
  return s.length > max ? `${s.slice(0, max - 1).trimEnd()}…` : s;
}

function tag(block: string, name: string): string {
  const m = block.match(new RegExp(`<${name}(?:\\s[^>]*)?>([\\s\\S]*?)</${name}>`, "i"));
  return m ? m[1]! : "";
}

function toIso(s: string): string {
  const t = Date.parse(plainText(s, 80));
  return Number.isFinite(t) ? new Date(t).toISOString() : "";
}

/** RSS 2.0 <item> and Atom <entry>, newest first as the feed lists them, at most `take` items. */
export function parseFeed(xml: string, take = 10): Headline[] {
  if (typeof xml !== "string" || xml.length === 0) return [];
  const out: Headline[] = [];
  const isAtom = /<feed[\s>]/i.test(xml) && !/<rss[\s>]/i.test(xml);
  const re = isAtom ? /<entry[\s>][\s\S]*?<\/entry>/gi : /<item[\s>][\s\S]*?<\/item>/gi;
  for (const m of xml.matchAll(re)) {
    if (out.length >= take) break;
    const b = m[0];
    const title = plainText(tag(b, "title"), 200);
    let url = "";
    if (isAtom) {
      const alt = b.match(/<link[^>]*rel=["']alternate["'][^>]*href=["']([^"']+)["']/i) ?? b.match(/<link[^>]*href=["']([^"']+)["']/i);
      url = alt ? decodeEntities(alt[1]!) : "";
    } else {
      url = plainText(tag(b, "link"), 500);
      if (!url) url = plainText(tag(b, "guid"), 500);
    }
    const desc = plainText(isAtom ? tag(b, "summary") || tag(b, "content") : tag(b, "description"));
    const at = toIso(isAtom ? tag(b, "updated") || tag(b, "published") : tag(b, "pubDate") || tag(b, "dc:date"));
    if (title && /^https?:\/\//.test(url)) out.push({ title, url: url.trim(), desc, at });
  }
  return out;
}

/** Hacker News via Algolia search API (front page, points filter applied in the query): title, link, points. */
export function parseHnAlgolia(j: unknown, take = 10): Headline[] {
  const hits = (j as { hits?: { title?: string; url?: string; objectID?: string; points?: number; created_at?: string }[] })?.hits;
  if (!Array.isArray(hits)) return [];
  const out: Headline[] = [];
  for (const h of [...hits].sort((a, b) => (b.points ?? 0) - (a.points ?? 0))) {
    if (out.length >= take) break;
    const title = plainText(h?.title ?? "", 200);
    const url = h?.url && /^https?:\/\//.test(h.url) ? h.url : h?.objectID ? `https://news.ycombinator.com/item?id=${h.objectID}` : "";
    if (title && url) out.push({ title, url, desc: `${h.points ?? 0} điểm trên Hacker News`, at: h.created_at ?? "" });
  }
  return out;
}

// ------------------------------------------------------------------ markets
/** Gold quote in VND per lượng (1 lượng = 10 chỉ = 37.5 g). */
export interface GoldQuote {
  buy: number;
  sell: number;
}
export interface GoldSource {
  sjc?: GoldQuote;
  ring?: GoldQuote;
  /** World spot in USD/oz when the source also reports it. */
  world?: number;
}

const num = (v: unknown): number => {
  const n = typeof v === "number" ? v : Number(String(v ?? "").replace(/,/g, ""));
  return Number.isFinite(n) ? n : NaN;
};
const pos = (n: number): boolean => Number.isFinite(n) && n > 0;

/** PNJ edge API: giamua / giaban in thousand VND per chỉ. SJC = masp "SJC", plain ring = masp "N24K". */
export function parsePnj(j: unknown): GoldSource {
  const rows = (j as { data?: { masp?: string; giamua?: unknown; giaban?: unknown }[] })?.data;
  if (!Array.isArray(rows)) return {};
  const q = (code: string): GoldQuote | undefined => {
    const r = rows.find((x) => x?.masp === code);
    if (!r) return undefined;
    const buy = num(r.giamua) * 10_000;
    const sell = num(r.giaban) * 10_000;
    return pos(buy) && pos(sell) ? { buy, sell } : undefined;
  };
  const out: GoldSource = {};
  const sjc = q("SJC");
  const ring = q("N24K");
  if (sjc) out.sjc = sjc;
  if (ring) out.ring = ring;
  return out;
}

/** BTMC: rows with numbered keys (@n_1, @pb_1, @ps_1, @pt_1...): VND per chỉ; @pt = world USD/oz. Matched by name. */
export function parseBtmc(j: unknown): GoldSource {
  const rows = (j as { DataList?: { Data?: Record<string, string>[] } })?.DataList?.Data;
  if (!Array.isArray(rows)) return {};
  const norm = rows.map((r) => {
    const get = (p: string) => {
      const k = Object.keys(r).find((x) => x.startsWith(`@${p}_`));
      return k ? r[k] : undefined;
    };
    return { name: String(get("n") ?? "").toUpperCase(), buy: num(get("pb")) * 10, sell: num(get("ps")) * 10, world: num(get("pt")) };
  });
  const out: GoldSource = {};
  const sjc = norm.find((r) => r.name.includes("MIẾNG SJC") && pos(r.buy) && pos(r.sell));
  const ring = norm.find((r) => r.name.includes("NHẪN TRÒN") && pos(r.buy) && pos(r.sell));
  if (sjc) out.sjc = { buy: sjc.buy, sell: sjc.sell };
  if (ring) out.ring = { buy: ring.buy, sell: ring.sell };
  const w = norm.find((r) => pos(r.world));
  if (w) out.world = w.world;
  return out;
}

/** gold-api.com /price/XAU → USD/oz. */
export function parseGoldApi(j: unknown): number | undefined {
  const p = num((j as { price?: unknown })?.price);
  return pos(p) ? p : undefined;
}

export interface FxQuote {
  buy?: number;
  transfer?: number;
  sell: number;
}

/** Vietcombank XML: Buy / Transfer / Sell with thousands commas; "-" when not quoted. */
export function parseVcb(xml: string, codes: string[] = ["USD", "EUR", "JPY", "CNY", "KRW", "SGD"]): Record<string, FxQuote> {
  const out: Record<string, FxQuote> = {};
  if (typeof xml !== "string") return out;
  for (const m of xml.matchAll(/<Exrate\b([^>]*)\/?>/gi)) {
    const a = m[1]!;
    const attr = (n: string) => a.match(new RegExp(`${n}="([^"]*)"`, "i"))?.[1] ?? "";
    const code = attr("CurrencyCode").trim().toUpperCase();
    if (!codes.includes(code)) continue;
    const sell = num(attr("Sell"));
    if (!pos(sell)) continue;
    const q: FxQuote = { sell };
    const buy = num(attr("Buy"));
    const tr = num(attr("Transfer"));
    if (pos(buy)) q.buy = buy;
    if (pos(tr)) q.transfer = tr;
    out[code] = q;
  }
  return out;
}

/** open.er-api.com (base USD): VND per 1 USD. */
export function parseErApi(j: unknown): number | undefined {
  const v = num((j as { rates?: Record<string, unknown> })?.rates?.VND);
  return pos(v) ? v : undefined;
}

export interface Bar {
  /** Vietnam calendar day YYYY-MM-DD. */
  day: string;
  close: number;
}

export function vnDay(unixSeconds: number): string {
  return new Date(unixSeconds * 1000 + 7 * 3_600_000).toISOString().slice(0, 10);
}

/** TradingView-style OHLC arrays (VNDirect dchart, DNSE chart-api): t[] (unix s) + c[]. Oldest first. */
export function parseOhlc(j: unknown): Bar[] {
  const t = (j as { t?: unknown[] })?.t;
  const c = (j as { c?: unknown[] })?.c;
  if (!Array.isArray(t) || !Array.isArray(c)) return [];
  const out: Bar[] = [];
  for (let i = 0; i < Math.min(t.length, c.length); i++) {
    const ts = num(t[i]);
    const close = num(c[i]);
    if (pos(ts) && pos(close)) out.push({ day: vnDay(ts), close });
  }
  return out;
}

/** VNDirect finfo stock_prices: newest first; close in thousand VND. */
export function parseFinfo(j: unknown): Bar[] {
  const rows = (j as { data?: { date?: string; close?: unknown }[] })?.data;
  if (!Array.isArray(rows)) return [];
  const out: Bar[] = [];
  for (const r of rows) {
    const close = num(r?.close);
    if (typeof r?.date === "string" && /^\d{4}-\d{2}-\d{2}$/.test(r.date) && pos(close)) out.push({ day: r.date, close });
  }
  return out.sort((a, b) => a.day.localeCompare(b.day));
}

// ------------------------------------------------------------------ security advisories
export interface Dependency {
  ecosystem: "Pub" | "npm";
  name: string;
  version: string;
}

/** pubspec.lock (YAML): only direct + transitive "hosted" packages with a version. */
export function parsePubspecLock(yaml: string): Dependency[] {
  const out: Dependency[] = [];
  if (typeof yaml !== "string") return out;
  const re = /^ {2}([a-z0-9_]+):\n(?:^ {4}.*\n)*?^ {4}source: hosted\n^ {4}version: "([^"]+)"/gm;
  for (const m of yaml.replace(/\r\n/g, "\n").matchAll(re)) out.push({ ecosystem: "Pub", name: m[1]!, version: m[2]! });
  return out;
}

/** package-lock.json v2/v3: "node_modules/<name>" entries. */
export function parsePackageLock(j: unknown): Dependency[] {
  const pk = (j as { packages?: Record<string, { version?: string; dev?: boolean }> })?.packages;
  if (!pk || typeof pk !== "object") return [];
  const out: Dependency[] = [];
  for (const [k, v] of Object.entries(pk)) {
    if (!k.startsWith("node_modules/") || !v?.version || v.dev) continue;
    out.push({ ecosystem: "npm", name: k.slice(k.lastIndexOf("node_modules/") + 13), version: v.version });
  }
  return out;
}

/** OSV querybatch result → vulnerability ids per dependency (same order as the query). */
export function parseOsvBatch(j: unknown, deps: Dependency[]): { dep: Dependency; ids: string[] }[] {
  const results = (j as { results?: { vulns?: { id?: string }[] }[] })?.results;
  if (!Array.isArray(results)) return [];
  const out: { dep: Dependency; ids: string[] }[] = [];
  results.forEach((r, i) => {
    const ids = (r?.vulns ?? []).map((v) => v?.id).filter((x): x is string => typeof x === "string");
    if (ids.length && deps[i]) out.push({ dep: deps[i]!, ids });
  });
  return out;
}
