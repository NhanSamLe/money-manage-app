import { DEFAULT_MINUTES, type LifeKind } from "./parse";

// LiMa schedule engine (D-029). Pure functions, no I/O, cheap enough for the 10 ms Worker CPU budget.
// A day = template anchors (wake/sleep, work, meals, commute) + recurring events + one-off events (chat, MoMa event
// plans) + habits at their usual time + open tasks placed into free slots. Owner-touched, done or past blocks are
// never moved. Every generated block has a deterministic id (day + source), so regenerating is idempotent.

export interface TemplateBlockIn { id: string; title: string; kind: string; start: string; end: string; flexible: boolean }
export interface TemplateIn { id: string; name: string; days: number[]; active: boolean; blocks: TemplateBlockIn[] }
export interface RecurringIn { id: string; title: string; kind: string; days: number[]; start: string; end: string; interval_weeks: number; start_date: string; until: string | null; place?: string | null; active: boolean }
export interface EventIn {
  id: string; title: string; kind: string; start_at: string; end_at: string | null; source: string; status: string;
  gen_day?: string | null; locked?: boolean; flexible?: boolean; task_id?: string | null; habit_id?: string | null;
  recurring_id?: string | null; template_block_id?: string | null; plan_id?: string | null; place?: string | null; note?: string | null;
}
export interface TaskIn { id: string; title: string; due_at: string | null; priority: number; estimate_min: number; energy: "HIGH" | "LOW" | "ANY"; placed_event_id?: string | null; carried_count?: number; done?: boolean }
export interface HabitIn { id: string; name: string; kind: string; usual_time: string | null; minutes: number; target: number; period: "DAY" | "WEEK"; today: number; this_week?: number }
export interface PlanIn { id: string; title: string; kind: string; starts_at: string; ends_at: string }
export interface SettingsIn { lead_min: number; brief_time: string | null; checkin_time: string; auto_generate: boolean }

export interface GenBlock {
  id: string; title: string; kind: LifeKind; start_at: string; end_at: string; source: "TEMPLATE" | "RECURRING" | "AUTO" | "PLAN";
  flexible: boolean; template_block_id?: string; recurring_id?: string; task_id?: string; habit_id?: string; plan_id?: string; note?: string | null;
}
export interface Conflict {
  kind: "OVERLAP" | "ANCHOR_SPLIT" | "ANCHOR_MOVED";
  message: string;
  a: { id: string; title: string; start: string; end: string };
  b?: { id: string; title: string; start: string; end: string };
  /** One tap: move event `event_id` to start/end (HH:MM of the day). */
  proposal?: { event_id: string; start_at: string; end_at: string; label: string };
}
export interface DayPlan {
  day: string;
  template: string | null;
  events: GenBlock[];
  places: { task_id: string; event_id: string }[];
  unplaced: { task_id: string; title: string; reason: string }[];
  conflicts: Conflict[];
  free: { start: string; end: string; minutes: number }[];
  wake: string;
  sleep: string;
}

export const GENERATED = new Set(["TEMPLATE", "RECURRING", "AUTO", "PLAN"]);
const KINDS = new Set(["WORK", "STUDY", "MEAL", "COMMUTE", "REST", "SPORT", "SLEEP", "SOCIAL", "OTHER"]);
const kindOf = (k: string): LifeKind => (KINDS.has(k) ? (k as LifeKind) : "OTHER");
const MIN_SLOT = 15;

// ---------------------------------------------------------------- time helpers (VN = UTC+7, no DST)
export const toMin = (hhmm: string) => Number(hhmm.slice(0, 2)) * 60 + Number(hhmm.slice(3, 5));
export const hhmm = (m: number) => {
  const t = ((Math.round(m) % 1440) + 1440) % 1440;
  return `${String(Math.floor(t / 60)).padStart(2, "0")}:${String(t % 60).padStart(2, "0")}`;
};
export const dayStartMs = (day: string) => Date.parse(`${day}T00:00:00+07:00`);
/** Minutes from the start of `day` (VN) to an instant (negative before, > 1440 after). */
export const minOf = (day: string, iso: string) => Math.round((Date.parse(iso) - dayStartMs(day)) / 60_000);
export const isoAt = (day: string, minutes: number) => new Date(dayStartMs(day) + minutes * 60_000).toISOString();
export const addDays = (day: string, n: number) => new Date(Date.parse(`${day}T00:00:00Z`) + n * 86_400_000).toISOString().slice(0, 10);
/** ISO weekday 1 (Mon) .. 7 (Sun). */
export const isoDow = (day: string) => ((new Date(`${day}T00:00:00Z`).getUTCDay() + 6) % 7) + 1;
export const mondayOf = (day: string) => addDays(day, 1 - isoDow(day));

/** Stable uuid-shaped id from a seed (FNV-1a based; deterministic in Workers and tests, no async crypto). */
export function stableId(seed: string): string {
  const parts: string[] = [];
  for (let k = 0; k < 4; k++) {
    let h = 0x811c9dc5 ^ (k * 0x9e3779b1);
    for (let i = 0; i < seed.length; i++) {
      h ^= seed.charCodeAt(i);
      h = Math.imul(h, 0x01000193) >>> 0;
    }
    parts.push((h >>> 0).toString(16).padStart(8, "0"));
  }
  const hex = parts.join("");
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-4${hex.slice(13, 16)}-${((parseInt(hex[16]!, 16) & 0x3) | 0x8).toString(16)}${hex.slice(17, 20)}-${hex.slice(20, 32)}`;
}

// ---------------------------------------------------------------- rules
/** The active template for a date: the most specific one (fewest days) that covers its weekday. */
export function templateFor(day: string, templates: TemplateIn[]): TemplateIn | null {
  const dow = isoDow(day);
  const hits = templates.filter((t) => t.active && t.days.includes(dow));
  return hits.sort((a, b) => a.days.length - b.days.length)[0] ?? null;
}

/** Does a weekly rule occur on `day`? Interval counted in whole weeks from the Monday of start_date. */
export function recurringOn(r: RecurringIn, day: string): boolean {
  if (!r.active || day < r.start_date || (r.until && day > r.until)) return false;
  if (!r.days.includes(isoDow(day))) return false;
  const weeks = Math.round((Date.parse(`${mondayOf(day)}T00:00:00Z`) - Date.parse(`${mondayOf(r.start_date)}T00:00:00Z`)) / (7 * 86_400_000));
  return weeks % Math.max(1, r.interval_weeks) === 0;
}

/** [start, end) minutes of a template/recurring block on its day (end after midnight → > 1440). */
function span(start: string, end: string): [number, number] {
  const s = toMin(start);
  let e = toMin(end);
  if (e <= s) e += 1440;
  return [s, e];
}

/** Default templates for a new owner (owner edits them; the engine learns better ones from logs). */
export function defaultTemplates(owner: string): TemplateIn[] {
  const b = (tpl: string, i: number, title: string, kind: LifeKind, start: string, end: string, flexible = false): TemplateBlockIn => ({
    id: stableId(`${owner}|tpl|${tpl}|${i}`), title, kind, start, end, flexible,
  });
  return [
    {
      id: stableId(`${owner}|tpl|weekday`), name: "Ngày thường", days: [1, 2, 3, 4, 5], active: true,
      blocks: [
        b("weekday", 1, "Ăn sáng", "MEAL", "06:45", "07:15", true),
        b("weekday", 2, "Di chuyển", "COMMUTE", "07:30", "08:00", true),
        b("weekday", 3, "Làm việc", "WORK", "08:00", "12:00"),
        b("weekday", 4, "Ăn trưa", "MEAL", "12:00", "13:00", true),
        b("weekday", 5, "Làm việc", "WORK", "13:00", "17:00"),
        b("weekday", 6, "Về nhà", "COMMUTE", "17:15", "17:45", true),
        b("weekday", 7, "Ăn tối", "MEAL", "18:30", "19:15", true),
        b("weekday", 8, "Ngủ", "SLEEP", "23:00", "06:30"),
      ],
    },
    {
      id: stableId(`${owner}|tpl|sat`), name: "Thứ 7", days: [6], active: true,
      blocks: [
        b("sat", 1, "Ăn sáng", "MEAL", "08:00", "08:30", true),
        b("sat", 2, "Ăn trưa", "MEAL", "12:00", "13:00", true),
        b("sat", 3, "Ăn tối", "MEAL", "18:30", "19:30", true),
        b("sat", 4, "Ngủ", "SLEEP", "23:30", "07:30"),
      ],
    },
    {
      id: stableId(`${owner}|tpl|sun`), name: "Chủ nhật", days: [7], active: true,
      blocks: [
        b("sun", 1, "Ăn sáng", "MEAL", "08:00", "08:30", true),
        b("sun", 2, "Ăn trưa", "MEAL", "12:00", "13:00", true),
        b("sun", 3, "Ăn tối", "MEAL", "18:30", "19:15", true),
        b("sun", 4, "Ngủ", "SLEEP", "23:00", "06:30"),
      ],
    },
  ];
}

// ---------------------------------------------------------------- occupancy
type Iv = { s: number; e: number; id: string; title: string; commitment: boolean };
function overlaps(a: { s: number; e: number }, b: { s: number; e: number }) {
  return a.s < b.e && a.e > b.s;
}
/** Free gaps of at least `min` minutes inside [from, to) not covered by `busy`. */
export function freeGaps(busy: { s: number; e: number }[], from: number, to: number, min = MIN_SLOT): { s: number; e: number }[] {
  const sorted = busy.filter((b) => b.e > from && b.s < to).sort((a, b) => a.s - b.s);
  const out: { s: number; e: number }[] = [];
  let cur = from;
  for (const b of sorted) {
    if (b.s > cur && b.s - cur >= min) out.push({ s: cur, e: Math.min(b.s, to) });
    cur = Math.max(cur, b.e);
    if (cur >= to) break;
  }
  if (to - cur >= min) out.push({ s: cur, e: to });
  return out;
}

/** First free start >= `after` (and <= `latest`) where a `len`-minute block fits. */
function fitAfter(busy: { s: number; e: number }[], len: number, after: number, latest: number): number | null {
  for (const g of freeGaps(busy, after, latest + len, len)) if (g.e - g.s >= len) return g.s;
  return null;
}
/** Nearest free start to `want` within ±`radius`. */
function fitNear(busy: { s: number; e: number }[], len: number, want: number, radius: number, lo: number, hi: number): number | null {
  for (let d = 0; d <= radius; d += 5) {
    for (const s of d === 0 ? [want] : [want + d, want - d]) {
      if (s < lo || s + len > hi) continue;
      if (!busy.some((b) => overlaps({ s, e: s + len }, b))) return s;
    }
  }
  return null;
}

export interface DayInput {
  day: string;
  owner: string;
  now: Date;
  templates: TemplateIn[];
  recurring: RecurringIn[];
  events: EventIn[];
  tasks: TaskIn[];
  habits: HabitIn[];
  plans: PlanIn[];
}

/** Is an existing row something the engine must leave where it is? */
function keeps(e: EventIn, day: string, nowMin: number): boolean {
  if (!GENERATED.has(e.source)) return true;
  if (e.locked || e.status !== "PLANNED") return true;
  if (e.gen_day && e.gen_day !== day) return true; // another day's block (e.g. last night's sleep)
  return minOf(day, e.start_at) < nowMin; // already started: history
}

/** Generates (or regenerates) one day. Pure; `now` decides what is history. */
export function generateDay(input: DayInput): DayPlan {
  const { day, owner } = input;
  const nowMin = minOf(day, input.now.toISOString());
  const tpl = templateFor(day, input.templates);
  const prevTpl = templateFor(addDays(day, -1), input.templates);
  const conflicts: Conflict[] = [];
  const events: GenBlock[] = [];
  const kept = input.events.filter((e) => keeps(e, day, nowMin) && e.status !== "SKIPPED");
  const busy: Iv[] = kept.map((e) => ({
    s: minOf(day, e.start_at), e: minOf(day, e.end_at ?? new Date(Date.parse(e.start_at) + 30 * 60_000).toISOString()), id: e.id, title: e.title,
    commitment: !GENERATED.has(e.source) || e.source === "RECURRING" || e.source === "PLAN" || Boolean(e.locked),
  }));
  const keptIds = new Set(kept.map((e) => e.id));
  const block = (b: Omit<GenBlock, "start_at" | "end_at"> & { s: number; e: number }): GenBlock => {
    const { s, e, ...rest } = b;
    return { ...rest, start_at: isoAt(day, s), end_at: isoAt(day, e) };
  };
  const add = (g: GenBlock, s: number, e: number, commitment: boolean) => {
    events.push(g);
    busy.push({ s, e, id: g.id, title: g.title, commitment });
  };

  // Waking window: last night's sleep end → tonight's sleep start.
  const prevSleep = prevTpl?.blocks.find((b) => b.kind === "SLEEP");
  const sleepBlock = tpl?.blocks.find((b) => b.kind === "SLEEP");
  const wake = (() => {
    const existing = input.events.filter((e) => e.kind === "SLEEP" && e.status !== "SKIPPED" && e.end_at && minOf(day, e.end_at) > 0 && minOf(day, e.end_at) < 720);
    if (existing.length) return Math.max(...existing.map((e) => minOf(day, e.end_at!)));
    if (prevSleep) {
      const [s, e] = span(prevSleep.start, prevSleep.end);
      if (e > 1440) return e - 1440;
      void s;
    }
    return 6 * 60;
  })();
  const sleepStart = sleepBlock ? span(sleepBlock.start, sleepBlock.end)[0] : 23 * 60;

  // Last night's sleep (belongs to yesterday's template) so the morning is never empty.
  if (prevSleep) {
    const [s, e] = span(prevSleep.start, prevSleep.end);
    const id = stableId(`${owner}|${addDays(day, -1)}|tb|${prevSleep.id}`);
    if (e > 1440 && !keptIds.has(id) && !busy.some((b) => overlaps({ s: 0, e: e - 1440 }, b))) {
      busy.push({ s: s - 1440, e: e - 1440, id, title: prevSleep.title, commitment: false });
    }
  }

  // 1) MoMa event plans of the day (commitments).
  for (const p of input.plans) {
    const s = minOf(day, p.starts_at);
    const e = minOf(day, p.ends_at);
    if (e <= 0 || s >= 1440) continue;
    const id = stableId(`${owner}|${day}|plan|${p.id}`);
    if (keptIds.has(id)) continue;
    const clash = busy.find((b) => b.commitment && overlaps({ s, e }, b));
    if (clash) conflicts.push(overlapConflict(day, { id, title: p.title, s, e }, clash, busy, sleepStart));
    add(block({ id, title: p.title, kind: "SOCIAL", source: "PLAN", flexible: false, plan_id: p.id, s, e }), s, e, true);
  }

  // 2) Recurring events (commitments).
  for (const r of input.recurring.filter((x) => recurringOn(x, day))) {
    const [s, e] = span(r.start, r.end);
    const id = stableId(`${owner}|${day}|rec|${r.id}`);
    if (keptIds.has(id)) continue;
    const clash = busy.find((b) => b.commitment && overlaps({ s, e }, b));
    if (clash) conflicts.push(overlapConflict(day, { id, title: r.title, s, e }, clash, busy, sleepStart));
    add(block({ id, title: r.title, kind: kindOf(r.kind), source: "RECURRING", flexible: false, recurring_id: r.id, s, e }), s, e, true);
  }

  // 3) Template anchors: fixed ones are split around commitments; flexible ones (meals, commute) move nearby.
  for (const tb of tpl?.blocks ?? []) {
    const [s0, e0] = span(tb.start, tb.end);
    const id = stableId(`${owner}|${day}|tb|${tb.id}`);
    if (keptIds.has(id) || e0 <= nowMin) continue;
    const s = Math.max(s0, tb.kind === "SLEEP" ? s0 : Math.min(s0, s0)); // anchors keep their own start
    const len = e0 - s;
    const clashes = busy.filter((b) => overlaps({ s, e: e0 }, b));
    if (!clashes.length) {
      add(block({ id, title: tb.title, kind: kindOf(tb.kind), source: "TEMPLATE", flexible: tb.flexible, template_block_id: tb.id, s, e: e0 }), s, e0, false);
      continue;
    }
    if (tb.flexible) {
      const at = fitNear(busy, len, s, 90, Math.max(wake, nowMin), Math.max(sleepStart, e0));
      if (at !== null) {
        add(block({ id, title: tb.title, kind: kindOf(tb.kind), source: "TEMPLATE", flexible: true, template_block_id: tb.id, s: at, e: at + len }), at, at + len, false);
        conflicts.push({ kind: "ANCHOR_MOVED", message: `${tb.title} dời sang ${hhmm(at)} vì trùng ${clashes[0]!.title}`, a: span4(id, tb.title, at, at + len) });
      }
      continue;
    }
    // Fixed anchor: keep the free parts (>= 15 minutes).
    let k = 0;
    for (const g of freeGaps(busy, s, e0)) {
      const gid = k === 0 ? id : stableId(`${owner}|${day}|tb|${tb.id}|${k}`);
      add(block({ id: gid, title: tb.title, kind: kindOf(tb.kind), source: "TEMPLATE", flexible: false, template_block_id: tb.id, s: g.s, e: g.e }), g.s, g.e, false);
      k++;
    }
    conflicts.push({ kind: "ANCHOR_SPLIT", message: `${tb.title} ${tb.start} - ${tb.end} nhường chỗ cho ${clashes.map((c) => c.title).join(", ")}`, a: span4(id, tb.title, s, e0) });
  }

  const lo = Math.max(wake, nowMin > 0 ? Math.ceil(nowMin / 5) * 5 : wake);
  const hi = sleepStart;

  // 4) Habits at their usual time (or the nearest free time within 2 hours) when not done yet.
  for (const h of input.habits) {
    if (!h.usual_time) continue;
    const doneEnough = h.period === "DAY" ? h.today >= h.target : (h.this_week ?? 0) >= h.target;
    if (doneEnough) continue;
    const id = stableId(`${owner}|${day}|habit|${h.id}`);
    if (keptIds.has(id)) continue;
    const len = Math.max(5, h.minutes || 15);
    const at = fitNear(busy, len, toMin(h.usual_time), 120, lo, hi);
    if (at === null) continue;
    add(block({ id, title: h.name, kind: kindOf(h.kind), source: "AUTO", flexible: true, habit_id: h.id, s: at, e: at + len }), at, at + len, false);
  }

  // 5) Tasks into free slots: overdue / due first, then priority, carried ones, shorter first on ties.
  const places: DayPlan["places"] = [];
  const unplaced: DayPlan["unplaced"] = [];
  const dayEnd = dayStartMs(day) + 86_400_000;
  const open = input.tasks
    .filter((t) => !t.done)
    .filter((t) => !t.placed_event_id || !kept.some((e) => e.id === t.placed_event_id && e.status === "DONE"))
    .filter((t) => !kept.some((e) => e.task_id === t.id && GENERATED.has(e.source) && e.gen_day === day)) // owner moved/locked its block
    .sort((a, b) => {
      const da = a.due_at ? Date.parse(a.due_at) : Infinity;
      const db = b.due_at ? Date.parse(b.due_at) : Infinity;
      const ua = da <= dayEnd ? 0 : 1;
      const ub = db <= dayEnd ? 0 : 1;
      return ua - ub || a.priority - b.priority || (b.carried_count ?? 0) - (a.carried_count ?? 0) || da - db || a.estimate_min - b.estimate_min;
    });
  for (const t of open.slice(0, 30)) {
    const len = Math.min(180, Math.max(10, t.estimate_min || 30));
    const due = t.due_at ? minOf(day, t.due_at) : Infinity;
    const latest = Math.min(hi - len, due - len);
    if (latest < lo) {
      if (t.due_at && Date.parse(t.due_at) <= dayEnd) unplaced.push({ task_id: t.id, title: t.title, reason: "Không còn chỗ trống trước hạn hôm nay" });
      continue;
    }
    const pref = t.energy === "HIGH" ? [lo, Math.min(latest, 15 * 60)] : t.energy === "LOW" ? [Math.max(lo, 17 * 60), latest] : [lo, latest];
    let at = pref[0]! <= pref[1]! ? fitAfter(busy, len, pref[0]!, pref[1]!) : null;
    if (at === null) at = fitAfter(busy, len, lo, latest);
    if (at === null) {
      unplaced.push({ task_id: t.id, title: t.title, reason: "Hết chỗ trống hôm nay" });
      continue;
    }
    const id = stableId(`${owner}|${day}|task|${t.id}`);
    const note = (t.carried_count ?? 0) > 0 ? `Chuyển từ hôm trước (${t.carried_count} lần)` : null;
    add(block({ id, title: t.title, kind: "OTHER", source: "AUTO", flexible: true, task_id: t.id, note, s: at, e: at + len }), at, at + len, false);
    places.push({ task_id: t.id, event_id: id });
  }

  const free = freeGaps(busy, lo, hi).map((g) => ({ start: hhmm(g.s), end: hhmm(g.e), minutes: g.e - g.s }));
  events.sort((a, b) => Date.parse(a.start_at) - Date.parse(b.start_at));
  return { day, template: tpl?.name ?? null, events, places, unplaced, conflicts, free, wake: hhmm(wake), sleep: hhmm(sleepStart) };
}

function span4(id: string, title: string, s: number, e: number) {
  return { id, title, start: hhmm(s), end: hhmm(e) };
}

/** Two commitments overlap: propose moving the movable one (one-off) to the nearest free slot after. */
function overlapConflict(day: string, a: { id: string; title: string; s: number; e: number }, b: Iv, busy: Iv[], sleepStart: number): Conflict {
  // Move the other (movable) commitment b after the new fixed block a, keeping b's own length.
  const len = b.e - b.s;
  const at = fitAfter([...busy, { s: a.s, e: a.e }], len, a.e, Math.max(sleepStart - len, a.e));
  return {
    kind: "OVERLAP",
    message: `${a.title} ${hhmm(a.s)} - ${hhmm(a.e)} trùng ${b.title} ${hhmm(b.s)} - ${hhmm(b.e)}`,
    a: span4(a.id, a.title, a.s, a.e),
    b: span4(b.id, b.title, b.s, b.e),
    ...(at !== null ? { proposal: { event_id: b.id, start_at: isoAt(day, at), end_at: isoAt(day, at + (b.e - b.s)), label: `Dời ${b.title} sang ${hhmm(at)}` } } : {}),
  };
}

// ---------------------------------------------------------------- re-flow after a late / longer block
export interface Reflow {
  moves: { id: string; start_at: string; end_at: string }[];
  dropped: { id: string; task_id: string | null; title: string }[];
}
/**
 * Pushes the day's movable planned blocks (flexible generated ones) that would start before `untilMin` to after it,
 * keeping their order and lengths, around fixed blocks; blocks that no longer fit before bedtime are dropped
 * (their tasks carry over in the evening). Pure.
 */
export function reflowDay(day: string, events: EventIn[], fromMin: number, untilMin: number, sleepMin: number): Reflow {
  const movable = (e: EventIn) => e.status === "PLANNED" && GENERATED.has(e.source) && e.flexible === true && !e.locked;
  const dayEvents = events.filter((e) => e.status !== "SKIPPED");
  const fixed = dayEvents.filter((e) => !movable(e)).map((e) => ({ s: minOf(day, e.start_at), e: minOf(day, e.end_at ?? e.start_at) }));
  const moving = dayEvents
    .filter((e) => movable(e) && minOf(day, e.start_at) >= fromMin && minOf(day, e.start_at) < Math.max(untilMin, fromMin) + 24 * 60)
    .sort((a, b) => Date.parse(a.start_at) - Date.parse(b.start_at));
  const stay = dayEvents.filter((e) => movable(e) && !moving.includes(e)).map((e) => ({ s: minOf(day, e.start_at), e: minOf(day, e.end_at ?? e.start_at) }));
  const busy = [...fixed, ...stay, { s: fromMin, e: untilMin }];
  const out: Reflow = { moves: [], dropped: [] };
  let cursor = untilMin;
  for (const e of moving) {
    const s0 = minOf(day, e.start_at);
    const len = Math.max(5, minOf(day, e.end_at ?? e.start_at) - s0);
    if (s0 >= cursor && !busy.some((b) => overlaps({ s: s0, e: s0 + len }, b))) {
      busy.push({ s: s0, e: s0 + len });
      cursor = Math.max(cursor, s0 + len);
      continue;
    }
    const at = fitAfter(busy, len, Math.max(cursor, s0), sleepMin - len);
    if (at === null) {
      out.dropped.push({ id: e.id, task_id: e.task_id ?? null, title: e.title });
      continue;
    }
    busy.push({ s: at, e: at + len });
    cursor = at + len;
    out.moves.push({ id: e.id, start_at: isoAt(day, at), end_at: isoAt(day, at + len) });
  }
  return out;
}

/** "về nhà muộn 30 phút", "trễ 1 tiếng", "muộn nửa tiếng" → minutes, else null. */
export function delayFrom(text: string, folded: string): number | null {
  void text;
  const m = /\b(muon|tre|cham)\b\D{0,12}?(\d+(?:[.,]\d+)?)\s*(phut|p|tieng|gio|h)\b/.exec(folded);
  if (m) {
    const n = Number(m[2]!.replace(",", "."));
    return m[3] === "phut" || m[3] === "p" ? Math.round(n) : Math.round(n * 60);
  }
  if (/\b(muon|tre)\s+nua\s+tieng\b/.test(folded)) return 30;
  return null;
}

// ---------------------------------------------------------------- reminders (scheduled by the LiMa app locally)
export interface Reminder { id: number; at: string; kind: "BLOCK" | "BRIEF" | "CHECKIN"; title: string; body: string; route: string; event_id?: string }

const numId = (seed: string) => {
  let h = 2166136261;
  for (let i = 0; i < seed.length; i++) h = Math.imul(h ^ seed.charCodeAt(i), 16777619) >>> 0;
  return h & 0x7fffffff;
};

export function reminderSchedule(day: string, events: EventIn[], settings: SettingsIn, wakeHHMM: string, now: Date): Reminder[] {
  const out: Reminder[] = [];
  const t = now.getTime();
  const lead = Math.max(0, settings.lead_min ?? 10);
  for (const e of events) {
    if (e.status !== "PLANNED") continue;
    const s = Date.parse(e.start_at);
    if (s < dayStartMs(day) || s >= dayStartMs(day) + 86_400_000) continue;
    const at = s - lead * 60_000;
    if (at <= t) continue;
    const end = e.end_at ? ` - ${hhmm(minOf(day, e.end_at))}` : "";
    out.push({ id: numId(`${e.id}|${e.start_at}`), at: new Date(at).toISOString(), kind: "BLOCK", title: e.title, body: `${hhmm(minOf(day, e.start_at))}${end}`, route: `/day/${day}`, ...(e.id ? { event_id: e.id } : {}) });
  }
  const brief = settings.brief_time ? toMin(settings.brief_time) : toMin(wakeHHMM) + 15;
  const briefAt = dayStartMs(day) + brief * 60_000;
  if (briefAt > t) out.push({ id: numId(`brief|${day}`), at: new Date(briefAt).toISOString(), kind: "BRIEF", title: "Kế hoạch hôm nay", body: "Xem lịch hôm nay", route: `/day/${day}` });
  const checkAt = dayStartMs(day) + toMin(settings.checkin_time || "21:30") * 60_000;
  if (checkAt > t) out.push({ id: numId(`checkin|${day}`), at: new Date(checkAt).toISOString(), kind: "CHECKIN", title: "Nhìn lại hôm nay", body: "Đánh dấu việc đã xong và xem lịch ngày mai", route: `/review/day/${day}` });
  return out.sort((a, b) => a.at.localeCompare(b.at));
}

// ---------------------------------------------------------------- learning anchors from what really happened
export interface TemplateSuggestion { template_id: string; block_id: string; title: string; from: string; to: string; samples: number }
/**
 * Compares the last weeks' actual SLEEP/MEAL blocks (done or logged) with the template anchors and suggests new
 * times when the median differs by >= 30 minutes over at least 3 samples. Pure.
 */
export function learnTemplates(templates: TemplateIn[], history: EventIn[]): TemplateSuggestion[] {
  const out: TemplateSuggestion[] = [];
  const real = history.filter((e) => e.status === "DONE" || e.source === "LOG");
  for (const t of templates.filter((x) => x.active)) {
    for (const b of t.blocks) {
      if (b.kind !== "SLEEP" && b.kind !== "MEAL") continue;
      const bs = toMin(b.start);
      const samples = real
        .filter((e) => e.kind === b.kind)
        .map((e) => {
          let d = new Date(Date.parse(e.start_at) + 7 * 3_600_000).toISOString().slice(0, 10);
          let m = minOf(d, e.start_at);
          // Going to sleep after midnight belongs to the previous day's night (Mon 00:15 = Sunday night).
          if (b.kind === "SLEEP" && m < 12 * 60) {
            d = addDays(d, -1);
            m += 1440;
          }
          return { d, m };
        })
        .filter(({ d, m }) => {
          const diff = Math.abs(m - bs) % 1440;
          return t.days.includes(isoDow(d)) && Math.min(diff, 1440 - diff) <= 150; // within ±2.5 h of the anchor
        })
        .map(({ m }) => m);
      if (samples.length < 3) continue;
      const med = samples.sort((x, y) => x - y)[Math.floor(samples.length / 2)]!;
      const want = b.kind === "SLEEP" && bs < 12 * 60 ? bs + 1440 : bs;
      if (Math.abs(med - want) < 30) continue;
      out.push({ template_id: t.id, block_id: b.id, title: b.title, from: b.start, to: hhmm(Math.round(med / 5) * 5), samples: samples.length });
    }
  }
  return out;
}

export { DEFAULT_MINUTES };
