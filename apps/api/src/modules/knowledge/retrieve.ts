import { PACK } from "../../knowledge/pack.generated";
import { terms } from "./tokenize";
import type { KnowledgeFact, KnowledgePack } from "./types";

// Knowledge retrieval for Bơ (D-036): BM25 over the build-time keyword index of the bundled pack (diacritics folded,
// unigrams + bigrams), boosted by the app and the screen the owner is on. Pure and synchronous: no I/O, no AI, ~0 ms.
// Facts past valid_until (or before valid_from) are never returned.

export type KnowledgeApp = "moma" | "lima";

export interface RetrieveOptions {
  /** Vietnam local date YYYY-MM-DD (validity window check). */
  today: string;
  app?: KnowledgeApp | undefined;
  /** Screen / topic the owner is on ("vehicle", "budget", "sleep"...): its domain is boosted. */
  screen?: string | undefined;
  /** 3-5 (default 4). */
  k?: number | undefined;
}

export interface RetrievedFact {
  fact: KnowledgeFact;
  score: number;
}

/** Below this BM25 score a fact is noise (one weak shared word), never sent to the model. */
export const MIN_SCORE = 5;
/** A fact must score at least this share of the best one to ride along. */
export const RELATIVE_CUTOFF = 0.4;

/**
 * Question words that say nothing about the topic ("bao lâu", "bao nhiêu", "quá", "hôm nay"): dropped from the QUERY only
 * (unigrams, and bigrams made only of them). The index is unchanged.
 */
export const QUERY_STOP = new Set("bao lau nhieu qua sao hom tinh biet muon hoi roi chua vay nao".split(" "));

const APP_BOOST: Record<KnowledgeApp, Partial<Record<string, number>>> = {
  moma: { finance: 1.3, documents: 1.1, shopping: 1.1 },
  lima: { health: 1.2, nutrition: 1.2, habits: 1.2, emotional: 1.1, calendar: 1.1, places: 1.1, vehicle: 1.1 },
};
export const SCREEN_BOOST = 1.6;
/** Screen names the apps send (and domain names themselves) -> domain. */
const SCREEN_DOMAIN: Record<string, string> = {
  vehicle: "vehicle", xe: "vehicle", maintenance: "vehicle",
  device: "device", phone: "device",
  documents: "documents", papers: "documents", giay_to: "documents",
  health: "health", sleep: "health", steps: "health", exercise: "health",
  nutrition: "nutrition", meals: "nutrition", food: "nutrition",
  habits: "habits", focus: "habits", streak: "habits",
  emotional: "emotional", mood: "emotional", journal: "emotional", vent: "emotional",
  finance: "finance", budget: "finance", budgets: "finance", transactions: "finance", money: "finance", goals: "finance", debts: "finance",
  shopping: "shopping",
  places: "places", map: "places", checkins: "places",
  calendar: "calendar", schedule: "calendar", agenda: "calendar", day: "calendar",
};

export function screenDomain(screen: string | undefined): string | undefined {
  if (!screen) return undefined;
  return SCREEN_DOMAIN[screen.trim().toLowerCase().replace(/[^a-z_]/g, "")];
}

/** Valid on `today`: not before valid_from, not after valid_until. */
export function isActive(f: Pick<KnowledgeFact, "valid_from" | "valid_until">, today: string): boolean {
  if (f.valid_from && today < f.valid_from) return false;
  if (f.valid_until && today > f.valid_until) return false;
  return true;
}

/** Top 3-5 facts for a question (best first). Empty when nothing in the pack really covers it. */
export function retrieve(query: string, opts: RetrieveOptions, pack: KnowledgePack = PACK): RetrievedFact[] {
  const k = Math.min(5, Math.max(3, opts.k ?? 4));
  const q = [...new Set(terms(query.slice(0, 2000)))].filter((t) => !t.split("_").every((w) => QUERY_STOP.has(w)));
  if (!q.length) return [];
  const { k1, b, avgdl, len, postings } = pack.index;
  const n = pack.facts.length;
  const scores = new Map<number, number>();
  for (const t of q) {
    const list = postings[t];
    if (!list?.length) continue;
    const df = list.length / 2;
    const idf = Math.log(1 + (n - df + 0.5) / (df + 0.5));
    for (let i = 0; i < list.length; i += 2) {
      const doc = list[i]!;
      const tf = list[i + 1]!;
      const dl = len[doc] ?? avgdl;
      const s = (idf * tf * (k1 + 1)) / (tf + k1 * (1 - b + (b * dl) / avgdl));
      scores.set(doc, (scores.get(doc) ?? 0) + s);
    }
  }
  const boostApp = opts.app ? APP_BOOST[opts.app] : {};
  const boostDomain = screenDomain(opts.screen);
  const ranked: RetrievedFact[] = [];
  for (const [doc, raw] of scores) {
    const fact = pack.facts[doc];
    if (!fact || !isActive(fact, opts.today)) continue;
    let s = raw * (boostApp[fact.domain] ?? 1);
    if (boostDomain && fact.domain === boostDomain) s *= SCREEN_BOOST;
    ranked.push({ fact, score: Math.round(s * 1000) / 1000 });
  }
  ranked.sort((a, b2) => b2.score - a.score || a.fact.id.localeCompare(b2.fact.id));
  const top = ranked[0]?.score ?? 0;
  return ranked.filter((r) => r.score >= MIN_SCORE && r.score >= top * RELATIVE_CUTOFF).slice(0, k);
}

export function factById(id: string, pack: KnowledgePack = PACK): KnowledgeFact | undefined {
  return pack.facts.find((f) => f.id === id);
}

/** Active hotline facts (crisis card), in pack order. */
export function hotlines(today: string, pack: KnowledgePack = PACK): KnowledgeFact[] {
  return pack.facts.filter((f) => f.kind === "hotline" && isActive(f, today));
}

/** What the model sees of a fact: id, text, owner note, figures, publisher + check date. ~150 tokens each. */
export function promptFact(f: KnowledgeFact) {
  return {
    id: f.id,
    title: f.title_vi,
    text: f.text_vi,
    ...(f.note_vi ? { note: f.note_vi } : {}),
    ...(Object.keys(f.numbers).length ? { numbers: f.numbers } : {}),
    applies_to: f.applies_to,
    source: `${f.source.publisher}, kiểm tra ${f.source.checked}`,
    ...(f.safety.medical || f.safety.legal ? { caution: f.safety.medical ? "y tế" : "pháp lý" } : {}),
  };
}

export interface Citation {
  id: string;
  title: string;
  publisher: string;
  url: string;
  /** YYYY-MM-DD the source was last opened. */
  checked: string;
  kind: string;
  confidence: string;
  /** Owner-decided framing ("Theo Honda VN..."). */
  note?: string;
  /** Fixed caution line for the chip: medical / legal / hotline. */
  caution?: string;
}

export const CAUTION = {
  medical: "Thông tin tham khảo, không thay lời khuyên của bác sĩ.",
  legal: "Nên kiểm tra lại với cơ quan chức năng nếu việc quan trọng.",
  hotline: "Nên gọi xác minh trước.",
} as const;

export function citationOf(f: KnowledgeFact): Citation {
  const caution = f.kind === "hotline" ? CAUTION.hotline : f.safety.medical ? CAUTION.medical : f.safety.legal ? CAUTION.legal : undefined;
  return {
    id: f.id,
    title: f.title_vi,
    publisher: f.source.publisher,
    url: f.source.url,
    checked: f.source.checked,
    kind: f.kind,
    confidence: f.confidence,
    ...(f.note_vi ? { note: f.note_vi } : {}),
    ...(caution ? { caution } : {}),
  };
}

/**
 * Keeps only `[id]` citations of facts that were actually given to the model this turn; any other bracketed id is
 * removed from the text (the model must not cite what it was not shown). Returns the cleaned text + citations in order.
 */
export function applyCitations(reply: string, given: KnowledgeFact[]): { text: string; citations: Citation[] } {
  const byId = new Map(given.map((f) => [f.id, f]));
  const used: KnowledgeFact[] = [];
  const text = reply
    .replace(/\[([a-z0-9_]+(?:\.[a-z0-9_]+){1,4})\]/g, (_m, id: string) => {
      const f = byId.get(id);
      if (!f) return "";
      if (!used.includes(f)) used.push(f);
      return `[${id}]`;
    })
    .replace(/[ \t]{2,}/g, " ")
    .replace(/\s+([.,;:!?])/g, "$1")
    .trim();
  return { text, citations: used.map(citationOf) };
}
