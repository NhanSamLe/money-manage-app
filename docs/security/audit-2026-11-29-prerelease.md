# Kiểm tra bảo mật trước phát hành — MoMa / LiMa — 2026-11-29

Phạm vi: nhánh `dev`, commit `bf37238` (cộng các thay đổi chưa commit của agent khác chỉ sửa chữ giao diện, không xét).
Đã xem: `apps/api` (mọi route mới, `security.ts`, `resolve.ts`, `modules/integrations|life|news|knowledge|transactions`), migration 023–031, `apps/android` và `apps/lima` (manifest, Kotlin, mã hóa nhật ký/kho mật khẩu), `.github/workflows`, cây thư mục hiện tại (không xét lịch sử git) để tìm khóa bí mật và email cá nhân.
Báo cáo trước: `docs/security/audit-2026-11-29.md`.

## Tóm tắt

- **Critical 0 · High 1 (đã sửa) · Medium 4 · Low 11 · Info 5.**
- Các phần gia cố của migration 026 vẫn còn sau 027–031:
  - Mọi hàm `public.pf_*` mới là SECURITY DEFINER, có `search_path` cố định, gọi `assert_owner`, và chỉ `service_role` được gọi.
  - Mọi bảng mới bật RLS.
  - Tự gạch nợ vẫn chỉ áp dụng với nguồn `BANK`. Tự gộp giao dịch trùng vẫn chỉ áp dụng khi cả hai bên là `BANK` hoặc `NOTIFICATION`.
  - Kiểm tra thiết bị bị thu hồi và giới hạn tần suất không bị đổi.
- Mọi route mới đều đi qua middleware `auth`, nghĩa là kiểm tra chủ sở hữu và thiết bị bị thu hồi. Ngoại lệ là các route công khai đã biết: `/v1/ics/:token`, `/v1/internal/*` và webhook.
- Body bị giới hạn 64 KiB, trừ hai route tải ảnh 8 MB.
- Lớp rào dữ liệu không tin cậy của M-01 vẫn còn ở trợ lý. Gợi ý trả lời, hóa đơn email và thời khóa biểu dùng rào có nonce. Mọi đầu ra AI chỉ là đề xuất, chủ sở hữu phải chạm để xác nhận.
- Nhật ký và kho mật khẩu được mã hóa đầu cuối: server chỉ nhận bản mã. Bí mật tích hợp được mã hóa AES-GCM với IV ngẫu nhiên và AAD, và không bao giờ được trả về.
- Không tìm thấy khóa bí mật hay email thật của chủ sở hữu trong cây thư mục.
- Mọi action trong workflow đã ghim theo SHA.
- Không cần migration 032 (không có lỗi SQL mức Critical hoặc High).

## Phát hiện

| ID | Mức | Vùng | Phát hiện | File:dòng | Trạng thái |
|---|---|---|---|---|---|
| PR-H-01 | **High** | LiMa Android, ký bản phát hành | Bản release LiMa được ký bằng khóa debug (`signingConfig = signingConfigs.getByName("debug")`, còn nguyên mẫu của Flutter). Khóa debug không phải bí mật, nên ai có nó cũng ký được một "bản cập nhật" mà máy chấp nhận. Mọi bản cập nhật sau cũng bị buộc vào khóa đó. | `apps/lima/android/app/build.gradle.kts:35-41` (trước khi sửa) | ✅ Đã sửa. Làm giống MoMa: đọc `android/key.properties` (đã nằm trong git-ignore). Lệnh `assembleRelease`/`bundleRelease` thiếu khóa sẽ **dừng build**, không còn rơi về khóa debug. Đã kiểm tra: `gradlew :app:tasks` chạy được, `assembleRelease --dry-run` không có khóa thì báo lỗi "Refusing to sign with debug keys". LiMa chưa phát hành bản nào, nên đổi khóa không làm hỏng việc cập nhật. |
| PR-M-01 | Medium | API, giới hạn tần suất (AI và tải ảnh) | `ownerRateRule` chỉ giới hạn `/v1/ai/*`, `/v1/life/agent`, `/v1/life/schedule`, `/v1/commands` và ảnh hóa đơn. Các route **gọi AI** sau chưa bị giới hạn theo chủ sở hữu: `POST /v1/life/log` (AI khi câu chưa rõ), `POST /v1/life/review`, `POST /v1/integrations/timetable/parse`, `POST /v1/integrations/reply/suggest`. Route tải ảnh nhật ký `POST /v1/life/journal/:id/photos` (8 MB, không kiểm tra mục nhật ký có tồn tại) cũng chưa bị giới hạn. Người cầm token có thể đốt chi phí DeepSeek hoặc làm đầy R2. Để khai thác cần token chủ sở hữu còn hiệu lực trên thiết bị chưa bị thu hồi. | `apps/api/src/entrypoints/security.ts:61-69`; `routes-life.ts:282,305`; `routes-integrations.ts:338,424`; `routes-life-schedule.ts:344` | ⏳ Chỉ ghi nhận. Cách sửa: thêm các đường này vào nhóm `ai` (30/phút), thêm `/v1/life/journal/*/photos` vào nhóm `upload`. |
| PR-M-02 | Medium | Hóa đơn email | `hasGmailAuthPass` nối **mọi** header `Authentication-Results`, `ARC-Authentication-Results` và `Received-SPF`, rồi tìm `dkim=pass … gmail.com`. Người gửi giả có thể tự chèn header `Authentication-Results: …dkim=pass header.d=gmail.com` và đặt envelope sender là Gmail của chủ sở hữu. Như vậy chỉ còn danh sách domain người gửi chặn lại, mà header `From` thì kẻ gian tự đặt được. Hậu quả: đề xuất hóa đơn giả (vẫn cần một chạm để ghi) và tốn chi phí AI ở nhánh dự phòng. Cloudflare Email Routing có thể đã từ chối thư giả SPF, nhưng chưa được xác minh. | `apps/api/src/modules/integrations/receipts.ts:83-86`, `routes-integrations.ts:159` | ⏳ Chỉ ghi nhận. Cách sửa: chỉ tin kết quả do Cloudflare thêm vào, tức header trên cùng có authserv-id `mx.cloudflare.net`, hoặc dùng `message.headers` trước khi gộp. Thêm test với header giả. |
| PR-M-03 | Medium | MoMa Android, sao chép dữ liệu | Chưa có `android:dataExtractionRules`. Từ Android 12, `allowBackup=false` không chặn chuyển dữ liệu sang máy mới (device-to-device), nên cache SQLite tài chính dạng rõ có thể bị chép sang. LiMa đã có quy tắc chặn hết. (Còn lại từ L-03.) | `apps/android/android/app/src/main/AndroidManifest.xml:9-14` | ⏳ Chỉ ghi nhận. Cách sửa: chép `res/xml/data_extraction_rules.xml` của LiMa sang MoMa. |
| PR-M-04 | Medium | Trợ lý MoMa, chế độ tự chạy | Khi chủ sở hữu bật "Tự ghi", mọi bước `low` đều tự chạy. Điều này áp dụng cả với yêu cầu tạo từ chữ OCR trong ảnh (`_photoRequest(ocr)`) và bước xóa ghi nhớ (`DELETE /ai/memory`). Bộ lọc câu lệnh cài (`INJECTION_RE`) chỉ bắt các mẫu đã biết. Đã giảm nhẹ: chế độ này mặc định tắt và không được lưu lại, giao dịch hoàn tác được, các nhóm nhạy cảm (nợ, mục tiêu, định kỳ, chia tiền) cần câu của chủ sở hữu. | `apps/android/lib/features/assistant/assistant_page.dart:454-458,524`; `apps/api/src/modules/ai/agent.ts:856-912` | ⏳ Chỉ ghi nhận. Cách sửa: không tự chạy với lượt có ảnh hoặc OCR, đưa thao tác xóa ghi nhớ lên mức `high`. |
| PR-L-01 | Low | Liên kết sâu | `moma://app/ai?voice=1` là liên kết BROWSABLE, nên một trang web có thể mở MoMa ở trạng thái đang nghe. LiMa có `MainActivity` exported và nhận `ACTION_VOICE`/`mic`, nên một ứng dụng khác có thể mở trợ lý đang nghe. Hành động vẫn cần chạm xác nhận. | `apps/android/android/app/src/main/AndroidManifest.xml:37-42`; `apps/lima/android/app/src/main/kotlin/vn/lima/app/widgets/WidgetsBridge.kt:68` | ⏳ |
| PR-L-02 | Low | LiMa, chống chụp màn hình | Các màn "mindset" (reframe, quyết định) nhận chữ nhạy cảm nhưng không bật `SecureWindow`. Chỉ nhật ký và kho mật khẩu có. | `apps/lima/lib/features/mindset/mindset_pages.dart` | ⏳ |
| PR-L-03 | Low | LiMa, mã hóa đầu cuối | Tham số Argon2 (`m`, `t`) lấy từ phong bì do server gửi, không có cận trên. Server độc hại có thể làm treo app khi mở khóa (không làm yếu được khóa). AES-GCM không gắn AAD theo id mục hoặc ngày, nên server có thể tráo bản mã giữa các mục mà app không phát hiện. | `apps/lima/lib/features/journal/journal_crypto.dart:32-47` | ⏳ |
| PR-L-04 | Low | SQL, nhiều người dùng sau này | `pf_life_checkin_add`: `on conflict (id) do update` không kiểm tra `owner_id`. `pf_life_day_save`/`pf_life_task_upsert`: `placed_event_id` không lọc theo chủ sở hữu. Không khai thác được khi chỉ có một chủ sở hữu. | `supabase/migrations/20261129000023_life.sql:1074, 785-787, 422` | ⏳ |
| PR-L-05 | Low | SQL, quy ước | `pf_private.pairing_window()` không có `set search_path`. Hàm chỉ trả một hằng, không tham chiếu đối tượng nào. | `20261129000031_review_fixes.sql:233` | ⏳ |
| PR-L-06 | Low | SQL, giới hạn tần suất | `pf_life_rate_hit` không chặn trên `p_window_sec` (khác `pf_rate_hit`, vốn kẹp ở 1..3600). Nó cũng dùng chung bảng `pf_rate_limit`, khóa md5. | `20261129000023_life.sql:1124-1135` | ⏳ |
| PR-L-07 | Low | Chống SSRF cho ICS | `fetchIcs` đọc `res.text()` trước khi kiểm tra 2 MB khi không có content-length. Danh sách host cho phép, chặn IP và tên nội bộ, kiểm tra lại redirect đều tốt. (Còn lại từ lần trước.) | `apps/api/src/modules/integrations/ics.ts:57` | ⏳ |
| PR-L-08 | Low | CI | `pip install jsonschema pyyaml` không ghim phiên bản (job không có secret). `actions/checkout` để `persist-credentials` mặc định là true. | `.github/workflows/ci.yml:28`; `ci.yml`, `moma-news.yml:36`, `pages.yml:28` | ⏳ |
| PR-L-09 | Low | Repo | `.gitignore` gốc không có `**/key.properties`, `**/local.properties`. Hiện chỉ `.gitignore` trong từng thư mục android chặn hai file này. | `.gitignore` | ⏳ |
| PR-L-10 | Low | Script tin tức | Khóa BTMC phải nằm trong query string (API bắt buộc). Nếu khóa có ký tự bị `encodeURIComponent` đổi thì bản mã hóa không được GitHub che. | `apps/api/scripts/news-collect.ts:95` | ⏳ |
| PR-L-11 | Low | Còn mở từ báo cáo trước | L-04 (APK cập nhật không kiểm tra chứng chỉ), L-06 (SePay chế độ API key), L-09 (phụ thuộc dev), L-13 (nút trên push/widget bỏ qua khóa ứng dụng): lần này không kiểm tra lại. | xem `audit-2026-11-29.md` | ⏳ |
| PR-I-01 | Info | SQL | `pf_execute_command` bỏ qua ràng buộc thiết bị khi `p_device` là null; chỉ còn kiểm tra phiên bị thu hồi. Worker luôn truyền `x-device-id`. | `20261129000026_security_hardening.sql:187-191` | — |
| PR-I-02 | Info | SQL | Tự ghép chuyển khoản giữa tài khoản của mình dùng "mã tham chiếu" lấy từ chữ tự do (note/merchant) khi một bên là BANK hoặc NOTIFICATION. Chỉ đổi phân loại, số dư không đổi. Từ 031, bên có khoản định kỳ không bao giờ được coi là chắc chắn. | `20261128000010_transfer_pairing.sql:131`; `031:163` | — |
| PR-I-03 | Info | Tích cực | Đã xác minh tốt:<br>• 129 hàm của 023–031.<br>• Vòng revoke/grant (mọi hàm public đều có tiền tố `pf_`).<br>• Không có `DROP FUNCTION` hay overload mới.<br>• SQL động chỉ dùng `%I`/`%L`.<br>• `collect_try` của 031 chỉ áp dụng với `BANK`, cộng thêm khung ghép 15 phút.<br>• `try_same_payment` và `collect_candidates` không bị định nghĩa lại.<br>• `int_secret` chỉ lưu `cipher`/`iv`.<br>• Feed ICS chỉ lưu SHA-256 của token, có giới hạn tần suất theo IP, tắt là xóa.<br>• Thời tiết dùng host cố định và `redirect: "error"`.<br>• Đường dẫn ảnh nhật ký buộc theo owner. | — | — |
| PR-I-04 | Info | Tích cực (Android) | Đã xác minh tốt:<br>• Mọi PendingIntent là `FLAG_IMMUTABLE`. Riêng geofence là `MUTABLE`, nhưng API bắt buộc như vậy và intent tường minh tới receiver không exported.<br>• FileProvider chỉ mở `updates/`, `clip/`.<br>• Không có `Log.*` trong Kotlin.<br>• LiMa: Argon2id (kho mật khẩu 64 MiB/t=3), nonce mới cho mỗi lần mã hóa, clipboard nhạy cảm tự xóa sau 30 giây, hàng đợi mã hóa bằng Keystore, `allowBackup=false` cùng data-extraction rules, không cho HTTP thường.<br>• Mục từ email không bao giờ tự ghi sổ. Gợi ý trả lời chỉ gửi khi chủ sở hữu chạm. | — | — |
| PR-I-05 | Info | Tích cực (CI và khóa bí mật) | Đã xác minh tốt:<br>• Mọi `uses:` ghim SHA, đã đối chiếu tag upstream.<br>• `permissions` tối thiểu.<br>• Secret chỉ đặt ở `env` của từng step. Không có `pull_request_target`, không chèn biểu thức vào `run:`.<br>• Trong cây thư mục chỉ có khóa publishable (công khai), giá trị test giả, và email giả hoặc mẫu. Không có email thật của chủ sở hữu.<br>• `wrangler.toml [vars]` chỉ chứa URL và khóa publishable. | — | — |

## Kiểm thử

- API:
  - `npx tsc --noEmit -p .` báo 1 lỗi tại `src/modules/insights/analysis.ts:240`.
  - `npx vitest run test/unit` cho kết quả 464/465. Test lỗi là `agent-tools.test.ts`, "two equally likely recorded payments".
  - Cả hai lỗi đều nằm trong file **đang được agent khác sửa** (chưa commit). Lần kiểm tra này không đổi mã API.
  - Không chạy e2e vì không đổi SQL hay route.
- LiMa:
  - `flutter analyze`: không có lỗi.
  - `gradlew :app:tasks`: OK.
  - `gradlew :app:assembleRelease --dry-run` khi không có khóa: dừng với lỗi như mong muốn.

## Chủ sở hữu cần làm trước khi phát hành LiMa

1. Tạo keystore phát hành riêng cho LiMa, đặt ngoài repo, rồi viết `apps/lima/android/key.properties` (`storeFile`, `storePassword`, `keyAlias`, `keyPassword`), giống `apps/android/android/key.properties`. Sao lưu keystore ở nơi an toàn: mất khóa thì không phát hành được bản cập nhật.
2. Nên sửa PR-M-01 và PR-M-02 trước bản 1.2.1. Mỗi việc khoảng 1 giờ.
