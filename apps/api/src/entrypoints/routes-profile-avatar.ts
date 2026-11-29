import type { Context, Hono } from "hono";
import { DomainError } from "../shared/errors";
import { sniffImage } from "./routes-attachments";

// The owner's profile photo, shared by MoMa and LiMa (one account, two apps). One object per owner in R2 at
// `avatars/<ownerId>`; the version lives in the object's custom metadata, so there is no SQL. Never public: every
// read goes through the owner-authenticated API. Bytes are never logged.

/** The subset of the Workers R2 binding used here (keeps tests free of the Workers runtime). */
export interface AvatarBucket {
  put(
    key: string,
    value: ArrayBuffer,
    options?: { httpMetadata?: { contentType?: string }; customMetadata?: Record<string, string> },
  ): Promise<unknown>;
  get(key: string): Promise<{ body: ReadableStream; size: number; customMetadata?: Record<string, string>; uploaded?: Date } | null>;
  head?(key: string): Promise<{ size: number; customMetadata?: Record<string, string>; uploaded?: Date } | null>;
  delete(key: string): Promise<void>;
}

/** The phone sends a 512 x 512 JPEG at about q85 (30-120 KB); 512 KB leaves room for a PNG or WebP. */
export const MAX_AVATAR_BYTES = 512 * 1024;
export const AVATAR_PATH = "/v1/profile/avatar";

/** PUT /v1/profile/avatar carries a raw picture: the body limit for it is MAX_AVATAR_BYTES (http.ts). */
export function isAvatarUpload(method: string, path: string): boolean {
  return method === "PUT" && (path === AVATAR_PATH || path === `${AVATAR_PATH}/`);
}

export const avatarKey = (owner: string) => `avatars/${owner}`;

/** A new opaque version per upload: time-ordered (base 36 ms) plus a random tail, safe inside an ETag. */
export function newAvatarVersion(now = Date.now()): string {
  const rnd = crypto.getRandomValues(new Uint8Array(4));
  return `${now.toString(36)}-${[...rnd].map((b) => b.toString(16).padStart(2, "0")).join("")}`;
}

/** True when an If-None-Match header names this version (`"v"`, `W/"v"`, a list, or `*`). */
export function etagMatches(header: string | undefined, version: string): boolean {
  if (!header) return false;
  return header.split(",").some((t) => {
    const s = t.trim();
    return s === "*" || s.replace(/^W\//, "").replace(/^"|"$/g, "") === version;
  });
}

function ok(c: Context<any>, data: unknown, status = 200) {
  return c.json({ data, meta: { request_id: (c as any).get("rid") } }, status as any);
}

type Meta = { version: string; updated_at: string; type: string; size: number };
function metaOf(o: { size: number; customMetadata?: Record<string, string>; uploaded?: Date }): Meta | null {
  const v = o.customMetadata?.version;
  if (!v) return null;
  return {
    version: v,
    updated_at: o.customMetadata?.updated_at ?? (o.uploaded ?? new Date(0)).toISOString(),
    type: o.customMetadata?.type ?? "image/jpeg",
    size: o.size,
  };
}

export function registerProfileAvatarRoutes(
  app: Hono<any>,
  getBucket: (env: any) => AvatarBucket | undefined,
  auth: (c: Context<any>, next: () => Promise<void>) => Promise<unknown>,
) {
  const bucketOf = (c: Context<any>): AvatarBucket => {
    const b = getBucket(c.env);
    if (!b) throw new DomainError("STORAGE_UNAVAILABLE");
    return b;
  };
  const owner = (c: Context<any>) => (c as any).get("owner") as string;
  const r2 = async <T>(op: string, f: () => Promise<T>): Promise<T> => {
    try {
      return await f();
    } catch (e) {
      console.log(JSON.stringify({ op, error: String(e).slice(0, 200) }));
      throw new DomainError("STORAGE_UNAVAILABLE");
    }
  };

  // Body = the raw picture (already squared and compressed on the phone). Replaces any earlier photo.
  app.put(AVATAR_PATH, auth, async (c) => {
    const declared = Number(c.req.header("content-length") ?? "0");
    if (declared > MAX_AVATAR_BYTES) throw new DomainError("AVATAR_TOO_LARGE");
    const buf = await c.req.arrayBuffer();
    if (buf.byteLength === 0) throw new DomainError("VALIDATION_FAILED");
    if (buf.byteLength > MAX_AVATAR_BYTES) throw new DomainError("AVATAR_TOO_LARGE");
    const type = sniffImage(new Uint8Array(buf, 0, Math.min(16, buf.byteLength)));
    if (!type) throw new DomainError("ATTACHMENT_TYPE");
    const version = newAvatarVersion();
    const updated_at = new Date().toISOString();
    const bucket = bucketOf(c);
    await r2("r2_avatar_put_failed", () =>
      bucket.put(avatarKey(owner(c)), buf, { httpMetadata: { contentType: type }, customMetadata: { version, type, updated_at } }),
    );
    return ok(c, { version, updated_at });
  });

  app.get(AVATAR_PATH, auth, async (c) => {
    const bucket = bucketOf(c);
    const key = avatarKey(owner(c));
    const ifNone = c.req.header("if-none-match");
    // Conditional read: a HEAD first, so an unchanged photo costs no download.
    if (ifNone && bucket.head) {
      const h = await r2("r2_avatar_head_failed", () => bucket.head!(key));
      const m = h ? metaOf(h) : null;
      if (!m) throw new DomainError("NOT_FOUND");
      if (etagMatches(ifNone, m.version)) return notModified(m.version);
    }
    const obj = await r2("r2_avatar_get_failed", () => bucket.get(key));
    const m = obj ? metaOf(obj) : null;
    if (!obj || !m) throw new DomainError("NOT_FOUND");
    if (etagMatches(ifNone, m.version)) {
      await obj.body.cancel().catch(() => undefined);
      return notModified(m.version);
    }
    return new Response(obj.body, {
      headers: {
        "content-type": m.type,
        "content-length": String(obj.size),
        etag: `"${m.version}"`,
        "x-avatar-updated-at": m.updated_at,
        // Private to the owner; always revalidated (the photo can change from the other app).
        "cache-control": "private, max-age=0",
      },
    });
  });

  // Version only (no bytes): `null` when the owner has no photo on the server.
  app.get(`${AVATAR_PATH}/meta`, auth, async (c) => {
    const bucket = bucketOf(c);
    const key = avatarKey(owner(c));
    let m: Meta | null;
    if (bucket.head) {
      const h = await r2("r2_avatar_head_failed", () => bucket.head!(key));
      m = h ? metaOf(h) : null;
    } else {
      const o = await r2("r2_avatar_get_failed", () => bucket.get(key));
      m = o ? metaOf(o) : null;
      await o?.body.cancel().catch(() => undefined);
    }
    return ok(c, m ? { version: m.version, updated_at: m.updated_at, content_type: m.type, size_bytes: m.size } : null);
  });

  // Idempotent: removing a photo that is not there still answers deleted.
  app.delete(AVATAR_PATH, auth, async (c) => {
    const bucket = bucketOf(c);
    await r2("r2_avatar_delete_failed", () => bucket.delete(avatarKey(owner(c))));
    return ok(c, { deleted: true });
  });
}

function notModified(version: string) {
  return new Response(null, { status: 304, headers: { etag: `"${version}"`, "cache-control": "private, max-age=0" } });
}
