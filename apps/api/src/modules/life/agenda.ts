import { fold } from "./parse";
import {
  GENERATED,
  addDays,
  freeGaps,
  hhmm,
  isoAt,
  isoDow,
  minOf,
  recurringOn,
  templateFor,
  toMin,
  type EventIn,
  type PlanIn,
  type RecurringIn,
  type TemplateIn,
} from "./engine";

// LiMa agenda for any range (D-029): rules (templates, recurring) are expanded on demand — only days that were
// generated or edited exist as rows. Merged with one-off blocks, tasks due and read-only MoMa items (event plans,
// debts due, expected recurring bills). Plus a deterministic Vietnamese "when" parser and availability answers.

// ---------------------------------------------------------------- relative dates
export interface When {
  from: string;
  to: string;
  /** Part of day window in minutes, when the phrase names one (sáng/trưa/chiều/tối/đêm). */
  part?: { name: string; from: number; to: number };
  label: string;
}

const DOW: Record<string, number> = { hai: 1, "2": 1, ba: 2, "3": 2, tu: 3, "4": 3, nam: 4, "5": 4, sau: 5, "6": 5, bay: 6, "7": 6 };
const DOW_NAME = ["", "Thứ Hai", "Thứ Ba", "Thứ Tư", "Thứ Năm", "Thứ Sáu", "Thứ Bảy", "Chủ nhật"];
const PARTS: Record<string, { name: string; from: number; to: number }> = {
  sang: { name: "sáng", from: 5 * 60, to: 12 * 60 },
  trua: { name: "trưa", from: 11 * 60, to: 14 * 60 },
  chieu: { name: "chiều", from: 12 * 60, to: 18 * 60 },
  toi: { name: "tối", from: 18 * 60, to: 23 * 60 },
  dem: { name: "đêm", from: 21 * 60, to: 24 * 60 },
};

export const fmtDay = (d: string) => `${DOW_NAME[isoDow(d)]}, ${d.slice(8, 10)}/${d.slice(5, 7)}`;
const lastOfMonth = (y: number, m: number) => new Date(Date.UTC(y, m, 0)).toISOString().slice(0, 10); // m is 1-based

/**
 * Parses Vietnamese relative dates deterministically (no AI): hôm nay, mai, mốt, hôm qua, thứ 5 (này / tuần sau),
 * chủ nhật, cuối tuần (này / sau), tuần này / sau, tháng này / sau / tháng 12, 15/12(/2026), N ngày tới, + sáng/chiều/tối.
 * Returns null when there is no date phrase.
 */
export function parseWhen(text: string, today: string): When | null {
  const f = ` ${fold(text).replace(/[^a-z0-9/ ]/g, " ").replace(/\s+/g, " ").trim()} `;
  const partKey = Object.keys(PARTS).find((k) => f.includes(` ${k} `) && !f.includes(` an ${k} `));
  const part = partKey ? PARTS[partKey] : undefined;
  const one = (d: string, label: string): When => ({ from: d, to: d, ...(part ? { part } : {}), label: part ? `${part.name} ${label}` : label });
  const range = (a: string, b: string, label: string): When => ({ from: a, to: b, ...(part ? { part } : {}), label });
  const dow = isoDow(today);
  const nextWeek = / (tuan sau|tuan toi) /.test(f);

  let m = / (\d{1,2})\/(\d{1,2})(?:\/(\d{4}))? /.exec(f);
  if (m) {
    const y0 = Number(today.slice(0, 4));
    let y = m[3] ? Number(m[3]) : y0;
    const mm = Number(m[2]);
    const dd = Number(m[1]);
    if (mm >= 1 && mm <= 12 && dd >= 1 && dd <= 31) {
      let d = `${y}-${String(mm).padStart(2, "0")}-${String(dd).padStart(2, "0")}`;
      if (!m[3] && d < today) d = `${++y}-${d.slice(5)}`;
      if (new Date(`${d}T00:00:00Z`).toISOString().slice(0, 10) === d) return one(d, fmtDay(d));
    }
  }
  if (/ hom nay | nay /.test(f) && !/ (tuan|thang) nay /.test(f)) return one(today, "hôm nay");
  if (/ hom qua /.test(f)) return one(addDays(today, -1), "hôm qua");
  if (/ (ngay mai| mai) /.test(f) || / mai /.test(f)) return one(addDays(today, 1), "ngày mai");
  if (/ (mot|ngay kia) /.test(f)) return one(addDays(today, 2), "ngày mốt");
  m = / thu (hai|ba|tu|nam|sau|bay|[2-7]) /.exec(f);
  const cn = / (cn|chu nhat) /.test(f);
  if (m || cn) {
    const target = cn ? 7 : DOW[m![1]!]!;
    let d: string;
    if (nextWeek) d = addDays(today, 7 - dow + target);
    else {
      let ahead = target - dow;
      if (ahead < 0) ahead += 7;
      d = addDays(today, ahead);
    }
    return one(d, fmtDay(d));
  }
  if (/ cuoi tuan /.test(f)) {
    const sat = addDays(today, 6 - dow + (nextWeek ? 7 : 0));
    const from = dow >= 6 && !nextWeek ? today : sat;
    return range(from, addDays(sat, 1), nextWeek ? "cuối tuần sau" : "cuối tuần này");
  }
  if (nextWeek) return range(addDays(today, 8 - dow), addDays(today, 14 - dow), "tuần sau");
  if (/ tuan nay /.test(f)) return range(today, addDays(today, 7 - dow), "tuần này");
  const y = Number(today.slice(0, 4));
  const mo = Number(today.slice(5, 7));
  if (/ thang (sau|toi) /.test(f)) {
    const ny = mo === 12 ? y + 1 : y;
    const nm = mo === 12 ? 1 : mo + 1;
    return range(`${ny}-${String(nm).padStart(2, "0")}-01`, lastOfMonth(ny, nm), `tháng ${nm}/${ny}`);
  }
  if (/ thang nay /.test(f)) return range(today, lastOfMonth(y, mo), `tháng ${mo}/${y}`);
  m = / thang (\d{1,2}) /.exec(f);
  if (m && Number(m[1]) >= 1 && Number(m[1]) <= 12) {
    const nm = Number(m[1]);
    const ny = nm < mo ? y + 1 : y;
    const from = nm === mo ? today : `${ny}-${String(nm).padStart(2, "0")}-01`;
    return range(from, lastOfMonth(ny, nm), `tháng ${nm}/${ny}`);
  }
  m = / (\d{1,2}) ngay (toi|nua|sap toi) /.exec(f);
  if (m) return range(today, addDays(today, Math.min(60, Number(m[1])) - 1), `${m[1]} ngày tới`);
  if (part) return one(today, "hôm nay");
  return null;
}

// ---------------------------------------------------------------- agenda
export type AgendaCategory = "ROUTINE" | "WORK" | "EVENT" | "TASK" | "PLAN" | "BILL" | "DEBT" | "BIRTHDAY";
export interface AgendaItem {
  date: string;
  start: string | null; // HH:MM, null = all day
  end: string | null;
  title: string;
  kind: string;
  category: AgendaCategory;
  important: boolean;
  source: string;
  ref?: string;
  amount?: string;
  virtual?: boolean; // expanded from a rule, not stored
}
export interface AgendaInputs {
  templates: TemplateIn[];
  recurring: RecurringIn[];
  events: EventIn[];
  materialised: string[];
  tasks: { id: string; title: string; due_at: string | null; priority: number }[];
  plans: PlanIn[];
  debts: { id: string; direction: string; due_date: string; principal: string; who: string }[];
  bills: { id: string; name: string; kind: string; amount: string; due_date: string }[];
}

const vnDate = (iso: string) => new Date(Date.parse(iso) + 7 * 3_600_000).toISOString().slice(0, 10);
const isBirthday = (t: string) => /sinh nhat|birthday/.test(fold(t));
const money = (n: string) => `${Number(n).toLocaleString("vi-VN").replace(/,/g, ".")} ₫`;

function categoryOf(e: { kind: string; source: string; title: string }): AgendaCategory {
  if (isBirthday(e.title)) return "BIRTHDAY";
  if (e.source === "PLAN") return "PLAN";
  if (e.source === "TEMPLATE") return e.kind === "WORK" ? "WORK" : "ROUTINE";
  if (e.source === "AUTO") return "TASK";
  return "EVENT";
}

/** Merged agenda for [from, to] (inclusive), ordered by date and time. Pure. */
export function buildAgenda(from: string, to: string, inp: AgendaInputs): AgendaItem[] {
  const items: AgendaItem[] = [];
  const mat = new Set(inp.materialised);
  for (let d = from; d <= to; d = addDays(d, 1)) {
    const dayEvents = inp.events.filter((e) => vnDate(e.start_at) === d && e.status !== "SKIPPED");
    for (const e of dayEvents) {
      if (!mat.has(d) && GENERATED.has(e.source) && e.source !== "PLAN") continue; // stale generated rows of a non-materialised day
      const c = categoryOf(e);
      items.push({
        date: d, start: hhmm(minOf(d, e.start_at)), end: e.end_at ? hhmm(minOf(d, e.end_at)) : null, title: e.title, kind: e.kind, category: c,
        important: c === "EVENT" || c === "PLAN" || c === "BIRTHDAY", source: e.source, ref: e.id,
      });
    }
    if (!mat.has(d)) {
      // Virtual expansion of rules for days that were never generated.
      for (const r of inp.recurring.filter((x) => recurringOn(x, d))) {
        if (dayEvents.some((e) => e.recurring_id === r.id)) continue;
        items.push({ date: d, start: r.start, end: r.end, title: r.title, kind: r.kind, category: isBirthday(r.title) ? "BIRTHDAY" : "EVENT", important: true, source: "RECURRING", ref: r.id, virtual: true });
      }
      const tpl = templateFor(d, inp.templates);
      for (const b of tpl?.blocks ?? []) {
        items.push({ date: d, start: b.start, end: b.end, title: b.title, kind: b.kind, category: b.kind === "WORK" ? "WORK" : "ROUTINE", important: false, source: "TEMPLATE", ref: b.id, virtual: true });
      }
    }
  }
  for (const t of inp.tasks) {
    if (!t.due_at) continue;
    const d = vnDate(t.due_at);
    if (d < from || d > to) continue;
    items.push({ date: d, start: hhmm(minOf(d, t.due_at)), end: null, title: `Hạn: ${t.title}`, kind: "OTHER", category: "TASK", important: t.priority === 1 || true, source: "TASK", ref: t.id });
  }
  for (const p of inp.plans) {
    const d = vnDate(p.starts_at);
    if (d < from || d > to || items.some((i) => i.source === "PLAN" && i.title === p.title && i.date === d)) continue;
    items.push({ date: d, start: hhmm(minOf(d, p.starts_at)), end: hhmm(minOf(d, p.ends_at)), title: p.title, kind: "SOCIAL", category: "PLAN", important: true, source: "PLAN", ref: p.id });
  }
  for (const x of inp.debts) {
    if (x.due_date < from || x.due_date > to) continue;
    const t = x.direction === "RECEIVABLE" ? `${x.who} hẹn trả ${money(x.principal)}` : `Hạn trả ${x.who} ${money(x.principal)}`;
    items.push({ date: x.due_date, start: null, end: null, title: t, kind: "OTHER", category: "DEBT", important: true, source: "DEBT", ref: x.id, amount: x.principal });
  }
  for (const b of inp.bills) {
    if (b.due_date < from || b.due_date > to) continue;
    items.push({ date: b.due_date, start: null, end: null, title: `${b.name} ${money(b.amount)}`, kind: "OTHER", category: "BILL", important: true, source: "BILL", ref: b.id, amount: b.amount });
  }
  return items.sort((a, b) => a.date.localeCompare(b.date) || (a.start ?? "").localeCompare(b.start ?? "") || a.title.localeCompare(b.title));
}

/** Per-day density for the month grid: counts by category (routine excluded). */
export function densityByDay(items: AgendaItem[]): Record<string, Partial<Record<AgendaCategory, number>>> {
  const out: Record<string, Partial<Record<AgendaCategory, number>>> = {};
  for (const i of items) {
    if (i.category === "ROUTINE") continue;
    const d = (out[i.date] ??= {});
    d[i.category] = (d[i.category] ?? 0) + 1;
  }
  return out;
}

// ---------------------------------------------------------------- availability
export interface Availability {
  label: string;
  days: { date: string; label: string; busy: { start: string; end: string; title: string }[]; free: { start: string; end: string; minutes: number }[] }[];
  text: string;
}
const DEFAULT_WINDOW = { from: 7 * 60, to: 22 * 60 + 30 };

export function availability(when: When, items: AgendaItem[]): Availability {
  const win = when.part ?? { name: "", ...DEFAULT_WINDOW };
  const days: Availability["days"] = [];
  for (let d = when.from; d <= when.to; d = addDays(d, 1)) {
    const timed = items.filter((i) => i.date === d && i.start && i.end && i.category !== "TASK");
    const busyAll = timed.map((i) => {
      const s = toMin(i.start!);
      let e = toMin(i.end!);
      if (e <= s) e += 1440;
      return { s, e, i };
    });
    const busy = busyAll
      .filter((b) => b.i.category !== "ROUTINE" && b.s < win.to && b.e > win.from)
      .map((b) => ({ start: b.i.start!, end: b.i.end!, title: b.i.title }));
    const free = freeGaps(busyAll.map(({ s, e }) => ({ s, e })), win.from, win.to, 30).map((g) => ({ start: hhmm(g.s), end: hhmm(g.e), minutes: g.e - g.s }));
    days.push({ date: d, label: fmtDay(d), busy, free });
  }
  const lines = days.slice(0, 7).map((d) => {
    const b = d.busy.length ? `bận ${d.busy.map((x) => `${x.start} - ${x.end} ${x.title}`).join(", ")}` : "không có lịch";
    const f = d.free.length ? `; rảnh ${d.free.slice(0, 3).map((x) => `${x.start} - ${x.end}`).join(", ")}` : "; kín lịch";
    return `${d.label}${when.part ? ` (${when.part.name})` : ""}: ${b}${f}.`;
  });
  return { label: when.label, days, text: lines.join("\n") };
}

/** "Tháng sau có việc gì?": important items grouped (deadlines, events, bills/debts, birthdays), routine excluded. */
export function rangeSummary(when: When, items: AgendaItem[]) {
  const imp = items.filter((i) => i.category !== "ROUTINE" && i.category !== "WORK");
  const group = (cats: AgendaCategory[]) => imp.filter((i) => cats.includes(i.category));
  const g = {
    deadlines: group(["TASK"]),
    events: group(["EVENT", "PLAN"]),
    money: group(["BILL", "DEBT"]),
    birthdays: group(["BIRTHDAY"]),
  };
  const fmt = (i: AgendaItem) => `${i.date.slice(8, 10)}/${i.date.slice(5, 7)}${i.start ? ` ${i.start}` : ""} ${i.title}`;
  // Recurring events repeat: show each rule once with its count.
  const dedupe = (xs: AgendaItem[]) => {
    const seen = new Map<string, { i: AgendaItem; n: number }>();
    for (const i of xs) {
      const k = i.virtual && i.source === "RECURRING" ? `r|${i.ref}` : `${i.date}|${i.title}|${i.start}`;
      const cur = seen.get(k);
      if (cur) cur.n++;
      else seen.set(k, { i, n: 1 });
    }
    return [...seen.values()].map(({ i, n }) => (n > 1 ? `${i.title} (${n} lần, từ ${i.date.slice(8, 10)}/${i.date.slice(5, 7)})` : fmt(i)));
  };
  const parts = [
    g.deadlines.length ? `Hạn chót: ${dedupe(g.deadlines).join("; ")}` : "",
    g.events.length ? `Sự kiện: ${dedupe(g.events).join("; ")}` : "",
    g.money.length ? `Tiền: ${dedupe(g.money).join("; ")}` : "",
    g.birthdays.length ? `Sinh nhật: ${dedupe(g.birthdays).join("; ")}` : "",
  ].filter(Boolean);
  return { label: when.label, groups: g, text: parts.length ? parts.join("\n") : `Chưa có việc gì đáng chú ý trong ${when.label}.` };
}

export { isoAt };
