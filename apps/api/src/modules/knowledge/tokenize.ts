import { normalizeKey } from "../ai/memory";

// Query tokenizer of the knowledge pack. MUST stay identical to packages/knowledge/scripts/lib.mjs (terms()):
// test/unit/knowledge.test.ts rebuilds the index of every fact with this file and compares it with the generated one.

/** Function words that carry no topic (folded). Only words whose folded form cannot collide with a content word: "dang" (đang/đăng kiểm), "toi" (tôi/tối), "the" (thể/thẻ), "lai" (lại/lãi) stay indexed. */
export const STOP = new Set(
  "la va cua cac mot nhung trong nay se hoac neu nao gi ai minh oi nhe nha vay sao khong duoc cung".split(" "),
);

/** Same folding as the build: lowercase, no diacritics, đ -> d, a-z0-9 words. */
export const fold = normalizeKey;

/** Unigrams (not stop words) + bigrams of adjacent non-stop words ("thay_nhot"). */
export function terms(text: string): string[] {
  const words = fold(text).split(" ").filter(Boolean);
  const out: string[] = [];
  for (let i = 0; i < words.length; i++) {
    const w = words[i]!;
    if (STOP.has(w)) continue;
    out.push(w);
    const n = words[i + 1];
    if (n && !STOP.has(n)) out.push(`${w}_${n}`);
  }
  return out;
}

export const FIELD_WEIGHTS = { tags: 3, title_vi: 2, text_vi: 1, note_vi: 1 } as const;

/** Weighted term frequencies of one fact (tags 3x, title 2x, text and note 1x). */
export function docTerms(f: { tags: string[]; title_vi: string; text_vi: string; note_vi?: string | undefined }): Map<string, number> {
  const tf = new Map<string, number>();
  const add = (text: string, w: number) => {
    for (const t of terms(text)) tf.set(t, (tf.get(t) ?? 0) + w);
  };
  for (const tag of f.tags) add(tag, FIELD_WEIGHTS.tags);
  add(f.title_vi, FIELD_WEIGHTS.title_vi);
  add(f.text_vi, FIELD_WEIGHTS.text_vi);
  if (f.note_vi) add(f.note_vi, FIELD_WEIGHTS.note_vi);
  return tf;
}
