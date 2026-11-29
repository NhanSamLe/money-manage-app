import { afterEach, describe, expect, it, vi } from "vitest";
import type { Config } from "../../src/bootstrap/config";
import { buildApp } from "../../src/entrypoints/http";
import { MAX_AVATAR_BYTES, etagMatches, isAvatarUpload, type AvatarBucket } from "../../src/entrypoints/routes-profile-avatar";
import { ownerRateRule } from "../../src/entrypoints/security";
import type { SessionVerifier } from "../../src/modules/auth/verify-session";
import type { FinanceGateway } from "../../src/modules/ledger/ports";

const OWNER = "11111111-1111-4111-8111-111111111111";
const cfg: Config = { supabaseUrl: "https://db.test", publishableKey: "pk", serviceRoleKey: "sk", ownerEmail: "o@test", dbTimeoutMs: 1000 };
const headers = { authorization: "Bearer t", "x-device-id": "44444444-4444-4444-4444-444444444444" };
const JPEG = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3, 4, 5, 6, 7, 8]);
const PNG = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 0]);
const WEBP = new Uint8Array([0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50]);
const PATH = "/v1/profile/avatar";

function fakeBucket(opts: { head?: boolean } = {}) {
  const store = new Map<string, { bytes: Uint8Array; meta: Record<string, string> }>();
  const bucket: AvatarBucket & { store: typeof store } = {
    store,
    put: vi.fn(async (k: string, v: ArrayBuffer, o?: { customMetadata?: Record<string, string> }) => {
      store.set(k, { bytes: new Uint8Array(v), meta: o?.customMetadata ?? {} });
    }),
    get: vi.fn(async (k: string) => {
      const v = store.get(k);
      return v ? { body: new Response(v.bytes).body!, size: v.bytes.byteLength, customMetadata: v.meta } : null;
    }),
    delete: vi.fn(async (k: string) => {
      store.delete(k);
    }),
  };
  if (opts.head !== false) {
    bucket.head = vi.fn(async (k: string) => {
      const v = store.get(k);
      return v ? { size: v.bytes.byteLength, customMetadata: v.meta } : null;
    });
  }
  return bucket;
}

function makeApp(sessionUser = OWNER) {
  // Device and rate checks fail open in tests (no RPCs answered), as in the attachment tests.
  vi.stubGlobal("fetch", vi.fn(async () => new Response("{}", { status: 404 })));
  const gw = { getOwnerId: vi.fn(async () => OWNER) } as unknown as FinanceGateway;
  const verifier = { verify: vi.fn(async () => ({ userId: sessionUser, sessionId: "s" })) } as unknown as SessionVerifier;
  return buildApp(() => ({ cfg, gw, verifier }) as any);
}

afterEach(() => vi.unstubAllGlobals());

describe("profile avatar routes", () => {
  it("put -> get -> 304 -> replace -> delete, one R2 object per owner with the version in metadata", async () => {
    const bucket = fakeBucket();
    const app = makeApp();
    const env = { ATTACHMENTS: bucket } as never;

    expect((await app.request(PATH, { headers }, env)).status).toBe(404);
    const none = (await (await app.request(`${PATH}/meta`, { headers }, env)).json()) as any;
    expect(none.data).toBeNull();

    const up = await app.request(PATH, { method: "PUT", headers: { ...headers, "content-type": "image/jpeg" }, body: JPEG }, env);
    expect(up.status).toBe(200);
    const v1 = ((await up.json()) as any).data;
    expect(v1.version).toMatch(/^[0-9a-z]+-[0-9a-f]{8}$/);
    expect(typeof v1.updated_at).toBe("string");
    expect([...bucket.store.keys()]).toEqual([`avatars/${OWNER}`]);
    expect(bucket.store.get(`avatars/${OWNER}`)!.meta).toMatchObject({ version: v1.version, type: "image/jpeg" });

    const img = await app.request(PATH, { headers }, env);
    expect(img.status).toBe(200);
    expect(img.headers.get("etag")).toBe(`"${v1.version}"`);
    expect(img.headers.get("cache-control")).toBe("private, max-age=0");
    expect(img.headers.get("content-type")).toBe("image/jpeg");
    expect(new Uint8Array(await img.arrayBuffer())).toEqual(JPEG);

    const gets = vi.mocked(bucket.get).mock.calls.length;
    const same = await app.request(PATH, { headers: { ...headers, "if-none-match": `"${v1.version}"` } }, env);
    expect(same.status).toBe(304);
    expect(same.headers.get("etag")).toBe(`"${v1.version}"`);
    expect(bucket.get).toHaveBeenCalledTimes(gets); // the 304 was answered from a HEAD, no download

    const meta = (await (await app.request(`${PATH}/meta`, { headers }, env)).json()) as any;
    expect(meta.data).toMatchObject({ version: v1.version, content_type: "image/jpeg", size_bytes: JPEG.length });

    const up2 = await app.request(PATH, { method: "PUT", headers, body: PNG }, env);
    const v2 = ((await up2.json()) as any).data;
    expect(v2.version).not.toBe(v1.version);
    const changed = await app.request(PATH, { headers: { ...headers, "if-none-match": `"${v1.version}"` } }, env);
    expect(changed.status).toBe(200);
    expect(changed.headers.get("content-type")).toBe("image/png");
    expect(bucket.store.size).toBe(1);

    const del = await app.request(PATH, { method: "DELETE", headers }, env);
    expect(del.status).toBe(200);
    expect(((await del.json()) as any).data).toEqual({ deleted: true });
    expect(bucket.store.size).toBe(0);
    expect((await app.request(PATH, { headers }, env)).status).toBe(404);
    expect((await app.request(PATH, { headers: { ...headers, "if-none-match": `"${v2.version}"` } }, env)).status).toBe(404);
    // Deleting again is idempotent.
    expect((await app.request(PATH, { method: "DELETE", headers }, env)).status).toBe(200);
  });

  it("answers 304 without HEAD support too (falls back to GET)", async () => {
    const bucket = fakeBucket({ head: false });
    const app = makeApp();
    const env = { ATTACHMENTS: bucket } as never;
    const v = ((await (await app.request(PATH, { method: "PUT", headers, body: WEBP }, env)).json()) as any).data.version;
    expect((await app.request(PATH, { headers: { ...headers, "if-none-match": `W/"${v}"` } }, env)).status).toBe(304);
  });

  it("sniffs the real type and refuses non-images, empty and oversized bodies before touching R2", async () => {
    const bucket = fakeBucket();
    const app = makeApp();
    const env = { ATTACHMENTS: bucket } as never;
    const put = (body: BodyInit, extra: Record<string, string> = {}) =>
      app.request(PATH, { method: "PUT", headers: { ...headers, ...extra }, body }, env);

    const svg = await put(new TextEncoder().encode("<svg onload=alert(1)>"), { "content-type": "image/jpeg" });
    expect(svg.status).toBe(422);
    expect(((await svg.json()) as any).error.code).toBe("ATTACHMENT_TYPE");
    expect((await put(new Uint8Array(0))).status).toBe(400);

    const big = new Uint8Array(MAX_AVATAR_BYTES + 1);
    big.set(JPEG);
    const tooBig = await put(big, { "content-length": String(big.byteLength) });
    expect(tooBig.status).toBe(422);
    expect(((await tooBig.json()) as any).error.code).toBe("AVATAR_TOO_LARGE");
    // Streamed without content-length: still capped.
    const streamed = await put(big);
    expect(streamed.status).toBe(422);
    expect(bucket.put).not.toHaveBeenCalled();

    // A real 400 KB photo passes (above the 64 KiB JSON cap, below 512 KB).
    const photo = new Uint8Array(400 * 1024);
    photo.set(JPEG);
    expect((await put(photo, { "content-length": String(photo.byteLength) })).status).toBe(200);
  });

  it("requires the owner session, and reports storage unavailable when the bucket is not bound", async () => {
    const bucket = fakeBucket();
    const stranger = makeApp("99999999-9999-4999-8999-999999999999");
    const env = { ATTACHMENTS: bucket } as never;
    expect((await stranger.request(PATH, { method: "PUT", headers, body: JPEG }, env)).status).toBe(403);
    expect((await stranger.request(PATH, { headers }, env)).status).toBe(403);
    expect((await stranger.request(PATH, { method: "DELETE", headers }, env)).status).toBe(403);
    expect(bucket.put).not.toHaveBeenCalled();

    const app = makeApp();
    const unbound = await app.request(PATH, { method: "PUT", headers, body: JPEG }, {} as never);
    expect(unbound.status).toBe(503);
    expect(((await unbound.json()) as any).error.code).toBe("TEMPORARY_FAILURE");
  });

  it("only the PUT gets the 512 KB body exception; PUT and DELETE share the upload rate budget", () => {
    expect(isAvatarUpload("PUT", PATH)).toBe(true);
    expect(isAvatarUpload("GET", PATH)).toBe(false);
    expect(isAvatarUpload("PUT", `${PATH}/meta`)).toBe(false);
    expect(isAvatarUpload("PUT", "/v1/profile")).toBe(false);
    expect(ownerRateRule("PUT", PATH)?.group).toBe("upload");
    expect(ownerRateRule("DELETE", PATH)?.group).toBe("upload");
    expect(ownerRateRule("GET", PATH)).toBeNull();
  });

  it("matches If-None-Match forms", () => {
    expect(etagMatches('"a1"', "a1")).toBe(true);
    expect(etagMatches('W/"a1"', "a1")).toBe(true);
    expect(etagMatches('"x", "a1"', "a1")).toBe(true);
    expect(etagMatches("*", "a1")).toBe(true);
    expect(etagMatches('"a2"', "a1")).toBe(false);
    expect(etagMatches(undefined, "a1")).toBe(false);
  });
});
