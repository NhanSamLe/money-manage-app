// Trusted, tiered news sources and the daily run plan (D-030; design: docs/architecture-life-platform.md §4b–4d).
// Pure data + tiny helpers, shared by the GitHub Actions collector (scripts/news-collect.ts) and the Worker.
// Tune here only: adding a feed never needs an app release.
//
// Tier 1 = official (government, statistics office, vendors' own blogs / changelogs, vulnerability databases)
// Tier 2 = major newsrooms with editorial checks
// Tier 3 = curated community / specialist sites (only high-signal items, scored lower)

export type Tier = 1 | 2 | 3;

export const TOPICS = {
  it_flutter: { label: "Flutter & Dart", it: true, weight: 0.8 },
  it_android: { label: "Android & Kotlin", it: true, weight: 0.7 },
  it_web: { label: "TypeScript & Node.js", it: true, weight: 0.6 },
  it_cloud: { label: "Cloud, Cloudflare, Postgres", it: true, weight: 0.7 },
  it_ai: { label: "AI & LLM", it: true, weight: 0.7 },
  it_security: { label: "Bảo mật", it: true, weight: 0.8 },
  it_general: { label: "Công nghệ chung", it: true, weight: 0.45 },
  tai_chinh: { label: "Tài chính – ngân hàng, lãi suất", it: false, weight: 0.7 },
  vang: { label: "Giá vàng", it: false, weight: 0.6 },
  kinh_te: { label: "Kinh tế", it: false, weight: 0.5 },
  chung_khoan: { label: "Chứng khoán", it: false, weight: 0.4 },
  bat_dong_san: { label: "Bất động sản", it: false, weight: 0.5 },
  suc_khoe: { label: "Sức khỏe", it: false, weight: 0.5 },
  giao_duc: { label: "Giáo dục & học tập", it: false, weight: 0.5 },
  doi_song: { label: "Đời sống & kỹ năng", it: false, weight: 0.4 },
  chinh_sach: { label: "Chính sách & quy định", it: false, weight: 0.5 },
} as const;
export type Topic = keyof typeof TOPICS;
export const isTopic = (t: string): t is Topic => Object.prototype.hasOwnProperty.call(TOPICS, t);
export const isItTopic = (t: string): boolean => isTopic(t) && TOPICS[t].it;

export interface Feed {
  id: string;
  name: string;
  url: string;
  tier: Tier;
  /** Default topic when no keyword says otherwise. */
  topic: Topic;
  /** Which runs read this feed (m = 06:30, n = 11:30, e = 17:30 weekdays; w = both weekend runs). */
  slots: string;
  /** Newest items taken from this feed per run (keeps the ≤ 100 headlines/day budget). */
  take: number;
  /** "rss" (RSS 2.0 / Atom, default) or "hn" (Hacker News Algolia JSON). */
  format?: "rss" | "hn";
}

export const FEEDS: Feed[] = [
  // ---- IT, tier 1: official blogs / changelogs of what MoMa is built with
  { id: "flutter", name: "Flutter Blog", url: "https://medium.com/feed/flutter", tier: 1, topic: "it_flutter", slots: "mw", take: 3 },
  { id: "dart", name: "Dart Blog", url: "https://dart.dev/blog/feed.xml", tier: 1, topic: "it_flutter", slots: "ew", take: 2 },
  { id: "android", name: "Android Developers Blog", url: "https://android-developers.googleblog.com/feeds/posts/default", tier: 1, topic: "it_android", slots: "mw", take: 3 },
  { id: "kotlin", name: "Kotlin Blog", url: "https://blog.jetbrains.com/kotlin/feed/", tier: 1, topic: "it_android", slots: "ew", take: 2 },
  { id: "typescript", name: "TypeScript Blog", url: "https://devblogs.microsoft.com/typescript/feed/", tier: 1, topic: "it_web", slots: "nw", take: 2 },
  { id: "nodejs", name: "Node.js Blog", url: "https://nodejs.org/en/feed/blog.xml", tier: 1, topic: "it_web", slots: "nw", take: 2 },
  { id: "cloudflare", name: "Cloudflare Blog", url: "https://blog.cloudflare.com/rss/", tier: 1, topic: "it_cloud", slots: "ew", take: 3 },
  { id: "supabase", name: "Supabase Blog", url: "https://supabase.com/rss.xml", tier: 1, topic: "it_cloud", slots: "nw", take: 2 },
  { id: "postgresql", name: "PostgreSQL News", url: "https://www.postgresql.org/news.rss", tier: 1, topic: "it_cloud", slots: "ew", take: 2 },
  { id: "github", name: "GitHub Blog", url: "https://github.blog/feed/", tier: 1, topic: "it_general", slots: "mw", take: 2 },
  // ---- IT, tier 2: reputable tech press
  { id: "vnx_sohoa", name: "VnExpress Số hóa", url: "https://vnexpress.net/rss/so-hoa.rss", tier: 2, topic: "it_general", slots: "mew", take: 4 },
  { id: "vietnamnet_tech", name: "VietNamNet Công nghệ", url: "https://vietnamnet.vn/cong-nghe.rss", tier: 2, topic: "it_general", slots: "n", take: 3 },
  { id: "verge", name: "The Verge", url: "https://www.theverge.com/rss/index.xml", tier: 2, topic: "it_general", slots: "e", take: 3 },
  { id: "ars", name: "Ars Technica", url: "https://feeds.arstechnica.com/arstechnica/technology-lab", tier: 2, topic: "it_general", slots: "m", take: 3 },
  { id: "techcrunch", name: "TechCrunch", url: "https://techcrunch.com/feed/", tier: 2, topic: "it_general", slots: "n", take: 3 },
  { id: "infoq", name: "InfoQ", url: "https://feed.infoq.com/", tier: 2, topic: "it_general", slots: "ew", take: 3 },
  // ---- IT, tier 3: community, only high-score items
  // Algolia is HN's own search backend (JSON); hnrss.org was down (502) on 2026-11-29
  { id: "hn", name: "Hacker News", url: "https://hn.algolia.com/api/v1/search?tags=front_page&numericFilters=points%3E300", tier: 3, topic: "it_general", slots: "mw", take: 4, format: "hn" },
  // ---- Official Vietnam
  { id: "nso", name: "Cục Thống kê", url: "https://www.nso.gov.vn/feed/", tier: 1, topic: "kinh_te", slots: "m", take: 3 },
  // ---- Major Vietnamese newsrooms
  { id: "vnx_kinhdoanh", name: "VnExpress Kinh doanh", url: "https://vnexpress.net/rss/kinh-doanh.rss", tier: 2, topic: "kinh_te", slots: "mew", take: 5 },
  { id: "tuoitre_kinhdoanh", name: "Tuổi Trẻ Kinh doanh", url: "https://tuoitre.vn/rss/kinh-doanh.rss", tier: 2, topic: "kinh_te", slots: "n", take: 4 },
  { id: "thanhnien_kinhte", name: "Thanh Niên Kinh tế", url: "https://thanhnien.vn/rss/kinh-te.rss", tier: 2, topic: "kinh_te", slots: "e", take: 3 },
  { id: "vneconomy_taichinh", name: "VnEconomy Tài chính", url: "https://vneconomy.vn/tai-chinh.rss", tier: 2, topic: "tai_chinh", slots: "nw", take: 3 },
  { id: "vnx_suckhoe", name: "VnExpress Sức khỏe", url: "https://vnexpress.net/rss/suc-khoe.rss", tier: 2, topic: "suc_khoe", slots: "mw", take: 3 },
  { id: "dantri_suckhoe", name: "Dân trí Sức khỏe", url: "https://dantri.com.vn/rss/suc-khoe.rss", tier: 2, topic: "suc_khoe", slots: "e", take: 2 },
  { id: "vnx_giaoduc", name: "VnExpress Giáo dục", url: "https://vnexpress.net/rss/giao-duc.rss", tier: 2, topic: "giao_duc", slots: "nw", take: 3 },
  // ---- Specialist (markets, lifestyle)
  { id: "cafef_ck", name: "CafeF Chứng khoán", url: "https://cafef.vn/thi-truong-chung-khoan.rss", tier: 3, topic: "chung_khoan", slots: "e", take: 3 },
  { id: "cafef_tcnh", name: "CafeF Tài chính – Ngân hàng", url: "https://cafef.vn/tai-chinh-ngan-hang.rss", tier: 3, topic: "tai_chinh", slots: "mn", take: 3 },
  { id: "cafebiz_song", name: "CafeBiz Sống", url: "https://cafebiz.vn/rss/song.rss", tier: 3, topic: "doi_song", slots: "ew", take: 2 },
];

/** Registrable domain: last two labels, or three for Vietnamese second-level zones (vnexpress.net, nso.gov.vn). */
export function baseDomain(host: string): string {
  const parts = host.toLowerCase().replace(/\.$/, "").split(".");
  const vn2 = parts.length >= 3 && parts[parts.length - 1] === "vn" && ["com", "gov", "org", "edu", "net"].includes(parts[parts.length - 2]!);
  return parts.slice(vn2 ? -3 : -2).join(".");
}

/** Extra link domains a feed legitimately points to (its articles live on a sibling site). */
const LINK_ALIASES: Record<string, string[]> = {
  flutter: ["flutter.dev"],
  dart: ["dart.dev"],
  android: ["android.com", "googleblog.com"],
  github: ["github.com", "github.blog"],
};

/** A link is trusted when it is on the same registrable domain as one of the registry's feeds (or an alias). */
export const TRUSTED_DOMAINS = new Set([...FEEDS.map((f) => baseDomain(new URL(f.url).hostname)), ...Object.values(LINK_ALIASES).flat(), "osv.dev"]);

export function isTrustedUrl(u: string, feedId?: string): boolean {
  try {
    const url = new URL(u);
    if (url.protocol !== "https:" && url.protocol !== "http:") return false;
    const d = baseDomain(url.hostname);
    if (feedId) {
      const feed = FEEDS.find((f) => f.id === feedId);
      if (!feed) return false;
      return d === baseDomain(new URL(feed.url).hostname) || (LINK_ALIASES[feedId] ?? []).includes(d);
    }
    return TRUSTED_DOMAINS.has(d);
  } catch {
    return false;
  }
}
/** Hacker News items link to arbitrary sites: they are allowed only through the HN feed itself (tier 3). */
export const OPEN_LINK_FEEDS = new Set(["hn"]);

export type Slot = "m" | "n" | "e" | "wa" | "wp";

/** Per-run plan: how many headlines may be read and how many items are summarised (IT share inside). */
export const SLOT_PLAN: Record<Slot, { label: string; read: number; pick: number; pickIt: number; feeds: string; stocks: boolean }> = {
  m: { label: "Bản tin sáng", read: 40, pick: 6, pickIt: 3, feeds: "m", stocks: false },
  n: { label: "Bản tin trưa", read: 25, pick: 4, pickIt: 2, feeds: "n", stocks: false },
  e: { label: "Bản tin chiều", read: 35, pick: 5, pickIt: 3, feeds: "e", stocks: true },
  wa: { label: "Bản tin cuối tuần (sáng)", read: 50, pick: 6, pickIt: 3, feeds: "w", stocks: false },
  wp: { label: "Bản tin cuối tuần (tối)", read: 50, pick: 6, pickIt: 3, feeds: "w", stocks: false },
};
export const isSlot = (s: string): s is Slot => Object.prototype.hasOwnProperty.call(SLOT_PLAN, s);

/** Which run a moment belongs to (Vietnam time): weekdays 06:30 / 11:30 / 17:30, weekends 08:00 / 18:00. */
export function slotFor(at: Date): Slot {
  const vn = new Date(at.getTime() + 7 * 3_600_000);
  const day = vn.getUTCDay();
  const h = vn.getUTCHours();
  if (day === 0 || day === 6) return h < 13 ? "wa" : "wp";
  if (h < 10) return "m";
  if (h < 15) return "n";
  return "e";
}

/** Feeds read in a run, newest-first budget applied later by the collector. */
export function feedsFor(slot: Slot): Feed[] {
  const key = SLOT_PLAN[slot].feeds;
  return FEEDS.filter((f) => f.slots.includes(key));
}
