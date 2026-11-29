import { DEFAULT_ONESIGNAL_APP_ID, type Config } from "../../bootstrap/config";

export const ONESIGNAL_URL = "https://api.onesignal.com/notifications?c=push";
const TIMEOUT_MS = 5_000;

export interface PushMessage {
  /** OneSignal external_id = the owner's Supabase auth user id (the app calls OneSignal.login(userId)). */
  ownerId: string;
  title: string;
  body: string;
  data?: Record<string, unknown>;
  androidGroup?: string;
  /** The moment the sender acts for (a cron tick's scheduled time); quiet hours and the daily cap use it (AUTO-06). */
  at?: Date;
  /** Android/iOS action buttons (OneSignal `buttons`, max 3). The tapped button's id reaches the app's click listener. */
  buttons?: { id: string; text: string }[];
}

/**
 * Best effort: never throws. Returns true when OneSignal accepted the request.
 * Disabled (returns false, no request) when the REST key is not configured.
 */
export async function sendPush(
  cfg: Pick<Config, "onesignalAppId" | "onesignalRestKey"> & Partial<Pick<Config, "supabaseUrl" | "serviceRoleKey">>,
  fetchImpl: typeof fetch = fetch,
  msg: PushMessage,
): Promise<boolean> {
  if (!msg.ownerId) return false;
  // The in-app bell shows the same item (stored even when push delivery is off or fails).
  await saveToInbox(cfg, msg);
  if (!cfg.onesignalRestKey) return false;
  // AUTO-06: reminders and suggestions are capped per day and silent at night; money events always go out.
  if (!(await pushAllowed(cfg, msg))) return false;
  // OneSignal residual risk (audit 2026-11-29): identity verification is not available for the Flutter SDK, so a push
  // could reach a device that logged into the owner's external id. With "Ẩn số tiền" on, pushes carry no amounts,
  // merchants or memos; the in-app inbox (saved above, behind sign-in) keeps the full text.
  if (await hideAmounts(cfg, msg.ownerId)) msg = privatePush(msg);
  try {
    const res = await fetchImpl(ONESIGNAL_URL, {
      method: "POST",
      headers: { authorization: `Key ${cfg.onesignalRestKey}`, "content-type": "application/json" },
      body: JSON.stringify({
        app_id: cfg.onesignalAppId || DEFAULT_ONESIGNAL_APP_ID,
        target_channel: "push",
        include_aliases: { external_id: [msg.ownerId] },
        headings: { en: msg.title, vi: msg.title },
        contents: { en: msg.body, vi: msg.body },
        ...(msg.data ? { data: msg.data } : {}),
        ...(msg.androidGroup ? { android_group: msg.androidGroup } : {}),
        ...(msg.buttons?.length ? { buttons: msg.buttons.slice(0, 3).map((b) => ({ id: b.id, text: b.text })) } : {}),
      }),
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });
    if (!res.ok) {
      // Status only: the response body may echo ids, and the request carries the key.
      console.log(JSON.stringify({ op: "push.onesignal", outcome: "error", upstream_status: res.status }));
      return false;
    }
    return true;
  } catch (e) {
    console.log(JSON.stringify({ op: "push.onesignal", outcome: "error", err: (e as Error)?.name ?? "Error" }));
    return false;
  }
}

const SENSITIVE_DATA = new Set(["amount", "direction", "merchant", "content", "note", "counterparty", "who", "balance", "remaining"]);
const MONEY_RE = /[+-]?\d[\d.,]*\s*(?:đ|₫|k|tr|triệu|nghìn|ngàn)?/gi;

/** The lock-screen-safe version of a push: same route and type, no figures or third-party text. */
export function privatePush(msg: PushMessage): PushMessage {
  const data = msg.data ? Object.fromEntries(Object.entries(msg.data).filter(([k]) => !SENSITIVE_DATA.has(k))) : undefined;
  const title = msg.data?.type === "bank_tx" ? "Có giao dịch mới" : msg.title.replace(MONEY_RE, "•••");
  const { data: _d, ...rest } = msg;
  return { ...rest, title, body: "Mở MoMa để xem chi tiết.", ...(data ? { data } : {}) };
}

/** Push types about money that just moved or about safety: never capped, never held for the night (AUTO-06). */
export const URGENT_PUSH_TYPES: ReadonlySet<string> = new Set(["bank_tx", "collect", "split", "capacity", "ai_cost_anomaly", "security", "device"]);

export function isUrgentPush(msg: Pick<PushMessage, "data">): boolean {
  return URGENT_PUSH_TYPES.has(String(msg.data?.type ?? ""));
}

/** Daily cap + quiet hours (pf_push_allow, migration 031). Unknown -> allowed (never lose a push to an outage). */
async function pushAllowed(cfg: Partial<Pick<Config, "supabaseUrl" | "serviceRoleKey">>, msg: PushMessage): Promise<boolean> {
  if (isUrgentPush(msg) || !cfg.supabaseUrl || !cfg.serviceRoleKey) return true;
  try {
    const res = await fetch(`${cfg.supabaseUrl}/rest/v1/rpc/pf_push_allow`, {
      method: "POST",
      headers: { apikey: cfg.serviceRoleKey, authorization: `Bearer ${cfg.serviceRoleKey}`, "content-type": "application/json" },
      body: JSON.stringify({ p_owner: msg.ownerId, p_urgent: false, p_at: (msg.at ?? new Date()).toISOString() }),
      signal: AbortSignal.timeout(3_000),
    });
    if (!res.ok) return true;
    return (await res.json().catch(() => true)) !== false;
  } catch {
    return true;
  }
}

/** Owner's "Ẩn số tiền" for pushes (pf_push_pref, migration 026). Unknown -> false (previous behaviour). */
async function hideAmounts(cfg: Partial<Pick<Config, "supabaseUrl" | "serviceRoleKey">>, ownerId: string): Promise<boolean> {
  if (!cfg.supabaseUrl || !cfg.serviceRoleKey) return false;
  try {
    const res = await fetch(`${cfg.supabaseUrl}/rest/v1/rpc/pf_push_pref_get`, {
      method: "POST",
      headers: { apikey: cfg.serviceRoleKey, authorization: `Bearer ${cfg.serviceRoleKey}`, "content-type": "application/json" },
      body: JSON.stringify({ p_owner: ownerId }),
      signal: AbortSignal.timeout(3_000),
    });
    if (!res.ok) return false;
    const j = (await res.json().catch(() => null)) as { hide_amounts?: unknown } | null;
    return j?.hide_amounts === true;
  } catch {
    return false;
  }
}

/** Where a notification opens in the app; every pushed item carries one. */
export function routeFor(msg: PushMessage): string {
  const r = msg.data?.route;
  if (typeof r === "string" && r.startsWith("/")) return r;
  return "/notifications";
}

/** Stores the push in pf_notification (migration 012). Best effort: never throws, 3 s timeout. */
async function saveToInbox(
  cfg: Partial<Pick<Config, "supabaseUrl" | "serviceRoleKey">>,
  msg: PushMessage,
): Promise<void> {
  if (!cfg.supabaseUrl || !cfg.serviceRoleKey) return;
  try {
    const res = await fetch(`${cfg.supabaseUrl}/rest/v1/rpc/pf_notification_add`, {
      method: "POST",
      headers: {
        apikey: cfg.serviceRoleKey,
        authorization: `Bearer ${cfg.serviceRoleKey}`,
        "content-type": "application/json",
      },
      body: JSON.stringify({
        p_owner: msg.ownerId,
        p_type: String(msg.data?.type ?? "general"),
        p_title: msg.title,
        p_body: msg.body,
        p_data: { ...(msg.data ?? {}), route: routeFor(msg) },
      }),
      signal: AbortSignal.timeout(3_000),
    });
    if (!res.ok) console.log(JSON.stringify({ op: "push.inbox", outcome: "error", upstream_status: res.status }));
  } catch (e) {
    console.log(JSON.stringify({ op: "push.inbox", outcome: "error", err: (e as Error)?.name ?? "Error" }));
  }
}

/** 1500000 -> "1.500.000" (Vietnamese thousands separator). */
export function formatVnd(amount: number): string {
  const n = Math.round(Math.abs(amount));
  return String(n).replace(/\B(?=(\d{3})+(?!\d))/g, ".");
}

/** Notification for one applied bank event: "Tiền vào +1.500.000 đ" / "Tiền ra -200.000 đ". */
export function bankEventPush(
  ownerId: string,
  ev: { direction: "in" | "out"; amount: number; bankName: string; content: string },
  txId?: string,
): PushMessage {
  const isIn = ev.direction === "in";
  const title = `${isIn ? "Tiền vào +" : "Tiền ra -"}${formatVnd(ev.amount)} đ`;
  const content = ev.content.trim();
  const short = content.length > 80 ? `${content.slice(0, 79)}…` : content;
  const bank = ev.bankName.trim() || "Ngân hàng";
  const body = short ? `${bank} • ${short}` : bank;
  return {
    ownerId,
    title,
    body,
    data: {
      type: "bank_tx",
      direction: ev.direction,
      amount: String(ev.amount),
      ...(txId ? { tx_id: txId } : {}),
      // Tapping opens the recorded transaction (or the list when the id is unknown).
      route: txId ? `/tx/${txId}` : "/home",
    },
    androidGroup: "moma_bank",
  };
}
