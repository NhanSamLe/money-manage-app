# API: LiMa memories (D-035, migration 032)

Contract for the LiMa app: places visited, the memory timeline, moments, and month / quarter / year summaries with
comparison. All routes are under `/v1/life/*` (the app's `api.get/post/put/delete` already prefix `/v1`), need the
owner session + `x-device-id` like every LiMa route, and answer `{ "data": ..., "meta": { "request_id" } }` or
`{ "error": { "code", "message", "retryable", "request_id" } }`.

Common errors: `400 VALIDATION_FAILED` (bad / unknown field, too large, bad date), `401 UNAUTHENTICATED`,
`403 IDENTITY_CONFLICT | DEVICE_REVOKED | OWNER_NOT_BOUND`, `404 NOT_FOUND`, `409 VERSION_CONFLICT`,
`429 RATE_LIMITED` (header `Retry-After`), `503 DB_ERROR | TEMPORARY_FAILURE`. JSON bodies are capped at 64 KB.

Money is a decimal string of whole đồng (`"85000"`); format it with the app's money formatter (`85.000 ₫`).
Dates are Vietnam local `YYYY-MM-DD`; instants are ISO 8601.

---

## 1. Moments: privacy model (read this first)

- A moment is **end-to-end encrypted on the phone with the journal data key** (same key and envelope as the private
  journal, `GET /v1/life/journal/key`). Put **everything personal inside the ciphertext**: title, text, tags, mood,
  people, and the **local photo ids**. Suggested sealed JSON (client-side only, the server never parses it):
  `{"v":1,"title":"Ăn phở với mẹ","text":"...","tags":["gia đình"],"photos":["<local file id>", ...]}`.
  Tags: keep the client rule ≤ 5 tags, ≤ 20 characters each; they are inside the ciphertext, so the server cannot
  filter by tag (filter after decrypting).
- **Photos are NEVER uploaded** (owner decision, D-035). No upload route exists for moments; do not use the journal
  photo upload for moments. Photos stay in LiMa's private app storage on the phone. The server does not know a photo
  exists.
- **Backup is manual and local**: "Sao lưu" exports one encrypted file (moments + their photos, sealed with a key the
  owner chooses, e.g. derived from a backup passcode with Argon2id like the vault export) that the owner saves wherever
  they want; "Khôi phục" imports that file on a new phone (photos back into app storage, moments re-sent with their
  ids, so the import is idempotent). The server only ever keeps the ciphertext rows.
- Clear metadata on the server: `day` (coarse local day for the timeline), optional `at`, optional `place_id`.
  Anything else (a `text`, `title`, `tags`, `photo_keys`, `photos` field...) is refused with 400.

### POST /v1/life/moments — create or edit

```json
{ "id": "6f1c...-uuid made by the app", "day": "2026-11-29", "at": "2026-11-29T05:30:00.000Z",
  "place_id": "b2e0...-uuid or null", "ciphertext": "base64(nonce || sealed json)", "alg": "AES-256-GCM",
  "key_version": 1, "expected_version": 1 }
```

- `ciphertext`: base64 / base64url, 24 - 32.768 characters. `alg`: `AES-256-GCM` (default) or `XCHACHA20-POLY1305`.
- `day` ≤ tomorrow; `at` must fall within ±1 day of `day`; `place_id` must be one of the owner's places.
- New id → `201`, `created: true`. Re-sending the same create (same ciphertext + day, no `expected_version`) → `200`
  with the stored row (safe offline retry). Editing an existing moment **requires** `expected_version`; a stale or
  missing version → `409 VERSION_CONFLICT` (reload, re-apply, send again).

Response:
```json
{ "data": { "id": "6f1c...", "day": "2026-11-29", "at": "2026-11-29T05:30:00+00:00", "place_id": "b2e0...",
  "place": { "id": "b2e0...", "name": "Phở Thìn", "kind": "FOOD" }, "ciphertext": "...", "alg": "AES-256-GCM",
  "key_version": 1, "version": 1, "created_at": "...", "updated_at": "...", "created": true } }
```

### GET /v1/life/moments?from=YYYY-MM-DD&to=YYYY-MM-DD
Range ≤ 400 days. Newest first. Array of the moment object above (without `created`).

### GET /v1/life/moments/:id — one moment (404 when missing).

### DELETE /v1/life/moments/:id?expected_version=2
`expected_version` optional; when given and stale → 409. Response `{ "deleted": true | false }`. Delete the local
photos of the moment on the phone yourself.

---

## 2. Places

Places are created **automatically**; the app never creates one directly.
- From every check-in (`POST /v1/life/checkins`, including geofence enters which become check-ins): same normalized
  name (accents / case ignored) within ~150 m = the same place; otherwise a new place. A check-in without a name joins
  the nearest place within ~80 m, if any. A chain (two "Highlands Coffee" far apart) gives two places.
- From MoMa spending: an expense within ±60 minutes of a check-in is linked to that place when the merchant name
  matches the place (or the expense has no merchant and the place is not Nhà / Nơi làm / Trường). A merchant seen once
  is remembered (`merchants`), so later payments there count as a visit even without a check-in.
- Kind is guessed from the check-in type (geofence kind, OSM type) or the name (`FOOD`, `CAFE`, `SHOP`, `WORK`,
  `SCHOOL`, `HOME`, `TRAVEL`, `OTHER`); the owner can change it (then it never changes automatically).
- `visit_count` = number of distinct days visited. Coordinates are rounded to 3 decimals (~100 m), always.
- Place names come from OSM / notifications / merchants: show them as plain text, never as links or actions.

Place object:
```json
{ "id": "b2e0...", "name": "Phở Thìn", "kind": "FOOD", "lat": 21.019, "lon": 105.851, "source": "CHECKIN",
  "starred": false, "hidden": false, "first_visit": "2026-11-25", "last_visit": "2026-11-29", "visit_count": 4,
  "total_spent": "85000", "version": 3, "updated_at": "..." }
```

### GET /v1/life/places
Query (all optional): `kind`, `q` (search, accent-insensitive), `from` + `to` (both or neither, ≤ 3.700 days: only
places visited in that range; `visits` / `spent` are then counted inside the range, by exact day), `sort` =
`visits` (default) | `last` | `spent` | `name`, `include_hidden=true`, `limit` 1-100 (default 50), `offset` ≤ 5.000.
Starred places come first. Each call first runs a small bounded sync (new check-ins / payments), so the list is
current.

```json
{ "data": { "items": [ { "...place": "...", "visits": 4, "spent": "85000" } ], "total": 12, "limit": 50, "offset": 0 } }
```

### GET /v1/life/places/:id — detail
Place object plus:
```json
{ "months": [ { "month": "2026-11", "visits": 3, "days": [25, 28, 29] } ],
  "checkins": [ { "id": "...", "at": "...", "note": null } ],
  "spending": { "count": 2, "by_month": [ { "month": "2026-11", "amount": "115000" } ],
                "recent": [ { "tx_id": "...", "amount": "55000", "at": "...", "merchant": "HIGHLANDS COFFEE", "how": "CHECKIN" } ] },
  "merchants": [ "highlands coffee" ] }
```
`months` survive check-in retention (check-ins themselves are deleted after 2 years; `checkins` shows the last 50).

### POST /v1/life/places/:id — edit (POST, the LiMa client has no PATCH)
```json
{ "name": "Phở Thìn Hàng Bông", "kind": "FOOD", "starred": true, "hidden": false, "add_merchant": "PHO THIN HB",
  "expected_version": 3 }
```
At least one field besides `expected_version`. `name` 1-160, `add_merchant` 2-80 (links that merchant's MoMa
payments to this place, including unlinked ones from the last 2 years). Renaming keeps the old name as an alias so
later check-ins with the map's old name still land here. Stale `expected_version` → 409. Returns the place object.

### POST /v1/life/places/:id/merge — `{ "into": "<other place id>" }`
Moves visit days, linked spending, check-ins, moments and aliases of `:id` into `into`, then removes `:id`.
`into == :id` → 400; unknown id → 404. Returns the merged place.

### DELETE /v1/life/places/:id → `{ "deleted": true }`
Removes the place, its visit days and spending links. **Check-ins and moments are kept** (their place is cleared) and
the place is not re-created from those check-ins. Use `hidden: true` instead to just hide it from lists.

### POST /v1/life/places/sync
Manual sync (same as the one in the list); returns counters `{ checkins, geofence, tx_scanned, tx_linked, more }`.

---

## 3. Timeline

### GET /v1/life/timeline?from=YYYY-MM-DD&to=YYYY-MM-DD&cursor=YYYY-MM-DD&limit=14
Range ≤ 400 days, `limit` 1-31 days per page (default 14). Days newest first; only days with something to show.
Next page: pass `next_cursor` as `cursor` (null = no more).

```json
{ "data": { "days": [ { "day": "2026-11-29", "items": [
    { "type": "CHECKIN", "id": "...", "at": "...", "place_name": "Phở Thìn", "note": null,
      "place": { "id": "...", "name": "Phở Thìn", "kind": "FOOD", "hidden": false } },
    { "type": "MOMENT", "id": "...", "day": "2026-11-29", "at": "...", "place": { "...": "..." }, "ciphertext": "...",
      "alg": "AES-256-GCM", "key_version": 1, "version": 2 },
    { "type": "SPEND", "tx_id": "...", "amount": "250000", "at": "...", "merchant": "Siêu thị", "place": null },
    { "type": "NEW_PLACE", "place": { "id": "...", "name": "Công viên Thống Nhất", "kind": "OTHER" } },
    { "type": "STEPS_RECORD", "steps": 12000 },
    { "type": "LONG_SLEEP", "sleep_min": 540 },
    { "type": "HABIT_STREAK", "habit_id": "...", "name": "Đọc sách", "streak": 30 },
    { "type": "MOOD", "avg": 4.0, "n": 1 },
    { "type": "JOURNAL", "id": "...", "version": 1 }
  ] } ], "next_cursor": "2026-11-26" } }
```
Rules: `SPEND` = the day's largest expense if ≥ 100.000 ₫; `STEPS_RECORD` = ≥ 8.000 steps and more than any day of the
previous 90; `LONG_SLEEP` = ≥ 8 giờ 30 phút; `HABIT_STREAK` at 7, 14, 21, 30, 50, 100, 150, 200, 365, 500, 730, 1000
days; `JOURNAL` is a reference only (open it with the journal API). Items within a day are ordered by time; items without
a time come last. `MOMENT` items carry the ciphertext: decrypt on the phone.

---

## 4. Summaries and comparison (rules, no AI)

Period codes: `YEAR` = `2026`; `QUARTER` = `2026-Q4` (or any month of it, `2026-11`); `MONTH` = `2026-11`.

Stats object (`null` for a metric = **chưa có dữ liệu**; never show 0 for null):
```json
{ "kind": "YEAR", "start": "2025-01-01", "end": "2025-12-31", "has_data": true,
  "places": { "visited": 40, "new": 34, "top": [ { "place_id": "...", "name": "Phở Thìn", "kind": "FOOD", "visits": 12 } ] },
  "moments": 10, "checkins": 300,
  "money": { "expense": "120500000", "income": "200000000", "savings_rate": 39.8,
             "top_categories": [ { "name": "Ăn uống", "amount": "40000000" } ] },
  "sleep": { "avg_min": 430, "days": 300, "sum": 129000 }, "steps": { "avg": 6500, "days": 300, "sum": 1950000 },
  "mood": { "avg": 3.8, "n": 200, "sum": 760 }, "focus": { "minutes": 1250, "sessions": 50 },
  "habits": { "done": 200, "due": 300, "pct": 67 },
  "usage": { "avg_min_per_day": 190, "days": 300, "sum": 57000, "late_night_min": 3000, "late_night_avg": 10 } }
```
`money` follows the MoMa ledger rules (unclassified money counts, transfers / debt principal / adjustments do not).
`habits` counts daily habits only. `focus` / `habits` / `usage` / `checkins` become null for old periods whose raw rows
may already be trimmed and that were never summarized; summarized periods keep them forever.

Status of a period: `STORED` (closed, summary kept), `COMPUTED` (closed, computed now from durable data), `LIVE`
(current period, computed on demand, not stored), `NO_DATA` (nothing at all: show "chưa có dữ liệu"), `FUTURE`.

### GET /v1/life/summary?kind=YEAR&period=2025
`period` optional (default: current). Returns `{ kind, start, status, stats, narrative, narrative_at, computed_at,
period: "2025", label: "Năm 2025", lines: ["Đến 40 nơi khác nhau, 34 nơi mới", ...] }`.

### GET /v1/life/summaries?kind=MONTH&from=2025-01&to=2026-11
Stored summaries (closed periods) newest first, ≤ 120: `[{ kind, start, stats, narrative, computed_at }]` (charts).

### GET /v1/life/compare?kind=YEAR&period=2026&with=1,2,3,4,5,6
`with` (default `1`): up to 10 comma-separated tokens; a number 1-30 = that many years back (same month / quarter),
or an explicit code of the same kind (`2023`, `2023-Q2`, `2023-05`). Duplicates and the base itself are dropped.

```json
{ "data": { "kind": "YEAR",
  "base": { "period": "2026", "label": "Năm 2026", "start": "2026-01-01", "status": "LIVE", "stats": { "...": "..." }, "narrative": null },
  "periods": [
    { "period": "2025", "label": "Năm 2025", "years_back": 1, "status": "STORED", "stats": { "...": "..." },
      "deltas": { "places_new": 12, "expense": -3000000, "sleep_avg_min": 30, "...": null },
      "insights": [ "Đi 34 nơi mới, nhiều hơn năm 2025 là 12 nơi",
                    "Chi tiêu 120.500.000 ₫, ít hơn năm 2025 là 3.000.000 ₫ (giảm 2%)" ] },
    { "period": "2024", "label": "Năm 2024", "years_back": 2, "status": "NO_DATA", "stats": { "...": "..." },
      "deltas": null, "insights": [ "Năm 2024: chưa có dữ liệu" ] } ],
  "insights": [ "...all lines in order..." ] } }
```
`deltas` = base minus that period for: `places_visited, places_new, checkins, moments, expense, income, savings_rate,
sleep_avg_min, steps_avg, mood_avg, focus_minutes, habit_pct, usage_avg_min, late_night_avg` (null when either side is
unknown). Insight lines are ready to show (one fact per line, money already formatted).

### POST /v1/life/recap — optional AI narrative
Body `{ "kind": "YEAR", "period": "2025", "with": "1" }` (`period`, `with` optional). Rate limited (AI group 30/min +
LiMa AI 60/hour, then 429). Sends only aggregated numbers and top place / category names (no moments, no ids, no
coordinates) to the AI, cost tag `life_recap`. Without AI (or if it fails) the narrative is the rule lines.

```json
{ "data": { "kind": "YEAR", "period": "2025", "label": "Năm 2025", "narrative": "3 đến 5 câu ...", "ai": true,
  "saved": true, "lines": [ "..." ], "compare": { "...same as GET /compare..." } } }
```
`saved` = the narrative was stored on a closed period (shown again in `summary.narrative`).

---

## 5. Assistant (shared chat, LiMa context)

New read-only LIFE ops answered by the server (no confirmation, nothing is executed). The action arrives as
`{ "type": "ANSWER", "what": "PLACES" | "TIMELINE" | "RECAP" | "COMPARE", "params": {...}, "data": ... }`:
- `PLACES` → `data` = the places list response (top 10).
- `TIMELINE` → `data` = a timeline page (≤ 7 days).
- `RECAP` → `data` = the `GET /summary` response.
- `COMPARE` → `data` = the `GET /compare` response (e.g. "so sánh năm nay với 3 năm trước" → `with: "3"`).
`data` is null when the lookup failed; show a short "Chưa tra được, thử lại sau" card.
