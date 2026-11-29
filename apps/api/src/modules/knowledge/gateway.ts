import { serviceHeaders, type Config } from "../../bootstrap/config";
import { DomainError } from "../../shared/errors";
import type { InterestRow } from "../news/select";
import type { MacroRow, PriceRow, SeriesPoint } from "./market";

// Server-only RPCs of migration 024 (knowledge + news notebook + interest profile).
export interface SavedItem {
  id: string;
  title: string;
  summary: string;
  url: string;
  source: string;
  topic: string;
  saved_at: string;
}

export interface KnowledgeGateway {
  upsertPrices(owner: string, rows: PriceRow[]): Promise<{ upserted: number }>;
  market(owner: string, days: number, symbols: string[] | null): Promise<Record<string, SeriesPoint[]>>;
  upsertMacro(owner: string, rows: (MacroRow & { unit: string; source: string; url?: string | null; verified?: boolean; manual?: boolean })[]): Promise<{ upserted: number }>;
  macro(owner: string): Promise<(MacroRow & Record<string, unknown>)[]>;
  watchSet(owner: string, symbols: string[]): Promise<string[]>;
  watchList(owner: string): Promise<string[]>;
  savedAdd(owner: string, s: Omit<SavedItem, "id" | "saved_at">): Promise<SavedItem>;
  savedList(owner: string, limit: number): Promise<SavedItem[]>;
  savedDelete(owner: string, id: string): Promise<unknown>;
  interests(owner: string): Promise<InterestRow[]>;
  signal(owner: string, topic: string, action: "open" | "save" | "skip", dflt: number): Promise<unknown>;
  applyInterests(owner: string, rows: { topic: string; weight: number }[], reset: boolean): Promise<unknown>;
  undoInterest(owner: string, topic: string): Promise<{ topic: string; weight: number }>;
}

export class SupabaseKnowledgeGateway implements KnowledgeGateway {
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
  upsertPrices(owner: string, rows: PriceRow[]) {
    return this.rpc<{ upserted: number }>("pf_kn_price_upsert", { p_owner: owner, p_rows: rows });
  }
  market(owner: string, days: number, symbols: string[] | null) {
    return this.rpc<Record<string, SeriesPoint[]>>("pf_kn_market", { p_owner: owner, p_days: days, p_symbols: symbols });
  }
  upsertMacro(owner: string, rows: unknown[]) {
    return this.rpc<{ upserted: number }>("pf_kn_macro_upsert", { p_owner: owner, p_rows: rows });
  }
  macro(owner: string) {
    return this.rpc<(MacroRow & Record<string, unknown>)[]>("pf_kn_macro_list", { p_owner: owner });
  }
  watchSet(owner: string, symbols: string[]) {
    return this.rpc<string[]>("pf_kn_watch_set", { p_owner: owner, p_symbols: symbols });
  }
  watchList(owner: string) {
    return this.rpc<string[]>("pf_kn_watch_list", { p_owner: owner });
  }
  savedAdd(owner: string, s: Omit<SavedItem, "id" | "saved_at">) {
    return this.rpc<SavedItem>("pf_kn_saved_add", { p_owner: owner, p_title: s.title, p_summary: s.summary, p_url: s.url, p_source: s.source, p_topic: s.topic });
  }
  savedList(owner: string, limit: number) {
    return this.rpc<SavedItem[]>("pf_kn_saved_list", { p_owner: owner, p_limit: limit });
  }
  savedDelete(owner: string, id: string) {
    return this.rpc<unknown>("pf_kn_saved_delete", { p_owner: owner, p_id: id });
  }
  interests(owner: string) {
    return this.rpc<InterestRow[]>("pf_kn_interest_list", { p_owner: owner });
  }
  signal(owner: string, topic: string, action: "open" | "save" | "skip", dflt: number) {
    return this.rpc<unknown>("pf_kn_interest_signal", { p_owner: owner, p_topic: topic, p_action: action, p_default: dflt });
  }
  applyInterests(owner: string, rows: { topic: string; weight: number }[], reset: boolean) {
    return this.rpc<unknown>("pf_kn_interest_apply", { p_owner: owner, p_rows: rows, p_reset: reset });
  }
  undoInterest(owner: string, topic: string) {
    return this.rpc<{ topic: string; weight: number }>("pf_kn_interest_undo", { p_owner: owner, p_topic: topic });
  }
}
