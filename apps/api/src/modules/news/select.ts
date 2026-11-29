// Picking ~15 useful items a day out of ≤ 100 headlines, without AI (D-030). Pure functions.
// Steps: topic by keywords → drop already-seen links / events → cluster the same event across sources → cross-check
// (a claim counts as verified from a tier-1 source or ≥ 2 different tier-2 sources) → score
// (interest × tier × freshness × verification × keyword boost) → fill the run's quota (IT share first).
import { FEEDS, OPEN_LINK_FEEDS, SLOT_PLAN, TOPICS, isItTopic, isTopic, isTrustedUrl, type Slot, type Tier, type Topic } from "./sources";

export interface Candidate {
  /** Feed id from FEEDS, or "osv" for security advisories. */
  src: string;
  title: string;
  url: string;
  desc: string;
  at: string;
}

export interface Scored extends Candidate {
  id: string;
  source: string;
  tier: Tier;
  topic: Topic;
  it: boolean;
  verified: boolean;
  /** Number of other trusted sources that reported the same event. */
  also: number;
  numeric: boolean;
  score: number;
  /** Event key used for cross-run de-duplication. */
  key: string;
}

/** Lowercase, no Vietnamese diacritics, letters/digits only. */
export function fold(s: string): string {
  return s
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .replace(/đ/g, "d")
    .replace(/Đ/g, "d")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, " ")
    .trim();
}

const STOP = new Set(
  "va cua cho cac la co trong voi nhung mot duoc khi tu nay the den da se tai ve ra o thi nhu hon nam ngay thang the and the of to in for on a an is are with how why what new".split(" "),
);

export function tokens(s: string): string[] {
  return fold(s).split(" ").filter((w) => w.length > 1 && !STOP.has(w));
}

/** Short stable hash (FNV-1a 32-bit, base36) for links and event keys. */
export function hash(s: string): string {
  let h = 0x811c9dc5;
  for (let i = 0; i < s.length; i++) {
    h ^= s.charCodeAt(i);
    h = Math.imul(h, 0x01000193);
  }
  return (h >>> 0).toString(36);
}

export function eventKey(title: string): string {
  return hash(tokens(title).slice(0, 8).sort().join(" "));
}

// Keyword → topic (checked on title + description, folded). Order matters: the first hit wins.
const TOPIC_RULES: [Topic, RegExp][] = [
  ["it_security", /\b(cve|lo hong|vulnerab|exploit|malware|ransomware|bao mat|security advisory|zero day|ma doc)\b/],
  ["it_flutter", /\b(flutter|dart)\b/],
  ["it_android", /\b(android|kotlin|jetpack|compose|google play)\b/],
  ["it_cloud", /\b(cloudflare|workers|supabase|postgres|postgresql|serverless|kubernetes|aws|azure|gcp|database)\b/],
  ["it_ai", /\b(ai|llm|gpt|claude|gemini|deepseek|openai|anthropic|machine learning|tri tue nhan tao)\b/],
  ["it_web", /\b(typescript|javascript|node js|nodejs|deno|bun|react|npm)\b/],
  ["vang", /\b(gia vang|vang mieng|vang nhan|sjc|xau)\b/],
  ["tai_chinh", /\b(lai suat|ngan hang|tin dung|vay mua nha|tiet kiem|ty gia|nhnn)\b/],
  ["chung_khoan", /\b(chung khoan|vn index|vnindex|co phieu|hose|hnx)\b/],
  ["bat_dong_san", /\b(bat dong san|can ho|chung cu|nha o|gia nha|du an nha)\b/],
  ["chinh_sach", /\b(nghi dinh|thong tu|luat|quy dinh|chinh phu|quoc hoi|bo tai chinh)\b/],
  ["suc_khoe", /\b(suc khoe|benh|bac si|dinh duong|giac ngu|tap luyen|vaccine)\b/],
  ["giao_duc", /\b(giao duc|hoc sinh|sinh vien|dai hoc|tuyen sinh|hoc bong|ky nang)\b/],
];

export function topicOf(c: Candidate, feedTopic: Topic): Topic {
  const t = ` ${fold(`${c.title} ${c.desc}`)} `;
  // official IT feeds keep their own topic unless the item is a security notice
  const feed = FEEDS.find((f) => f.id === c.src);
  for (const [topic, re] of TOPIC_RULES) {
    if (!re.test(t)) continue;
    if (feed && feed.tier === 1 && isItTopic(feed.topic) && topic !== "it_security") return feedTopic;
    if (isItTopic(feedTopic) !== isItTopic(topic) && feed?.tier !== 2) continue; // IT feeds stay IT, others stay non-IT
    return topic;
  }
  return feedTopic;
}

/** Claims with figures / policy changes need cross-checking. */
export function isNumericClaim(s: string): boolean {
  return /\d/.test(s) && /(%|ty dong|trieu|nghin ty|lai suat|tang|giam|usd|dong\/)/.test(fold(s));
}

const TIER_WEIGHT: Record<Tier, number> = { 1: 1, 2: 0.85, 3: 0.65 };

export interface Interests {
  /** Topic weight 0..1 (defaults from TOPICS, learned values override). */
  weights: Partial<Record<Topic, number>>;
  /** Folded keywords the owner cares about (from saved items, goals...), each adds a boost. */
  keywords?: string[];
}

export function weightOf(i: Interests, t: Topic): number {
  const w = i.weights[t];
  return typeof w === "number" && Number.isFinite(w) ? Math.min(Math.max(w, 0), 1) : TOPICS[t].weight;
}

export function freshness(at: string, now: Date): number {
  const t = Date.parse(at);
  if (!Number.isFinite(t)) return 0.6; // undated: neutral-low
  const hours = Math.max(0, (now.getTime() - t) / 3_600_000);
  if (hours > 72) return 0;
  return Math.pow(0.5, hours / 18); // half-life 18 h
}

function jaccard(a: string[], b: string[]): number {
  if (!a.length || !b.length) return 0;
  const sa = new Set(a);
  const sb = new Set(b);
  let inter = 0;
  for (const x of sa) if (sb.has(x)) inter++;
  return inter / (sa.size + sb.size - inter);
}

export interface SelectInput {
  candidates: Candidate[];
  slot: Slot;
  now: Date;
  interests: Interests;
  /** Link hashes and event keys already shown in earlier runs (KV, 72 h). */
  seen: Set<string>;
}

export interface Selection {
  /** Ordered best-first, at most pick + 3 (spares in case the AI drops a PR piece). */
  shortlist: Scored[];
  read: number;
  dropped: { seen: number; untrusted: number; stale: number };
}

export function scoreAndSelect(inp: SelectInput): Selection {
  const plan = SLOT_PLAN[inp.slot];
  const dropped = { seen: 0, untrusted: 0, stale: 0 };
  const items: (Scored & { toks: string[] })[] = [];
  const byLink = new Set<string>();
  for (const c of inp.candidates.slice(0, 120)) {
    const feed = FEEDS.find((f) => f.id === c.src);
    const isOsv = c.src === "osv";
    if (!feed && !isOsv) {
      dropped.untrusted++;
      continue;
    }
    if (!isOsv && !OPEN_LINK_FEEDS.has(c.src) && !isTrustedUrl(c.url, c.src)) {
      dropped.untrusted++;
      continue;
    }
    const linkHash = hash(c.url);
    const key = eventKey(c.title);
    if (byLink.has(linkHash) || inp.seen.has(linkHash) || inp.seen.has(key)) {
      dropped.seen++;
      continue;
    }
    byLink.add(linkHash);
    const fresh = isOsv ? 1 : freshness(c.at, inp.now);
    if (fresh === 0) {
      dropped.stale++;
      continue;
    }
    const tier: Tier = isOsv ? 1 : feed!.tier;
    const topic = isOsv ? "it_security" : topicOf(c, feed!.topic);
    items.push({
      ...c,
      id: linkHash,
      source: isOsv ? "OSV (cơ sở dữ liệu lỗ hổng)" : feed!.name,
      tier,
      topic,
      it: isItTopic(topic),
      verified: false,
      also: 0,
      numeric: isNumericClaim(`${c.title} ${c.desc}`),
      score: fresh,
      key,
      toks: tokens(c.title),
    });
  }

  // Cluster the same event across sources: keep the best-tier / freshest item, count distinct other sources.
  items.sort((a, b) => a.tier - b.tier || b.score - a.score);
  const kept: (Scored & { toks: string[]; tiers: { src: string; tier: Tier }[] })[] = [];
  for (const it of items) {
    const twin = kept.find((k) => jaccard(k.toks, it.toks) >= 0.5);
    if (twin) {
      if (!twin.tiers.some((t) => t.src === it.src)) twin.tiers.push({ src: it.src, tier: it.tier });
      continue;
    }
    kept.push({ ...it, tiers: [{ src: it.src, tier: it.tier }] });
  }

  const kw = (inp.interests.keywords ?? []).map(fold).filter((k) => k.length >= 3);
  for (const k of kept) {
    const t1 = k.tiers.some((t) => t.tier === 1);
    const t2 = new Set(k.tiers.filter((t) => t.tier === 2).map((t) => t.src)).size;
    k.verified = t1 || t2 >= 2;
    k.also = k.tiers.length - 1;
    const text = ` ${fold(`${k.title} ${k.desc}`)} `;
    const boost = Math.min(1.5, 1 + 0.15 * kw.filter((w) => text.includes(` ${w} `)).length);
    const verification = k.verified ? 1 : k.numeric ? 0.7 : 0.9;
    const corroboration = 1 + 0.05 * Math.min(k.also, 3);
    k.score = weightOf(inp.interests, k.topic) * TIER_WEIGHT[k.tier] * k.score * verification * boost * corroboration;
  }

  const ranked = kept.sort((a, b) => b.score - a.score).filter((k) => k.score > 0.02);
  const it = ranked.filter((k) => k.it);
  const other = ranked.filter((k) => !k.it);
  const pickIt = Math.min(plan.pickIt, it.length);
  const pickOther = Math.min(plan.pick - pickIt, other.length);
  const chosen = [...it.slice(0, pickIt), ...other.slice(0, pickOther)];
  // top up from whichever pool still has items (quiet IT day → more general news, and vice versa)
  const rest = ranked.filter((k) => !chosen.includes(k));
  while (chosen.length < plan.pick && rest.length) chosen.push(rest.shift()!);
  const spares = rest.slice(0, 3);
  const shortlist = [...chosen, ...spares].map(({ toks: _t, tiers: _s, ...s }) => s);
  return { shortlist, read: Math.min(inp.candidates.length, 120), dropped };
}

// ------------------------------------------------------------------ interest profile (weekly adaptation)
export interface InterestRow {
  topic: string;
  weight: number;
  prev_weight?: number | null;
  opens: number;
  saves: number;
  skips: number;
  changed_at?: string | null;
}

/**
 * Weekly, deterministic (no AI cost): new = 0.85·current + 0.15·default (slow pull back to defaults so a topic is
 * never lost) + 0.04·opens + 0.10·saves − 0.03·skips, clamped to [0.05, 1], rounded to 0.01.
 * Only topics whose weight really changes (≥ 0.02) are returned; the previous weight is kept server-side for undo.
 */
export function adaptInterests(rows: InterestRow[]): { topic: Topic; weight: number; from: number }[] {
  const out: { topic: Topic; weight: number; from: number }[] = [];
  for (const r of rows) {
    if (!isTopic(r.topic)) continue;
    const base = TOPICS[r.topic].weight;
    const cur = Number(r.weight);
    const next = Math.round(Math.min(1, Math.max(0.05, 0.85 * cur + 0.15 * base + 0.04 * r.opens + 0.1 * r.saves - 0.03 * r.skips)) * 100) / 100;
    if (Math.abs(next - cur) >= 0.02) out.push({ topic: r.topic, weight: next, from: cur });
  }
  return out;
}

export function interestsFrom(rows: InterestRow[], keywords: string[] = []): Interests {
  const weights: Partial<Record<Topic, number>> = {};
  for (const r of rows) if (isTopic(r.topic)) weights[r.topic] = Number(r.weight);
  return { weights, keywords };
}
