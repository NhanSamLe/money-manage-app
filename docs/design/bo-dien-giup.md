# "Bơ điền giúp": AI-assisted forms (MoMa + LiMa)

Owner request (29/11/2026): every page and every function gets help from Bơ; no form is filled from scratch.

Status:
- API `POST /v1/ai/fill`: done (`apps/api/src/entrypoints/routes-ai-fill.ts`, `apps/api/src/modules/ai/fill.ts`).
- MoMa: done (`apps/android/lib/core/bo/`, wired into the forms listed in section 5).
- LiMa: done (`apps/lima/lib/core/bo/`, wired into the screens marked in section 6.1; tests in `apps/lima/test/bo_fill_test.dart`).

## 1. The three layers

| Layer | What the owner sees | Source | Offline |
|---|---|---|---|
| 1. Smart defaults | The form opens already filled: account, time, usual amount, due date, activity kind... Each filled field has a small "Bơ đoán" tag; its ⓘ explains why. | The owner's own history, rules only | Yes |
| 2. One sentence | A "Bơ điền giúp" bar at the top: type or say one sentence, Bơ fills the form. | Rules on the phone first; `POST /v1/ai/fill` only when the rules are unsure and there is a network | Rules: yes. AI: online only |
| 3. One-tap chips | 3 to 5 chips under the important fields: recent people, places, amounts, times, names. A camera button where a photo can fill the form. | History + fixed common values; photos use on-device OCR | Yes |

Rules that hold on every form:
- Bơ never saves. The owner reviews and taps the form's own Lưu button. Money, debts and events are never created from parsed text without that tap.
- A field the owner edits is theirs: its "Bơ đoán" tag disappears and later guesses never overwrite it, unless the owner sends a new sentence.
- When Bơ is unsure (confidence below 0.75), the field gets an amber frame, a "Bơ đoán, xem lại" tag, and "Hay là" chips with one-tap alternatives.
- The questions the server returns (at most 2, for example "Bạn trả bằng tài khoản nào?") are shown under the bar. They are hints, not dialogs.

## 2. Component spec

MoMa reference implementation: `apps/android/lib/core/bo/bo_assist.dart`. LiMa should rebuild the same parts with LiMa tokens (`LimaSpace`, `LimaType`, `context.lima`) and LiMa inputs (`LimaTextField`, `LimaSelect`, `LimaButton`). Do not import MoMa code into LiMa.

### 2.1 `BoSentenceBar`
- Placement: first element of the form, above every field. Card with `tintSoft` background, radius 20, padding 12.
- Label: "Bơ điền giúp", with a "?" that opens the standard info dialog. The dialog text has 3 lines: what the bar does, one example sentence for this form ("Ví dụ: …"), and "Bơ không tự lưu". Examples go only in this dialog, never in placeholders.
- Text field placeholder: "Nhập hoặc nói". Max 300 characters. Submit with the keyboard's done key or the arrow button.
- Mic button: the existing voice flow (permission rationale sheet, Vietnamese recognizer, auto-stop after 1.5 s of silence). The final words fill the field and submit.
- Mic tooltip: "Nói thay vì gõ". The ⓘ dialog says what the mic does, plus the camera (`photo: true`) and any form-specific line (`extraHelp`).
- Camera button (optional, `photo: true`): picks a photo, reads its text on the phone (ML Kit), then fills from rules only (`boFillFromReceipt`). The photo text never goes to the AI and never triggers anything.
- While working: a 2 px progress line. After the fill, one summary line: "Bơ đã điền 4 ô. Kiểm tra rồi bấm Lưu." or "… 1 ô cần bạn xem lại …". If nothing was understood: "Bơ chưa hiểu câu này. Bạn nói rõ hơn hoặc nhập từng ô nhé."
- API: `form`, `onFill(fill, form, {fromPhoto})`, optional `formFor(text)` to choose the form from the words (for example, "lương 20tr" on the expense tab becomes an income), optional `onSentence(text, context)` to run a second form's rules (for example, people for a split rule), optional `context()`.

### 2.2 `BoMarks` (state)
A `ChangeNotifier` map `field -> BoMark(reason, confidence, alternatives)`.
- Call `guess(field, reason, confidence, alternatives)` when Bơ fills a field.
- Call `clear(field)` whenever the owner edits that field (onChanged, picker change, chip tap).
- Dispose it with the form.

### 2.3 `BoField` + `BoGuessTag`
`BoField(marks, field, child, onAlternative)` wraps any input:
- no mark: the child as is;
- mark: a small tag above it, right-aligned. The tag reads "✨ Bơ đoán ⓘ", or "Bơ đoán, xem lại" in warn colours when unsure. Tapping it opens the info dialog with the reason ("Tài khoản bạn hay dùng vào giờ này", "Bơ hiểu từ câu bạn vừa nói (có AI hỗ trợ).");
- unsure mark: an amber 1.4 px frame around the child, and "Hay là" chips with the alternatives.

### 2.4 `BoChips`
A `Wrap` with spacing 8, `ActionChip`s in compact density, an optional muted label first, at most 5 chips, and the currently selected value hidden. Chip labels follow the owner's UI rules: money "1.020.000 ₫", time "07:30", dates "dd/MM/yyyy", one fact per chip, and no "·".

### 2.5 Service
`BoFillService.fill(form, text, ctx)`:
1. Run the phone rules first (`boFillRules`). Returning the rules' result is enough when every required field is present with confidence ≥ 0.75, and the "AI helps" fields (category) are filled or there is nothing to pick from.
2. Otherwise `POST /v1/ai/fill {form, text, context}`. On any error (offline, 429, 503), keep the rules' result.
3. Keep only ids the phone knows (accounts, categories) from the server answer.

Context sent: today, the owner's accounts, categories, contacts, merchants and places. Names only, no balances, no account numbers. Never journal text, vault items, moments or any end-to-end encrypted content.

## 3. API contract: `POST /v1/ai/fill`

Request:
```json
{ "form": "debt_create", "text": "Nam mượn 500k hẹn cuối tháng",
  "context": { "today": "2026-11-26", "accounts": [{"id":"…","name":"Tiền mặt","kind":"CASH"}],
               "categories": [{"id":"…","name":"Ăn uống","type":"EXPENSE"}],
               "contacts": ["Nam","Lan"], "merchants": ["Highlands"], "places": ["Văn phòng"] },
  "allow_ai": true }
```
Response (`data`):
```json
{ "form": "debt_create", "ai": false,
  "fields": { "person": "Nam", "direction": "LENT", "amount": 500000, "due_date": "2026-11-30", "note": "" },
  "confidence": { "person": 0.95, "direction": 0.9, "amount": 0.95, "due_date": 0.9 },
  "alternatives": { "direction": ["BORROWED"] },
  "questions": [] }
```
- `form` also accepts the hyphenated names (`journal-meta`, `place-rename`).
- Limits: text ≤ 300 characters, at most 30 accounts, 80 categories, 50 contacts, 30 merchants and 30 places. Unknown keys in `context` are refused (400), so journal or vault data cannot be attached by mistake.
- `context.today` is accepted only within one day of the server's Vietnam date.
- Rate limit: group "ai", 30 per minute per owner (`security.ts`, all of `/v1/ai/*`).
- AI: DeepSeek `deepseek-flash`, thinking off, `max_tokens` 300, `temperature` 0. The prompt has a fixed system text, then a fixed per-form schema (both form the cached prefix), then fenced data, then the owner's sentence alone and last (M-01). Long digit runs (phone, account and ID numbers) are masked before the model sees the sentence. Usage is reserved and settled in `pf_ai_usage` with feature `fill`.
- Validation: every value is checked against the form schema: money is an integer 1 to 10^12 (0 where allowed), dates are real dates within ±10 years, times are HH:MM, enums use known values, ids must exist in the context, person names are letters only, text is cleaned and must not contain links or markup. Invalid values and unknown fields are dropped. AI confidences are capped at 0.85. Sure rule values win; a different AI value becomes an alternative.
- Rules-only forms (never sent to the AI): `journal_meta`, `document`.
- Logs: only `{op: "ai.fill", form, ai, fields: <count>}`. Never the sentence and never field values.

### 3.1 Form registry (field names the apps map to)
| Form | Fields (required in bold) |
|---|---|
| tx_expense / tx_income | **amount**, category_id, account_id, date, time, merchant, note |
| transfer | **amount**, from_account_id, to_account_id, fee, date, time, note |
| debt_create | **direction** (LENT = they owe the owner, BORROWED), **person**, **amount**, date, due_date, account_id, note |
| debt_repay | direction (IN = they pay the owner, OUT), person, **amount**, date, account_id, note |
| goal | **name**, **target_amount**, target_date, monthly_amount, note |
| budget | category_id, **amount**, month (YYYY-MM) |
| recurring | **name**, kind, **amount**, **frequency** (DAILY, WEEKLY, MONTHLY, YEARLY), day_of_month, weekday (1 = Monday), start_date, category_id, account_id |
| split | title, **total**, people[], date, note |
| contact | **name**, phone, note |
| account | **name**, kind (CASH, BANK, EWALLET, CREDIT, SAVING), opening_balance |
| plan_event | **title**, date, time, budget, place, note |
| event (LiMa) | **title**, date, start_time, end_time, place, remind_minutes, kind (WORK, STUDY, MEAL, SPORT, REST, COMMUTE, SLEEP, SOCIAL, OTHER), note |
| task (LiMa) | **title**, due_date, due_time, priority (low, normal, high), estimate_min, note |
| habit (LiMa) | **name**, frequency (DAILY, WEEKLY), times_per_week, remind_time, target, unit, kind |
| journal_meta (LiMa, rules only) | date, mood (1 to 5), tags[], place. Never the journal text. |
| place_rename (LiMa) | **name**, kind (home, work, school, food, cafe, shop, gym, other) |
| asset (LiMa, future) | **name**, value, purchased_date, warranty_until, note |
| document (LiMa, rules only, future) | **title**, kind (id_card, passport, license, insurance, contract, invoice, other), issued_date, expiry_date. ID numbers are never put in the title. |

### 3.2 What the rules understand
- Amounts: "65k", "1tr2", "1,5tr", "2 triệu rưỡi", "300 nghìn", "65.000", "5 củ", "2 lít". A bare "45" is read as 45.000 ₫ but marked unsure. Counts like "3 người", "30 phút" and "tháng 11" are not money.
- Dates: hôm nay, hôm qua, hôm kia, mai, mốt (accented, or after "hẹn" when typed without accents), thứ 2 to chủ nhật with "tuần sau", "tuần này" and "tuần trước", cuối tuần, cuối tháng (này or sau), đầu tháng sau, giữa tháng, "3 ngày nữa", "2 tuần nữa", "sau 1 tháng", "ngày 15", 15/12, 15/12/2026, "15 tháng 12". Transactions read a bare weekday backwards (the last one), plans read it forwards (the next one).
- Times: 7h, 7h30, 07:30, "7 giờ", "7h kém 15", "9h rưỡi", "8h tối" (becomes 20:00), ranges "7h-9h". "sáng", "trưa", "chiều" and "tối" alone give 07:30, 12:00, 15:00 and 19:00, marked unsure.
- People: contacts first (whole name, or a capitalised given name), then "Nam mượn", "cho chị Lan", "mượn Hùng", "Nam, Hùng và Lan", and lowercase "nam muon". "Mai" (a name) versus "mai" (tomorrow) is decided by capitalisation and position.
- Short forms: ck, tm, cf, đt, hđ, sn, hnay, hqua, bm, ts, cty, tt, vs, cn, t2 to t7, "a/c/e + Tên". The owner's own abbreviations (assistant memory ALIAS) are applied on the server.
- Accounts: the account name, bank aliases (vcb, tcb, mb, acb, bidv, tpb, vpb, momo, zalopay) and "tiền mặt".

## 4. Cost estimate (AI pass)
- Most sentences are handled by the rules (sure amount plus a known category). The AI is called only for unsure fills: a guess of 20 to 30% of fills.
- One AI fill uses about 1,500 prompt tokens (about 900 of them the cached system and schema prefix) and about 120 output tokens. At deepseek-flash peak prices (cache hit 0.006, miss 0.3, output 1.2 µUSD/token) that is about 0.00037 USD per call, and about half that off-peak.
- Owner usage of 40 fills per day with 10 AI calls costs about 0.004 USD per day (about 0.11 USD per month). Heavy use of 100 AI calls per day costs about 0.04 USD per day. The hard bound is the "ai" rate limit (30 per minute) plus `max_tokens` 300.

## 5. MoMa inventory (implemented)
| Screen | File | Layer 1 defaults | Layer 2 form | Layer 3 chips / camera |
|---|---|---|---|---|
| Thêm giao dịch (chi, thu, chuyển) | features/transactions/quick_entry_page.dart | account and category used at this hour, tagged | tx_expense, tx_income, transfer (picked from the words) | usual amounts for the note or category, recent notes, receipt camera |
| Sửa giao dịch | features/transactions/tx_sheets.dart (TxEditSheet) | the existing values plus the classifier chip | tx_expense, tx_income, transfer | recent merchants, receipt camera (expense) |
| Hủy giao dịch, reason | tx_sheets.dart and tx_detail_page.dart | "Nhập nhầm" | (one field) | Nhập nhầm, Bị trùng, Đơn bị hủy, Đã hoàn tiền |
| Thêm công nợ | features/planning/debts_view.dart (_AddDebtSheet) | usual due date (median gap or end of month), usual account, tagged | debt_create | recent people (the last amount with that person fills in), due-date chips |
| Thu nợ / trả nợ | debts_view.dart (_DebtActionSheet) | remaining amount and the loan's account, tagged | debt_repay | "Hết …", "Một nửa …" |
| Sửa khoản nợ | debts_view.dart (_EditDebtSheet) | existing values | debt_create (person, amount, due, note) | due-date chips |
| Người mới (from a transaction) | features/planning/debt_from_tx.dart (_NameForm) | (none) | contact | (none) |
| Mục tiêu tiết kiệm | features/planning/goals_view.dart (_AddGoalSheet) | (none) | goal | common goal names, 6 months, 1 year, end of the year |
| Dành thêm / Rút lại | goals_view.dart (_GoalMoveSheet) | the account with the most free money, tagged | transfer (amount, account) | "Đủ mục tiêu …", "Rút hết …", round amounts |
| Ngân sách | features/planning/budgets_view.dart (_BudgetSheet) | the last 30 days' spending, tagged | budget | "Như 30 ngày qua …", round amounts |
| Khoản định kỳ | features/planning/recurring_view.dart (_RecurringSheet) | usual account, tagged | recurring | common names, "Ngày 1/5/10/15 hàng tháng" |
| Quy tắc chia tự động | features/splits/recurring_split_sheet.dart | (from the suggestion, existing) | recurring, then split rules for the people | contacts (existing FilterChips) |
| Chia tiền | features/splits/split_sheet.dart | preselected group, or people read from the attached bill photo (5.1) | split (people) | contacts (existing FilterChips) |
| Dự toán sự kiện | features/plans/plans_view.dart (EventPlanSheet) | 19:00 (existing) | plan_event | time chips (existing), any parsed time added |
| Kế hoạch lớn | plans_view.dart (LifePlanSheet) | (none) | goal (name and price) | kind chips (existing) |
| Thêm tài khoản | features/accounts/add_account_sheet.dart | preset (existing) | account (kind, bank, name, balance) | (none) |
| Sửa tài khoản | features/accounts/accounts_page.dart (EditAccountSheet) | existing values | account (balance, or a new name) | (none) |
| Danh mục | features/settings/categories_page.dart | parent guessed from the name's keywords, tagged | (one name field) | common category names not yet used |
| Nhận tiền (QR) | features/banks/receive_page.dart | (none) | tx_income (amount, content) | people who owe the owner: amount plus content |
| Nhắc nợ, message | features/collect/collect.dart (ReminderPanel) | MoMa's message (existing) | (free text) | Nhẹ nhàng, Ngắn gọn, Lịch sự, MoMa gợi ý |
| Nhập nhanh từ widget | features/widgets/quick_entry_overlay.dart | last account and ranked categories (existing) | tx_expense, tx_income | routine chips (existing) |

Not given a sentence bar, on purpose:
- sign-in, sign-up, password, PIN and the bank credentials (`bank_connect_page`, payee account number in `collect.dart`): security forms. No AI, no history.
- transaction search and filters: not data entry.
- CSV paste: a file import.
- assistant memory "Từ viết tắt": the owner's own dictionary.
- forms already filled automatically: notification capture, share capture, balance-gap sheets, onboarding.

### 5.1 Split sheet reads the attached bill photo
- When `SplitSheet` opens with no people (nothing preselected, no shares) and the transaction has pictures, up to 3 are read: cached bytes or the attachment download, then ML Kit on the phone. The photo never leaves the app's own storage path; no picture bytes go to the AI.
- Rules first (`features/splits/bill_people.dart`): a person is a line starting with a Vietnamese family name, a saved contact, or the owner's profile name. The owner is never a debtor ("Tính cả phần của bạn" is on when the owner is named). The bill's per-person amounts are used only when they add up to the transaction amount; otherwise an equal split, with a line saying so. Names and amounts read as separate columns are paired by order when the counts match.
- Only when the rules find nobody else: `POST /v1/bills/analyze` with `preview: true` (OCR text only; returns `{reading}` and writes nothing). Names that are not in the text are dropped. An older server rejects the field and the sheet falls back to the manual flow.
- Banner "Bơ đọc từ ảnh chứng từ: N người" with "Bỏ gợi ý". Nothing is saved before "Xác nhận chia". Offline or unreadable: the manual flow is unchanged.

## 6. LiMa: inventory and mapping (to implement)

Constraints for the LiMa agent:
- Use LiMa's own design system: `LimaSpace` (4 px grid), `LimaTextField.nhap(...)` and `LimaSelect.chon(...)` placeholders, `showLimaSheet`, `LimaDialog` for the ⓘ reason.
- Offline rules: port `apps/android/lib/core/bo/bo_parse.dart` to `apps/lima/lib/core/bo_parse.dart` and add the LiMa forms. The server's `fill.ts` (event, task, habit, journal_meta, place_rename) is the reference; keep the field names. Reuse LiMa's existing `core/text_expand.dart` (`expandShort`) for unaccented short notes: run it first, then the date and time rules on its clean text.
- Never send to `/ai/fill`: journal text (`journal_page` "Ghi chép"), decision reviews ("Kết quả thực tế", "Lần sau sẽ làm khác gì"), mindset tool answers, vault items, moments. These are end-to-end encrypted or private. They get layer 1 and layer 3 only (chips from fixed phrases, never from other entries' content).

| LiMa screen | File | Fields | Layer 1: pre-fill from | Layer 2: `/ai/fill` form | Layer 3: chips |
|---|---|---|---|---|---|
| Thêm vào lịch (free slot) | features/calendar/calendar_page.dart `showAddBlockSheet` | title, kind (start and end come from the slot) | kind from `expandShort` and the title words; the most used kind at this hour | `event` (title, kind; date and times only when said) | titles done most often in this hour slot; kind chips |
| Lịch / sự kiện mới (Hôm nay, Bơ chat) | features/today/today_page.dart, `/life/events` | title, date, start, end, place, reminder, kind | next free slot today (from `/life/day`); usual duration of this title; reminder from settings ("Nhắc trước mỗi việc") | `event` | recent titles, places (`/life/places`), "+30 phút / +1 giờ" |
| Thói quen mới | features/habits/habits_pages.dart `showHabitSheet` | name, target per day, usual time, kind | target 1; usual time = the next free slot of the right part of the day; kind from the name | `habit` (name, target, remind_time → usual_time, kind; frequency WEEKLY with times_per_week → period WEEK if LiMa adds it) | common habits (Uống nước 8 ly, Đọc sách 30 phút, Chạy bộ, Thiền 10 phút), times 06:00 / 07:30 / 21:00 |
| Việc mới | habits_pages.dart `showTaskSheet` | title, estimate, priority, due | estimate from similar past tasks (same first word), else 30; priority Vừa; due = today 23:59 when said "hôm nay" | `task` (title, due_date + due_time → due_at, priority low/normal/high → 3/2/1, estimate_min) | estimate chips 15/30/60, due chips Hôm nay / Mai / Cuối tuần / Cuối tháng |
| Ngày âm lịch (giỗ, sinh nhật) | features/home_widgets/widgets_page.dart | name, lunar day, lunar month | (none) | rules only on the phone: "giỗ ông nội 15/7 âm" gives the name, day 15 and month 7 (add `lunar` parsing to the LiMa port; no new server form needed) | Giỗ, Sinh nhật âm, Rằm, Mùng 1 |
| Nhật ký hôm nay | features/journal/journal_page.dart | text (E2E), mood | mood from today's mood log if any | `journal_meta` only, with a meta sentence typed in a separate small field ("vui, đi cafe #banbe"), and the server never calls the AI for it. The journal text itself: no Bơ. | mood chips 1 to 5, tags used before (stored locally, encrypted) |
| Xem lại quyết định | journal_page.dart | outcome, lesson (E2E) | (none) | none (private) | none |
| Rèn luyện tư duy (3 điều tốt, đổi góc nhìn, quyết định, bài học) | features/mindset/mindset_pages.dart `MindsetToolPage` | free text (E2E journal) | review date (Xem lại sau) default 30 days | none (private) | "Xem lại sau" chips 7 / 30 / 90 ngày |
| Phiên tập trung | mindset_pages.dart `FocusPage` | label, duration | the next task's title; duration 25 phút | `task` (title → label, estimate_min → duration) | today's open tasks, 25 / 50 / 90 phút |
| Mục tiêu rõ ràng | mindset_pages.dart `GoalClarityPage` | why, next step | (none) | none (private reflection) | none |
| Đổi tên / loại địa điểm | features/places/places_pages.dart, auto_places.dart | name, kind | reverse-geocoded name (`checkin/geo.dart`) and the kind from its category | `place_rename` | the 8 kind chips (existing), names used before for nearby places |
| Check-in | features/checkin/checkin_page.dart | place | current location (existing) | none | recent places |
| Nhịp sinh hoạt | features/onboarding/rhythm.dart | wake, sleep, work start, work end | from health and usage data (existing) | none (times only) | 06:00 / 06:30 / 07:00; 22:30 / 23:00 / 23:30 |
| Thông báo: giờ yên tĩnh, nhắc trước | features/notifications/notifications_page.dart | quiet start and end, minutes before | existing settings | none | 22:00 to 07:00; 5 / 10 / 15 / 30 phút |
| Hồ sơ: tên hiển thị | features/settings/profile_pages.dart | display name | the shared MoMa / LiMa profile (existing) | none | none |
| Kết nối (iCal URL, Gmail, nhóm công việc) | integrations/integrations_page.dart | URLs and names | (none) | none (links and credentials: no AI) | none |
| Kho mật khẩu | features/vault/vault_page.dart | title, user, password, url, note (E2E) | password generator (existing) | none (vault: never) | none |
| Nhập nhanh (widget) | features/home_widgets/quick_log_overlay.dart | one line → `/life/log` | (none) | already server-side (`/life/log`) | recent logs |
| Đăng nhập, đăng ký, quên mật khẩu, PIN | features/auth, features/lock | credentials | (none) | none (security) | none |

Mapping notes for LiMa:
- `/ai/fill` `event` gives `date` + `start_time` + `end_time`. LiMa sends `start_at` and `end_at`: combine them in local time. When there is no end time, use the usual duration for that kind (60 minutes).
- `task.priority` is low/normal/high. LiMa uses 3/2/1. `due_date` + `due_time` gives `due_at` (23:59 when there is no time).
- `habit.remind_time` gives LiMa's `usual_time`. LiMa's "Số lần mỗi ngày" is `target`.
- Tests to add in LiMa: rules parity (the same ~30 sentences as `apps/api/test/unit/ai-fill.test.ts` for event and task); widget tests "defaults pre-filled", "sentence fills fields", "unsure highlighted", "nothing saved without the tap"; and a test that journal or vault text is never posted to `/ai/fill`.

### 6.1 LiMa delivery (29/11/2026)
| Screen | Sentence bar (form) | Layer 1 | Layer 3 |
|---|---|---|---|
| Thêm vào lịch (calendar `EventForm`) | `event`, mic, camera (ML Kit, rules only) | kind used most at this hour, kind from the title | titles of this hour and recent, "Thêm 30 phút / 1 giờ", places |
| Việc mới (`TaskForm`) | `task` | estimate (same first word, else 30), priority Vừa | 15 / 30 / 60 phút, Hôm nay / Mai / Cuối tuần / Cuối tháng |
| Thói quen mới (`HabitForm`) | `habit` (WEEKLY → period WEEK) | target 1, next free slot today, kind from the name | common habits, 06:00 / 07:30 / 21:00 |
| Phiên tập trung | `task` (title → label, estimate → duration) | next open task, 25 phút | open tasks, 25 / 50 / 90 phút |
| Ngày âm lịch (`LunarDayForm`) | `lunar`, rules only, no network | none | Giỗ, Sinh nhật âm, Rằm, Mùng 1 |
| Nhật ký hôm nay | `journal_meta` in its own small bar, rules only; the journal text has no Bơ | today's mood from the mood log | mood icons, tags used before (from entries decrypted on the phone) |
| Nhật ký quyết định | none (private) | Xem lại sau 30 ngày | 7 / 30 / 90 ngày |
| Nơi đã đến: Đổi tên (`PlaceRenameForm`, new) | `place_rename` | current name and kind | names of places within 300 m, the 8 kinds |
| Nhịp sinh hoạt | none | existing | 06:00 / 06:30 / 07:00, 22:30 / 23:00 / 23:30 |
| Thông báo | none | existing | quiet hours pairs, 5 / 10 / 15 / 30 phút |

Not given Bơ, on purpose or because there is no field: Check-in (one tap, no text field), Mục tiêu rõ ràng, decision review, mindset answers, vault, profile name, Kết nối, sign-in / PIN, Nhập nhanh widget (server-side `/life/log`). LiMa has no recurring-rule, template-block or goal-creation form yet.

## 7. Verification (MoMa delivery)
- API: `npx tsc --noEmit -p .`; `npx vitest run test/unit`. `test/unit/ai-fill.test.ts` has 177 tests: 32 tx_expense inputs, 30 debt_create, 30 event, 22 task, rules for every other form, validation, fencing and route behaviour.
- MoMa: `flutter analyze --fatal-infos`; `flutter test` (`test/bo_fill_test.dart`: 30 offline-rule cases plus widget tests for defaults, sentence fill, unsure highlight, AI merge, and "nothing saved without a tap"); `flutter build apk --release`.
- `node scripts/check-ui-strings.mjs`: 0 findings (examples of what the owner types are marked `ui-guard-allow` and appear only in ⓘ dialogs).
