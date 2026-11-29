import { formatVnd } from "../../shared/money";
import { SLOT_QUESTION, optionText, type Slot as Meal } from "../ai/routine";
import { normalizeKey } from "../ai/memory";
import type { CompanionState } from "./persona";

// Bơ's daily short conversation (D-036): one line for right now + 2-3 one-tap replies, from rules and templates only.
// NO AI call. Pure: the route gathers the inputs (each source optional, failures become null) and the clock is injected.
// Copy follows the owner's formats: 07:30, "1.020.000 ₫", no "·", one idea per line, warm and never preachy.

export type DaySlot = "morning" | "midday" | "evening" | "night";
export type MealName = Meal;
export const MEALS: MealName[] = ["breakfast", "lunch", "dinner"];

/** Screens the app can open (client-side navigation, no write). Documented in docs/api/companion.md. */
export const OPEN_SCREENS = ["quick_entry", "budgets", "transactions", "schedule", "habits", "moments_new", "mood", "sleep"] as const;
export type OpenScreen = (typeof OPEN_SCREENS)[number];

export type CompanionAction =
  | { type: "open"; screen: OpenScreen; meal?: MealName }
  | { type: "chat"; prefill: string }
  | { type: "vent" }
  | { type: "dismiss" }
  | { type: "mood_log"; mood: 1 | 2 | 3 | 4 | 5 }
  | { type: "meal_skip"; meal: MealName }
  | { type: "habit_check"; habit_id: string }
  | { type: "routine_record"; meal: MealName; key: string };

export interface QuickReply {
  label: string;
  action: CompanionAction;
  /** The app must ask before applying (money above the confirm threshold). */
  confirm?: boolean;
}

export interface CompanionInput {
  now: Date;
  /** "all" = the single Bơ widget that speaks for both apps: no per-app emphasis. */
  app: "moma" | "lima" | "all";
  /** Quiet hours, local HH:MM; `from` > `to` wraps midnight. */
  quiet: { from: string; to: string };
  meals?: { done: Record<MealName, boolean>; skipped: string[] } | null;
  /** Learned one-tap answers for the meal being asked (routine.ts), fetched only when a meal question is due. */
  mealOptions?: { meal: MealName; options: { key: string; label: string; amount: number }[] } | null;
  /** This month's total budget (sum of limits incl. carried) and spending, in đồng. */
  budget?: { limit: number; spent: number } | null;
  spentToday?: number | null;
  events?: { title: string; start_at: string; end_at?: string | null; status?: string }[] | null;
  habits?: { id: string; name: string; target: number; today: number; streak: number; period: "DAY" | "WEEK" | string }[] | null;
  /** Last night's sleep in minutes (Health Connect). */
  sleepMin?: number | null;
  /** Latest mood logged today (1-5). */
  mood?: { value: number; at: string } | null;
  /** Places checked in today (names are the owner's / OSM data: shown only). */
  places?: { name: string }[] | null;
}

export interface CompanionNow {
  date: string;
  time: string;
  slot: DaySlot;
  quiet: boolean;
  /** Which rule spoke (stable id, for the app's analytics-free "don't repeat" logic and tests). */
  rule: string;
  /** Which app the line is about: "money" (MoMa: spending, meals, budget) or "life" (LiMa: day, habits, sleep, mood). */
  domain: "money" | "life";
  /** One idea per line, joined with "\n". */
  line: string;
  lines: string[];
  mood_state: CompanionState;
  quick_replies: QuickReply[];
}

/** Routine answers above this amount (đồng) ask before recording. */
export const CONFIRM_AMOUNT = 200_000;
/** Meal question windows (local minutes): after the usual meal time, before the slot closes. */
export const MEAL_ASK: Record<MealName, [number, number]> = {
  breakfast: [7 * 60 + 30, 10 * 60 + 30],
  lunch: [12 * 60 + 15, 14 * 60 + 30],
  dinner: [19 * 60 + 30, 22 * 60 + 30],
};
const SHORT_SLEEP_MIN = 6 * 60;
const GOOD_SLEEP_MIN = 7 * 60 + 30;

const VN = 7 * 3_600_000;
function local(now: Date) {
  const v = new Date(now.getTime() + VN);
  const minutes = v.getUTCHours() * 60 + v.getUTCMinutes();
  const date = v.toISOString().slice(0, 10);
  const [y, m] = date.split("-").map(Number) as [number, number];
  const daysInMonth = new Date(Date.UTC(y, m, 0)).getUTCDate();
  return { date, minutes, day: v.getUTCDate(), daysInMonth, weekday: v.getUTCDay() };
}
export const hhmm = (min: number) => `${String(Math.floor(min / 60) % 24).padStart(2, "0")}:${String(min % 60).padStart(2, "0")}`;
const toMin = (s: string) => Number(s.slice(0, 2)) * 60 + Number(s.slice(3, 5));
/** "07:30" in Vietnam time for an instant. */
export function vnTime(iso: string): string {
  const v = new Date(Date.parse(iso) + VN);
  return hhmm(v.getUTCHours() * 60 + v.getUTCMinutes());
}
/** "7 tiếng 20 phút", "45 phút", "8 tiếng". */
export function duration(min: number): string {
  const h = Math.floor(min / 60);
  const m = Math.round(min % 60);
  if (!h) return `${m} phút`;
  return m ? `${h} tiếng ${m} phút` : `${h} tiếng`;
}

export function inQuiet(minutes: number, quiet: { from: string; to: string }): boolean {
  const a = toMin(quiet.from);
  const b = toMin(quiet.to);
  if (a === b) return false;
  return a < b ? minutes >= a && minutes < b : minutes >= a || minutes < b;
}

export function slotOfDay(minutes: number): DaySlot {
  if (minutes >= 5 * 60 && minutes < 11 * 60) return "morning";
  if (minutes >= 11 * 60 && minutes < 17 * 60) return "midday";
  if (minutes >= 17 * 60 && minutes < 23 * 60) return "evening";
  return "night";
}

/** Owner / OSM text shown inside a line: one line, no control characters, bounded. */
function show(s: string, max = 50): string {
  const t = String(s ?? "").replace(/[\p{Cc}\p{Zl}\p{Zp}]+/gu, " ").replace(/\s+/g, " ").trim();
  return t.length > max ? `${t.slice(0, max - 1)}…` : t;
}

/** Deterministic variant per (day, rule): lines change from day to day but not between widget refreshes. */
function pick<T>(variants: T[], date: string, rule: string): T {
  let h = 0;
  for (const ch of `${date}|${rule}`) h = (h * 31 + ch.charCodeAt(0)) >>> 0;
  return variants[h % variants.length]!;
}

interface Candidate {
  rule: string;
  priority: number;
  state: CompanionState;
  lines: string[];
  replies: QuickReply[];
}

/** Per-app emphasis: MoMa leans on money and meals, LiMa on the day, habits, sleep and mood. */
const APP_WEIGHT: Record<"moma" | "lima" | "all", Partial<Record<string, number>>> = {
  all: {},
  moma: { over_budget: 1.2, overpace: 1.2, meal: 1.2, spent_modest: 1.2 },
  lima: { short_sleep: 1.2, good_sleep: 1.2, next_event: 1.2, day_plan: 1.2, habit_streak: 1.2, habits_done: 1.2, mood_ask: 1.2, place_today: 1.2 },
};

const DISMISS = (label = "Để sau nha"): QuickReply => ({ label, action: { type: "dismiss" } });

function mealCandidate(inp: CompanionInput, meal: MealName, minutes: number): Candidate | null {
  const [from, to] = MEAL_ASK[meal];
  if (minutes < from || minutes >= to) return null;
  if (!inp.meals || inp.meals.done[meal] || inp.meals.skipped.includes(meal)) return null;
  const opts = inp.mealOptions?.meal === meal ? inp.mealOptions.options.slice(0, 2) : [];
  const replies: QuickReply[] = opts.map((o) => ({
    label: optionText(o),
    action: { type: "routine_record", meal, key: o.key },
    ...(o.amount > CONFIRM_AMOUNT ? { confirm: true } : {}),
  }));
  if (replies.length < 2) replies.push({ label: "Ghi bữa này", action: { type: "open", screen: "quick_entry", meal } });
  replies.push({ label: "Không ghi bữa này", action: { type: "meal_skip", meal } });
  return {
    rule: `meal_${meal}`,
    priority: 60,
    state: "curious",
    lines: [SLOT_QUESTION[meal], opts.length ? "Chạm một cái là mình ghi liền." : "Kể mình nghe, mình ghi cho."],
    replies: replies.slice(0, 3),
  };
}

/** Money rules speak for MoMa; everything else (day, habits, sleep, mood, places, greetings, quiet) for LiMa. */
const MONEY_RULES = new Set(["over_budget", "overpace", "spent_modest"]);
export function domainOf(rule: string): "money" | "life" {
  return MONEY_RULES.has(rule) || rule.startsWith("meal_") ? "money" : "life";
}

/** Everything Bơ could say now, then the strongest one (app-weighted). */
export function companionNow(inp: CompanionInput): CompanionNow {
  const t = local(inp.now);
  const slot = slotOfDay(t.minutes);
  const quiet = inQuiet(t.minutes, inp.quiet);
  const base = { date: t.date, time: hhmm(t.minutes), slot, quiet };
  const out = (c: Candidate): CompanionNow => ({ ...base, rule: c.rule, domain: domainOf(c.rule), line: c.lines.join("\n"), lines: c.lines, mood_state: c.state, quick_replies: c.replies.slice(0, 3) });

  if (quiet) {
    return out({
      rule: "quiet",
      priority: 100,
      state: "sleepy",
      lines: pick([["Khuya rồi nè.", "Cất điện thoại đi ngủ thôi, mai mình nói tiếp nha."], ["Giờ này là giờ ngủ đó nha.", "Mai Bơ chờ bạn ở đây."]], t.date, "quiet"),
      replies: [DISMISS("Đi ngủ đây"), { label: "Mình chưa ngủ được", action: { type: "vent" } }],
    });
  }

  const c: Candidate[] = [];
  const todayEvents = (inp.events ?? [])
    .filter((e) => e.status !== "SKIPPED" && e.status !== "DONE" && !Number.isNaN(Date.parse(e.start_at)))
    .sort((a, b) => Date.parse(a.start_at) - Date.parse(b.start_at));

  // ---- mood logged low today: listen first, everything else can wait
  if (inp.mood && inp.mood.value <= 2) {
    c.push({
      rule: "low_mood",
      priority: 90,
      state: "supportive",
      lines: pick([["Hôm nay có vẻ hơi nặng nề ha.", "Muốn kể mình nghe chút không?"], ["Mình thấy bạn đang không vui lắm.", "Bơ ở đây nghe bạn nè."]], t.date, "low_mood"),
      replies: [{ label: "Tâm sự với Bơ", action: { type: "vent" } }, DISMISS()],
    });
  }

  // ---- sleep (morning)
  if (slot === "morning" && typeof inp.sleepMin === "number" && inp.sleepMin > 0) {
    if (inp.sleepMin < SHORT_SLEEP_MIN) {
      c.push({
        rule: "short_sleep",
        priority: 70,
        state: "concerned",
        lines: [`Đêm qua bạn ngủ ${duration(inp.sleepMin)} thôi.`, "Hôm nay nhẹ nhàng với bản thân nha."],
        replies: [{ label: "Mình ổn", action: { type: "mood_log", mood: 4 } }, { label: "Hơi mệt", action: { type: "mood_log", mood: 2 } }, { label: "Xem lịch hôm nay", action: { type: "open", screen: "schedule" } }],
      });
    } else if (inp.sleepMin >= GOOD_SLEEP_MIN) {
      c.push({
        rule: "good_sleep",
        priority: 30,
        state: "proud",
        lines: pick([[`Ngủ đủ ${duration(inp.sleepMin)}, xịn ghê.`, "Hôm nay quẩy nhẹ thôi!"], [`Đêm qua ngủ ${duration(inp.sleepMin)} luôn.`, "Pin đầy rồi đó nha."]], t.date, "good_sleep"),
        replies: [{ label: "Xem lịch hôm nay", action: { type: "open", screen: "schedule" } }, DISMISS("Chào Bơ")],
      });
    }
  }

  // ---- money vs budget (never scolding: same side as the owner)
  const b = inp.budget;
  if (b && b.limit > 0 && slot !== "night") {
    const progress = Math.min(1, Math.max(0.03, (t.day - 1 + t.minutes / 1440) / t.daysInMonth));
    const daysLeft = t.daysInMonth - t.day + 1;
    const perDay = Math.max(0, Math.round((b.limit - b.spent) / Math.max(1, daysLeft) / 1000) * 1000);
    const replies: QuickReply[] = [
      { label: "Xem ngân sách", action: { type: "open", screen: "budgets" } },
      { label: "Gợi ý cách cân lại", action: { type: "chat", prefill: "Giúp mình cân lại chi tiêu tháng này" } },
      DISMISS("Biết rồi nè"),
    ];
    if (b.spent > b.limit) {
      c.push({
        rule: "over_budget",
        priority: slot === "morning" ? 50 : 75,
        state: "supportive",
        lines: [`Tháng này chi ${formatVnd(b.spent)} rồi.`, `Vượt ngân sách ${formatVnd(b.spent - b.limit)} á.`, "Không sao, mấy hôm tới mình cùng nhẹ tay nha."],
        replies,
      });
    } else if (b.spent > b.limit * 0.3 && b.spent / (b.limit * progress) > 1.15) {
      c.push({
        rule: "overpace",
        priority: 65,
        state: "concerned",
        lines: [`Tháng này đã chi ${formatVnd(b.spent)} trên ${formatVnd(b.limit)}.`, pick(["Hơi nhanh tay xíu rồi đó nha.", "Ví đang chạy hơi nhanh á."], t.date, "overpace"), `Mỗi ngày còn lại tầm ${formatVnd(perDay)} là đẹp.`],
        replies,
      });
    } else if (slot === "evening" && typeof inp.spentToday === "number" && inp.spentToday > 0 && inp.spentToday <= perDay * 0.8) {
      c.push({
        rule: "spent_modest",
        priority: 48,
        state: "proud",
        lines: [`Hôm nay chi ${formatVnd(inp.spentToday)}.`, pick(["Gọn gàng ghê, mình khen đó!", "Chi tiêu khéo ghê nha."], t.date, "spent_modest")],
        replies: [{ label: "Xem chi tiêu", action: { type: "open", screen: "transactions" } }, DISMISS("Cảm ơn Bơ")],
      });
    }
  }

  // ---- meals ("Sáng nay bạn ăn gì?") with learned one-tap answers
  for (const meal of MEALS) {
    const m = mealCandidate(inp, meal, t.minutes);
    if (m) c.push(m);
  }

  // ---- schedule (LiMa)
  const nowMs = inp.now.getTime();
  const next = todayEvents.find((e) => Date.parse(e.start_at) > nowMs);
  if (next && Date.parse(next.start_at) - nowMs <= 90 * 60_000) {
    c.push({
      rule: "next_event",
      priority: 68,
      state: "talking",
      lines: [`${vnTime(next.start_at)} có ${show(next.title)}.`, "Chuẩn bị dần là vừa nha."],
      replies: [{ label: "Xem lịch", action: { type: "open", screen: "schedule" } }, DISMISS("Ok luôn")],
    });
  } else if (slot === "morning" && todayEvents.length && next) {
    c.push({
      rule: "day_plan",
      priority: 55,
      state: "talking",
      lines: [`Hôm nay bạn có ${todayEvents.length} việc.`, `Đầu tiên lúc ${vnTime(next.start_at)}: ${show(next.title)}.`],
      replies: [{ label: "Xem lịch", action: { type: "open", screen: "schedule" } }, DISMISS("Ok luôn")],
    });
  }

  // ---- habits and streaks
  const daily = (inp.habits ?? []).filter((h) => h.period === "DAY" && h.target > 0);
  const atRisk = daily.filter((h) => h.streak >= 3 && h.today < h.target).sort((a, b2) => b2.streak - a.streak)[0];
  if (atRisk && slot !== "morning") {
    c.push({
      rule: "habit_streak",
      priority: slot === "evening" ? 62 : 45,
      state: "curious",
      lines: [`Chuỗi ${show(atRisk.name, 40)} đang ${atRisk.streak} ngày.`, pick(["Đừng để đứt nha, làm nốt đi!", "Giữ lửa thêm một ngày nữa nha."], t.date, "habit_streak")],
      replies: [{ label: "Xong rồi", action: { type: "habit_check", habit_id: atRisk.id } }, DISMISS("Để lát nữa")],
    });
  }
  if (slot === "evening" && daily.length >= 2 && daily.every((h) => h.today >= h.target)) {
    c.push({
      rule: "habits_done",
      priority: 58,
      state: "celebrate",
      lines: [`Hôm nay bạn xong hết ${daily.length} thói quen.`, pick(["Đỉnh thật sự!", "Ai mà chăm vậy trời!"], t.date, "habits_done")],
      replies: [{ label: "Xem chuỗi", action: { type: "open", screen: "habits" } }, DISMISS("Cảm ơn Bơ")],
    });
  }

  // ---- mood check-in (evening, nothing logged yet)
  if (slot === "evening" && !inp.mood) {
    c.push({
      rule: "mood_ask",
      priority: 50,
      state: "listening",
      lines: [pick(["Hôm nay của bạn thế nào?", "Một chữ thôi: hôm nay sao rồi?"], t.date, "mood_ask")],
      replies: [{ label: "Tốt lắm", action: { type: "mood_log", mood: 4 } }, { label: "Bình thường", action: { type: "mood_log", mood: 3 } }, { label: "Không vui", action: { type: "mood_log", mood: 2 } }],
    });
  }

  // ---- places visited today
  const place = (inp.places ?? []).map((p) => show(p.name, 40)).find((n) => n && !["nha", "noi lam", "truong"].includes(normalizeKey(n)));
  if (slot === "evening" && place) {
    c.push({
      rule: "place_today",
      priority: 40,
      state: "talking",
      lines: [`Hôm nay bạn ghé ${place}.`, "Lưu lại thành kỷ niệm không?"],
      replies: [{ label: "Lưu kỷ niệm", action: { type: "open", screen: "moments_new" } }, DISMISS("Thôi khỏi")],
    });
  }

  // ---- greeting (always available)
  const greet: Record<Exclude<DaySlot, "night">, { state: CompanionState; lines: string[][] }> = {
    morning: { state: "wave", lines: [["Chào buổi sáng!", "Hôm nay mình đồng hành tiếp nha."], ["Dậy rồi đó hả?", "Bơ chúc bạn một ngày suôn sẻ."]] },
    midday: { state: "idle", lines: [["Trưa rồi nè.", "Nghỉ tay uống miếng nước nha."], ["Giữa ngày rồi.", "Duỗi vai một cái cho đỡ mỏi nha."]] },
    evening: { state: "idle", lines: [["Tối rồi nè.", "Thư giãn chút đi, hôm nay bạn làm tốt rồi."], ["Một ngày nữa sắp xong.", "Bơ tự hào về bạn đó."]] },
  };
  const g = greet[slot === "night" ? "evening" : slot];
  c.push({
    rule: `greet_${slot}`,
    priority: 10,
    state: g.state,
    lines: pick(g.lines, t.date, `greet_${slot}`),
    replies: [
      { label: "Trò chuyện với Bơ", action: { type: "chat", prefill: "" } },
      ...(inp.app === "all"
        ? [{ label: "Ghi chi tiêu", action: { type: "open", screen: "quick_entry" } }, { label: "Xem lịch", action: { type: "open", screen: "schedule" } }]
        : [inp.app === "moma" ? { label: "Ghi chi tiêu", action: { type: "open", screen: "quick_entry" } } : { label: "Xem lịch", action: { type: "open", screen: "schedule" } }]),
    ] as QuickReply[],
  });

  const w = APP_WEIGHT[inp.app];
  const best = c
    .map((x) => ({ x, p: x.priority * (w[x.rule.startsWith("meal_") ? "meal" : x.rule] ?? 1) }))
    .sort((a, b2) => b2.p - a.p || a.x.rule.localeCompare(b2.x.rule))[0]!.x;
  return out(best);
}

/** Whether a meal question may be asked now (the route then loads the learned options; avoids reading the ledger otherwise). */
export function mealDue(now: Date, meals: CompanionInput["meals"]): MealName | null {
  if (!meals) return null;
  const t = local(now);
  for (const meal of MEALS) {
    const [from, to] = MEAL_ASK[meal];
    if (t.minutes >= from && t.minutes < to && !meals.done[meal] && !meals.skipped.includes(meal)) return meal;
  }
  return null;
}
