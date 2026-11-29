// The people the owner lends to, borrows from and splits with. One person can be called several ways: the saved name
// plus nicknames kept as one line of the contact's note ("Biệt danh: Duy béo, anh Duy"), so no schema change is needed.
// The same rules live on the phone (apps/android/lib/core/people.dart).

export const NICKNAME_PREFIX = "Biệt danh:";

export interface Person {
  id: string;
  alias: string;
  note?: string | null;
}

export function foldName(s: string): string {
  return s
    .normalize("NFD")
    .replace(/\p{M}+/gu, "")
    .replace(/đ/g, "d")
    .replace(/Đ/g, "D")
    .toLowerCase()
    .replace(/[^\p{L}\p{N}]+/gu, " ")
    .trim();
}

export function nicknamesOf(note: string | null | undefined): string[] {
  const line = (note ?? "").split("\n").find((l) => l.trim().startsWith(NICKNAME_PREFIX));
  if (!line) return [];
  return line
    .trim()
    .slice(NICKNAME_PREFIX.length)
    .split(",")
    .map((x) => x.trim())
    .filter(Boolean);
}

/**
 * [exact]: the one person saved under exactly this name or nickname. Otherwise [candidates] are the people it might
 * mean (a shared word such as the given name); the caller asks instead of guessing between several.
 */
export function findPeople<T extends Person>(name: string, people: T[]): { exact: T | null; candidates: T[] } {
  const n = foldName(name);
  if (!n) return { exact: null, candidates: [] };
  const names = (p: T) => [p.alias, ...nicknamesOf(p.note)].map(foldName).filter(Boolean);
  const exact = people.filter((p) => names(p).includes(n));
  if (exact.length === 1) return { exact: exact[0]!, candidates: [] };
  if (exact.length > 1) return { exact: null, candidates: exact };
  const words = n.split(" ");
  const candidates = people.filter((p) =>
    names(p).some((a) => {
      const own = a.split(" ");
      return words.every((w) => own.includes(w)) || own.every((w) => words.includes(w));
    }),
  );
  return { exact: null, candidates };
}

/** Letters to change to turn [a] into [b]. */
function distance(a: string, b: string): number {
  let row = Array.from({ length: b.length + 1 }, (_, j) => j);
  for (let i = 1; i <= a.length; i++) {
    const next = [i];
    for (let j = 1; j <= b.length; j++) next[j] = Math.min(next[j - 1]! + 1, row[j]! + 1, row[j - 1]! + (a[i - 1] === b[j - 1] ? 0 : 1));
    row = next;
  }
  return row[b.length]!;
}

/**
 * People whose full name is almost the same (a misread photo or a typo: "Trần Gia Thiên" for "Trần Gia Thân").
 * Only ever offered to the owner, never picked automatically.
 */
export function similarPeople<T extends Person>(name: string, people: T[]): T[] {
  const n = foldName(name);
  if (n.length < 8) return [];
  return people.filter((p) => [p.alias, ...nicknamesOf(p.note)].map(foldName).some((a) => a !== n && a.length >= 8 && distance(a, n) <= 2));
}

/** The one person a name can only mean: an exact name / nickname, else the single candidate. */
export function onePerson<T extends Person>(name: string, people: T[]): T | null {
  const r = findPeople(name, people);
  return r.exact ?? (r.candidates.length === 1 ? r.candidates[0]! : null);
}
