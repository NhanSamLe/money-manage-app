// Market knowledge P1 (D-030): daily rows for gold, world gold, FX, VN indices and the watchlist; figures cross-checked
// between two independent sources; indicators computed in code (moving averages, % changes, volatility, 52-week
// distance, SJC premium over world gold). The AI never invents numbers: it may only describe these.
import type { Bar, FxQuote, GoldSource } from "../news/parse";
import { DEFAULT_MARKET, type MarketAssumptions } from "../plans/project";

export const MARKET_DISCLAIMER = "Số liệu tham khảo, tính tự động từ nguồn công khai; không phải lời khuyên đầu tư.";
/** 1 lượng = 37.5 g, 1 troy ounce = 31.1035 g. */
export const LUONG_PER_OZ = 37.5 / 31.1035;

export interface MarketIngest {
  /** ISO time of the collection run. */
  at: string;
  gold?: { pnj?: GoldSource; btmc?: GoldSource };
  xau?: { goldapi?: number };
  fx?: { vcb?: Record<string, FxQuote>; er_usd?: number };
  index?: { vndirect?: Record<string, Bar[]>; dnse?: Record<string, Bar[]> };
  stocks?: { vndirect?: Record<string, Bar[]>; dnse?: Record<string, Bar[]> };
}

export interface PriceRow {
  symbol: string;
  day: string;
  value: number;
  buy?: number;
  sell?: number;
  unit: string;
  source: string;
  verified: boolean;
}

export function vnToday(at: Date): string {
  return new Date(at.getTime() + 7 * 3_600_000).toISOString().slice(0, 10);
}

/** Two independent figures agree when they differ by at most `tol` (relative). */
export function agree(a: number | undefined, b: number | undefined, tol: number): boolean {
  if (!a || !b) return false;
  return Math.abs(a - b) / Math.max(a, b) <= tol;
}

const round = (n: number, d = 0) => Math.round(n * 10 ** d) / 10 ** d;

/**
 * Cross-checked rows for one run. Primary source wins the value; `verified` = a second independent source agrees
 * (gold SJC ±1.5%, rings ±3% because brands differ, world gold ±1.5%, indices ±0.5%, stocks ±1%), or the source is
 * official tier 1 (Vietcombank rates).
 */
export function buildRows(m: MarketIngest): PriceRow[] {
  const day = vnToday(new Date(m.at));
  const rows: PriceRow[] = [];
  const pnj = m.gold?.pnj;
  const btmc = m.gold?.btmc;
  const sjc = pnj?.sjc ?? btmc?.sjc;
  if (sjc) {
    rows.push({ symbol: "GOLD_SJC", day, value: sjc.sell, buy: sjc.buy, sell: sjc.sell, unit: "VND/luong", source: pnj?.sjc ? "PNJ" : "BTMC", verified: agree(pnj?.sjc?.sell, btmc?.sjc?.sell, 0.015) });
  }
  const ring = pnj?.ring ?? btmc?.ring;
  if (ring) {
    rows.push({ symbol: "GOLD_RING", day, value: ring.sell, buy: ring.buy, sell: ring.sell, unit: "VND/luong", source: pnj?.ring ? "PNJ" : "BTMC", verified: agree(pnj?.ring?.sell, btmc?.ring?.sell, 0.03) });
  }
  const xau = m.xau?.goldapi ?? btmc?.world;
  if (xau) rows.push({ symbol: "XAU", day, value: round(xau, 2), unit: "USD/oz", source: m.xau?.goldapi ? "gold-api.com" : "BTMC", verified: agree(m.xau?.goldapi, btmc?.world, 0.015) });

  const vcb = m.fx?.vcb ?? {};
  for (const [code, q] of Object.entries(vcb)) {
    const mid = q.transfer ?? q.sell;
    const row: PriceRow = { symbol: `${code}VND`, day, value: mid, sell: q.sell, unit: "VND", source: "Vietcombank", verified: true };
    if (q.buy) row.buy = q.buy;
    rows.push(row);
  }
  if (!vcb.USD && m.fx?.er_usd) rows.push({ symbol: "USDVND", day, value: round(m.fx.er_usd), unit: "VND", source: "open.er-api.com", verified: false });

  const bars = (group: { vndirect?: Record<string, Bar[]>; dnse?: Record<string, Bar[]> } | undefined, unit: string, tol: number) => {
    if (!group) return;
    const symbols = new Set([...Object.keys(group.vndirect ?? {}), ...Object.keys(group.dnse ?? {})]);
    for (const sym of symbols) {
      const a = group.vndirect?.[sym] ?? [];
      const b = group.dnse?.[sym] ?? [];
      const primary = a.length ? a : b;
      const last = primary[primary.length - 1];
      if (!last) continue;
      const other = (a.length ? b : a).find((x) => x.day === last.day);
      rows.push({ symbol: sym, day: last.day, value: last.close, unit, source: a.length ? "VNDirect" : "DNSE", verified: agree(last.close, other?.close, tol) });
    }
  };
  bars(m.index, "diem", 0.005);
  bars(m.stocks, "nghin VND", 0.01);
  return rows.filter((r) => /^[A-Z0-9_.]{1,20}$/.test(r.symbol) && r.value > 0);
}

// ------------------------------------------------------------------ indicators
export interface SeriesPoint {
  day: string;
  value: number;
  buy?: number | null;
  sell?: number | null;
  verified?: boolean;
  source?: string;
}

export interface Indicators {
  symbol: string;
  last: number;
  day: string;
  change_1d?: number;
  change_7d?: number;
  change_30d?: number;
  ma7?: number;
  ma30?: number;
  volatility_30d?: number;
  from_52w_high?: number;
  trend: "up" | "down" | "flat" | "unknown";
  verified: boolean;
  source: string;
}

const pct = (a: number, b: number) => round(((a - b) / b) * 100, 2);

function valueAtOrBefore(s: SeriesPoint[], day: string): number | undefined {
  for (let i = s.length - 1; i >= 0; i--) if (s[i]!.day <= day) return s[i]!.value;
  return undefined;
}

function minusDays(day: string, n: number): string {
  const d = new Date(`${day}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() - n);
  return d.toISOString().slice(0, 10);
}

/** Deterministic indicators for one daily series (oldest first). */
export function indicators(symbol: string, series: SeriesPoint[]): Indicators | null {
  const s = series.filter((p) => Number(p.value) > 0).map((p) => ({ ...p, value: Number(p.value) }));
  const last = s[s.length - 1];
  if (!last) return null;
  const out: Indicators = { symbol, last: last.value, day: last.day, trend: "unknown", verified: !!last.verified, source: last.source ?? "" };
  const prev = s[s.length - 2];
  if (prev) out.change_1d = pct(last.value, prev.value);
  const v7 = valueAtOrBefore(s, minusDays(last.day, 7));
  const v30 = valueAtOrBefore(s, minusDays(last.day, 30));
  if (v7 && s[0]!.day <= minusDays(last.day, 7)) out.change_7d = pct(last.value, v7);
  if (v30 && s[0]!.day <= minusDays(last.day, 30)) out.change_30d = pct(last.value, v30);
  const avg = (xs: number[]) => xs.reduce((a, b) => a + b, 0) / xs.length;
  if (s.length >= 7) out.ma7 = round(avg(s.slice(-7).map((p) => p.value)), 2);
  if (s.length >= 30) out.ma30 = round(avg(s.slice(-30).map((p) => p.value)), 2);
  const tail = s.slice(-31);
  if (tail.length >= 10) {
    const rets = tail.slice(1).map((p, i) => Math.log(p.value / tail[i]!.value));
    const m = avg(rets);
    const sd = Math.sqrt(avg(rets.map((r) => (r - m) ** 2)));
    out.volatility_30d = round(sd * 100, 2); // daily, in %
  }
  const year = s.filter((p) => p.day >= minusDays(last.day, 365));
  const high = Math.max(...year.map((p) => p.value));
  if (year.length >= 20) out.from_52w_high = pct(last.value, high);
  if (out.ma7 !== undefined && out.ma30 !== undefined) {
    const gap = (out.ma7 - out.ma30) / out.ma30;
    out.trend = gap > 0.01 ? "up" : gap < -0.01 ? "down" : "flat";
  }
  return out;
}

/** SJC sell price minus world gold converted to VND per lượng (XAU × USD/VND sell × 37.5/31.1035). */
export function sjcPremium(sjcSell: number | undefined, xauUsd: number | undefined, usdVndSell: number | undefined) {
  if (!sjcSell || !xauUsd || !usdVndSell) return null;
  const world = xauUsd * usdVndSell * LUONG_PER_OZ;
  return { world_vnd_per_luong: round(world), premium_vnd: round(sjcSell - world), premium_pct: pct(sjcSell, world) };
}

/** Big daily moves worth one sentence in the next digest: gold/XAU ±1.5%, indices ±2%, USD ±1%. */
export function significantMoves(ind: Indicators[]): Indicators[] {
  const lim: Record<string, number> = { GOLD_SJC: 1.5, GOLD_RING: 1.5, XAU: 1.5, VNINDEX: 2, HNX: 2, UPCOM: 2, USDVND: 1 };
  return ind.filter((i) => i.change_1d !== undefined && lim[i.symbol] !== undefined && Math.abs(i.change_1d) >= lim[i.symbol]!);
}

export const SYMBOL_LABEL: Record<string, string> = {
  GOLD_SJC: "Vàng miếng SJC (bán ra)",
  GOLD_RING: "Vàng nhẫn trơn (bán ra)",
  XAU: "Vàng thế giới",
  USDVND: "USD (Vietcombank)",
  EURVND: "EUR (Vietcombank)",
  VNINDEX: "VN-Index",
  HNX: "HNX-Index",
  UPCOM: "UPCoM-Index",
};

export function formatValue(symbol: string, v: number): string {
  if (symbol.startsWith("GOLD_")) return `${(v / 1_000_000).toLocaleString("vi-VN", { maximumFractionDigits: 1 })} triệu/lượng`;
  if (symbol === "XAU") return `${v.toLocaleString("en-US", { maximumFractionDigits: 0 })} USD/oz`;
  if (symbol.endsWith("VND")) return `${Math.round(v).toLocaleString("vi-VN")} đ`;
  return v.toLocaleString("vi-VN", { maximumFractionDigits: 2 });
}

// ------------------------------------------------------------------ planning provider (flag: off until wired)
export interface MacroRow {
  kind: string;
  period: string;
  region?: string;
  value: number | string;
}

function latest(rows: MacroRow[], kind: string): number | undefined {
  const r = rows.filter((x) => x.kind === kind).sort((a, b) => b.period.localeCompare(a.period))[0];
  const v = r ? Number(r.value) : NaN;
  return Number.isFinite(v) ? v : undefined;
}

/**
 * MarketAssumptions for the planning module (D-027) from kn_macro: CPI y/y → consumer inflation, deposit / mortgage
 * rates, apartment price growth → HOUSE price inflation. Anything missing keeps DEFAULT_MARKET. Plug it in through
 * PlanDeps.market when the "live market" flag is turned on (not wired in 1.2.0).
 */
export function marketAssumptionsFrom(rows: MacroRow[]): MarketAssumptions {
  const cpi = latest(rows, "CPI_YOY") ?? latest(rows, "CPI_AVG_YTD");
  const deposit = latest(rows, "DEPOSIT_RATE");
  const mortgage = latest(rows, "MORTGAGE_RATE");
  const apt = latest(rows, "APT_PRICE_YOY");
  const used = [cpi, deposit, mortgage, apt].filter((x) => x !== undefined).length;
  return {
    priceInflationPct: (k) => (k === "HOUSE" && apt !== undefined ? apt : DEFAULT_MARKET.priceInflationPct(k)),
    cpiPct: () => cpi ?? DEFAULT_MARKET.cpiPct(),
    depositRatePct: () => deposit ?? DEFAULT_MARKET.depositRatePct(),
    loanRatePct: (k) => (k === "HOUSE" && mortgage !== undefined ? mortgage : DEFAULT_MARKET.loanRatePct(k)),
    source: used ? `Số liệu thị trường MoMa (${used} chỉ số cập nhật), còn lại là giả định mặc định` : DEFAULT_MARKET.source,
  };
}
