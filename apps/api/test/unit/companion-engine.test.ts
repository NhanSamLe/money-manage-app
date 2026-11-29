import { describe, expect, it } from "vitest";
import { COMPANION_STATES } from "../../src/modules/companion/persona";
import { companionNow, duration, inQuiet, mealDue, slotOfDay, type CompanionInput } from "../../src/modules/companion/engine";

// Fake clock: Vietnam local time "YYYY-MM-DD HH:MM" -> instant. 2026-11-29 is a Sunday.
const at = (local: string) => new Date(`${local.replace(" ", "T")}:00+07:00`);
const HABIT = "00000000-0000-4000-8000-000000000001";
const base = (local: string, over: Partial<CompanionInput> = {}): CompanionInput => ({
  now: at(local),
  app: "moma",
  quiet: { from: "23:00", to: "07:00" },
  meals: { done: { breakfast: true, lunch: true, dinner: true }, skipped: [] },
  ...over,
});

function check(r: ReturnType<typeof companionNow>) {
  // Contract for widgets: a known state, 1-3 lines, 2-3 quick replies (quiet hours may have 2), owner formats.
  expect(COMPANION_STATES).toContain(r.mood_state);
  expect(r.lines.length).toBeGreaterThanOrEqual(1);
  expect(r.lines.length).toBeLessThanOrEqual(3);
  expect(r.line).toBe(r.lines.join("\n"));
  expect(r.quick_replies.length).toBeGreaterThanOrEqual(2);
  expect(r.quick_replies.length).toBeLessThanOrEqual(3);
  const all = [r.line, ...r.quick_replies.map((q) => q.label)].join("\n");
  expect(all).not.toContain("·");
  expect(all).not.toMatch(/\d+(k|tr)\b/);
  expect(all).not.toMatch(/\d\s?đ\b/);
  return r;
}

describe("clock helpers", () => {
  it("slots, quiet hours across midnight, durations", () => {
    expect(slotOfDay(7 * 60)).toBe("morning");
    expect(slotOfDay(12 * 60)).toBe("midday");
    expect(slotOfDay(18 * 60)).toBe("evening");
    expect(slotOfDay(2 * 60)).toBe("night");
    expect(inQuiet(23 * 60 + 30, { from: "23:00", to: "07:00" })).toBe(true);
    expect(inQuiet(6 * 60 + 59, { from: "23:00", to: "07:00" })).toBe(true);
    expect(inQuiet(7 * 60, { from: "23:00", to: "07:00" })).toBe(false);
    expect(inQuiet(13 * 60, { from: "13:00", to: "14:00" })).toBe(true);
    expect(duration(320)).toBe("5 tiếng 20 phút");
    expect(duration(480)).toBe("8 tiếng");
    expect(duration(45)).toBe("45 phút");
  });
});

describe("companionNow (rules + templates, no AI)", () => {
  it("quiet hours: sleepy good-night line whatever else is pending", () => {
    const r = check(companionNow(base("2026-11-29 23:30", { budget: { limit: 1_000_000, spent: 5_000_000 } })));
    expect(r.quiet).toBe(true);
    expect(r.rule).toBe("quiet");
    expect(r.mood_state).toBe("sleepy");
    expect(r.quick_replies.map((q) => q.action.type)).toContain("vent");
  });

  it("morning, breakfast not logged: asks with learned one-tap answers", () => {
    const r = check(
      companionNow(
        base("2026-11-29 08:10", {
          meals: { done: { breakfast: false, lunch: false, dinner: false }, skipped: [] },
          mealOptions: { meal: "breakfast", options: [{ key: "banh mi", label: "Bánh mì", amount: 20000 }, { key: "xoi", label: "Xôi", amount: 15000 }] },
        }),
      ),
    );
    expect(r.rule).toBe("meal_breakfast");
    expect(r.mood_state).toBe("curious");
    expect(r.lines[0]).toBe("Sáng nay bạn ăn gì?");
    expect(r.quick_replies.map((q) => q.label)).toEqual(["Bánh mì 20.000 ₫", "Xôi 15.000 ₫", "Không ghi bữa này"]);
    expect(r.quick_replies[0]!.action).toEqual({ type: "routine_record", meal: "breakfast", key: "banh mi" });
    expect(r.quick_replies[0]!.confirm).toBeUndefined();
  });

  it("expensive routine answers ask before recording; no options -> open quick entry", () => {
    const r = companionNow(
      base("2026-11-29 12:40", { meals: { done: { breakfast: true, lunch: false, dinner: false }, skipped: [] }, mealOptions: { meal: "lunch", options: [{ key: "lau", label: "Lẩu", amount: 350000 }] } }),
    );
    expect(r.quick_replies[0]).toMatchObject({ label: "Lẩu 350.000 ₫", confirm: true });
    const none = check(companionNow(base("2026-11-29 12:40", { meals: { done: { breakfast: true, lunch: false, dinner: false }, skipped: [] } })));
    expect(none.quick_replies[0]!.action).toEqual({ type: "open", screen: "quick_entry", meal: "lunch" });
    const skipped = companionNow(base("2026-11-29 12:40", { meals: { done: { breakfast: true, lunch: false, dinner: false }, skipped: ["lunch"] } }));
    expect(skipped.rule).not.toBe("meal_lunch");
  });

  it("over budget: supportive, never scolding, amounts in the owner's format", () => {
    const r = check(companionNow(base("2026-11-29 15:00", { budget: { limit: 8_000_000, spent: 8_300_000 } })));
    expect(r.rule).toBe("over_budget");
    expect(r.mood_state).toBe("supportive");
    expect(r.lines).toEqual(["Tháng này chi 8.300.000 ₫ rồi.", "Vượt ngân sách 300.000 ₫ á.", "Không sao, mấy hôm tới mình cùng nhẹ tay nha."]);
    expect(r.line).not.toMatch(/phải|đừng|sao lại|lãng phí/i);
  });

  it("spending ahead of pace: concerned, with a per-day amount for the rest of the month", () => {
    // 10 Nov: a third of the month gone, 60% of the budget spent.
    const r = check(companionNow(base("2026-11-10 13:00", { budget: { limit: 10_000_000, spent: 6_000_000 } })));
    expect(r.rule).toBe("overpace");
    expect(r.mood_state).toBe("concerned");
    expect(r.lines[2]).toBe("Mỗi ngày còn lại tầm 190.000 ₫ là đẹp.");
  });

  it("on pace: no money line; a modest day in the evening gets a compliment", () => {
    const r = companionNow(base("2026-11-15 13:00", { budget: { limit: 10_000_000, spent: 4_000_000 } }));
    expect(r.rule).toBe("greet_midday");
    const e = check(companionNow(base("2026-11-15 19:00", { budget: { limit: 10_000_000, spent: 4_000_000 }, spentToday: 120000, mood: { value: 4, at: "2026-11-15T10:00:00Z" } })));
    expect(e.rule).toBe("spent_modest");
    expect(e.lines[0]).toBe("Hôm nay chi 120.000 ₫.");
  });

  it("LiMa: short sleep in the morning outranks the greeting and the day plan", () => {
    const r = check(
      companionNow(base("2026-11-29 07:40", { app: "lima", sleepMin: 320, events: [{ title: "Họp nhóm", start_at: "2026-11-29T03:00:00Z", status: "PLANNED" }] })),
    );
    expect(r.rule).toBe("short_sleep");
    expect(r.lines[0]).toBe("Đêm qua bạn ngủ 5 tiếng 20 phút thôi.");
    expect(r.quick_replies.map((q) => q.action.type)).toEqual(["mood_log", "mood_log", "open"]);
  });

  it("LiMa: next event within 90 minutes, 07:30-style time", () => {
    const r = check(companionNow(base("2026-11-29 13:00", { app: "lima", events: [{ title: "Gặp khách", start_at: "2026-11-29T07:30:00Z", status: "PLANNED" }] })));
    expect(r.rule).toBe("next_event");
    expect(r.lines[0]).toBe("14:30 có Gặp khách.");
  });

  it("habit streak at risk in the evening: one tap checks it", () => {
    const r = check(
      companionNow(base("2026-11-29 20:00", { app: "lima", mood: { value: 4, at: "2026-11-29T10:00:00Z" }, habits: [{ id: HABIT, name: "Đọc sách", target: 1, today: 0, streak: 5, period: "DAY" }] })),
    );
    expect(r.rule).toBe("habit_streak");
    expect(r.lines[0]).toBe("Chuỗi Đọc sách đang 5 ngày.");
    expect(r.quick_replies[0]!.action).toEqual({ type: "habit_check", habit_id: HABIT });
  });

  it("all habits done: celebrate", () => {
    const habits = [
      { id: HABIT, name: "Đọc sách", target: 1, today: 1, streak: 5, period: "DAY" },
      { id: "00000000-0000-4000-8000-000000000002", name: "Đi bộ", target: 1, today: 1, streak: 2, period: "DAY" },
    ];
    const r = check(companionNow(base("2026-11-29 21:00", { app: "lima", mood: { value: 4, at: "2026-11-29T10:00:00Z" }, habits })));
    expect(r.rule).toBe("habits_done");
    expect(r.mood_state).toBe("celebrate");
  });

  it("evening without a mood: asks with three mood taps; a low mood switches to listening", () => {
    const r = check(companionNow(base("2026-11-29 19:00", { app: "lima" })));
    expect(r.rule).toBe("mood_ask");
    expect(r.quick_replies.map((q) => q.action)).toEqual([{ type: "mood_log", mood: 4 }, { type: "mood_log", mood: 3 }, { type: "mood_log", mood: 2 }]);
    const low = companionNow(base("2026-11-29 19:00", { app: "lima", mood: { value: 2, at: "2026-11-29T11:00:00Z" }, budget: { limit: 1, spent: 9 } }));
    expect(low.rule).toBe("low_mood");
    expect(low.mood_state).toBe("supportive");
    expect(low.quick_replies[0]!.action).toEqual({ type: "vent" });
  });

  it("places visited today (not home/work) in the evening", () => {
    const r = companionNow(base("2026-11-29 21:00", { app: "lima", mood: { value: 4, at: "2026-11-29T10:00:00Z" }, places: [{ name: "Nhà" }, { name: "Phở Hòa" }] }));
    expect(r.rule).toBe("place_today");
    expect(r.lines[0]).toBe("Hôm nay bạn ghé Phở Hòa.");
  });

  it("app weighting: the same inputs lead with money in MoMa and with the day in LiMa", () => {
    const inp = { budget: { limit: 10_000_000, spent: 6_000_000 }, events: [{ title: "Gặp khách", start_at: "2026-11-10T06:30:00Z", status: "PLANNED" }] };
    expect(companionNow(base("2026-11-10 13:00", { ...inp, app: "moma" })).rule).toBe("overpace");
    expect(companionNow(base("2026-11-10 13:00", { ...inp, app: "lima" })).rule).toBe("next_event");
  });

  it("deterministic per day (widgets refresh without flicker) and only owner text is shown, bounded", () => {
    const a = companionNow(base("2026-11-29 09:00"));
    const b = companionNow(base("2026-11-29 10:00"));
    expect(a.line).toBe(b.line);
    const long = companionNow(base("2026-11-29 13:00", { app: "lima", events: [{ title: `Họp\n${"x".repeat(200)}`, start_at: "2026-11-29T06:30:00Z" }] }));
    expect(long.lines[0]!.length).toBeLessThan(70);
    expect(long.lines[0]).not.toContain("\n");
  });

  it("works with no data at all (every source failed): a greeting", () => {
    const r = check(companionNow({ now: at("2026-11-29 09:00"), app: "lima", quiet: { from: "23:00", to: "07:00" } }));
    expect(r.rule).toBe("greet_morning");
    expect(r.mood_state).toBe("wave");
  });

  it("mealDue tells the route when to read routine options", () => {
    const meals = { done: { breakfast: false, lunch: false, dinner: false }, skipped: [] };
    expect(mealDue(at("2026-11-29 08:00"), meals)).toBe("breakfast");
    expect(mealDue(at("2026-11-29 07:00"), meals)).toBeNull();
    expect(mealDue(at("2026-11-29 08:00"), { ...meals, skipped: ["breakfast"] })).toBeNull();
    expect(mealDue(at("2026-11-29 20:00"), meals)).toBe("dinner");
    expect(mealDue(at("2026-11-29 20:00"), null)).toBeNull();
  });
});

describe("one Bơ for both apps (app=all, home-screen widget)", () => {
  it("tags each line with its domain: money lines speak for MoMa, the rest for LiMa", () => {
    const money = check(companionNow(base("2026-11-29 15:00", { app: "all", budget: { limit: 1_000_000, spent: 1_500_000 } })));
    expect(money.domain).toBe("money");
    const life = check(companionNow(base("2026-11-29 15:00", { app: "all" })));
    expect(life.domain).toBe("life");
  });

  it("the greeting offers both apps' quick actions", () => {
    const r = check(companionNow(base("2026-11-29 15:00", { app: "all" })));
    if (r.rule.startsWith("greet_")) {
      const labels = r.quick_replies.map((q) => q.label);
      expect(labels).toContain("Ghi chi tiêu");
      expect(labels).toContain("Xem lịch");
    }
  });
});
