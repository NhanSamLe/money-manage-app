import { serviceHeaders, type Config } from "../../bootstrap/config";
import { DomainError } from "../../shared/errors";
import type { CommandContext, FinanceGateway } from "./ports";

interface PgError {
  code?: string;
  message?: string;
}

export class SupabaseFinanceGateway implements FinanceGateway {
  constructor(private readonly cfg: Config) {}

  private async rpc<T>(name: string, args: Record<string, unknown>): Promise<T> {
    const res = await fetch(`${this.cfg.supabaseUrl}/rest/v1/rpc/${name}`, {
      method: "POST",
      headers: serviceHeaders(this.cfg),
      body: JSON.stringify(args),
      signal: AbortSignal.timeout(this.cfg.dbTimeoutMs),
    });
    if (!res.ok) {
      const body = (await res.json().catch(() => ({}))) as PgError;
      if (body.code !== "P0001") console.log(JSON.stringify({ op: "rpc_failed", rpc: name, status: res.status, pg: body.code ?? null }));
      // RPCs raise stable domain codes as the exception message (errcode P0001).
      throw new DomainError(body.code === "P0001" && body.message ? body.message : "DB_ERROR");
    }
    return (await res.json()) as T;
  }

  executeCommand(ctx: CommandContext, commandId: string, hash: string, command: unknown) {
    return this.rpc<Record<string, unknown>>("pf_execute_command", {
      p_owner: ctx.ownerId,
      p_session: ctx.sessionId,
      p_device: ctx.deviceId,
      p_command_id: commandId,
      p_hash: hash,
      p_command: command,
    });
  }
  async aiReserve(ownerId: string, estimateMicro: number, capMicro: number, provider: string, model: string, feature?: string) {
    const args = { p_owner: ownerId, p_estimate: estimateMicro, p_cap: capMicro, p_provider: provider, p_model: model };
    // Always the 6-argument reserve: since migration 026 it also enforces the owner's optional daily fuse (audit M-03).
    try {
      return await this.rpc<{ id: string }>("pf_ai_reserve", { ...args, p_feature: feature ?? "" });
    } catch (e) {
      // Migration 022 (feature column) not applied yet: record the call untagged rather than not at all.
      if (e instanceof DomainError && e.code === "DB_ERROR") return this.rpc<{ id: string }>("pf_ai_reserve", args);
      throw e;
    }
  }
  aiSettle(ownerId: string, reservationId: string, actualMicro: number) {
    return this.rpc("pf_ai_settle", { p_owner: ownerId, p_id: reservationId, p_actual: actualMicro });
  }
  aiMarkUnknown(ownerId: string, reservationId: string) {
    return this.rpc("pf_ai_mark_unknown", { p_owner: ownerId, p_id: reservationId });
  }
  aiUsage(ownerId: string) {
    return this.rpc<{ period: string; spent_micro: number; reserved_micro: number; calls: number }>("pf_ai_usage_read", { p_owner: ownerId });
  }
  linkAccount(ownerId: string, accountId: string, a: { externalId: string; numberHash: string; last4: string; holder: string; bank: string; balance: number }) {
    return this.rpc("pf_link_account", {
      p_owner: ownerId, p_account: accountId, p_provider: "SEPAY", p_external: a.externalId, p_number_hash: a.numberHash,
      p_last4: a.last4, p_holder: a.holder, p_bank: a.bank, p_balance: a.balance,
    });
  }
  readLinks(ownerId: string) {
    return this.rpc("pf_read_account_links", { p_owner: ownerId });
  }
  linkFind(numberHash: string) {
    return this.rpc<{ owner_id: string; account_id: string } | null>("pf_link_find", { p_provider: "SEPAY", p_number_hash: numberHash });
  }
  setLinkCursor(ownerId: string, accountId: string, cursor: string) {
    return this.rpc("pf_link_set_cursor", { p_owner: ownerId, p_account: accountId, p_cursor: cursor });
  }
  ingestBankEvent(e: { externalId: string; numberHash: string; direction: "in" | "out"; amount: number; atIso: string; content: string; categoryId: string; balance: number | null; payload: unknown }) {
    return this.rpc<{ status: string; tx_id?: string; owner_id?: string }>("pf_ingest_bank_event", {
      p_provider: "SEPAY", p_external: e.externalId, p_number_hash: e.numberHash, p_direction: e.direction, p_amount: e.amount,
      p_at: e.atIso, p_content: e.content, p_category: e.categoryId, p_balance: e.balance, p_payload: e.payload,
    });
  }
  readAccounts(ownerId: string) {
    return this.rpc("pf_read_accounts", { p_owner: ownerId });
  }
  readCategories(ownerId: string) {
    return this.rpc("pf_read_categories", { p_owner: ownerId });
  }
  readTransactions(ownerId: string, limit: number, before: { at: string; id: string } | null) {
    return this.rpc("pf_read_transactions", { p_owner: ownerId, p_limit: limit, p_before_at: before?.at ?? null, p_before_id: before?.id ?? null });
  }
  readDashboard(ownerId: string, fromIso: string, toIso: string) {
    return this.rpc("pf_read_dashboard", { p_owner: ownerId, p_from: fromIso, p_to: toIso });
  }
  readProfile(ownerId: string) {
    return this.rpc("pf_read_profile", { p_owner: ownerId });
  }
  readContacts(ownerId: string) {
    return this.rpc("pf_read_contacts", { p_owner: ownerId });
  }
  readDebts(ownerId: string, todayLocal: string) {
    return this.rpc("pf_read_debts", { p_owner: ownerId, p_today: todayLocal });
  }
  readGoals(ownerId: string) {
    return this.rpc("pf_read_goals", { p_owner: ownerId });
  }
  readBudgets(ownerId: string, monthFirstDay: string) {
    return this.rpc("pf_read_budgets", { p_owner: ownerId, p_month: monthFirstDay });
  }
  async readRecurring(ownerId: string, todayLocal: string) {
    await this.rpc("pf_sync_occurrences", { p_owner: ownerId, p_today: todayLocal });
    return this.rpc("pf_read_recurring", { p_owner: ownerId });
  }
  registerDevice(ownerId: string, sessionId: string, deviceId: string, label: string) {
    return this.rpc("pf_device_register", { p_owner: ownerId, p_session: sessionId, p_device: deviceId, p_label: label });
  }
  getOwnerId() {
    return this.rpc<string | null>("pf_get_owner", {});
  }
  async checkDevice(ownerId: string, deviceId: string | null, sessionId: string) {
    const r = await this.rpc<{ status: "OK" | "UNKNOWN" | "REVOKED" }>("pf_device_check", { p_owner: ownerId, p_device: deviceId, p_session: sessionId });
    return r.status;
  }
  listDevices(ownerId: string, currentDeviceId: string | null) {
    return this.rpc("pf_device_list", { p_owner: ownerId, p_current: currentDeviceId });
  }
  rateHit(bucketHex: string, windowSeconds: number, limit: number) {
    return this.rpc<{ allowed: boolean; count: number; retry_after: number }>("pf_rate_hit", { p_bucket: bucketHex, p_window_seconds: windowSeconds, p_limit: limit });
  }
  aiGuardGet(ownerId: string) {
    return this.rpc("pf_ai_guard_get", { p_owner: ownerId });
  }
  aiGuardSet(ownerId: string, enabled: boolean, dailyCapMicro: number) {
    return this.rpc("pf_ai_guard_set", { p_owner: ownerId, p_enabled: enabled, p_daily_cap_micro: dailyCapMicro });
  }
  pushPrefGet(ownerId: string) {
    return this.rpc("pf_push_pref_get", { p_owner: ownerId });
  }
  pushPrefSet(ownerId: string, hideAmounts: boolean) {
    return this.rpc("pf_push_pref_set", { p_owner: ownerId, p_hide: hideAmounts });
  }
  aiAnomalyCheck(ownerId: string) {
    return this.rpc<{ alert: boolean; today_micro: number; avg_micro: number }>("pf_ai_anomaly_check", { p_owner: ownerId });
  }
  getSetupState() {
    return this.rpc<string>("pf_get_setup_state", {});
  }
}
