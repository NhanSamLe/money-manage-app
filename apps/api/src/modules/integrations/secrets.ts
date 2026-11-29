// Envelope encryption for integration secrets at rest (the owner's secret iCal address). AES-256-GCM with a key held
// only in the Worker secret INTEGRATIONS_KEY (base64, 32 bytes); Postgres stores ciphertext + IV only. Secrets are
// never returned to the client after saving (only a masked hint) and never logged.

function b64ToBytes(b64: string): Uint8Array {
  const bin = atob(b64);
  return Uint8Array.from(bin, (c) => c.charCodeAt(0));
}

function bytesToB64(bytes: Uint8Array): string {
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s);
}

export class SecretsUnavailable extends Error {}

async function keyFrom(secretB64: string | undefined): Promise<CryptoKey> {
  if (!secretB64) throw new SecretsUnavailable("INTEGRATIONS_KEY missing");
  const raw = b64ToBytes(secretB64);
  if (raw.length !== 32) throw new SecretsUnavailable("INTEGRATIONS_KEY must be 32 bytes");
  return crypto.subtle.importKey("raw", raw, "AES-GCM", false, ["encrypt", "decrypt"]);
}

export async function sealSecret(plain: string, keyB64: string | undefined, aad: string): Promise<{ cipher: string; iv: string }> {
  const key = await keyFrom(keyB64);
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const ct = await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData: new TextEncoder().encode(aad) }, key, new TextEncoder().encode(plain));
  return { cipher: bytesToB64(new Uint8Array(ct)), iv: bytesToB64(iv) };
}

export async function openSecret(cipher: string, iv: string, keyB64: string | undefined, aad: string): Promise<string> {
  const key = await keyFrom(keyB64);
  const pt = await crypto.subtle.decrypt({ name: "AES-GCM", iv: b64ToBytes(iv), additionalData: new TextEncoder().encode(aad) }, key, b64ToBytes(cipher));
  return new TextDecoder().decode(pt);
}

/** "https://calendar.google.com/calendar/ical/...basic.ics" -> "calendar.google.com/…/basic.ics" */
export function maskUrl(u: string): string {
  try {
    const x = new URL(u);
    const last = x.pathname.split("/").filter(Boolean).pop() ?? "";
    return `${x.hostname}/…/${last.length > 12 ? `${last.slice(0, 4)}…${last.slice(-8)}` : last}`;
  } catch {
    return "…";
  }
}

/** Constant-time string comparison (both sides hashed first so lengths do not leak). */
export async function safeEqual(a: string, b: string): Promise<boolean> {
  const [ha, hb] = await Promise.all([a, b].map((s) => crypto.subtle.digest("SHA-256", new TextEncoder().encode(s))));
  const x = new Uint8Array(ha!);
  const y = new Uint8Array(hb!);
  let diff = 0;
  for (let i = 0; i < x.length; i++) diff |= x[i]! ^ y[i]!;
  return diff === 0;
}

export async function sha256Hex(s: string): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

export function randomToken(bytes = 24): string {
  return bytesToB64(crypto.getRandomValues(new Uint8Array(bytes))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}
