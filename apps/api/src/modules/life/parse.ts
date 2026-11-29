// LiMa quick-log parser (D-029): turns a short Vietnamese line into one time block without any AI call.
// "12h ăn cơm", "7h30-11h30 làm việc", "tối nay 8h học tiếng Anh 1 tiếng", "mai 6h chạy bộ", "về nhà 18h học 1 tiếng".
// Only when the line has no clear time/activity does the route ask the model (cheap fallback).

export type LifeKind = "WORK" | "STUDY" | "MEAL" | "COMMUTE" | "REST" | "SPORT" | "SLEEP" | "SOCIAL" | "OTHER";
export const LIFE_KINDS: LifeKind[] = ["WORK", "STUDY", "MEAL", "COMMUTE", "REST", "SPORT", "SLEEP", "SOCIAL", "OTHER"];

export interface ParsedLog {
  /** VN local date YYYY-MM-DD. */
  date: string;
  /** "HH:MM" VN local, null when no time was found. */
  start: string | null;
  end: string | null;
  kind: LifeKind;
  title: string;
  /** 0..1: >= 0.6 is good enough to save without asking the model. */
  confidence: number;
  /** True when the block is already over at parse time (a log of something done). */
  past: boolean;
}

/** Default length of a block when only the start is known (minutes). */
export const DEFAULT_MINUTES: Record<LifeKind, number> = {
  WORK: 60, STUDY: 60, MEAL: 30, COMMUTE: 30, REST: 60, SPORT: 45, SLEEP: 480, SOCIAL: 120, OTHER: 30,
};

export const KIND_LABEL: Record<LifeKind, string> = {
  WORK: "Làm việc", STUDY: "Học", MEAL: "Ăn uống", COMMUTE: "Di chuyển", REST: "Nghỉ ngơi", SPORT: "Thể thao",
  SLEEP: "Ngủ", SOCIAL: "Gặp gỡ", OTHER: "Khác",
};

/** Lower-case, no diacritics (đ → d). Keeps spaces and punctuation positions per word. */
export function fold(s: string): string {
  return s.normalize("NFD").replace(/[̀-ͯ]/g, "").replace(/đ/g, "d").replace(/Đ/g, "d").toLowerCase();
}

// Phrases are matched on the folded text with word boundaries; longer phrases first so "di lam" beats "di".
const KIND_WORDS: [LifeKind, string[]][] = [
  ["SLEEP", ["di ngu", "ngu trua", "ngu", "thuc day", "day"]],
  ["SPORT", ["chay bo", "tap gym", "gym", "tap the duc", "the duc", "da bong", "da banh", "boi", "yoga", "dap xe", "tap"]],
  ["STUDY", ["hoc bai", "on thi", "lam bai tap", "doc sach", "hoc", "on bai", "nghien cuu"]],
  ["MEAL", ["an sang", "an trua", "an toi", "an com", "an chieu", "an vat", "an", "bua sang", "bua trua", "bua toi", "com", "pho", "bun", "banh mi"]],
  ["WORK", ["lam viec", "di lam", "hop", "code", "lap trinh", "du an", "cong ty", "deadline", "lam"]],
  ["COMMUTE", ["ve nha", "di ve", "di chuyen", "len cong ty", "do xang", "dua don"]],
  ["SOCIAL", ["di nhau", "nhau", "cafe voi", "gap ban", "di choi", "hen ho", "sinh nhat", "an cuoi"]],
  ["REST", ["nghi ngoi", "nghi", "xem phim", "choi game", "luot", "giai tri", "thu gian", "cafe", "ca phe"]],
];

const FILLER = new Set(["luc", "vao", "tu", "den", "toi", "khoang", "tam", "da", "roi", "se", "di", "la", "con", "va", "thi"]);
const PERIOD: Record<string, "AM" | "NOON" | "PM" | "NIGHT"> = { sang: "AM", trua: "NOON", chieu: "PM", toi: "NIGHT", dem: "NIGHT" };
const WEEKDAY: Record<string, number> = { hai: 1, "2": 1, ba: 2, "3": 2, tu: 3, "4": 3, nam: 4, "5": 4, sau: 5, "6": 5, bay: 6, "7": 6 };

function pad(n: number) {
  return String(n).padStart(2, "0");
}
function addDays(date: string, n: number): string {
  const d = new Date(`${date}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
}
function minutesOf(hhmm: string): number {
  const [h, m] = hhmm.split(":").map(Number);
  return h! * 60 + m!;
}
function hhmm(total: number): string {
  const t = ((total % 1440) + 1440) % 1440;
  return `${pad(Math.floor(t / 60))}:${pad(t % 60)}`;
}

/** VN local "now" parts from an instant. */
export function vnNow(now: Date): { date: string; minutes: number; weekday: number } {
  const v = new Date(now.getTime() + 7 * 3_600_000);
  return { date: v.toISOString().slice(0, 10), minutes: v.getUTCHours() * 60 + v.getUTCMinutes(), weekday: v.getUTCDay() };
}

/** ISO instant of a VN local date + "HH:MM". */
export function vnIso(date: string, time: string): string {
  return new Date(`${date}T${time}:00+07:00`).toISOString();
}

function applyPeriod(h: number, period: "AM" | "NOON" | "PM" | "NIGHT" | undefined): number {
  if (period === "NOON") return h <= 2 ? h + 12 : h;
  if (period === "PM") return h < 12 ? h + 12 : h;
  if (period === "NIGHT") return h >= 5 && h < 12 ? h + 12 : h; // "tối 8h" = 20h; "đêm 1h" stays 1h
  if (period === "AM") return h === 12 ? 0 : h;
  return h;
}

const TIME_RE = /^(\d{1,2})(?:h|g|:)(\d{2})?(?:p)?$/;
const RANGE_RE = /^(\d{1,2})(?:h|g|:)(\d{2})?[-–](\d{1,2})(?:h|g|:)?(\d{2})?$/;

export function detectKind(folded: string): LifeKind {
  const text = ` ${folded.replace(/[^a-z0-9 ]/g, " ").replace(/\s+/g, " ")} `;
  let best: { kind: LifeKind; len: number; at: number } | null = null;
  for (const [kind, words] of KIND_WORDS) {
    for (const w of words) {
      const at = text.indexOf(` ${w} `);
      if (at < 0) continue;
      // Longest phrase wins; on a tie the later activity wins ("về nhà 18h học" → học).
      if (!best || w.length > best.len || (w.length === best.len && at > best.at)) best = { kind, len: w.length, at };
    }
  }
  // "về nhà ... học ..." describes the study block: a commute phrase loses to any other activity found.
  if (best?.kind === "COMMUTE") {
    for (const [kind, words] of KIND_WORDS) {
      if (kind === "COMMUTE") continue;
      if (words.some((w) => w.length >= 2 && text.indexOf(` ${w} `) > best!.at)) return kind;
    }
  }
  return best?.kind ?? "OTHER";
}

/**
 * Parses one line. `now` decides "today" and whether the block is already past. Never throws.
 */
export function parseLifeLine(line: string, now: Date = new Date()): ParsedLog {
  const words = line.trim().split(/\s+/).filter(Boolean);
  const norm = words.map((w) => fold(w).replace(/[.,!?;]+$/g, ""));
  const used = new Array<boolean>(words.length).fill(false);
  const today = vnNow(now);
  let date = today.date;
  let dayExplicit = false;
  let period: "AM" | "NOON" | "PM" | "NIGHT" | undefined;
  let startMin: number | null = null;
  let endMin: number | null = null;
  let duration: number | null = null;

  for (let i = 0; i < norm.length; i++) {
    const w = norm[i]!;
    const next = norm[i + 1];
    // ---- day
    if ((w === "hom" && next === "nay") || (w === "ngay" && next === "mai") || (w === "hom" && next === "qua") || (w === "ngay" && next === "kia")) {
      date = next === "nay" ? today.date : next === "mai" ? addDays(today.date, 1) : next === "qua" ? addDays(today.date, -1) : addDays(today.date, 2);
      dayExplicit = true;
      used[i] = used[i + 1] = true;
      i++;
      continue;
    }
    if (w === "nay" && i > 0 && PERIOD[norm[i - 1]!]) {
      used[i] = true;
      dayExplicit = true;
      continue;
    }
    if (w === "mai" || w === "mot") {
      date = addDays(today.date, w === "mai" ? 1 : 2);
      dayExplicit = true;
      used[i] = true;
      continue;
    }
    if ((w === "thu" && next && WEEKDAY[next] !== undefined) || w === "cn" || (w === "chu" && next === "nhat")) {
      const target = w === "thu" ? WEEKDAY[next!]! : 0;
      let ahead = (target - today.weekday + 7) % 7;
      if (ahead === 0) ahead = 7;
      date = addDays(today.date, ahead);
      dayExplicit = true;
      used[i] = true;
      if (w !== "cn") used[i + 1] = true;
      if (w !== "cn") i++;
      continue;
    }
    // ---- period of day
    // "ăn tối"/"ăn trưa" keep the word inside the activity title; the period is still inferred later.
    if (PERIOD[w] && !(i > 0 && (norm[i - 1] === "an" || norm[i - 1] === "bua"))) {
      period = PERIOD[w];
      used[i] = true;
      continue;
    }
    // ---- time range "7h30-11h30" / "7h-9h"
    let m = RANGE_RE.exec(w);
    if (m && startMin === null) {
      startMin = Number(m[1]) * 60 + Number(m[2] ?? 0);
      endMin = Number(m[3]) * 60 + Number(m[4] ?? 0);
      used[i] = true;
      continue;
    }
    // ---- duration: "1 tiếng", "1,5 tiếng", "30 phút", "nửa tiếng", "2h" after a start, "1 tiếng rưỡi"
    if (startMin !== null && /^\d+([.,]\d+)?$/.test(w) && next && ["tieng", "gio", "phut", "p", "h"].includes(next)) {
      const n = Number(w.replace(",", "."));
      duration = next === "phut" || next === "p" ? n : n * 60;
      used[i] = used[i + 1] = true;
      if (norm[i + 2] === "ruoi") {
        duration += 30;
        used[i + 2] = true;
        i++;
      }
      i++;
      continue;
    }
    if (startMin !== null && /^(\d+([.,]\d+)?)(tieng|phut|p)$/.test(w)) {
      const mm = /^(\d+([.,]\d+)?)(tieng|phut|p)$/.exec(w)!;
      duration = mm[3] === "tieng" ? Number(mm[1]!.replace(",", ".")) * 60 : Number(mm[1]!.replace(",", "."));
      used[i] = true;
      continue;
    }
    if (w === "nua" && next === "tieng") {
      duration = 30;
      used[i] = used[i + 1] = true;
      i++;
      continue;
    }
    // ---- single time "12h", "8h30", "18:00", "8 giờ (rưỡi)"
    m = TIME_RE.exec(w);
    if (m && Number(m[1]) <= 24) {
      const t = Number(m[1]) * 60 + Number(m[2] ?? 0);
      if (startMin === null) startMin = t;
      else if (endMin === null && norm[i - 1] === "den") endMin = t;
      else continue;
      used[i] = true;
      if (norm[i - 1] === "den" || norm[i - 1] === "luc" || norm[i - 1] === "tu") used[i - 1] = true;
      continue;
    }
    if (/^\d{1,2}$/.test(w) && next === "gio" && Number(w) <= 24) {
      const t = Number(w) * 60 + (norm[i + 2] === "ruoi" ? 30 : 0);
      if (startMin === null) startMin = t;
      else if (endMin === null && norm[i - 1] === "den") endMin = t;
      used[i] = used[i + 1] = true;
      if (norm[i + 2] === "ruoi") {
        used[i + 2] = true;
        i++;
      }
      i++;
      continue;
    }
  }

  const folded = fold(line);
  const kind = detectKind(folded);
  // Period: explicit word, otherwise the activity hints ("ăn tối 7h" → 19h, "ăn trưa 12h").
  if (!period) {
    if (/\ban toi\b|\bbua toi\b/.test(folded)) period = "NIGHT";
    else if (/\ban trua\b|\bbua trua\b/.test(folded)) period = "NOON";
  }
  if (startMin !== null) {
    const h = Math.floor(startMin / 60);
    startMin = applyPeriod(h, period) * 60 + (startMin % 60);
  }
  if (endMin !== null) {
    const h = Math.floor(endMin / 60);
    let e = applyPeriod(h, period) * 60 + (endMin % 60);
    if (startMin !== null && e <= startMin && e + 720 > startMin) e += 720; // "1h-3h chiều" style without period on end
    endMin = e;
  }
  if (startMin !== null && endMin === null) endMin = startMin + (duration ?? DEFAULT_MINUTES[kind]);
  if (startMin !== null && endMin !== null && endMin <= startMin) endMin += 1440; // crosses midnight (sleep)

  // Title: the words that were not about day/time, without filler at the edges.
  const rest = words.filter((_, i) => !used[i]);
  while (rest.length && FILLER.has(fold(rest[0]!))) rest.shift();
  while (rest.length && FILLER.has(fold(rest[rest.length - 1]!))) rest.pop();
  let title = rest.join(" ").replace(/\s+/g, " ").trim().replace(/[,.;]+$/, "");
  if (!title) title = KIND_LABEL[kind];
  title = title.charAt(0).toLocaleUpperCase("vi") + title.slice(1);

  const start = startMin === null ? null : hhmm(startMin);
  const endsNextDay = startMin !== null && endMin !== null && endMin >= 1440;
  const end = endMin === null ? null : hhmm(endMin);
  let past = false;
  if (start) {
    const endAbs = endMin! + (date === today.date ? 0 : date < today.date ? -1440 : 1440 * 400);
    past = !dayExplicit || date <= today.date ? (date < today.date ? true : endAbs <= today.minutes) : false;
    if (endsNextDay && date === today.date) past = false;
  }
  const confidence = start && kind !== "OTHER" ? 0.9 : start ? 0.65 : kind !== "OTHER" ? 0.4 : 0.2;
  return { date, start, end, kind, title: title.slice(0, 120), confidence, past };
}

/** Event body (POST /life/events shape) for a parsed line, or null without a time. */
export function eventFromParsed(p: ParsedLog, id: string, source: "LOG" | "AI" | "MANUAL" = "LOG"): Record<string, unknown> | null {
  if (!p.start || !p.end) return null;
  const startIso = vnIso(p.date, p.start);
  let endIso = vnIso(p.date, p.end);
  if (Date.parse(endIso) <= Date.parse(startIso)) endIso = new Date(Date.parse(endIso) + 86_400_000).toISOString();
  return { id, title: p.title, kind: p.kind, start_at: startIso, end_at: endIso, source, status: p.past ? "DONE" : "PLANNED" };
}
