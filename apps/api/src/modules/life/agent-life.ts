import { LIFE_KINDS, KIND_LABEL, parseLifeLine, vnIso, type LifeKind } from "./parse";
import type { LifeEventJson, LifeHabitJson, LifeTaskJson } from "./gateway";

// The shared assistant's LiMa step (D-029). One step kind "LIFE" with an op; each becomes a CALL the LiMa app performs
// on /v1/life/* (allow-listed there). From MoMa (context "money") the step only points to LiMa, because the MoMa app
// does not execute /life calls. Creates use fresh client ids so the card can undo them with one DELETE.

export interface LifeSnapshot {
  events: LifeEventJson[];
  tasks: LifeTaskJson[];
  habits: LifeHabitJson[];
}

export const LIFE_PROMPT = [
  '- LIFE (lịch trình, việc cần làm, thói quen của app LiMa): {"do":"LIFE","op":"EVENT|MOVE|DONE|SKIP|TASK|TASK_DONE|HABIT|HABIT_CHECK|LOG|SCHEDULE|REVIEW|GOAL|AGENDA|PLACES|TIMELINE|RECAP|COMPARE", ...}:',
  '  EVENT {"title","kind":"WORK|STUDY|MEAL|COMMUTE|REST|SPORT|SLEEP|SOCIAL|OTHER","date":"YYYY-MM-DD","start":"HH:MM","end":"HH:MM hoặc null","place":"hoặc null"}; MOVE/DONE/SKIP {"event":"id trong DATA.life.events", MOVE thêm "date","start","end"}; TASK {"title","due":"YYYY-MM-DD hoặc null","priority":1|2|3}; TASK_DONE {"task":"id"}; HABIT {"name","kind","target":số lần,"period":"DAY|WEEK"}; HABIT_CHECK {"habit":"id","count":số hoặc null}; LOG {"text":"câu nhật ký nguyên văn"} khi người dùng kể việc đã/đang làm ("12h ăn cơm", "về nhà học 1 tiếng"); SCHEDULE {"text":"yêu cầu xếp lịch","date":"YYYY-MM-DD"} khi người dùng nhờ xếp/lên lịch cả ngày; REVIEW {} khi muốn tổng kết tuần; AGENDA {"when":"nguyên văn cụm thời gian người dùng nói, vd thứ 5, tối thứ 7, tháng sau, 15/12"} khi hỏi có bận/rảnh không, có lịch gì, tháng sau có việc gì (hệ thống tự tra lịch, bạn KHÔNG tự trả lời; hỏi rảnh để đi chơi/nhậu thì thêm bước PLAN_EVENT save=false để dự toán tiền); GOAL {"title","area":"STUDY|HEALTH|CAREER|LIFE","target_date":"YYYY-MM-DD hoặc null"}.',
  '  Kỷ niệm (CHỈ ĐỌC, hệ thống tự tra và trả số liệu; bạn KHÔNG tự tính hay bịa số): PLACES {"q":"tên nơi hoặc null","kind":"FOOD|CAFE|SHOP|WORK|SCHOOL|HOME|TRAVEL|OTHER hoặc null","from":"YYYY-MM-DD hoặc null","to":"YYYY-MM-DD hoặc null"} khi hỏi đã đến đâu, quán nào hay đến, chi bao nhiêu ở đó; TIMELINE {"from":"YYYY-MM-DD","to":"YYYY-MM-DD"} khi hỏi hôm đó/tuần đó đã đi đâu, làm gì (tối đa 31 ngày); RECAP {"period_kind":"MONTH|QUARTER|YEAR","period":"2026 hoặc 2026-Q4 hoặc 2026-11"} khi muốn tổng kết tháng/quý/năm; COMPARE {"period_kind","period","with":"số năm trước, vd 1 hoặc 1,2,3; hoặc kỳ cụ thể, vd 2023,2020"} khi muốn so sánh hiện tại với trước đây ("so sánh năm nay với 3 năm trước" → period_kind YEAR, period năm nay, with "3").',
  "DATA.app cho biết người dùng đang ở app nào: \"life\" là LiMa (ưu tiên lịch trình, thói quen, sức khỏe, học tập; DATA.life có lịch hôm nay/mai, việc chưa xong, thói quen) — vẫn ghi tiền được nếu người dùng nói về tiền. Không có DATA.app là MoMa (tài chính).",
].join("\n");

const HHMM = /^([01]\d|2[0-3]):[0-5]\d$/;
const DATE = /^\d{4}-\d{2}-\d{2}$/;

type Ctx = { today: string; app?: "money" | "life"; life?: LifeSnapshot };
type Action =
  | { id: string; type: "CALL"; risk: "low" | "high"; title: string; lines: string[]; call: { method: "POST" | "DELETE"; path: string; body?: Record<string, unknown> }; undo_call?: { method: "POST" | "DELETE"; path: string; body?: Record<string, unknown> } }
  | { id: string; type: "ASK"; question: string }
  | { id: string; type: "ANSWER"; what: "AGENDA"; data: unknown; when: string }
  | { id: string; type: "ANSWER"; what: MemoryWhat; data: unknown; params: Record<string, string> };

/** Read-only memory lookups answered by the server (routes-agent.ts enrichMemories); never executable. */
export const MEMORY_WHATS = ["PLACES", "TIMELINE", "RECAP", "COMPARE"] as const;
export type MemoryWhat = (typeof MEMORY_WHATS)[number];
const PERIOD_KIND_RE = /^(MONTH|QUARTER|YEAR)$/;
const PLACE_KIND_RE = /^(FOOD|CAFE|SHOP|WORK|SCHOOL|HOME|TRAVEL|OTHER)$/;
const PERIOD_RE = /^\d{4}(-(Q[1-4]|0[1-9]|1[0-2]))?$/;
const WITH_RE = /^\d{1,4}(-(Q[1-4]|0[1-9]|1[0-2]))?(,\d{1,4}(-(Q[1-4]|0[1-9]|1[0-2]))?){0,9}$/;

/** Validated parameters of a memory lookup step (bad values dropped, the server fills defaults). */
export function memoryParams(op: MemoryWhat, s: Record<string, unknown>): Record<string, string> {
  const out: Record<string, string> = {};
  const put = (k: string, v: unknown, re: RegExp) => {
    const t = typeof v === "number" ? String(v) : typeof v === "string" ? v.trim().toUpperCase() : "";
    if (t && re.test(t)) out[k] = t;
  };
  if (op === "PLACES") {
    const q = str(s.q, 80);
    if (q) out.q = q;
    put("kind", s.kind, PLACE_KIND_RE);
  }
  if (op === "PLACES" || op === "TIMELINE") {
    put("from", s.from, DATE);
    put("to", s.to, DATE);
  }
  if (op === "RECAP" || op === "COMPARE") {
    put("kind", s.period_kind ?? s.kind, PERIOD_KIND_RE);
    put("period", s.period, PERIOD_RE);
    if (op === "COMPARE") put("with", typeof s.with === "string" ? s.with.replace(/\s+/g, "") : Array.isArray(s.with) ? s.with.join(",") : s.with, WITH_RE);
  }
  return out;
}

/** Compact life data for the model (today + tomorrow blocks, open to-dos, habits). */
export function lifeBrief(l: LifeSnapshot | undefined) {
  if (!l) return null;
  const t = (iso: string | null) => {
    if (!iso) return null;
    const d = new Date(Date.parse(iso) + 7 * 3_600_000);
    return `${d.toISOString().slice(0, 10)} ${d.toISOString().slice(11, 16)}`;
  };
  return {
    events: l.events.slice(0, 30).map((e) => ({ id: e.id, title: e.title, kind: e.kind, start: t(e.start_at), end: t(e.end_at), status: e.status, version: e.version })),
    tasks: l.tasks.filter((x) => !x.done).slice(0, 15).map((x) => ({ id: x.id, title: x.title, due: x.due_at, priority: x.priority, version: x.version })),
    habits: l.habits.slice(0, 15).map((h) => ({ id: h.id, name: h.name, target: h.target, period: h.period, today: h.today, streak: h.streak })),
  };
}

const str = (v: unknown, max: number) => (typeof v === "string" && v.trim() ? v.trim().slice(0, max) : null);

function endFor(date: string, start: string, end: string | null, kind: LifeKind): { start_at: string; end_at: string } {
  const startAt = vnIso(date, start);
  let endAt = end ? vnIso(date, end) : null;
  if (!endAt) {
    const p = parseLifeLine(`${start.replace(":", "h")} ${KIND_LABEL[kind]}`, new Date(`${date}T00:00:00+07:00`));
    endAt = p.end ? vnIso(date, p.end) : new Date(Date.parse(startAt) + 30 * 60_000).toISOString();
  }
  if (Date.parse(endAt) <= Date.parse(startAt)) endAt = new Date(Date.parse(endAt) + 86_400_000).toISOString();
  return { start_at: startAt, end_at: endAt };
}

/** Resolves one LIFE step to a CALL (or a question). `newId` makes client ids (crypto.randomUUID in production). */
export function lifeAction(s: Record<string, unknown>, id: string, ctx: Ctx, newId: () => string = () => crypto.randomUUID()): Action {
  const ask = (q: string): Action => ({ id, type: "ASK", question: q });
  if (ctx.app !== "life") return ask("Phần lịch trình và thói quen bạn nhắn trong app LiMa nhé, mình xếp giúp ngay ở đó.");
  const op = String(s.op ?? "").toUpperCase();
  const date = typeof s.date === "string" && DATE.test(s.date) ? s.date : ctx.today;
  const kind: LifeKind = (LIFE_KINDS as string[]).includes(String(s.kind)) ? (s.kind as LifeKind) : "OTHER";
  const events = ctx.life?.events ?? [];
  const findEvent = () => events.find((e) => e.id === s.event);
  type Call = { method: "POST" | "DELETE"; path: string; body?: Record<string, unknown> };
  const call = (title: string, lines: string[], method: "POST" | "DELETE", path: string, body?: Record<string, unknown>, undo?: Call): Action => ({
    id, type: "CALL", risk: "low", title, lines, call: { method, path, ...(body ? { body } : {}) }, ...(undo ? { undo_call: undo } : {}),
  });

  switch (op) {
    case "EVENT": {
      const title = str(s.title, 120);
      const start = typeof s.start === "string" && HHMM.test(s.start) ? s.start : null;
      if (!title || !start) return ask("Bạn muốn xếp việc gì, lúc mấy giờ?");
      const end = typeof s.end === "string" && HHMM.test(s.end) ? s.end : null;
      const t = endFor(date, start, end, kind);
      const eid = newId();
      const body = { id: eid, title, kind, ...t, source: "AI", ...(str(s.place, 120) ? { place: str(s.place, 120) } : {}) };
      return call(title, [`${start}${end ? ` - ${end}` : ""}`, date === ctx.today ? "Hôm nay" : date, KIND_LABEL[kind]], "POST", "/life/events", body, { method: "DELETE", path: `/life/events/${eid}` });
    }
    case "MOVE":
    case "DONE":
    case "SKIP": {
      const e = findEvent();
      if (!e) return ask("Bạn muốn đổi lịch nào?");
      if (op === "MOVE") {
        const start = typeof s.start === "string" && HHMM.test(s.start) ? s.start : null;
        if (!start) return ask(`Dời "${e.title}" sang mấy giờ?`);
        const end = typeof s.end === "string" && HHMM.test(s.end) ? s.end : null;
        const dur = e.end_at ? Date.parse(e.end_at) - Date.parse(e.start_at) : 30 * 60_000;
        const startAt = vnIso(date, start);
        const endAt = end ? endFor(date, start, end, kind).end_at : new Date(Date.parse(startAt) + dur).toISOString();
        return call(`Dời "${e.title}"`, [`Sang ${start}`, date === ctx.today ? "Hôm nay" : date], "POST", "/life/events", { id: e.id, start_at: startAt, end_at: endAt },
          { method: "POST", path: "/life/events", body: { id: e.id, start_at: e.start_at, end_at: e.end_at } });
      }
      const status = op === "DONE" ? "DONE" : "SKIPPED";
      return call(`${op === "DONE" ? "Xong" : "Bỏ qua"}: ${e.title}`, [], "POST", "/life/events", { id: e.id, status },
        { method: "POST", path: "/life/events", body: { id: e.id, status: e.status } });
    }
    case "TASK": {
      const title = str(s.title, 160);
      if (!title) return ask("Việc cần làm là gì?");
      const due = typeof s.due === "string" && DATE.test(s.due) ? vnIso(s.due, "23:59") : null;
      const pr = [1, 2, 3].includes(Number(s.priority)) ? Number(s.priority) : 2;
      const tid = newId();
      return call(`Việc: ${title}`, [due ? `Hạn ${String(s.due)}` : "Không hạn"], "POST", "/life/tasks", { id: tid, title, priority: pr, ...(due ? { due_at: due } : {}) },
        { method: "DELETE", path: `/life/tasks/${tid}` });
    }
    case "TASK_DONE": {
      const t = (ctx.life?.tasks ?? []).find((x) => x.id === s.task);
      if (!t) return ask("Bạn đã xong việc nào?");
      return call(`Xong việc: ${t.title}`, [], "POST", "/life/tasks", { id: t.id, done: true }, { method: "POST", path: "/life/tasks", body: { id: t.id, done: false } });
    }
    case "HABIT": {
      const name = str(s.name ?? s.title, 80);
      if (!name) return ask("Bạn muốn tạo thói quen gì?");
      const target = Math.min(100, Math.max(1, Math.round(Number(s.target) || 1)));
      const period = s.period === "WEEK" ? "WEEK" : "DAY";
      const hid = newId();
      return call(`Thói quen: ${name}`, [`${target} lần/${period === "DAY" ? "ngày" : "tuần"}`], "POST", "/life/habits", { id: hid, name, kind, target, period },
        { method: "POST", path: "/life/habits", body: { id: hid, archived: true } });
    }
    case "HABIT_CHECK": {
      const hb = (ctx.life?.habits ?? []).find((x) => x.id === s.habit);
      if (!hb) return ask("Bạn vừa làm thói quen nào?");
      const n = Number.isFinite(Number(s.count)) && Number(s.count) > 0 ? Math.min(100, Math.round(Number(s.count))) : 1;
      return call(hb.name, [`Thêm ${n} lần`, `Hôm nay ${hb.today + n}/${hb.target}`], "POST", `/life/habits/${hb.id}/check`, { day: date, delta: n },
        { method: "POST", path: `/life/habits/${hb.id}/check`, body: { day: date, delta: -n } });
    }
    case "LOG": {
      const text = str(s.text, 500);
      if (!text) return ask("Bạn vừa làm gì?");
      return call("Ghi nhật ký", [text], "POST", "/life/log", { id: newId(), text });
    }
    case "SCHEDULE": {
      const text = str(s.text, 600);
      if (!text) return ask("Bạn muốn mình xếp lịch thế nào?");
      return call(`Xếp lịch ${date === ctx.today ? "hôm nay" : date}`, [text], "POST", "/life/schedule", { request: text, date });
    }
    case "AGENDA": {
      const when = str(s.when ?? s.text, 120);
      if (!when) return ask("Bạn muốn xem lịch ngày nào?");
      return { id, type: "ANSWER", what: "AGENDA", data: null, when };
    }
    case "REVIEW":
      return call("Tổng kết tuần", [], "POST", "/life/review", {});
    case "PLACES":
    case "TIMELINE":
    case "RECAP":
    case "COMPARE":
      return { id, type: "ANSWER", what: op, data: null, params: memoryParams(op, s) };
    case "GOAL": {
      const title = str(s.title, 120);
      if (!title) return ask("Mục tiêu của bạn là gì?");
      const area = ["STUDY", "HEALTH", "CAREER", "LIFE"].includes(String(s.area)) ? String(s.area) : "LIFE";
      const gid = newId();
      const target = typeof s.target_date === "string" && DATE.test(s.target_date) ? s.target_date : null;
      return call(`Mục tiêu: ${title}`, [target ? `Đến ${target}` : ""].filter(Boolean), "POST", "/life/goals", { id: gid, title, area, ...(target ? { target_date: target } : {}) },
        { method: "POST", path: "/life/goals", body: { id: gid, done: true } });
    }
    default:
      return ask("Mình chưa hiểu việc bạn muốn làm với lịch trình.");
  }
}
