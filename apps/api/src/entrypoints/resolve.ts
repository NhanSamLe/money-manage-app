import type { Context } from "hono";
import type { BankEvent } from "../modules/bank/sepay";
import type { ClassifyResult } from "../modules/ai/classify";
import { DomainError } from "../shared/errors";
import { bankEventPush, sendPush, type PushMessage } from "../modules/push/onesignal";
import { formatVnd } from "../shared/money";
import { inline } from "../shared/text";
import { classifyAfterIngest, type ClassifyDeps } from "./routes-classify";
import { collectAfterCommand, collectAfterTx, collectCandidate, type CollectDeps, type CollectPush } from "./routes-collect";
import { splitAfterTx, splitCandidate, type SplitDeps } from "./routes-splits";
import { pairableCommand, tgOf, type TransferDeps } from "./routes-transfers";

// The single money-event resolver (AUTO-02 / AUTO-05, D-034). Every new money-in / money-out (SePay webhook or poll,
// captured notification, typed / assistant entry) goes through the same steps in this order:
//   1. own-account transfer pairing and same-payment merge (SQL, one advisory lock: pf_transfer_try_pair)
//   2. debt auto-settle (SQL collect_try; captured money waits for the 15-minute pairing window)
//   3. recurring rule + split (an automatic split also waits for the pairing window)
//   4. classification (bank events here; commands through classifyAfterCommand)
// and the owner gets at most ONE push for it, sent after the steps, with the final result: "Nam trả nợ 535.000 ₫",
// "Đã ghi tiền nhà …", "Chuyển giữa tài khoản của bạn", else the plain "Tiền ra -45.000 ₫". Every step is best effort.

export type ResolverDeps = TransferDeps & CollectDeps & SplitDeps & ClassifyDeps;

export interface ResolveResult {
  pair: string;
  collect: string;
  split: string;
  /** The transaction that carries the money after step 1 (the kept copy of a merged duplicate). */
  txId: string;
  pushed: "none" | "bank" | "transfer" | "automation";
}

type Steps = { pair: boolean; collect: boolean; split: boolean };

function log(step: string, e: unknown) {
  console.log(JSON.stringify({ op: "resolve", step, outcome: "error", err: (e as Error)?.name ?? "Error" }));
}

/** Sends after the response on Workers (waitUntil); inline without an execution context (tests). */
export async function deliverPush(c: Context<any> | null, d: Pick<ResolverDeps, "cfg" | "pushFetch">, msg: PushMessage): Promise<void> {
  const p = sendPush(d.cfg, d.pushFetch ?? fetch, msg).then(() => undefined);
  let ctx: { waitUntil(p: Promise<unknown>): void } | undefined;
  try {
    ctx = c?.executionCtx; // Hono throws when there is no execution context
  } catch {
    ctx = undefined;
  }
  if (ctx && typeof ctx.waitUntil === "function") ctx.waitUntil(p);
  else await p;
}

/** One push for one or more automation results: the first one leads, the others become extra lines. */
export function mergePushes(owner: string, items: CollectPush[]): PushMessage | null {
  if (!items.length) return null;
  const [first, ...rest] = items;
  const body = [first!.body, ...rest.map((r) => r.title)].join("\n");
  return { ownerId: owner, title: first!.title, body, data: { type: first!.type, route: first!.route }, androidGroup: "moma_bank" };
}

export function transferPush(owner: string, ev: Pick<BankEvent, "amount" | "bankName">, transferTxId?: string): PushMessage {
  const bank = ev.bankName.trim() || "Ngân hàng";
  return {
    ownerId: owner,
    title: "Chuyển giữa tài khoản của bạn",
    body: inline([formatVnd(Math.abs(ev.amount)), bank]),
    data: { type: "bank_tx", amount: String(ev.amount), route: transferTxId ? `/tx/${transferTxId}` : "/home", ...(transferTxId ? { tx_id: transferTxId } : {}) },
    androidGroup: "moma_bank",
  };
}

export async function resolveMoneyEvent(
  c: Context<any> | null,
  d: ResolverDeps,
  owner: string,
  txId: string | undefined,
  step: string,
  opts: { bank?: BankEvent; pre?: ClassifyResult | null; steps?: Partial<Steps>; now?: Date } = {},
): Promise<ResolveResult | null> {
  if (!txId) return null;
  const steps: Steps = { pair: true, collect: true, split: true, ...opts.steps };
  const out: ResolveResult = { pair: "SKIP", collect: "SKIP", split: "SKIP", txId, pushed: "none" };
  const pushes: CollectPush[] = [];
  const onPush = (p: CollectPush) => void pushes.push(p);
  const hookOpts = { onPush, ...(opts.now ? { now: opts.now } : {}) };

  // 1. pairing / same payment
  if (steps.pair) {
    try {
      const r = await tgOf(d).tryPair(owner, txId);
      out.pair = r.kind === "SAME_PAYMENT" ? `SAME_${r.status}` : r.status;
      if ((r.status === "AUTO" || r.status === "ABSORBED") && r.kind !== "SAME_PAYMENT") {
        // An own-account transfer: no spending, no debt, no split, nothing to classify.
        if (opts.bank) {
          await deliverPush(c, d, transferPush(owner, opts.bank, r.transfer_tx_id));
          out.pushed = "transfer";
        }
        return out;
      }
      if (r.kind === "SAME_PAYMENT" && r.status === "AUTO" && r.keep_tx_id) out.txId = r.keep_tx_id;
    } catch (e) {
      // same line as routes-transfers.ts pairAfterTx (dashboards / tests read it)
      console.log(JSON.stringify({ op: "transfer_pair", step, outcome: "error", code: e instanceof DomainError ? e.code : (e as Error)?.name ?? "Error" }));
      out.pair = "ERROR";
    }
  }
  // 2. debt settle (collectAfterTx never throws)
  if (steps.collect) out.collect = await collectAfterTx(d, owner, out.txId, step, hookOpts);
  // 3. recurring split (a settled debt is no bill)
  if (steps.split && out.collect !== "AUTO") out.split = await splitAfterTx(d, owner, out.txId, step, hookOpts);
  // 4. classification of a bank event (still unclear money gets its batched "chưa rõ loại" question there)
  if (opts.bank && out.collect !== "AUTO") {
    try {
      await classifyAfterIngest(c, d, owner, out.txId, opts.pre ?? null);
    } catch (e) {
      log(`${step}:classify`, e);
    }
  }
  // One push: the automation result when there is one, else the plain bank line.
  const merged = mergePushes(owner, pushes);
  if (merged) {
    await deliverPush(c, d, merged);
    out.pushed = "automation";
  } else if (opts.bank && d.cfg.onesignalRestKey) {
    await deliverPush(c, d, bankEventPush(owner, opts.bank, out.txId));
    out.pushed = "bank";
  }
  return out;
}

/** /v1/commands: the same resolver for a committed money command (typed, captured notification, assistant). */
export async function resolveAfterCommand(
  c: Context<any> | null,
  d: ResolverDeps,
  owner: string,
  command: { command_type: string; payload: unknown },
  result: Record<string, unknown>,
): Promise<ResolveResult | null> {
  // A repayment (or a whole debt) undone: money MoMa had booked as that repayment comes back as it arrived.
  if (["DEBT_PAYMENT_REVERSE", "DEBT_CANCEL"].includes(command.command_type)) {
    await collectAfterCommand(d, owner, command, result);
    return null;
  }
  const pairTx = pairableCommand(command, result);
  const collectTx = collectCandidate(command, result);
  const splitTx = splitCandidate(command, result);
  const txId = pairTx ?? collectTx ?? splitTx;
  if (!txId) return null;
  return resolveMoneyEvent(c, d, owner, txId, "command", { steps: { pair: Boolean(pairTx), collect: Boolean(collectTx), split: Boolean(splitTx) } });
}
