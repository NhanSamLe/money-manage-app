import { serviceHeaders, type Config } from "../../bootstrap/config";
import { DomainError } from "../../shared/errors";
import type { LifeHabitJson } from "./gateway";

// LiMa phase 2 (migration 029, D-033): phone-usage aggregates, Health Connect totals, moods, focus sessions, goal
// clarity, energy-model inputs and the zero-knowledge password vault. Gateway is injectable (unit tests use fakes).

export const USAGE_CATEGORIES = ["social", "video", "game", "chat", "study", "work", "music", "shopping", "news", "other"] as const;
export type UsageCategory = (typeof USAGE_CATEGORIES)[number];

export interface UsageDay {
  day: string;
  minutes: Partial<Record<UsageCategory, number>>;
  top_apps: { label: string; category: UsageCategory; minutes: number; peak_hour?: number | null }[];
  total_min: number;
  unlocks: number;
  late_night_min: number;
  first_use: string | null;
  last_use: string | null;
}

export interface Phase2Gateway {
  usagePut(owner: string, p: Record<string, unknown>): Promise<Record<string, unknown>>;
  usage(owner: string, from: string, to: string): Promise<UsageDay[]>;
  usageClear(owner: string): Promise<{ deleted: number }>;
  healthPut(owner: string, p: Record<string, unknown>): Promise<Record<string, unknown>>;
  health(owner: string, from: string, to: string): Promise<Record<string, unknown>[]>;
  moodAdd(owner: string, p: Record<string, unknown>): Promise<Record<string, unknown>>;
  moods(owner: string, from: string, to: string): Promise<Record<string, unknown>[]>;
  focusPut(owner: string, p: Record<string, unknown>): Promise<Record<string, unknown>>;
  focusList(owner: string, from: string, to: string): Promise<Record<string, unknown>[]>;
  goalClarity(owner: string, goal: string, why: string | null, next: string | null): Promise<Record<string, unknown>>;
  goalClarityList(owner: string): Promise<Record<string, unknown>[]>;
  energyInputs(owner: string, day: string): Promise<Record<string, unknown>>;
  vaultKeyGet(owner: string): Promise<Record<string, unknown> | null>;
  vaultKeyPut(owner: string, p: Record<string, unknown>): Promise<Record<string, unknown>>;
  vaultItems(owner: string, since: string | null): Promise<Record<string, unknown>[]>;
  vaultItemPut(owner: string, p: Record<string, unknown>): Promise<Record<string, unknown>>;
  vaultItemDelete(owner: string, id: string): Promise<{ deleted: boolean }>;
}

export class SupabasePhase2Gateway implements Phase2Gateway {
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
      // Never log payloads (vault ciphertext, usage): only the RPC name and the Postgres code.
      if (body.code !== "P0001") console.log(JSON.stringify({ op: "rpc_failed", rpc: name, status: res.status, pg: body.code ?? null }));
      throw new DomainError(body.code === "P0001" && body.message ? body.message : "DB_ERROR");
    }
    return (await res.json()) as T;
  }

  usagePut(owner: string, p: Record<string, unknown>) {
    return this.rpc<Record<string, unknown>>("pf_life_usage_put", { p_owner: owner, p });
  }
  usage(owner: string, from: string, to: string) {
    return this.rpc<UsageDay[]>("pf_life_usage", { p_owner: owner, p_from: from, p_to: to });
  }
  usageClear(owner: string) {
    return this.rpc<{ deleted: number }>("pf_life_usage_clear", { p_owner: owner });
  }
  healthPut(owner: string, p: Record<string, unknown>) {
    return this.rpc<Record<string, unknown>>("pf_life_health_put", { p_owner: owner, p });
  }
  health(owner: string, from: string, to: string) {
    return this.rpc<Record<string, unknown>[]>("pf_life_health", { p_owner: owner, p_from: from, p_to: to });
  }
  moodAdd(owner: string, p: Record<string, unknown>) {
    return this.rpc<Record<string, unknown>>("pf_life_mood_add", { p_owner: owner, p });
  }
  moods(owner: string, from: string, to: string) {
    return this.rpc<Record<string, unknown>[]>("pf_life_moods", { p_owner: owner, p_from: from, p_to: to });
  }
  focusPut(owner: string, p: Record<string, unknown>) {
    return this.rpc<Record<string, unknown>>("pf_life_focus_put", { p_owner: owner, p });
  }
  focusList(owner: string, from: string, to: string) {
    return this.rpc<Record<string, unknown>[]>("pf_life_focus_list", { p_owner: owner, p_from: from, p_to: to });
  }
  goalClarity(owner: string, goal: string, why: string | null, next: string | null) {
    return this.rpc<Record<string, unknown>>("pf_life_goal_clarity", { p_owner: owner, p_goal: goal, p_why: why, p_next: next });
  }
  goalClarityList(owner: string) {
    return this.rpc<Record<string, unknown>[]>("pf_life_goal_clarity_list", { p_owner: owner });
  }
  energyInputs(owner: string, day: string) {
    return this.rpc<Record<string, unknown>>("pf_life_energy_inputs", { p_owner: owner, p_day: day });
  }
  vaultKeyGet(owner: string) {
    return this.rpc<Record<string, unknown> | null>("pf_life_vault_key_get", { p_owner: owner });
  }
  vaultKeyPut(owner: string, p: Record<string, unknown>) {
    return this.rpc<Record<string, unknown>>("pf_life_vault_key_put", { p_owner: owner, p });
  }
  vaultItems(owner: string, since: string | null) {
    return this.rpc<Record<string, unknown>[]>("pf_life_vault_items", { p_owner: owner, p_since: since });
  }
  vaultItemPut(owner: string, p: Record<string, unknown>) {
    return this.rpc<Record<string, unknown>>("pf_life_vault_item_put", { p_owner: owner, p });
  }
  vaultItemDelete(owner: string, id: string) {
    return this.rpc<{ deleted: boolean }>("pf_life_vault_item_delete", { p_owner: owner, p_id: id });
  }
}

// ---------------------------------------------------------------- Health Connect → habits

export interface HealthDay {
  steps: number;
  sleep_min: number;
  /** VN local "HH:MM" when the main sleep started, if known. */
  sleep_start_local: string | null;
  exercise_min: number;
}

const fold = (s: string) => s.normalize("NFD").replace(/[̀-ͯ]/g, "").replace(/đ/g, "d").replace(/Đ/g, "D").toLowerCase();

/** "6.000 bước" → 6000, "8k bước" → 8000, "10 nghìn bước" → 10000. */
function stepsGoal(name: string): number | null {
  const t = fold(name);
  const m = t.match(/(\d{1,3}(?:[.,]\d{3})+|\d+)\s*(k|nghin|ngan)?\s*buoc/);
  if (!m) return null;
  let n = Number(m[1]!.replace(/[.,]/g, ""));
  if (m[2]) n *= 1000;
  return n >= 100 && n <= 100_000 ? n : null;
}

/** "Ngủ trước 23:00" / "ngủ trước 23h" / "ngủ trước 11h30" → minutes after 18:00 (so 00:30 sorts after 23:00). */
function bedtimeGoal(name: string): number | null {
  const m = fold(name).match(/truoc\s*(\d{1,2})\s*(?:[:h]\s*(\d{2})?)?/);
  if (!m) return null;
  let h = Number(m[1]);
  const min = Number(m[2] ?? 0);
  if (h > 23 || min > 59) return null;
  if (h >= 6 && h <= 12) h = (h + 12) % 24; // "11h" = 23:00, "12h" = 00:00; 0..5 stay after midnight
  return eveningMinutes(h, min);
}
function eveningMinutes(h: number, m: number): number {
  return ((h + 24 - 18) % 24) * 60 + m;
}

/**
 * Which habits a day of Health Connect data completes, and with what count (p_set of pf_life_habit_check). Only
 * habits whose name or unit clearly matches are touched, and only upward (a manual tick is never lowered).
 */
export function healthHabitMatches(habits: Pick<LifeHabitJson, "id" | "name" | "kind" | "target" | "period" | "unit" | "today">[], d: HealthDay): { habit_id: string; set: number; why: string }[] {
  const out: { habit_id: string; set: number; why: string }[] = [];
  for (const h of habits) {
    const name = fold(h.name);
    const unit = fold(h.unit ?? "");
    const full = h.period === "DAY" ? h.target : 1;
    let set: number | null = null;
    let why = "";
    if (/buoc|step/.test(unit) || /buoc|di bo/.test(name)) {
      if (/nghin|ngan|k\b|1000/.test(unit)) {
        set = Math.min(h.target, Math.floor(d.steps / 1000));
        why = "steps_thousands";
      } else {
        const goal = stepsGoal(h.name) ?? 6000;
        if (d.steps >= goal) {
          set = full;
          why = "steps";
        }
      }
    } else if (h.kind === "SLEEP" || /ngu/.test(name)) {
      const bed = bedtimeGoal(h.name);
      if (bed != null) {
        if (d.sleep_start_local) {
          const [hh, mm] = d.sleep_start_local.split(":").map(Number);
          if (eveningMinutes(hh!, mm!) <= bed) {
            set = full;
            why = "bedtime";
          }
        }
      } else {
        const hours = fold(h.name).match(/(\d{1,2})\s*(?:tieng|gio|h)/);
        const need = (hours ? Number(hours[1]) : 7) * 60;
        if (d.sleep_min >= need && need > 0) {
          set = full;
          why = "sleep_duration";
        }
      }
    } else if (h.kind === "SPORT" || /tap|chay|gym|the duc|boi|yoga/.test(name)) {
      const mins = fold(h.name).match(/(\d{1,3})\s*phut/);
      const need = mins ? Number(mins[1]) : 15;
      if (d.exercise_min >= need) {
        set = full;
        why = "exercise";
      }
    }
    if (set != null && set > 0 && set > (h.today ?? 0)) out.push({ habit_id: h.id, set, why });
  }
  return out;
}

// ---------------------------------------------------------------- usage summary (weekly review)

export interface UsageSummary {
  days: number;
  total_min: number;
  avg_min_per_day: number;
  by_category: { category: UsageCategory; minutes: number }[];
  top_app: { label: string; minutes: number; peak_hour: number | null } | null;
  late_night_min: number;
  late_nights: number;
  avg_unlocks: number;
  latest_last_use: string | null;
}

export function usageSummary(days: UsageDay[]): UsageSummary {
  const cat = new Map<UsageCategory, number>();
  const apps = new Map<string, { minutes: number; peaks: Map<number, number> }>();
  let total = 0;
  let late = 0;
  let lateNights = 0;
  let unlocks = 0;
  let latest: string | null = null;
  let latestKey = -1;
  for (const d of days) {
    total += d.total_min;
    late += d.late_night_min;
    if (d.late_night_min >= 15) lateNights++;
    unlocks += d.unlocks;
    for (const [k, v] of Object.entries(d.minutes ?? {})) cat.set(k as UsageCategory, (cat.get(k as UsageCategory) ?? 0) + (v ?? 0));
    for (const a of d.top_apps ?? []) {
      const e = apps.get(a.label) ?? { minutes: 0, peaks: new Map() };
      e.minutes += a.minutes;
      if (a.peak_hour != null) e.peaks.set(a.peak_hour, (e.peaks.get(a.peak_hour) ?? 0) + a.minutes);
      apps.set(a.label, e);
    }
    if (d.last_use) {
      const [h, m] = d.last_use.split(":").map(Number);
      const key = eveningMinutes(h!, m!);
      if (key > latestKey) {
        latestKey = key;
        latest = d.last_use;
      }
    }
  }
  let top: UsageSummary["top_app"] = null;
  for (const [label, e] of apps) {
    if (!top || e.minutes > top.minutes) {
      let peak: number | null = null;
      let best = -1;
      for (const [h, m] of e.peaks) if (m > best) [peak, best] = [h, m];
      top = { label, minutes: e.minutes, peak_hour: peak };
    }
  }
  const n = days.length;
  return {
    days: n,
    total_min: total,
    avg_min_per_day: n ? Math.round(total / n) : 0,
    by_category: [...cat.entries()].map(([category, minutes]) => ({ category, minutes })).sort((a, b) => b.minutes - a.minutes),
    top_app: top,
    late_night_min: late,
    late_nights: lateNights,
    avg_unlocks: n ? Math.round(unlocks / n) : 0,
    latest_last_use: latest,
  };
}
