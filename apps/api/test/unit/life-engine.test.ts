import { describe, expect, it } from "vitest";
import { availability, buildAgenda, densityByDay, parseWhen, rangeSummary, type AgendaInputs } from "../../src/modules/life/agenda";
import {
  defaultTemplates,
  delayFrom,
  generateDay,
  hhmm,
  isoDow,
  learnTemplates,
  minOf,
  recurringOn,
  reflowDay,
  reminderSchedule,
  stableId,
  templateFor,
  type EventIn,
  type RecurringIn,
} from "../../src/modules/life/engine";
import { fold } from "../../src/modules/life/parse";

const OWNER = "11111111-1111-4111-8111-111111111111";
const TPL = defaultTemplates(OWNER);
const MON = "2026-11-30";
const SAT = "2026-12-05";
const at = (day: string, t: string) => new Date(`${day}T${t}:00+07:00`).toISOString();
const view = (evs: { title: string; start_at: string; end_at: string }[], day: string) =>
  evs.map((e) => `${hhmm(minOf(day, e.start_at))}-${hhmm(minOf(day, e.end_at))} ${e.title}`);
const ev = (id: string, title: string, day: string, s: string, e: string, extra: Partial<EventIn> = {}): EventIn => ({
  id, title, kind: "OTHER", start_at: at(day, s), end_at: at(day, e), source: "MANUAL", status: "PLANNED", ...extra,
});
const BEFORE = new Date(`${addDay(MON, -1)}T21:30:00+07:00`); // generated the evening before
function addDay(d: string, n: number) {
  return new Date(Date.parse(`${d}T00:00:00Z`) + n * 86_400_000).toISOString().slice(0, 10);
}

describe("templates and recurring rules", () => {
  it("picks the most specific template per weekday", () => {
    expect(isoDow(MON)).toBe(1);
    expect(templateFor(MON, TPL)!.name).toBe("Ngày thường");
    expect(templateFor(SAT, TPL)!.name).toBe("Thứ 7");
    expect(templateFor("2026-12-06", TPL)!.name).toBe("Chủ nhật");
  });
  it("expands weekly rules with an interval across a month boundary", () => {
    const r: RecurringIn = { id: "r", title: "Lớp IELTS", kind: "STUDY", days: [2, 4], start: "19:00", end: "21:00", interval_weeks: 2, start_date: "2026-11-24", until: "2026-12-31", active: true };
    const hits = [] as string[];
    for (let d = "2026-11-23"; d <= "2026-12-20"; d = addDay(d, 1)) if (recurringOn(r, d)) hits.push(d);
    expect(hits).toEqual(["2026-11-24", "2026-11-26", "2026-12-08", "2026-12-10"]);
    expect(recurringOn({ ...r, until: "2026-12-09" }, "2026-12-10")).toBe(false);
  });
});

describe("day generation", () => {
  it("weekday vs weekend: the whole 24 h is planned (last night's sleep included)", () => {
    const mon = generateDay({ day: MON, owner: OWNER, now: BEFORE, templates: TPL, recurring: [], events: [], tasks: [], habits: [], plans: [] });
    expect(view(mon.events, MON)).toEqual([
      "06:45-07:15 Ăn sáng", "07:30-08:00 Di chuyển", "08:00-12:00 Làm việc", "12:00-13:00 Ăn trưa", "13:00-17:00 Làm việc",
      "17:15-17:45 Về nhà", "18:30-19:15 Ăn tối", "23:00-06:30 Ngủ",
    ]);
    expect(mon).toMatchObject({ template: "Ngày thường", wake: "06:30", sleep: "23:00" });
    expect(mon.free[0]).toEqual({ start: "06:30", end: "06:45", minutes: 15 });
    const sat = generateDay({ day: SAT, owner: OWNER, now: new Date(`${addDay(SAT, -1)}T21:30:00+07:00`), templates: TPL, recurring: [], events: [], tasks: [], habits: [], plans: [] });
    expect(view(sat.events, SAT)).toEqual(["08:00-08:30 Ăn sáng", "12:00-13:00 Ăn trưa", "18:30-19:30 Ăn tối", "23:30-07:30 Ngủ"]);
    expect(sat.wake).toBe("06:30"); // Friday night's sleep (weekday template) ends at 06:30
    // Deterministic ids: regenerating gives the same rows.
    const again = generateDay({ day: MON, owner: OWNER, now: BEFORE, templates: TPL, recurring: [], events: [], tasks: [], habits: [], plans: [] });
    expect(again.events.map((e) => e.id)).toEqual(mon.events.map((e) => e.id));
  });

  it("places tasks into free slots by due date, priority and energy; reports what does not fit", () => {
    const tasks = [
      { id: "t1", title: "Ôn bài Flutter", due_at: null, priority: 2, estimate_min: 60, energy: "LOW" as const },
      { id: "t2", title: "Nộp báo cáo", due_at: at(MON, "21:00"), priority: 1, estimate_min: 45, energy: "HIGH" as const },
      { id: "t3", title: "Việc quá dài", due_at: at(MON, "07:00"), priority: 1, estimate_min: 120, energy: "ANY" as const },
    ];
    const p = generateDay({ day: MON, owner: OWNER, now: BEFORE, templates: TPL, recurring: [], events: [], tasks, habits: [], plans: [] });
    const auto = p.events.filter((e) => e.source === "AUTO");
    expect(view(auto, MON)).toEqual(["17:45-18:30 Nộp báo cáo", "19:15-20:15 Ôn bài Flutter"]);
    expect(p.places).toEqual([{ task_id: "t2", event_id: stableId(`${OWNER}|${MON}|task|t2`) }, { task_id: "t1", event_id: stableId(`${OWNER}|${MON}|task|t1`) }]);
    expect(p.unplaced).toEqual([{ task_id: "t3", title: "Việc quá dài", reason: "Không còn chỗ trống trước hạn hôm nay" }]);
  });

  it("habits sit at their usual time; done habits are not placed", () => {
    const habits = [
      { id: "h1", name: "Đọc sách", kind: "STUDY", usual_time: "21:30", minutes: 30, target: 1, period: "DAY" as const, today: 0 },
      { id: "h2", name: "Uống nước", kind: "OTHER", usual_time: "09:00", minutes: 5, target: 1, period: "DAY" as const, today: 1 },
    ];
    const p = generateDay({ day: MON, owner: OWNER, now: BEFORE, templates: TPL, recurring: [], events: [], tasks: [], habits, plans: [] });
    expect(view(p.events.filter((e) => e.habit_id), MON)).toEqual(["21:30-22:00 Đọc sách"]);
  });

  it("detects conflicts: commitments overlapping get a one-tap move proposal; anchors yield to commitments", () => {
    const events = [ev("m1", "Khám răng", MON, "10:00", "11:00"), ev("m2", "Họp phụ huynh", MON, "19:30", "20:30")];
    const recurring: RecurringIn[] = [{ id: "r1", title: "Lớp IELTS", kind: "STUDY", days: [1], start: "19:00", end: "21:00", interval_weeks: 1, start_date: "2026-11-01", until: null, active: true }];
    const plans = [{ id: "p1", title: "Ăn tối với Nam", kind: "AN_UONG", starts_at: at(MON, "18:00"), ends_at: at(MON, "19:00") }];
    const p = generateDay({ day: MON, owner: OWNER, now: BEFORE, templates: TPL, recurring, events, tasks: [], habits: [], plans });
    const overlap = p.conflicts.find((c) => c.kind === "OVERLAP")!;
    expect(overlap.message).toBe("Lớp IELTS 19:00 - 21:00 trùng Họp phụ huynh 19:30 - 20:30");
    expect(overlap.proposal).toMatchObject({ event_id: "m2", label: "Dời Họp phụ huynh sang 21:00" });
    expect(p.conflicts.some((c) => c.kind === "ANCHOR_SPLIT" && c.message.includes("Khám răng"))).toBe(true);
    expect(view(p.events.filter((e) => e.title === "Làm việc"), MON)).toEqual(["08:00-10:00 Làm việc", "11:00-12:00 Làm việc", "13:00-17:00 Làm việc"]);
    // Dinner (flexible) moved away from the MoMa plan and the class.
    const dinner = p.events.find((e) => e.title === "Ăn tối");
    expect(dinner === undefined || minOf(MON, dinner.start_at) < 18 * 60 || minOf(MON, dinner.start_at) >= 21 * 60).toBe(true);
  });

  it("never moves owner-touched, done or past blocks", () => {
    const lockedId = stableId(`${OWNER}|${MON}|tb|${TPL[0]!.blocks[0]!.id}`);
    const events = [ev(lockedId, "Ăn sáng", MON, "07:00", "07:20", { source: "TEMPLATE", locked: true, gen_day: MON })];
    const p = generateDay({ day: MON, owner: OWNER, now: BEFORE, templates: TPL, recurring: [], events, tasks: [], habits: [], plans: [] });
    expect(p.events.some((e) => e.id === lockedId)).toBe(false); // kept as stored, not regenerated
    const noon = generateDay({ day: MON, owner: OWNER, now: new Date(at(MON, "12:30")), templates: TPL, recurring: [], events: [], tasks: [], habits: [], plans: [] });
    expect(view(noon.events, MON)[0]).toBe("12:00-13:00 Ăn trưa"); // ongoing block kept, morning ones not re-created
    expect(noon.events.every((e) => minOf(MON, e.end_at) > 12 * 60 + 30)).toBe(true);
  });
});

describe("re-flow, carry-over and reminders", () => {
  const gen = (id: string, title: string, s: string, e: string, extra: Partial<EventIn> = {}) =>
    ev(id, title, MON, s, e, { source: "AUTO", flexible: true, gen_day: MON, ...extra });
  it("a late log pushes the rest of the day around fixed blocks; what no longer fits is dropped (carried later)", () => {
    const events = [
      gen("a", "Ôn bài", "18:00", "19:00", { task_id: "t1" }),
      ev("cls", "Lớp IELTS", MON, "19:30", "21:00", { source: "RECURRING" }),
      gen("b", "Đọc sách", "21:00", "21:30"),
      gen("c", "Dọn nhà", "21:30", "22:30", { task_id: "t2" }),
    ];
    const r = reflowDay(MON, events, 18 * 60, 18 * 60 + 45, 23 * 60);
    expect(r.moves.map((m) => `${m.id} ${hhmm(minOf(MON, m.start_at))}-${hhmm(minOf(MON, m.end_at))}`)).toEqual(["a 21:00-22:00", "b 22:00-22:30"]);
    expect(r.dropped).toEqual([{ id: "c", task_id: "t2", title: "Dọn nhà" }]);
  });
  it("reads delays from chat", () => {
    expect(delayFrom("về nhà muộn 30 phút", fold("về nhà muộn 30 phút"))).toBe(30);
    expect(delayFrom("trễ 1 tiếng", fold("trễ 1 tiếng"))).toBe(60);
    expect(delayFrom("muộn nửa tiếng", fold("muộn nửa tiếng"))).toBe(30);
    expect(delayFrom("12h ăn cơm", fold("12h ăn cơm"))).toBeNull();
  });
  it("reminder schedule: lead time per block, morning brief, evening check-in, nothing in the past", () => {
    const events = [ev("x", "Học tiếng Anh", MON, "19:00", "20:00"), ev("y", "Đã qua", MON, "06:00", "06:30"), ev("z", "Xong rồi", MON, "20:00", "21:00", { status: "DONE" })];
    const r = reminderSchedule(MON, events, { lead_min: 10, brief_time: null, checkin_time: "21:30", auto_generate: true }, "06:30", new Date(at(MON, "06:20")));
    expect(r.map((x) => `${x.kind} ${hhmm(minOf(MON, x.at))} ${x.title}`)).toEqual(["BRIEF 06:45 Kế hoạch hôm nay", "BLOCK 18:50 Học tiếng Anh", "CHECKIN 21:30 Nhìn lại hôm nay"]);
    expect(r.find((x) => x.kind === "BLOCK")!.body).toBe("19:00 - 20:00");
  });
  it("learns new anchor times from real logs", () => {
    const history: EventIn[] = ["2026-11-24", "2026-11-25", "2026-11-26"].map((d, i) => ev(`s${i}`, "Ngủ", d, "00:15", "07:00", { kind: "SLEEP", status: "DONE", source: "LOG" }));
    const sug = learnTemplates(TPL, history);
    expect(sug).toEqual([expect.objectContaining({ title: "Ngủ", from: "23:00", to: "00:15", samples: 3 })]);
  });
});

describe("relative dates, agenda, availability", () => {
  const today = "2026-11-29"; // Sunday
  it("parses Vietnamese time phrases without AI", () => {
    expect(parseWhen("thứ 5 có bận không", today)).toMatchObject({ from: "2026-12-03", to: "2026-12-03", label: "Thứ Năm, 03/12" });
    expect(parseWhen("thứ 5 tuần sau", today)).toMatchObject({ from: "2026-12-03" });
    expect(parseWhen("tối thứ 7 rảnh không", today)).toMatchObject({ from: "2026-12-05", part: { name: "tối", from: 1080, to: 1380 } });
    expect(parseWhen("mai có gì", today)).toMatchObject({ from: "2026-11-30", to: "2026-11-30" });
    expect(parseWhen("cuối tuần sau", today)).toMatchObject({ from: "2026-12-05", to: "2026-12-06" });
    expect(parseWhen("tuần sau", today)).toMatchObject({ from: "2026-11-30", to: "2026-12-06" });
    expect(parseWhen("tháng sau có việc gì", today)).toMatchObject({ from: "2026-12-01", to: "2026-12-31", label: "tháng 12/2026" });
    expect(parseWhen("15/12", today)).toMatchObject({ from: "2026-12-15" });
    expect(parseWhen("10/1", today)).toMatchObject({ from: "2027-01-10" });
    expect(parseWhen("tháng 2", today)).toMatchObject({ from: "2027-02-01", to: "2027-02-28" });
    expect(parseWhen("ăn tối với Nam", today)).toBeNull();
  });

  const inputs: AgendaInputs = {
    templates: TPL,
    recurring: [{ id: "r1", title: "Lớp IELTS", kind: "STUDY", days: [2, 4], start: "19:00", end: "21:00", interval_weeks: 1, start_date: "2026-11-01", until: null, active: true }],
    events: [ev("e1", "Sinh nhật Lan", "2026-12-12", "18:00", "21:00"), ev("e2", "Họp dự án", "2026-12-03", "15:00", "16:00")],
    materialised: [],
    tasks: [{ id: "t1", title: "Nộp đồ án", due_at: at("2026-12-20", "23:59"), priority: 1 }],
    plans: [{ id: "p1", title: "Nhậu với nhóm Nam", kind: "NHAU", starts_at: at("2026-12-05", "19:00"), ends_at: at("2026-12-05", "22:00") }],
    debts: [{ id: "d1", direction: "RECEIVABLE", due_date: "2026-12-10", principal: "535000", who: "Nam" }],
    bills: [{ id: "b1", name: "Tiền nhà", kind: "EXPENSE", amount: "1600000", due_date: "2026-12-05" }],
  };

  it("merges rules (expanded on demand), one-offs, tasks and MoMa items; density excludes routine", () => {
    const items = buildAgenda("2026-12-01", "2026-12-31", inputs);
    expect(items.filter((i) => i.title === "Lớp IELTS")).toHaveLength(10); // every Tue/Thu of December (1 → 31)
    expect(items.find((i) => i.title === "Sinh nhật Lan")).toMatchObject({ category: "BIRTHDAY", important: true });
    expect(items.find((i) => i.category === "DEBT")!.title).toBe("Nam hẹn trả 535.000 ₫");
    expect(items.find((i) => i.category === "BILL")!.title).toBe("Tiền nhà 1.600.000 ₫");
    const dens = densityByDay(items);
    expect(dens["2026-12-05"]).toEqual({ PLAN: 1, BILL: 1 });
    expect(dens["2026-12-01"]).toEqual({ EVENT: 1, WORK: 2 });
  });

  it("answers availability for a busy and a free day, and summarises a month", () => {
    const thu = parseWhen("thứ 5 có bận không", today)!;
    const a = availability(thu, buildAgenda(thu.from, thu.to, inputs));
    expect(a.days[0]!.busy.map((b) => `${b.start} - ${b.end} ${b.title}`)).toEqual(["08:00 - 12:00 Làm việc", "13:00 - 17:00 Làm việc", "15:00 - 16:00 Họp dự án", "19:00 - 21:00 Lớp IELTS"]);
    expect(a.days[0]!.free.map((f) => `${f.start} - ${f.end}`)).toEqual(["17:45 - 18:30", "21:00 - 22:30"]);
    expect(a.text.startsWith("Thứ Năm, 03/12: bận 08:00 - 12:00 Làm việc")).toBe(true);
    const sun = parseWhen("chủ nhật rảnh không", today)!;
    const b = availability(sun, buildAgenda(sun.from, sun.to, inputs));
    expect(b.days[0]!.busy).toEqual([]);
    expect(b.text).toContain("không có lịch");
    const dec = parseWhen("tháng sau", today)!;
    const s = rangeSummary(dec, buildAgenda(dec.from, dec.to, inputs));
    expect(s.text.split("\n")[0]).toBe("Hạn chót: 20/12 23:59 Hạn: Nộp đồ án");
    expect(s.text).toContain("Lớp IELTS (10 lần, từ 01/12)");
    expect(s.text).toContain("Sinh nhật: 12/12 18:00 Sinh nhật Lan");
    expect(s.text).toContain("Tiền: 05/12 Tiền nhà 1.600.000 ₫; 10/12 Nam hẹn trả 535.000 ₫");
  });
});
