import { serviceHeaders, type Config } from "../../bootstrap/config";
import { DomainError } from "../../shared/errors";

// Server-only RPCs of migration 030: transaction search with ledger totals, one transaction by id, and the safe fixes
// behind "Khoản này sai?". All rules live in SQL; this port only moves requests and results.

export interface TxSearchParams {
  from?: string | undefined;
  to?: string | undefined;
  kinds?: string[] | undefined;
  categories?: string[] | undefined;
  accounts?: string[] | undefined;
  sources?: string[] | undefined;
  q?: string | undefined;
  include_void?: boolean | undefined;
  oldest_first?: boolean | undefined;
  cursor_at?: string | undefined;
  cursor_id?: string | undefined;
  limit?: number | undefined;
}

export interface TxSearchResult {
  items: Array<Record<string, unknown>>;
  has_more: boolean;
  next: { at: string; id: string } | null;
  totals: { income: string; expense: string; count: number };
  counts: { all: number; expense: number; income: number; transfer: number };
}

export interface TxGateway {
  search(owner: string, p: TxSearchParams): Promise<TxSearchResult>;
  /** {tx, current} or null when the id is not the owner's. */
  get(owner: string, id: string): Promise<{ tx: unknown; current: unknown } | null>;
  exclude(owner: string, id: string, expectedVersion: number): Promise<unknown>;
  sameCandidates(owner: string, id: string): Promise<unknown>;
  sameMerge(owner: string, id: string, otherId: string): Promise<unknown>;
  transferCandidates(owner: string, id: string): Promise<unknown>;
  transferManual(owner: string, id: string, p: { other_tx_id?: string | undefined; account_id?: string | undefined }): Promise<unknown>;
}

export class SupabaseTxGateway implements TxGateway {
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

  search(owner: string, p: TxSearchParams) {
    return this.rpc<TxSearchResult>("pf_tx_search", { p_owner: owner, p });
  }
  get(owner: string, id: string) {
    return this.rpc<{ tx: unknown; current: unknown } | null>("pf_tx_get", { p_owner: owner, p_tx: id });
  }
  exclude(owner: string, id: string, expectedVersion: number) {
    return this.rpc("pf_tx_exclude", { p_owner: owner, p_tx: id, p_version: expectedVersion });
  }
  sameCandidates(owner: string, id: string) {
    return this.rpc("pf_same_payment_manual_candidates", { p_owner: owner, p_tx: id });
  }
  sameMerge(owner: string, id: string, otherId: string) {
    return this.rpc("pf_same_payment_manual", { p_owner: owner, p_a: id, p_b: otherId });
  }
  transferCandidates(owner: string, id: string) {
    return this.rpc("pf_transfer_manual_candidates", { p_owner: owner, p_tx: id });
  }
  transferManual(owner: string, id: string, p: { other_tx_id?: string | undefined; account_id?: string | undefined }) {
    return this.rpc("pf_transfer_manual", { p_owner: owner, p_tx: id, p });
  }
}
