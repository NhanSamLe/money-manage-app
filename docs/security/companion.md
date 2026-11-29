# Bơ (companion) — what is sent where (D-036)

Scope: `apps/api/src/modules/companion/*`, `modules/knowledge/*`, `entrypoints/routes-companion.ts`, the Bơ persona in
`modules/ai/agent.ts`, `packages/knowledge/`. Security is a release gate; this file is the data-flow record.

## Data flows

| Flow | Leaves the Worker? | Stored? | Logged? |
|---|---|---|---|
| `GET /v1/companion/now` (daily line, widgets) | No. Reads owner-scoped RPCs (reminders, budgets, dashboard, LiMa events/habits/health/mood/check-ins, routine options) in Supabase. **No AI call.** | No | No (only errors: code, never content) |
| `POST /v1/companion/reply` | No. Writes via existing owner-checked RPCs: mood row, meal skip, habit check, or `TX_CREATE` through `recordRoutine` (same idempotent command path as the push buttons). | The write itself | No |
| `POST /v1/companion/chat` **crisis** | **No.** Deterministic detector in the Worker; fixed card built from the bundled pack. AI is skipped. | No | One line: `{op:"companion.crisis", category, rule}`; never the text |
| `POST /v1/companion/chat` normal / vent | **Yes, to DeepSeek only**, for this one reply: fixed system prompt, fenced DATA (≤ 5 pack facts, ≤ 24 relevant memory lines, ≤ 6 history turns × 300 chars the app sends), and the owner's text alone in the last message. | Raw text: **never** (not in Postgres, KV, R2 or logs). Vent mode only: a ≤ 120-char summary as a memory NOTE (`tam su YYYY-MM-DD`, one per day, overwritten), **unless** `save_vent_summary=false` ("Không lưu tóm tắt tâm sự"), then nothing. | AI usage row (tokens, cost, feature `companion`); no content |
| `POST /v1/ai/agent` (Bơ in both apps) | Yes, DeepSeek, as before (audit M-01 fencing). Adds ≤ 5 pack facts (public, sourced text) to the fenced DATA. Crisis phrases never reach DeepSeek. | As before | As before |
| Knowledge pack | Bundled in the Worker (`src/knowledge/pack.generated.ts`). No network. | Git only | — |

DeepSeek: retention follows DeepSeek's API terms; the owner accepts this for chat replies (same as the existing assistant).
The vent text should be assumed visible to DeepSeek for that request.

## Controls

- **Crisis safety:** `detectCrisis` runs before any model call, on the owner's words only (photo OCR excluded). Fixed
  card: hotlines only from the pack (source URL + check date + "Nên gọi xác minh trước."), 115 for immediate danger,
  "Mình là trợ lý, không thay được chuyên gia". The model never writes crisis text. Tests: `test/unit/crisis.test.ts`
  (24 positive phrases with/without accents, 27 false positives: hyperbole "nóng muốn chết", "từ từ", sport diving,
  negations, films/news/prevention).
- **Prompt injection (M-01 kept):** pack facts, memory and history are inside `<<DỮ LIỆU>> … <<HẾT DỮ LIỆU>>`, every
  `<<` inside is rewritten, the owner's text travels alone last. System prompts are fixed strings (also keeps the
  DeepSeek prefix cache).
- **Grounding:** the model may cite only `[id]`s of facts given this turn; others are stripped server-side
  (`applyCitations`). No fact → "mình chưa chắc". No medical / legal / tax certainty beyond the facts; chips carry a fixed
  caution line. Shopping: item types and budget only, no links, referral codes or shop names (prompt rule + pack build
  rejects affiliate / tracking URLs).
- **Vent summary:** validated (`safeSummary`): ≤ 120 chars, no links / markup, no phone-like digit runs, rejected when it
  copies ≥ 6 consecutive words of the owner's text. Never returned to the app.
- **Quick replies:** strict zod union; `habit_id` must be a UUID; `routine_record` keys must match the owner's current
  learned options (the client cannot set an item or an amount); amounts > 200.000 ₫ need `confirmed=true`; writes need
  `x-device-id`; every RPC is owner-checked (`assert_owner`).
- **Rate limits:** `/companion/chat` in the AI group (30/min), other routes 60/min per owner. JSON bodies ≤ 64 KB, chat
  text ≤ 1.000 chars.
- **Untrusted display text:** event titles and place names are shown only (bounded, control characters removed), never
  acted on.
- **Pack integrity:** reviewed in Git (PR), validated by `packages/knowledge/scripts/build.mjs` (schema, unique ids,
  hotline review ≤ 3 months, no affiliate URLs) in CI and weekly (`knowledge-review.yml`, no third-party actions).

## Residual risks

- A determined user can phrase distress the rules miss; the vent prompt still tells the model to point to people and
  hotlines. Rules are reviewed when misses are reported.
- Hotline numbers come from a third-party directory (Find A Helpline); the owner must call them to verify before release
  (`review_by` 3 months).
- 115 is a fixed constant in `crisis.ts` (national emergency number, not from the pack).
