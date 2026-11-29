# API: Bơ, the companion (D-036)

Contract for the MoMa and LiMa apps (and their home-screen widgets). Bơ is ONE bot shared by both apps, with one memory.
All routes are under `/v1/companion/*`, need the owner session + `x-device-id` like every route, and answer
`{ "data": ..., "meta": { "request_id" } }` or `{ "error": { "code", "message", "retryable", "request_id" } }`.

Common errors: `400 VALIDATION_FAILED` (unknown field, bad value, too long), `401 UNAUTHENTICATED`,
`403 IDENTITY_CONFLICT | DEVICE_REVOKED | OWNER_NOT_BOUND`, `404 NOT_FOUND`, `429 RATE_LIMITED` (header `Retry-After`),
`503 AI_UNAVAILABLE | DB_ERROR | TEMPORARY_FAILURE`.

Rate limits per owner: `GET` 60/min (`companion-read`), `POST /reply` + `PUT /settings` 60/min (`companion`),
`POST /chat` shares the AI budget (30/min, group `ai`).

---

## 1. The 12 companion states (`mood_state`)

Same names as `CompanionState` in `apps/lima/lib/ui/art` (draw them with the app's accent: sunrise for LiMa, emerald for MoMa).

| state | when the server sends it |
|---|---|
| `idle` | greeting at midday / evening, nothing special |
| `wave` | morning greeting |
| `thinking` | never from the server: the app shows it while waiting for `POST /chat` or the agent |
| `talking` | an informative line (next event, plan of the day, a place visited) |
| `celebrate` | all daily habits done; good mood logged |
| `sleepy` | quiet hours ("Khuya rồi nè.") |
| `concerned` | short sleep; spending ahead of pace |
| `curious` | a question ("Sáng nay bạn ăn gì?", a streak to keep) |
| `proud` | modest spending today, good sleep, habit checked, meal recorded |
| `supportive` | low mood, over budget (never scolding), crisis card |
| `listening` | evening mood check-in, vent mode |
| `offline` | never from `/now`: the app shows it when it has no network (and `/chat` uses it when AI is off in chat mode) |

---

## 2. GET /v1/companion/now?app=moma|lima

What Bơ says right now. Rules and templates only: **0 AI calls**. Response header `cache-control: private, max-age=60`.
`app` (default `moma`) only changes emphasis: MoMa leads with money and meals, LiMa with the day, habits, sleep, mood.

```json
{ "data": {
  "enabled": true,
  "date": "2026-11-29", "time": "08:10", "slot": "morning", "quiet": false,
  "rule": "meal_breakfast",
  "line": "Sáng nay bạn ăn gì?\nChạm một cái là mình ghi liền.",
  "lines": ["Sáng nay bạn ăn gì?", "Chạm một cái là mình ghi liền."],
  "mood_state": "curious",
  "quick_replies": [
    { "label": "Bánh mì 20.000 ₫", "action": { "type": "routine_record", "meal": "breakfast", "key": "banh mi" } },
    { "label": "Xôi 15.000 ₫", "action": { "type": "routine_record", "meal": "breakfast", "key": "xoi" } },
    { "label": "Không ghi bữa này", "action": { "type": "meal_skip", "meal": "breakfast" } }
  ]
} }
```

- `line` = `lines` joined with `\n`, one idea per line, already in the owner's formats (07:30, `1.020.000 ₫`, no "·").
  Render each line on its own row; never join with a separator.
- 2-3 `quick_replies`. A reply with `"confirm": true` must be confirmed by the owner before sending (see 3).
- `rule` is stable (`quiet`, `low_mood`, `short_sleep`, `good_sleep`, `over_budget`, `overpace`, `spent_modest`,
  `meal_breakfast|lunch|dinner`, `next_event`, `day_plan`, `habit_streak`, `habits_done`, `mood_ask`, `place_today`,
  `greet_morning|midday|night|evening`). The text changes from day to day but not between refreshes of the same day.
- `enabled: false` (owner turned Bơ off): hide the bubble; the rest is still filled.
- Inputs (each optional; a failing source is just skipped): quiet hours, meals logged + skipped, this month's budget vs
  spending, today's spending, today's LiMa events, habits + streaks, last night's sleep, today's mood, today's check-ins,
  learned routine answers (read only when a meal question is due).

**Widgets:** call `/now` on widget refresh (every 30 min is plenty; at most once a minute, the response is cacheable for
60 s). Show `mood_state` + `lines` (2-3 lines max) + up to 2 quick replies as buttons. A tap on a button sends
`POST /v1/companion/reply`; for `open` / `chat` / `vent` open the app on that screen instead. Keep the last response for
offline display and switch the state to `offline` when there is no network.

### Action types

| `action.type` | fields | who performs it |
|---|---|---|
| `open` | `screen`: `quick_entry` `budgets` `transactions` `schedule` `habits` `moments_new` `mood` `sleep`; optional `meal` | app (navigation) |
| `chat` | `prefill` (may be "") | app: open Bơ chat with the text prefilled |
| `vent` | none | app: open "Tâm sự" (vent mode) |
| `dismiss` | none | app (server only acknowledges) |
| `mood_log` | `mood` 1-5 | server: writes a mood row, source `WIDGET` |
| `meal_skip` | `meal` | server: "Không ghi bữa này" for today |
| `habit_check` | `habit_id` | server: +1 for today |
| `routine_record` | `meal`, `key` | server: records the learned expense (TX_CREATE, undoable) |

---

## 3. POST /v1/companion/reply

```json
{ "app": "moma", "action": { "type": "routine_record", "meal": "lunch", "key": "lau" }, "confirmed": false }
```

Writes need `x-device-id`. Answers:

```json
{ "data": { "applied": false, "client": false, "needs_confirm": true, "confirm_text": "Ghi Lẩu 350.000 ₫?", "line": "", "mood_state": "curious", "quick_replies": [] } }
```

Send again with `"confirmed": true` after the owner taps "Có" (routine answers above 200.000 ₫ always ask). Done:

```json
{ "data": { "applied": true, "client": false, "line": "Đã ghi Lẩu 350.000 ₫.\nNgon miệng nha!", "mood_state": "proud", "quick_replies": [],
  "recorded": [{ "tx_id": "…", "label": "Lẩu", "amount": 350000, "command_id": "…", "undo": { "ops": [{ "op": "REVERSE_TX", "tx_id": "…" }] } }] } }
```

Show a "Hoàn tác" snackbar with `recorded[].undo` → `POST /v1/ai/undo` (`step_command_id` = `command_id`). The same tap
twice records once. A `key` that is not a current option returns 404. `open`/`chat`/`vent`/`dismiss` answer
`{ "applied": false, "client": true, ... }`. A low `mood_log` (1-2) returns a `vent` quick reply.

---

## 4. POST /v1/companion/chat (Bơ chat and "Tâm sự")

```json
{ "app": "lima", "mode": "vent", "text": "Hôm nay mình mệt quá…", "screen": "journal",
  "history": [{ "role": "user", "text": "…" }, { "role": "bo", "text": "…" }] }
```

`mode`: `chat` (questions, small talk) or `vent` (Tâm sự). `text` ≤ 1.000 chars, `history` ≤ 6 turns × 300 chars (keep it
on the phone; the server stores no conversation). `screen` boosts the knowledge domain (`vehicle`, `budgets`, `sleep`…).

Normal answer (one DeepSeek call):

```json
{ "data": { "type": "reply", "reply": "Honda VN khuyên thay nhớt mỗi 6.000 km [vehicle.honda.oil_interval].",
  "mood_state": "talking", "ai": true, "summary_saved": false,
  "citations": [{ "id": "vehicle.honda.oil_interval", "title": "Chu kỳ thay dầu xe máy Honda (khuyến cáo chung)",
    "publisher": "Honda Việt Nam", "url": "https://www.honda.com.vn/cau-hoi-thuong-gap", "checked": "2026-11-29",
    "kind": "manufacturer", "confidence": "medium",
    "note": "Theo Honda VN. Cửa hàng thường khuyên thay sau 1.500 - 2.000 km. Khi bạn đã có lịch sử thay nhớt riêng, ưu tiên lịch sử đó." }] } }
```

- Replace each `[id]` in `reply` with a small source chip (tap → publisher, `checked` date, `note`, `caution`, open `url`).
  Only ids listed in `citations` can appear. `caution` (medical / legal / hotline) must be shown with the chip.
- `summary_saved: true` in vent mode = a ≤ 120-char summary was kept in Bơ's memory (visible and deletable in the
  memory list `GET /v1/ai/memory`, kind NOTE, key `tam su YYYY-MM-DD`). The raw text is never stored.
- AI off / `ai: false`: a fixed line (`listening` in vent mode, `offline` in chat mode).

**Crisis card.** When the text has distress / self-harm / abuse phrases the server answers WITHOUT calling the AI:

```json
{ "data": { "type": "crisis", "ai": false, "mood_state": "supportive", "reply": "Nghe bạn nói vậy, mình lo cho bạn lắm.\n…", "citations": [], "summary_saved": false,
  "crisis_card": { "type": "crisis_card", "category": "self_harm", "mood_state": "supportive", "title": "Mình ở đây với bạn",
    "lines": ["Nghe bạn nói vậy, mình lo cho bạn lắm.", "Bạn không phải một mình chịu chuyện này.", "Gọi hoặc nhắn cho một người bạn tin tưởng ngay bây giờ nhé."],
    "emergency": { "label": "Nguy hiểm ngay lúc này: gọi cấp cứu 115", "phone": "115" },
    "hotlines": [{ "id": "emotional.hotline.ngay_mai", "name": "Đường dây Ngày Mai", "phone": "0963061414", "display": "096 306 1414",
      "hours": "T4 đến CN, 13:00 - 20:30", "open_now": true, "scope": "Việt Nam",
      "source": { "publisher": "Find A Helpline", "url": "https://findahelpline.com/countries/vn", "checked": "2026-11-29" },
      "verify": "Nên gọi xác minh trước." }],
    "footer": "Mình là trợ lý, không thay được chuyên gia. Số điện thoại lấy từ danh bạ công khai, nên gọi xác minh." } } }
```

Render it as a fixed card (not a chat bubble): the 115 button first, then each hotline with a call button (`tel:` +
`phone`), `display`, `hours`, an "Đang mở" / "Ngoài giờ" badge from `open_now` (null = unknown), the source + check date
and `verify`. Never edit or paraphrase the text. The same card can come from the agent: `POST /v1/ai/agent` returns
`crisis_card` (with empty `actions`) when the owner's sentence triggers it.

---

## 5. Settings: GET / PUT /v1/companion/settings

```json
{ "enabled": true, "quiet_from": "23:00", "quiet_to": "07:00", "save_vent_summary": true }
```

PUT takes any subset (strict). `save_vent_summary: false` is the switch **"Không lưu tóm tắt tâm sự"**. The same section
appears as `companion` in `GET /v1/reminders/settings`.

## 6. GET /v1/companion/knowledge?q=…&app=…&screen=…

No AI. Top ≤ 5 facts for a phrase: `{ "pack_version", "facts": [{ ...citation, "text", "score" }] }`. Use it for a
"Bơ biết gì về…" sheet or to resolve chips offline.

## 7. Agent (`POST /v1/ai/agent`) changes

- Request: optional `screen` (as above). Persona is Bơ for both apps.
- Response: optional `citations` (same shape as above) and optional `crisis_card`. Old clients ignore both.
