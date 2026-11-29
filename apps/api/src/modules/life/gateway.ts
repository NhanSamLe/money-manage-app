import { serviceHeaders, type Config } from "../../bootstrap/config";
import { DomainError } from "../../shared/errors";

// Supabase RPCs of migration 023 (LiMa). Injectable so routes and the agent are unit-tested with fakes.

export interface LifeEventJson {
  id: string;
  title: string;
  kind: string;
  start_at: string;
  end_at: string | null;
  place: string | null;
  note: string | null;
  source: string;
  status: "PLANNED" | "DONE" | "SKIPPED";
  plan_id: string | null;
  version: number;
  updated_at?: string;
}

export interface LifeTaskJson {
  id: string;
  title: string;
  note: string | null;
  due_at: string | null;
  priority: number;
  goal_id: string | null;
  done_at: string | null;
  done: boolean;
  version: number;
}

export interface LifeHabitJson {
  id: string;
  name: string;
  kind: string;
  target: number;
  period: "DAY" | "WEEK";
  unit: string | null;
  version: number;
  today: number;
  this_week: number;
  streak: number;
  last14: { day: string; count: number }[];
}

export interface LifeGateway {
  eventUpsert(owner: string, p: Record<string, unknown>): Promise<LifeEventJson>;
  eventDelete(owner: string, id: string): Promise<{ deleted: boolean }>;
  events(owner: string, from: string, to: string): Promise<LifeEventJson[]>;
  taskUpsert(owner: string, p: Record<string, unknown>): Promise<LifeTaskJson>;
  taskDelete(owner: string, id: string): Promise<{ deleted: boolean }>;
  tasks(owner: string): Promise<LifeTaskJson[]>;
  habitUpsert(owner: string, p: Record<string, unknown>): Promise<Record<string, unknown>>;
  habitCheck(owner: string, habit: string, day: string, delta: number | null, set: number | null): Promise<Record<string, unknown>>;
  habits(owner: string, today: string): Promise<LifeHabitJson[]>;
  logAdd(owner: string, p: Record<string, unknown>): Promise<Record<string, unknown>>;
  goalUpsert(owner: string, p: Record<string, unknown>): Promise<Record<string, unknown>>;
  goals(owner: string): Promise<Record<string, unknown>[]>;
  week(owner: string, weekStart: string): Promise<Record<string, unknown>>;
  reviewSave(owner: string, weekStart: string, stats: unknown, summary: string, suggestions: unknown[]): Promise<unknown>;
  reviewGet(owner: string, weekStart: string): Promise<Record<string, unknown> | null>;
  dayInputs(owner: string, day: string): Promise<Record<string, any>>;
  daySave(owner: string, day: string, events: unknown[], places: unknown[], now: string): Promise<Record<string, unknown>>;
  carry(owner: string, day: string): Promise<{ day: string; carried: number; tasks: { task_id: string; title: string }[] }>;
  templateUpsert(owner: string, p: Record<string, unknown>): Promise<Record<string, any>>;
  templateDelete(owner: string, id: string): Promise<{ deleted: boolean }>;
  templates(owner: string): Promise<Record<string, any>[]>;
  recurringUpsert(owner: string, p: Record<string, unknown>): Promise<Record<string, any>>;
  recurringDelete(owner: string, id: string): Promise<{ deleted: boolean }>;
  recurrings(owner: string): Promise<Record<string, any>[]>;
  settings(owner: string, p: Record<string, unknown>): Promise<Record<string, any>>;
  prefs(owner: string, p: Record<string, unknown>): Promise<Record<string, unknown>>;
  agendaInputs(owner: string, from: string, to: string): Promise<Record<string, any>>;
  search(owner: string, q: string): Promise<Record<string, any>>;
  journalKeyGet(owner: string): Promise<Record<string, unknown> | null>;
  journalKeyPut(owner: string, p: Record<string, unknown>): Promise<Record<string, unknown>>;
  journalPut(owner: string, p: Record<string, unknown>): Promise<Record<string, unknown>>;
  journalList(owner: string, from: string, to: string): Promise<Record<string, unknown>[]>;
  journalDelete(owner: string, id: string): Promise<{ deleted: boolean; photo_keys: string[] }>;
  checkinAdd(owner: string, p: Record<string, unknown>): Promise<Record<string, unknown>>;
  checkins(owner: string, from: string, to: string): Promise<Record<string, unknown>[]>;
  checkinDelete(owner: string, id: string): Promise<{ deleted: boolean }>;
  /** Optional so older fakes keep working; true while within the limit. */
  rateHit?(owner: string, bucket: string, limit: number, windowSec: number): Promise<boolean>;
}

export class SupabaseLifeGateway implements LifeGateway {
  constructor(private readonly cfg: Config) {}

  private async rpc<T>(name: string, args: Record<string, unknown>): Promise<T> {
    const res = await fetch(`${this.cfg.supabaseUrl}/rest/v1/rpc/${name}`, {
      method: "POST",
      headers: serviceHeaders(this.cfg),
      body: JSON.stringify(args),
      signal: AbortSignal.timeout(this.cfg.dbTimeoutMs),
    });
    if (!res.ok) {
      const body = (await res.json().catch(() => ({}))) as { code?: string; message?: string };
      if (body.code !== "P0001") console.log(JSON.stringify({ op: "rpc_failed", rpc: name, status: res.status, pg: body.code ?? null }));
      throw new DomainError(body.code === "P0001" && body.message ? body.message : "DB_ERROR");
    }
    return (await res.json()) as T;
  }

  eventUpsert(owner: string, p: Record<string, unknown>) {
    return this.rpc<LifeEventJson>("pf_life_event_upsert", { p_owner: owner, p });
  }
  eventDelete(owner: string, id: string) {
    return this.rpc<{ deleted: boolean }>("pf_life_event_delete", { p_owner: owner, p_id: id });
  }
  events(owner: string, from: string, to: string) {
    return this.rpc<LifeEventJson[]>("pf_life_events", { p_owner: owner, p_from: from, p_to: to });
  }
  taskUpsert(owner: string, p: Record<string, unknown>) {
    return this.rpc<LifeTaskJson>("pf_life_task_upsert", { p_owner: owner, p });
  }
  taskDelete(owner: string, id: string) {
    return this.rpc<{ deleted: boolean }>("pf_life_task_delete", { p_owner: owner, p_id: id });
  }
  tasks(owner: string) {
    return this.rpc<LifeTaskJson[]>("pf_life_tasks", { p_owner: owner });
  }
  habitUpsert(owner: string, p: Record<string, unknown>) {
    return this.rpc<Record<string, unknown>>("pf_life_habit_upsert", { p_owner: owner, p });
  }
  habitCheck(owner: string, habit: string, day: string, delta: number | null, set: number | null) {
    return this.rpc<Record<string, unknown>>("pf_life_habit_check", { p_owner: owner, p_habit: habit, p_day: day, p_delta: delta, p_set: set });
  }
  habits(owner: string, today: string) {
    return this.rpc<LifeHabitJson[]>("pf_life_habits", { p_owner: owner, p_today: today });
  }
  logAdd(owner: string, p: Record<string, unknown>) {
    return this.rpc<Record<string, unknown>>("pf_life_log_add", { p_owner: owner, p });
  }
  goalUpsert(owner: string, p: Record<string, unknown>) {
    return this.rpc<Record<string, unknown>>("pf_life_goal_upsert", { p_owner: owner, p });
  }
  goals(owner: string) {
    return this.rpc<Record<string, unknown>[]>("pf_life_goals", { p_owner: owner });
  }
  week(owner: string, weekStart: string) {
    return this.rpc<Record<string, unknown>>("pf_life_week", { p_owner: owner, p_week_start: weekStart });
  }
  reviewSave(owner: string, weekStart: string, stats: unknown, summary: string, suggestions: unknown[]) {
    return this.rpc("pf_life_review_save", { p_owner: owner, p_week_start: weekStart, p_stats: stats, p_summary: summary, p_suggestions: suggestions });
  }
  reviewGet(owner: string, weekStart: string) {
    return this.rpc<Record<string, unknown> | null>("pf_life_review_get", { p_owner: owner, p_week_start: weekStart });
  }
  dayInputs(owner: string, day: string) {
    return this.rpc<Record<string, any>>("pf_life_day_inputs", { p_owner: owner, p_day: day });
  }
  daySave(owner: string, day: string, events: unknown[], places: unknown[], now: string) {
    return this.rpc<Record<string, unknown>>("pf_life_day_save", { p_owner: owner, p_day: day, p_events: events, p_places: places, p_now: now });
  }
  carry(owner: string, day: string) {
    return this.rpc<{ day: string; carried: number; tasks: { task_id: string; title: string }[] }>("pf_life_carry", { p_owner: owner, p_day: day });
  }
  templateUpsert(owner: string, p: Record<string, unknown>) {
    return this.rpc<Record<string, any>>("pf_life_template_upsert", { p_owner: owner, p });
  }
  templateDelete(owner: string, id: string) {
    return this.rpc<{ deleted: boolean }>("pf_life_template_delete", { p_owner: owner, p_id: id });
  }
  templates(owner: string) {
    return this.rpc<Record<string, any>[]>("pf_life_templates", { p_owner: owner });
  }
  recurringUpsert(owner: string, p: Record<string, unknown>) {
    return this.rpc<Record<string, any>>("pf_life_recurring_upsert", { p_owner: owner, p });
  }
  recurringDelete(owner: string, id: string) {
    return this.rpc<{ deleted: boolean }>("pf_life_recurring_delete", { p_owner: owner, p_id: id });
  }
  recurrings(owner: string) {
    return this.rpc<Record<string, any>[]>("pf_life_recurrings", { p_owner: owner });
  }
  settings(owner: string, p: Record<string, unknown>) {
    return this.rpc<Record<string, any>>("pf_life_settings", { p_owner: owner, p });
  }
  prefs(owner: string, p: Record<string, unknown>) {
    return this.rpc<Record<string, unknown>>("pf_life_prefs", { p_owner: owner, p });
  }
  agendaInputs(owner: string, from: string, to: string) {
    return this.rpc<Record<string, any>>("pf_life_agenda_inputs", { p_owner: owner, p_from: from, p_to: to });
  }
  search(owner: string, q: string) {
    return this.rpc<Record<string, any>>("pf_life_search", { p_owner: owner, p_q: q });
  }
  journalKeyGet(owner: string) {
    return this.rpc<Record<string, unknown> | null>("pf_life_journal_key_get", { p_owner: owner });
  }
  journalKeyPut(owner: string, p: Record<string, unknown>) {
    return this.rpc<Record<string, unknown>>("pf_life_journal_key_put", { p_owner: owner, p });
  }
  journalPut(owner: string, p: Record<string, unknown>) {
    return this.rpc<Record<string, unknown>>("pf_life_journal_put", { p_owner: owner, p });
  }
  journalList(owner: string, from: string, to: string) {
    return this.rpc<Record<string, unknown>[]>("pf_life_journal_list", { p_owner: owner, p_from: from, p_to: to });
  }
  journalDelete(owner: string, id: string) {
    return this.rpc<{ deleted: boolean; photo_keys: string[] }>("pf_life_journal_delete", { p_owner: owner, p_id: id });
  }
  checkinAdd(owner: string, p: Record<string, unknown>) {
    return this.rpc<Record<string, unknown>>("pf_life_checkin_add", { p_owner: owner, p });
  }
  checkins(owner: string, from: string, to: string) {
    return this.rpc<Record<string, unknown>[]>("pf_life_checkins", { p_owner: owner, p_from: from, p_to: to });
  }
  checkinDelete(owner: string, id: string) {
    return this.rpc<{ deleted: boolean }>("pf_life_checkin_delete", { p_owner: owner, p_id: id });
  }
  rateHit(owner: string, bucket: string, limit: number, windowSec: number) {
    return this.rpc<boolean>("pf_life_rate_hit", { p_owner: owner, p_bucket: bucket, p_limit: limit, p_window_sec: windowSec });
  }
}
