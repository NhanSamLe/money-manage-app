// Shapes of the bundled knowledge pack (packages/knowledge, generated into src/knowledge/pack.generated.ts).

export type KnowledgeDomain = "vehicle" | "device" | "documents" | "health" | "nutrition" | "habits" | "emotional" | "finance" | "shopping" | "places" | "calendar";
export type KnowledgeKind = "law" | "manufacturer" | "guideline" | "research" | "hotline" | "heuristic" | "reference_data";

export interface KnowledgeFact {
  id: string;
  domain: KnowledgeDomain | string;
  kind: KnowledgeKind | string;
  tags: string[];
  title_vi: string;
  text_vi: string;
  /** Owner-decided framing shown with the fact (e.g. the oil change default "Theo Honda VN..."). */
  note_vi?: string;
  /** Only figures that are in the source. */
  numbers: Record<string, string | number | boolean | null | (string | number)[]>;
  applies_to: string;
  source: { url: string; publisher: string; title: string; published: string | null; checked: string; primary?: string };
  valid_from: string | null;
  valid_until: string | null;
  review_by: string;
  confidence: "high" | "medium" | "low" | string;
  safety: { medical: boolean; crisis: boolean; legal: boolean };
}

export interface KnowledgeIndex {
  k1: number;
  b: number;
  avgdl: number;
  /** Weighted length of each fact (same order as facts). */
  len: number[];
  /** Folded term -> flat [factIndex, weightedTf, factIndex, weightedTf, ...]. */
  postings: Record<string, number[]>;
}

export interface KnowledgePack {
  pack_version: string;
  generated: string;
  facts: KnowledgeFact[];
  index: KnowledgeIndex;
}
