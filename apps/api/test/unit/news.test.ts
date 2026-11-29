import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it, vi } from "vitest";
import type { Config } from "../../src/bootstrap/config";
import { buildApp } from "../../src/entrypoints/http";
import { RUN_TTL_S, runKey, savedKeywords, todayFeed, type NewsKv } from "../../src/entrypoints/routes-news";
import type { KnowledgeGateway, SavedItem } from "../../src/modules/knowledge/gateway";
import {
  LUONG_PER_OZ,
  agree,
  buildRows,
  indicators,
  marketAssumptionsFrom,
  significantMoves,
  sjcPremium,
  type SeriesPoint,
} from "../../src/modules/knowledge/market";
import { DEFAULT_MARKET } from "../../src/modules/plans/project";
import { applyDigest, buildDigestMessages } from "../../src/modules/news/digest";
import {
  decodeEntities,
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
  plainText,
} from "../../src/modules/news/parse";
import { adaptInterests, eventKey, fold, hash, isNumericClaim, scoreAndSelect, topicOf, type Candidate } from "../../src/modules/news/select";
import { FEEDS, SLOT_PLAN, TOPICS, feedsFor, isTrustedUrl, slotFor } from "../../src/modules/news/sources";
import type { SessionVerifier } from "../../src/modules/auth/verify-session";
import type { FinanceGateway } from "../../src/modules/ledger/ports";

const FIX = join(__dirname, "..", "fixtures", "news");
const fx = (n: string) => readFileSync(join(FIX, n), "utf8");
const fj = (n: string) => JSON.parse(fx(n)) as unknown;

describe("source registry", () => {
  it("reads ≤ 100 headlines a day and ~15 summaries, 6–8 of them IT", () => {
    const weekday = SLOT_PLAN.m.read + SLOT_PLAN.n.read + SLOT_PLAN.e.read;
    const weekend = SLOT_PLAN.wa.read + SLOT_PLAN.wp.read;
    expect(weekday).toBeLessThanOrEqual(100);
    expect(weekend).toBeLessThanOrEqual(100);
    const pick = SLOT_PLAN.m.pick + SLOT_PLAN.n.pick + SLOT_PLAN.e.pick;
    const it = SLOT_PLAN.m.pickIt + SLOT_PLAN.n.pickIt + SLOT_PLAN.e.pickIt;
    expect(pick).toBe(15);
    expect(it).toBeGreaterThanOrEqual(6);
    expect(it).toBeLessThanOrEqual(8);
  });
  it("every feed is https, has a known topic and runs at least once a week", () => {
    for (const f of FEEDS) {
      expect(f.url.startsWith("https://")).toBe(true);
      expect(Object.keys(TOPICS)).toContain(f.topic);
      expect(/[mnew]/.test(f.slots)).toBe(true);
    }
    expect(new Set(FEEDS.map((f) => f.id)).size).toBe(FEEDS.length);
  });
  it("slots follow Vietnam time (weekdays 06:30/11:30/17:30, weekends 08:00/18:00)", () => {
    expect(slotFor(new Date("2026-11-30T23:30:00Z"))).toBe("m"); // Tue 06:30 VN
    expect(slotFor(new Date("2026-12-01T04:30:00Z"))).toBe("n");
    expect(slotFor(new Date("2026-12-01T10:30:00Z"))).toBe("e");
    expect(slotFor(new Date("2026-11-28T01:00:00Z"))).toBe("wa"); // Sat 08:00 VN
    expect(slotFor(new Date("2026-11-29T11:00:00Z"))).toBe("wp"); // Sun 18:00 VN
    expect(feedsFor("e").every((f) => f.slots.includes("e"))).toBe(true);
  });
  it("trusts only registry domains", () => {
    expect(isTrustedUrl("https://vnexpress.net/a.html")).toBe(true);
    expect(isTrustedUrl("https://blog.cloudflare.com/x")).toBe(true);
    expect(isTrustedUrl("https://random-blog.example/x")).toBe(false);
    // per feed: article links on the feed's own registrable domain or a declared alias
    expect(isTrustedUrl("https://arstechnica.com/ai/2026/11/x/", "ars")).toBe(true);
    expect(isTrustedUrl("https://www.infoq.com/news/2026/11/x", "infoq")).toBe(true);
    expect(isTrustedUrl("https://blog.flutter.dev/x", "flutter")).toBe(true);
    expect(isTrustedUrl("https://vnexpress.net/x.html", "ars")).toBe(false);
    expect(isTrustedUrl("https://vnexpress.net/x.html", "unknown_feed")).toBe(false);
    expect(isTrustedUrl("javascript:alert(1)")).toBe(false);
  });
});

describe("feed parsers", () => {
  it("RSS: CDATA, entity-encoded HTML stripped, items without a link dropped", () => {
    const items = parseFeed(fx("rss.xml"));
    expect(items).toHaveLength(2);
    expect(items[0]).toMatchObject({ title: "Ngân hàng giảm lãi suất vay mua nhà xuống 8,5%", url: "https://vnexpress.net/ngan-hang-giam-lai-suat-1.html" });
    expect(items[0]!.desc).toBe("Nhiều ngân hàng điều chỉnh lãi suất & ưu đãi cho người mua nhà lần đầu.");
    expect(items[0]!.at).toBe("2026-11-28T18:30:00.000Z");
    expect(items[1]!.desc).toBe("Bản cập nhật mới cho lập trình viên di động.");
    expect(parseFeed(fx("rss.xml"), 1)).toHaveLength(1);
  });
  it("Atom: alternate link, decoded title and summary", () => {
    const [a] = parseFeed(fx("atom.xml"));
    expect(a).toMatchObject({ title: "Android 17 beta: what's new", url: "https://android-developers.googleblog.com/2026/11/android-17-beta.html", desc: "New APIs for privacy and performance." });
  });
  it("Hacker News JSON: highest points first, points in the description", () => {
    const hn = parseHnAlgolia(fj("hn.json"), 2);
    expect(hn).toHaveLength(2);
    expect(hn[0]!.desc).toMatch(/điểm trên Hacker News$/);
  });
  it("never throws on garbage", () => {
    expect(parseFeed("")).toEqual([]);
    expect(parseFeed("<html>nope</html>")).toEqual([]);
    expect(parseHnAlgolia(null)).toEqual([]);
    expect(plainText("a&#x1F600;b &unknown; c", 50)).toBe("a😀b &unknown; c");
    expect(decodeEntities("&#99999999;")).toBe("");
  });
});

describe("market parsers (live samples, 2026-11-29)", () => {
  it("PNJ: thousand VND per chỉ → VND per lượng", () => {
    expect(parsePnj(fj("pnj.json"))).toEqual({ sjc: { buy: 131_000_000, sell: 136_000_000 }, ring: { buy: 127_500_000, sell: 133_700_000 } });
  });
  it("BTMC: VND per chỉ → per lượng, world price, matched by name", () => {
    const b = parseBtmc(fj("btmc.json"));
    expect(b.sjc).toEqual({ buy: 129_500_000, sell: 136_000_000 });
    expect(b.ring).toEqual({ buy: 129_500_000, sell: 134_500_000 });
    expect(b.world).toBe(3679);
  });
  it("gold-api, Vietcombank XML, open.er-api", () => {
    expect(parseGoldApi(fj("goldapi.json"))).toBe(3650);
    const v = parseVcb(fx("vcb.xml"));
    expect(v.USD).toEqual({ buy: 25620, transfer: 25650, sell: 26030 });
    expect(v.EUR?.sell).toBe(29090.88);
    expect(v.AUD).toBeUndefined(); // not in the default list
    expect(parseErApi(fj("er.json"))).toBeGreaterThan(20000);
  });
  it("OHLC arrays (VNDirect dchart, DNSE) and finfo EOD give Vietnam days, oldest first", () => {
    const a = parseOhlc(fj("dchart.json"));
    const b = parseOhlc(fj("dnse.json"));
    // last trading day before the Saturday sample: Friday 27/11
    expect(a.at(-1)).toEqual({ day: "2026-11-27", close: 1653.9 });
    expect(b.at(-1)).toEqual({ day: "2026-11-27", close: 1653.9 });
    const f = parseFinfo(fj("finfo.json"));
    expect(f.map((x) => x.day)).toEqual(["2026-11-26", "2026-11-27"]);
    expect(f.at(-1)!.close).toBe(44.6);
    expect(parseOhlc(fj("dnse_stock.json")).at(-1)!.close).toBe(44.6);
  });
  it("lock files and OSV batch", () => {
    const pub = parsePubspecLock(fx("pubspec.lock"));
    expect(pub).toEqual([
      { ecosystem: "Pub", name: "zod_like", version: "1.2.3" },
      { ecosystem: "Pub", name: "http", version: "1.6.0" },
    ]);
    const npm = parsePackageLock({ packages: { "": { version: "1" }, "node_modules/zod": { version: "3.25.76" }, "node_modules/vitest": { version: "2", dev: true }, "node_modules/a/node_modules/b": { version: "0.1.0" } } });
    expect(npm.map((d) => d.name)).toEqual(["zod", "b"]);
    const hits = parseOsvBatch(fj("osv.json"), [...pub, npm[0]!]);
    expect(hits).toEqual([{ dep: pub[1], ids: ["GHSA-test-0001"] }]);
  });
});

const NOW = new Date("2026-11-29T00:00:00Z"); // 07:00 VN
const cand = (src: string, title: string, url: string, desc = "", hoursAgo = 2): Candidate => ({
  src,
  title,
  url,
  desc,
  at: new Date(NOW.getTime() - hoursAgo * 3_600_000).toISOString(),
});

describe("selection", () => {
  it("topics: keywords win for press feeds, official IT feeds keep their topic, security always wins", () => {
    expect(topicOf(cand("vnx_kinhdoanh", "Lãi suất vay mua nhà giảm", "https://vnexpress.net/a"), "kinh_te")).toBe("tai_chinh");
    expect(topicOf(cand("cloudflare", "AI inference on Workers", "https://blog.cloudflare.com/a"), "it_cloud")).toBe("it_cloud");
    expect(topicOf(cand("cloudflare", "Patch for CVE-2026-1234 in Workers", "https://blog.cloudflare.com/b"), "it_cloud")).toBe("it_security");
    expect(isNumericClaim("Giá vàng tăng 2%")).toBe(true);
    expect(isNumericClaim("Mẹo ngủ ngon")).toBe(false);
  });

  it("drops untrusted links and already-seen links/events; clusters the same event and cross-checks it", () => {
    const seen = new Set([hash("https://vnexpress.net/old.html")]);
    const sel = scoreAndSelect({
      slot: "m",
      now: NOW,
      seen,
      interests: { weights: {} },
      candidates: [
        cand("vnx_kinhdoanh", "Giá vàng SJC tăng 2 triệu đồng mỗi lượng", "https://vnexpress.net/vang-1.html", "", 1),
        cand("tuoitre_kinhdoanh", "Giá vàng SJC tăng 2 triệu đồng một lượng sáng nay", "https://tuoitre.vn/vang.htm", "", 1),
        cand("cafef_tcnh", "Lãi suất tiết kiệm tăng 0,5%", "https://cafef.vn/lai.chn", "", 1),
        cand("vnx_kinhdoanh", "Bài cũ đã hiện", "https://vnexpress.net/old.html"),
        cand("vnx_kinhdoanh", "Link lạ", "https://evil.example/x"),
        cand("flutter", "Flutter 4.2 is out", "https://medium.com/flutter/x", "", 3),
        cand("android", "Android 17 beta", "https://android-developers.googleblog.com/x", "", 5),
        cand("supabase", "Postgres 18 on Supabase", "https://supabase.com/blog/x", "", 4),
        cand("ars", "Old story", "https://arstechnica.com/old", "", 100),
      ],
    });
    expect(sel.dropped).toEqual({ seen: 1, untrusted: 1, stale: 1 });
    const gold = sel.shortlist.find((s) => s.title.startsWith("Giá vàng"));
    expect(gold).toMatchObject({ verified: true, also: 1, topic: "vang" }); // two tier-2 newsrooms
    const rate = sel.shortlist.find((s) => s.title.startsWith("Lãi suất"));
    expect(rate).toMatchObject({ verified: false, numeric: true }); // single tier-3 source with a figure
    expect(sel.shortlist.filter((s) => s.title.includes("SJC"))).toHaveLength(1); // clustered
    const itCount = sel.shortlist.slice(0, SLOT_PLAN.m.pick).filter((s) => s.it).length;
    expect(itCount).toBe(3);
  });

  it("interests steer the ranking; saved keywords boost", () => {
    const base = [cand("vnx_suckhoe", "Ngủ đủ giấc giúp tim khỏe", "https://vnexpress.net/ngu.html"), cand("vnx_giaoduc", "Học bổng kỹ sư phần mềm", "https://vnexpress.net/hb.html")];
    const a = scoreAndSelect({ slot: "n", now: NOW, seen: new Set(), interests: { weights: { suc_khoe: 1, giao_duc: 0.1 } }, candidates: base });
    expect(a.shortlist[0]!.topic).toBe("suc_khoe");
    const b = scoreAndSelect({ slot: "n", now: NOW, seen: new Set(), interests: { weights: { suc_khoe: 0.5, giao_duc: 0.5 }, keywords: ["hoc bong"] }, candidates: base });
    expect(b.shortlist[0]!.topic).toBe("giao_duc");
    expect(savedKeywords(["Học bổng Nhật", "Học bổng Úc", "Giá vàng"])).toEqual(["hoc", "bong"]);
  });

  it("weekly adaptation is deterministic, bounded and only returns real changes", () => {
    const out = adaptInterests([
      { topic: "it_flutter", weight: 0.8, opens: 10, saves: 3, skips: 0 },
      { topic: "doi_song", weight: 0.4, opens: 0, saves: 0, skips: 12 },
      { topic: "kinh_te", weight: 0.5, opens: 0, saves: 0, skips: 0 },
      { topic: "not_a_topic", weight: 0.5, opens: 9, saves: 9, skips: 0 },
    ]);
    expect(out).toEqual([
      { topic: "it_flutter", weight: 1, from: 0.8 },
      { topic: "doi_song", weight: 0.05, from: 0.4 },
    ]);
    expect(fold("Đà Lạt, Việt Nam!")).toBe("da lat viet nam");
    expect(eventKey("Giá vàng tăng mạnh hôm nay")).toBe(eventKey("hôm nay giá vàng tăng mạnh"));
  });
});

describe("digest", () => {
  const short = scoreAndSelect({
    slot: "n",
    now: NOW,
    seen: new Set(),
    interests: { weights: {} },
    candidates: [
      cand("vnx_suckhoe", "Ngủ đủ giấc giúp tim khỏe", "https://vnexpress.net/ngu.html"),
      cand("typescript", "TypeScript 6.1 released", "https://devblogs.microsoft.com/typescript/x"),
      cand("cafef_tcnh", "Khuyến mãi mở thẻ nhận quà", "https://cafef.vn/km.chn"),
      cand("vnx_giaoduc", "Học bổng kỹ sư", "https://vnexpress.net/hb.html"),
    ],
  }).shortlist;

  it("prompt: stable system first, only title + short description per item, capped output", () => {
    const { messages, maxTokens } = buildDigestMessages("n", short, [{ symbol: "XAU", label: "Vàng thế giới", now: "3,700 USD/oz", pct: 2.1 }]);
    expect(messages[0]!.role).toBe("system");
    expect(messages[0]!.content).not.toMatch(/2026|XAU/); // no per-run data in the cacheable prefix
    const data = JSON.parse(messages[1]!.content.slice(6));
    expect(Object.keys(data.candidates[0])).toEqual(["i", "source", "topic", "title", "desc"]);
    expect(data.market_moves[0]).toEqual({ name: "Vàng thế giới", now: "3,700 USD/oz", change_pct: 2.1 });
    expect(maxTokens).toBe(120 + 90 * short.length);
  });

  it("drops PR and skipped items, enforces the quota, adds health/unverified notes and the disclaimer", () => {
    const iPr = short.findIndex((s) => s.title.startsWith("Khuyến mãi"));
    const content = JSON.stringify({
      items: short.map((s, i) => ({ i, t: s.title, s: `Tóm tắt ${i}.`, pr: i === iPr })),
      market: "Vàng thế giới tăng 2,1%.",
    });
    const d = applyDigest("n", short, content, NOW, true);
    expect(d.ai).toBe(true);
    expect(d.items.length).toBeLessThanOrEqual(SLOT_PLAN.n.pick);
    expect(d.items.some((i) => i.title.startsWith("Khuyến mãi"))).toBe(false);
    expect(d.items.find((i) => i.topic === "suc_khoe")?.note).toMatch(/không thay thế tư vấn y tế/);
    expect(d.market_note).toMatch(/không phải lời khuyên đầu tư\.$/);
  });

  it("without AI (or with garbage output) the run still has titles", () => {
    expect(applyDigest("n", short, null, NOW, false)).toMatchObject({ ai: false, market_note: "" });
    expect(applyDigest("n", short, "not json", NOW, false).items).toHaveLength(Math.min(short.length, SLOT_PLAN.n.pick));
  });
});

describe("market knowledge", () => {
  it("cross-checks two independent sources; Vietcombank (tier 1) is verified alone", () => {
    const rows = buildRows({
      at: "2026-11-29T03:00:00Z",
      gold: { pnj: parsePnj(fj("pnj.json")), btmc: parseBtmc(fj("btmc.json")) },
      xau: { goldapi: parseGoldApi(fj("goldapi.json"))! },
      fx: { vcb: parseVcb(fx("vcb.xml")) },
      index: { vndirect: { VNINDEX: parseOhlc(fj("dchart.json")) }, dnse: { VNINDEX: parseOhlc(fj("dnse.json")) } },
      stocks: { vndirect: { FPT: parseFinfo(fj("finfo.json")) }, dnse: { FPT: parseOhlc(fj("dnse_stock.json")) } },
    });
    const by = Object.fromEntries(rows.map((r) => [r.symbol, r]));
    expect(by.GOLD_SJC).toMatchObject({ day: "2026-11-29", value: 136_000_000, source: "PNJ", verified: true });
    expect(by.GOLD_RING).toMatchObject({ source: "PNJ", verified: true }); // 133.7 vs 134.5 within 3%
    expect(by.XAU).toMatchObject({ value: 3650, verified: true }); // 3650 vs 3679 within 1.5%
    expect(by.USDVND).toMatchObject({ value: 25650, sell: 26030, verified: true, source: "Vietcombank" });
    expect(by.VNINDEX).toMatchObject({ day: "2026-11-27", value: 1653.9, verified: true });
    expect(by.FPT).toMatchObject({ day: "2026-11-27", value: 44.6, verified: true });
    expect(agree(100, 103, 0.015)).toBe(false);
  });

  it("one source only → stored but not verified; er-api only when Vietcombank is missing", () => {
    const rows = buildRows({ at: "2026-11-29T03:00:00Z", gold: { btmc: parseBtmc(fj("btmc.json")) }, fx: { vcb: {}, er_usd: 26100 } });
    const by = Object.fromEntries(rows.map((r) => [r.symbol, r]));
    expect(by.GOLD_SJC).toMatchObject({ source: "BTMC", verified: false });
    expect(by.XAU).toMatchObject({ value: 3679, source: "BTMC", verified: false });
    expect(by.USDVND).toMatchObject({ source: "open.er-api.com", verified: false });
  });

  const series = (vals: number[], start = "2026-10-01"): SeriesPoint[] =>
    vals.map((v, i) => {
      const d = new Date(`${start}T00:00:00Z`);
      d.setUTCDate(d.getUTCDate() + i);
      return { day: d.toISOString().slice(0, 10), value: v, verified: true, source: "x" };
    });

  it("indicators are computed in code: changes, moving averages, volatility, 52-week distance, trend", () => {
    const up = series(Array.from({ length: 40 }, (_, i) => 100 + i));
    const i = indicators("XAU", up)!;
    expect(i.last).toBe(139);
    expect(i.change_1d).toBeCloseTo(((139 - 138) / 138) * 100, 2);
    expect(i.change_7d).toBeCloseTo(((139 - 132) / 132) * 100, 2);
    expect(i.ma7).toBe(136);
    expect(i.trend).toBe("up");
    expect(i.volatility_30d).toBeGreaterThan(0);
    expect(i.from_52w_high).toBe(0);
    expect(indicators("X", [])).toBeNull();
    expect(indicators("X", series([5]))!.change_1d).toBeUndefined();
  });

  it("SJC premium over world gold and big-move detection", () => {
    const p = sjcPremium(136_000_000, 3650, 26030)!;
    expect(p.world_vnd_per_luong).toBe(Math.round(3650 * 26030 * LUONG_PER_OZ));
    expect(p.premium_pct).toBeGreaterThan(0);
    expect(sjcPremium(undefined, 1, 1)).toBeNull();
    const moves = significantMoves([
      { symbol: "XAU", last: 1, day: "d", change_1d: 1.6, trend: "flat", verified: true, source: "" },
      { symbol: "VNINDEX", last: 1, day: "d", change_1d: -1.9, trend: "flat", verified: true, source: "" },
      { symbol: "FPT", last: 1, day: "d", change_1d: 7, trend: "flat", verified: true, source: "" },
    ]);
    expect(moves.map((m) => m.symbol)).toEqual(["XAU"]);
  });

  it("planning provider uses kn_macro rows and falls back to the defaults", () => {
    const mk = marketAssumptionsFrom([
      { kind: "CPI_YOY", period: "2026-10", value: 4.57 },
      { kind: "CPI_YOY", period: "2026-09", value: 3.9 },
      { kind: "MORTGAGE_RATE", period: "2026-Q4", value: 10.5 },
    ]);
    expect(mk.cpiPct()).toBe(4.57);
    expect(mk.loanRatePct("HOUSE")).toBe(10.5);
    expect(mk.loanRatePct("CAR")).toBe(DEFAULT_MARKET.loanRatePct("CAR"));
    expect(mk.depositRatePct()).toBe(DEFAULT_MARKET.depositRatePct());
    expect(marketAssumptionsFrom([]).source).toBe(DEFAULT_MARKET.source);
  });
});

// ------------------------------------------------------------------ routes
const OWNER = "11111111-1111-4111-8111-111111111111";
const cfg = { supabaseUrl: "https://db.test", publishableKey: "pk", serviceRoleKey: "sk", ownerEmail: "o@test", dbTimeoutMs: 1000, cronSecret: "cron-secret-123" } as Config;
const headers = { authorization: "Bearer t", "x-device-id": "44444444-4444-4444-4444-444444444444", "content-type": "application/json" };
const cron = { "x-cron-secret": "cron-secret-123", "content-type": "application/json" };

function fakeKv() {
  const store = new Map<string, { v: string; ttl?: number }>();
  const kv: NewsKv & { store: typeof store } = {
    store,
    get: vi.fn(async (k: string) => store.get(k)?.v ?? null),
    put: vi.fn(async (k: string, v: string, o?: { expirationTtl?: number }) => {
      store.set(k, { v, ...(o?.expirationTtl ? { ttl: o.expirationTtl } : {}) });
    }),
  };
  return kv;
}

function fakeKn() {
  const saved: SavedItem[] = [];
  const prices: unknown[] = [];
  const kn = {
    upsertPrices: vi.fn(async (_o: string, rows: unknown[]) => {
      prices.push(...rows);
      return { upserted: rows.length };
    }),
    market: vi.fn(async () => ({})),
    upsertMacro: vi.fn(async (_o: string, rows: unknown[]) => ({ upserted: rows.length })),
    macro: vi.fn(async () => []),
    watchSet: vi.fn(async (_o: string, s: string[]) => s),
    watchList: vi.fn(async () => ["FPT"]),
    savedAdd: vi.fn(async (_o: string, s: Omit<SavedItem, "id" | "saved_at">) => {
      const r = { ...s, id: "55555555-5555-4555-8555-555555555555", saved_at: NOW.toISOString() };
      saved.push(r);
      return r;
    }),
    savedList: vi.fn(async () => saved),
    savedDelete: vi.fn(async () => ({ deleted: true })),
    interests: vi.fn(async () => [{ topic: "it_flutter", weight: 0.8, opens: 10, saves: 3, skips: 0 }]),
    signal: vi.fn(async () => ({})),
    applyInterests: vi.fn(async () => ({})),
    undoInterest: vi.fn(async (_o: string, t: string) => ({ topic: t, weight: 0.8 })),
  };
  return { kn: kn as unknown as KnowledgeGateway & typeof kn, saved, prices };
}

function makeApp(ai?: (b: Record<string, unknown>) => Promise<{ content: string; usage: { prompt_tokens: number; completion_tokens: number } }>) {
  const { kn, prices } = fakeKn();
  const gw = {
    getOwnerId: vi.fn(async () => OWNER),
    aiReserve: vi.fn(async () => ({ id: "r1" })),
    aiSettle: vi.fn(async () => ({})),
    aiMarkUnknown: vi.fn(async () => ({})),
  } as unknown as FinanceGateway & Record<string, ReturnType<typeof vi.fn>>;
  const verifier = { verify: vi.fn(async () => ({ userId: OWNER, sessionId: "s" })) } as unknown as SessionVerifier;
  const app = buildApp(() => ({ cfg, gw, verifier, kn, ...(ai ? { ai } : {}) }) as never);
  return { app, kn, gw, prices };
}

const runCandidates = (): Candidate[] => [
  cand("flutter", "Flutter 4.2 is out", "https://medium.com/flutter/x"),
  cand("android", "Android 17 beta", "https://android-developers.googleblog.com/x"),
  cand("supabase", "Postgres 18 on Supabase", "https://supabase.com/blog/x"),
  cand("vnx_kinhdoanh", "Giá xăng giảm nhẹ", "https://vnexpress.net/xang.html"),
  cand("vnx_suckhoe", "Ngủ đủ giấc giúp tim khỏe", "https://vnexpress.net/ngu.html"),
  cand("vnx_giaoduc", "Học bổng kỹ sư", "https://vnexpress.net/hb.html"),
  cand("cafef_tcnh", "Khuyến mãi mở thẻ nhận quà", "https://cafef.vn/km.chn"),
];

describe("news routes", () => {
  it("internal endpoints require the cron secret", async () => {
    const { app } = makeApp();
    const env = { NEWS: fakeKv() } as never;
    expect((await app.request("/v1/internal/news/ingest", { method: "POST", headers: { "content-type": "application/json" }, body: "{}" }, env)).status).toBe(401);
    expect((await app.request("/v1/internal/news/ingest", { method: "POST", headers: { ...cron, "x-cron-secret": "nope" }, body: "{}" }, env)).status).toBe(401);
    expect((await app.request("/v1/internal/news/ingest", { method: "POST", headers: cron, body: JSON.stringify({ candidates: "x" }) }, env)).status).toBe(400);
  });

  it("a run makes ONE tagged AI call, writes one KV key with a 48 h TTL and never touches Postgres for news", async () => {
    const ai = vi.fn(async (body: Record<string, unknown>) => {
      expect(body.thinking).toEqual({ type: "disabled" });
      const data = JSON.parse((body.messages as { content: string }[])[1]!.content.slice(6));
      return {
        content: JSON.stringify({ items: data.candidates.map((c: { i: number; title: string }) => ({ i: c.i, t: c.title, s: "Tóm tắt.", pr: c.title.startsWith("Khuyến mãi") })), market: "" }),
        usage: { prompt_tokens: 800, completion_tokens: 300 },
      };
    });
    const { app, kn, gw } = makeApp(ai);
    const kv = fakeKv();
    const env = { NEWS: kv } as never;
    const res = await app.request("/v1/internal/news/ingest", { method: "POST", headers: cron, body: JSON.stringify({ slot: "m", at: NOW.toISOString(), candidates: runCandidates() }) }, env);
    expect(res.status).toBe(200);
    const r = ((await res.json()) as any).data;
    expect(r).toMatchObject({ slot: "m", ai: true, kv: true });
    expect(r.items).toBe(SLOT_PLAN.m.pick);
    expect(ai).toHaveBeenCalledTimes(1);
    expect(gw.aiReserve).toHaveBeenCalledWith(OWNER, expect.any(Number), expect.any(Number), "deepseek", "deepseek-flash", "news");
    expect(gw.aiSettle).toHaveBeenCalledTimes(1);
    const key = runKey("m", NOW);
    expect(kv.store.get(key)?.ttl).toBe(RUN_TTL_S);
    expect(kv.store.get("news:index")?.ttl).toBe(RUN_TTL_S);
    expect(kv.store.has("news:seen")).toBe(true);
    expect(kn.upsertPrices).not.toHaveBeenCalled();
    const digest = JSON.parse(kv.store.get(key)!.v);
    expect(digest.items.some((i: { title: string }) => i.title.startsWith("Khuyến mãi"))).toBe(false);

    // a second run with the same headlines shows nothing new
    const again = await app.request("/v1/internal/news/ingest", { method: "POST", headers: cron, body: JSON.stringify({ slot: "n", at: new Date(NOW.getTime() + 5 * 3_600_000).toISOString(), candidates: runCandidates() }) }, env);
    expect(((await again.json()) as any).data).toMatchObject({ items: 0, kv: false });

    // the owner's feed reads KV only
    const feed = ((await (await app.request("/v1/news/today", { headers }, env)).json()) as any).data;
    expect(feed.available).toBe(true);
    expect(feed.items).toHaveLength(SLOT_PLAN.m.pick);
    expect(feed.items[0].run).toBe(SLOT_PLAN.m.label);
  });

  it("no KV binding → empty feed, not an error; no AI key → titles only", async () => {
    const { app } = makeApp();
    const feed = ((await (await app.request("/v1/news/today", { headers }, {} as never)).json()) as any).data;
    expect(feed).toMatchObject({ available: false, items: [] });
    const r = ((await (await app.request("/v1/internal/news/ingest", { method: "POST", headers: cron, body: JSON.stringify({ slot: "e", at: NOW.toISOString(), candidates: runCandidates() }) }, {} as never)).json()) as any).data;
    expect(r).toMatchObject({ ai: false, kv: false });
    expect(r.items).toBeGreaterThan(0);
    expect(await todayFeed(undefined)).toMatchObject({ available: false });
  });

  it("Sunday evening run adapts the interest profile (undoable)", async () => {
    const { app, kn } = makeApp();
    const sunday = new Date("2026-11-29T11:00:00Z"); // Sun 18:00 VN
    await app.request("/v1/internal/news/ingest", { method: "POST", headers: cron, body: JSON.stringify({ slot: "wp", at: sunday.toISOString(), candidates: runCandidates() }) }, { NEWS: fakeKv() } as never);
    expect(kn.applyInterests).toHaveBeenCalledWith(OWNER, [{ topic: "it_flutter", weight: 1 }], true);
    expect((await app.request("/v1/news/interests/it_flutter/undo", { method: "POST", headers }, {} as never)).status).toBe(200);
    expect(kn.undoInterest).toHaveBeenCalledWith(OWNER, "it_flutter");
    expect((await app.request("/v1/news/interests/nope/undo", { method: "POST", headers }, {} as never)).status).toBe(400);
    const list = ((await (await app.request("/v1/news/interests", { headers }, {} as never)).json()) as any).data;
    expect(list).toHaveLength(Object.keys(TOPICS).length);
    expect(list.find((x: { topic: string }) => x.topic === "it_flutter")).toMatchObject({ weight: 0.8, opens: 10 });
  });

  it("signals, save (notebook) and validation", async () => {
    const { app, kn } = makeApp();
    const env = {} as never;
    expect((await app.request("/v1/news/signal", { method: "POST", headers, body: JSON.stringify({ topic: "suc_khoe", action: "open" }) }, env)).status).toBe(200);
    expect(kn.signal).toHaveBeenCalledWith(OWNER, "suc_khoe", "open", TOPICS.suc_khoe.weight);
    expect((await app.request("/v1/news/signal", { method: "POST", headers, body: JSON.stringify({ topic: "x", action: "open" }) }, env)).status).toBe(400);
    const save = await app.request("/v1/news/save", { method: "POST", headers, body: JSON.stringify({ title: "Học bổng", summary: "Hai câu.", url: "https://vnexpress.net/hb.html", source: "VnExpress", topic: "giao_duc" }) }, env);
    expect(save.status).toBe(200);
    expect(kn.signal).toHaveBeenCalledWith(OWNER, "giao_duc", "save", TOPICS.giao_duc.weight);
    expect((await app.request("/v1/news/save", { method: "POST", headers, body: JSON.stringify({ title: "x", url: "javascript:alert(1)", source: "s", topic: "giao_duc" }) }, env)).status).toBe(400);
    expect((await app.request("/v1/news/saved/not-a-uuid", { method: "DELETE", headers }, env)).status).toBe(400);
  });

  it("knowledge ingest stores cross-checked rows; owner market view computes indicators", async () => {
    const { app, kn, prices } = makeApp();
    const body = { at: "2026-11-29T03:00:00Z", gold: { pnj: parsePnj(fj("pnj.json")), btmc: parseBtmc(fj("btmc.json")) }, xau: { goldapi: 3650 }, fx: { vcb: parseVcb(fx("vcb.xml")) } };
    const res = await app.request("/v1/internal/knowledge/ingest", { method: "POST", headers: cron, body: JSON.stringify(body) }, {} as never);
    expect(res.status).toBe(200);
    expect(prices.map((p: any) => p.symbol).sort()).toEqual(["EURVND", "GOLD_RING", "GOLD_SJC", "USDVND", "XAU"]);
    kn.market.mockResolvedValueOnce({
      GOLD_SJC: [{ day: "2026-11-28", value: 134_000_000 }, { day: "2026-11-29", value: 136_000_000 }],
      XAU: [{ day: "2026-11-29", value: 3650 }],
      USDVND: [{ day: "2026-11-29", value: 25650, sell: 26030 }],
    } as never);
    const view = ((await (await app.request("/v1/knowledge/market?days=30", { headers }, {} as never)).json()) as any).data;
    expect(view.indicators[0]).toMatchObject({ symbol: "GOLD_SJC", label: "Vàng miếng SJC (bán ra)" });
    expect(view.indicators[0].change_1d).toBeCloseTo(1.49, 2);
    expect(view.sjc_premium.premium_pct).toBeGreaterThan(0);
    expect(view.disclaimer).toMatch(/không phải lời khuyên đầu tư/);
    expect((await app.request("/v1/knowledge/watchlist", { method: "PUT", headers, body: JSON.stringify({ symbols: ["fpt", "VNM", "FPT"] }) }, {} as never)).status).toBe(200);
    expect(kn.watchSet).toHaveBeenCalledWith(OWNER, ["FPT", "VNM"]);
    expect((await app.request("/v1/knowledge/watchlist", { method: "PUT", headers, body: JSON.stringify({ symbols: ["bad symbol!"] }) }, {} as never)).status).toBe(400);
    const macro = await app.request("/v1/knowledge/macro", { method: "PUT", headers, body: JSON.stringify({ rows: [{ kind: "MORTGAGE_RATE", period: "2026-Q4", value: 9.5, unit: "%/năm" }] }) }, {} as never);
    expect(macro.status).toBe(200);
    expect(kn.upsertMacro).toHaveBeenCalledWith(OWNER, [expect.objectContaining({ kind: "MORTGAGE_RATE", manual: true, verified: false, region: "VN" })]);
  });
});
