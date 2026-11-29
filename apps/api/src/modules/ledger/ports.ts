// Port: every financial write/read goes through server-only DB RPCs. No ledger logic in TypeScript.
export interface CommandContext {
  ownerId: string;
  sessionId: string;
  deviceId: string;
}

export interface FinanceGateway {
  executeCommand(ctx: CommandContext, commandId: string, hash: string, command: unknown): Promise<Record<string, unknown>>;
  readAccounts(ownerId: string): Promise<unknown>;
  readCategories(ownerId: string): Promise<unknown>;
  readTransactions(ownerId: string, limit: number, before: { at: string; id: string } | null): Promise<unknown>;
  readDashboard(ownerId: string, fromIso: string, toIso: string): Promise<unknown>;
  readProfile(ownerId: string): Promise<unknown>;
  readContacts(ownerId: string): Promise<unknown>;
  readDebts(ownerId: string, todayLocal: string): Promise<unknown>;
  readGoals(ownerId: string): Promise<unknown>;
  readBudgets(ownerId: string, monthFirstDay: string): Promise<unknown>;
  /** Generates due occurrences (idempotent) and returns templates with their expected occurrences. */
  readRecurring(ownerId: string, todayLocal: string): Promise<unknown>;
  registerDevice(ownerId: string, sessionId: string, deviceId: string, label: string): Promise<unknown>;
  /** feature: which part of the app made the call (cost per feature on the capacity screen). */
  aiReserve(ownerId: string, estimateMicro: number, capMicro: number, provider: string, model: string, feature?: string): Promise<{ id: string }>;
  aiSettle(ownerId: string, reservationId: string, actualMicro: number): Promise<unknown>;
  aiMarkUnknown(ownerId: string, reservationId: string): Promise<unknown>;
  aiUsage(ownerId: string): Promise<{ period: string; spent_micro: number; reserved_micro: number; calls: number }>;
  linkAccount(ownerId: string, accountId: string, a: { externalId: string; numberHash: string; last4: string; holder: string; bank: string; balance: number }): Promise<unknown>;
  readLinks(ownerId: string): Promise<unknown>;
  linkFind(numberHash: string): Promise<{ owner_id: string; account_id: string } | null>;
  setLinkCursor(ownerId: string, accountId: string, cursor: string): Promise<unknown>;
  ingestBankEvent(e: { externalId: string; numberHash: string; direction: "in" | "out"; amount: number; atIso: string; content: string; categoryId: string; balance: number | null; payload: unknown }): Promise<{ status: string; tx_id?: string; owner_id?: string }>;
  getOwnerId(): Promise<string | null>;
  getSetupState(): Promise<string>;
  // Security (audit M-02/M-03/M-04, migration 026). Optional so unit-test fakes stay small; the Supabase gateway
  // used in production and e2e implements all of them.
  checkDevice?(ownerId: string, deviceId: string | null, sessionId: string): Promise<"OK" | "UNKNOWN" | "REVOKED">;
  listDevices?(ownerId: string, currentDeviceId: string | null): Promise<unknown>;
  rateHit?(bucketHex: string, windowSeconds: number, limit: number): Promise<{ allowed: boolean; count: number; retry_after: number }>;
  aiGuardGet?(ownerId: string): Promise<unknown>;
  aiGuardSet?(ownerId: string, enabled: boolean, dailyCapMicro: number): Promise<unknown>;
  aiAnomalyCheck?(ownerId: string): Promise<{ alert: boolean; today_micro: number; avg_micro: number }>;
  pushPrefGet?(ownerId: string): Promise<unknown>;
  pushPrefSet?(ownerId: string, hideAmounts: boolean): Promise<unknown>;
}
