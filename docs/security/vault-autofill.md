# Két mật khẩu: tự động điền trên Android (vault autofill)

Ngày: 2026-11-29. Phạm vi: `apps/lima` (Flutter `lib/features/vault/`, Kotlin `android/app/src/main/kotlin/vn/lima/app/autofill/`).
Liên quan: [audit-2026-11-29.md](audit-2026-11-29.md), [audit-2026-11-29-prerelease.md](audit-2026-11-29-prerelease.md) (PR-L-03).

## 1. Tóm tắt

LiMa trở thành dịch vụ tự động điền (Android Autofill Framework) của máy:

- Khi chủ sở hữu đăng nhập một app hoặc trang web, LiMa hỏi "Lưu mật khẩu cho <app / tên miền>?" (Lưu / Không / Không bao giờ cho app này). Bấm Lưu: mục được mã hóa bằng khóa dữ liệu của két ngay trên máy (AES-256-GCM), rồi lên máy chủ dưới dạng bản mã qua `/v1/life/vault/items` như mọi mục khác.
- Lần sau ở đúng app / trang đó, bàn phím hoặc danh sách thả xuống hiện "LiMa - <tên đăng nhập>" (tối đa 5 mục). Chủ sở hữu chạm để điền. Không bao giờ tự điền.
- Két đang khóa: chỉ hiện "LiMa - Mở két để điền". Chạm vào thì mở màn hình mở khóa của LiMa (sinh trắc hoặc mật khẩu chính).

Định dạng mật mã không đổi (zero-knowledge như D-033): Argon2id (64 MiB, t = 3) bọc khóa dữ liệu 256 bit; mỗi mục là một bản mã AES-256-GCM. Phần JSON bên trong bản mã có thêm:

```json
{"title": "...", "username": "...", "password": "...", "url": "...", "note": "...", "updated": "...",
 "apps": [{"package": "vn.abc.bank", "cert_sha256": "<64 hex>"}],
 "domains": ["abc.com.vn"]}
```

Khóa lạ (trường do bản mới hơn thêm) được giữ nguyên khi bản cũ sửa mục.

## 2. Luồng

| Bước | Ở đâu | Dữ liệu |
|---|---|---|
| App mở két | Flutter `VaultPage` | Gửi bản mã + phong bì (đã bọc) xuống bản sao offline; gửi khóa dữ liệu (32 byte) cho `VaultSession` (chỉ RAM). |
| Bản sao offline | `VaultStore` (Kotlin) | `noBackupFilesDir/autofill/*.bin`, bọc thêm bằng khóa AES-GCM không xuất được trong Android Keystore. Chỉ có bản mã, phong bì đã bọc, blob sinh trắc đã bọc bằng Keystore, danh sách "không bao giờ", phút tự khóa. |
| Yêu cầu điền | `LimaAutofillService.onFillRequest` | Phân tích màn hình, xác định đích (mục 3). Két khóa → phản hồi xác thực. Két mở → tối đa 5 Dataset đúng đích. |
| Mở khóa | `VaultUnlockActivity` | Sinh trắc: khóa Keystore `lima_bio_vault` (`setUserAuthenticationRequired(true)`, BIOMETRIC_STRONG, mất hiệu lực khi đổi vân tay) + `BiometricPrompt.CryptoObject` mở blob bọc khóa dữ liệu. Mật khẩu chính: Argon2id gốc Kotlin (đã kiểm theo vector RFC 9106 và theo phong bì do Dart tạo). Khóa luôn được kiểm bằng verifier trước khi dùng. |
| Lưu | `onSaveRequest` → `VaultSaveActivity` | Tên đăng nhập + mật khẩu chỉ nằm trong RAM (`PendingSaves`, token ngẫu nhiên, hết hạn 5 phút), không đi qua extra của Intent. Niêm phong bằng khóa dữ liệu → hàng "pending" trong bản sao offline. |
| Đồng bộ | `VaultAutofillSync` (Dart) | Mở trang Két: tải các hàng pending lên (chỉ bản mã); xung đột phiên bản → ghi đè (last write wins theo version như API); rồi tải danh sách mới xuống bản sao offline. Mất mạng → giữ pending, lần sau gửi. |

Tự khóa: khóa dữ liệu trong `VaultSession` bị xóa (ghi 0) sau cửa sổ tự khóa (mặc định 5 phút, chọn 1 / 5 / 15 phút), khi tắt màn hình, khi trang Két khóa, hoặc khi tiến trình kết thúc.

## 3. Quy tắc khớp (không nhầm tài khoản)

1. **App**: khớp khi **đúng package** VÀ **SHA-256 chứng chỉ ký** hiện tại của app (gồm lịch sử xoay khóa `signingCertificateHistory`) chứa giá trị `cert_sha256` đã lưu. Cùng package nhưng khác chứng chỉ → "app giả mạo", không điền (màn mở khóa báo rõ).
2. **Web**: chỉ tin `ViewNode.webDomain` khi app yêu cầu là trình duyệt trong danh sách cho phép VÀ đã xác minh:
   - Chrome (stable/beta/dev/canary), Samsung Internet, Firefox, Edge, Brave, Opera / Opera Mini, AOSP Browser: chứng chỉ ký phải trùng danh sách trình duyệt đặc quyền của Google (`gstatic.com/gpm-passkeys-privileged-apps/apps.json`, lấy ngày 2026-11-29, ghim trong `BrowserPolicy`).
   - Cốc Cốc, Mi Browser, `com.android.browser` của hãng (không có trong danh sách trên): chỉ khi là app hệ thống hoặc được cài từ kho (Play, Galaxy Store, Xiaomi GetApps, AppGallery). Bản cài tay cùng tên bị từ chối.
   - Trình duyệt chưa xác minh mà có webDomain → không gợi ý gì (kể cả mật khẩu "app" của chính trình duyệt đó).
   - App không phải trình duyệt mà có webDomain (WebView) → xử lý như app (package + chứng chỉ), không bao giờ theo tên miền.
3. **Tên miền**: khớp khi **cùng tên miền đăng ký** (eTLD+1) sau khi chuyển IDN sang punycode. `accounts.google.com` khớp `google.com`; `google.com.evil.io`, `evilgoogle.com`, `gооgle.com` (chữ Kirin), `paypa1.com`, `google.co.uk` thì không. Danh sách hậu tố công cộng thu gọn được đóng gói (`.com.vn`, `.co.uk`, …, và các host chia sẻ như `github.io`, `web.app`: `alice.github.io` không khớp `bob.github.io`). Không rõ thì từ chối (host một nhãn, IP khác nhau, chính hậu tố công cộng).
4. Không có so khớp mờ giữa các tên miền hay giữa app và web. Mục app không bao giờ hiện trên web và ngược lại.
5. Chỉ điền vào ô được nhận là tên đăng nhập / mật khẩu (autofill hints, HTML `autocomplete`/`type`, `inputType`, id/hint, kể cả tiếng Việt). Ô OTP, captcha, tìm kiếm, PIN, "nhập lại mật khẩu" không bao giờ được điền.
6. Tối đa 5 mục, mới cập nhật trước. "Cập nhật mật khẩu" khi cùng đích và cùng tên đăng nhập (không phân biệt hoa thường).

Cùng một quy tắc tên miền có ở Kotlin (`DomainRules.kt`) và Dart (`vault_domains.dart`), cả hai bộ kiểm thử đọc chung `apps/lima/test/fixtures/autofill_domains.json`.

## 4. Mô hình đe dọa

| Mối đe dọa | Cách giảm thiểu |
|---|---|
| **App lừa đảo có package giống** (`vn.abc.bank2`, `com.vn.abc.bank`) hoặc **cùng package** cài tay sau khi gỡ app thật | Khớp đúng chuỗi package, không mờ. Mỗi liên kết app lưu SHA-256 chứng chỉ ký; điền chỉ khi chứng chỉ hiện tại (đọc từ PackageManager, không phải từ app) trùng. Liên kết thiếu chứng chỉ bị bỏ khi giải mã. Khác chứng chỉ → từ chối và báo "app giả mạo". |
| **Trình duyệt độc hại giả webDomain** | webDomain chỉ được tin từ trình duyệt trong danh sách cho phép, xác minh bằng chứng chỉ ghim, hoặc (với trình duyệt không có chứng chỉ công bố) bằng cờ app hệ thống / nguồn cài từ kho. Mọi app khác bị coi là chính nó (package + chứng chỉ). Danh tính app do framework cung cấp (`activityComponent`), app không tự khai được. |
| **Dịch vụ trợ năng (accessibility) theo dõi** | Không bao giờ tự điền: chủ sở hữu phải chạm gợi ý, và framework mới đẩy giá trị vào đúng ô của app đích. Màn mở khóa và màn lưu của LiMa dùng FLAG_SECURE; ô mật khẩu chính là ô mật khẩu (trình đọc màn hình không đọc ký tự), `importantForAutofill=noExcludeDescendants`, `IME_FLAG_NO_PERSONALIZED_LEARNING`. Clipboard chỉ khi chủ sở hữu bấm Chép: gắn cờ nhạy cảm, tự xóa sau 45 giây. Giới hạn còn lại: một dịch vụ trợ năng đã được cấp quyền vẫn đọc được nội dung app đích sau khi điền; LiMa không chặn được điều này, chủ sở hữu chỉ nên bật trợ năng tin cậy. |
| **Nhìn trộm (shoulder surfing)** | Danh sách gợi ý chỉ hiện tên đăng nhập, không hiện mật khẩu. Danh sách trong app không hiện mật khẩu. FLAG_SECURE chặn chụp màn hình và ảnh xem trước trong Gần đây. Mật khẩu chính nhập dưới dạng ẩn. |
| **Mất điện thoại** | Không có khóa dữ liệu trên đĩa. Bản sao offline chỉ là bản mã, bọc thêm bằng Keystore. Khóa dữ liệu chỉ ở RAM trong cửa sổ tự khóa và bị xóa khi tắt màn hình. Sinh trắc dùng khóa Keystore cần BIOMETRIC_STRONG cho từng lần dùng và mất hiệu lực khi thêm vân tay / khuôn mặt. Mật khẩu chính: Argon2id 64 MiB, t = 3, nên đoán thử rất chậm. |
| **Bản sao lưu bị đánh cắp** | `allowBackup=false`, `dataExtractionRules` loại trừ, bản sao offline nằm trong `noBackupFilesDir`. Kể cả khi bị chép ra, tệp cần khóa Keystore phần cứng của chính máy đó, và bên trong vẫn chỉ là bản mã cần mật khẩu chính. Tệp CSV nhập vào: chỉ đọc vào RAM, LiMa nhắc và có nút xóa tệp. |
| **Máy chủ bị chiếm quyền** (chỉ có bản mã) | Máy chủ không có mật khẩu chính, khóa dữ liệu hay bản rõ. Liên kết app / tên miền nằm TRONG bản mã có xác thực (GCM), nên máy chủ không thể gắn một mật khẩu sang tên miền khác; tráo bản mã giữa các id chỉ di chuyển một mục thật của chủ sở hữu, không đổi đích của nó. Tham số Argon2 từ máy chủ có cận trên (m ≤ 256 MiB, t ≤ 10, p ≤ 4) ở cả Dart và Kotlin (PR-L-03), nên máy chủ không làm treo máy khi mở khóa. Giới hạn còn lại: máy chủ có thể quay lui một mục về phiên bản cũ hoặc xóa mục (mất sẵn sàng, không lộ dữ liệu). |

Thêm:

- **Thành phần Android**: dịch vụ `exported=true` vì framework phải bind, có `android:permission="android.permission.BIND_AUTOFILL_SERVICE"` (chỉ hệ thống có). `VaultUnlockActivity`, `VaultSaveActivity`: `exported=false`, `excludeFromRecents`, `noHistory`. Mọi PendingIntent tường minh và `FLAG_IMMUTABLE` (dữ liệu cần thiết nằm sẵn trong Intent lúc tạo; không cần cấu trúc màn hình do hệ thống chèn vào).
- **Hiển thị gói**: `<queries>` với intent MAIN/LAUNCHER để đọc chứng chỉ, tên và biểu tượng app có biểu tượng trên màn hình chính. Không dùng `QUERY_ALL_PACKAGES`.
- **Không log**: không có `Log.*`; lỗi kênh chỉ trả tên lớp ngoại lệ. Không gì từ két đi tới Trợ lý AI, analytics hay thông báo.

## 5. Kiểm thử

- Kotlin JVM (`android/app/src/test/.../AutofillRulesTest.kt`, `gradlew :app:testDebugUnitTest`): quy tắc tên miền (fixture chung), package + chứng chỉ (kể cả app giả mạo, tên gần giống, xoay khóa), chính sách trình duyệt, chọn tối đa 5, BLAKE2b và Argon2id (vector RFC 9106), mở két do Dart tạo, niêm phong / mở và phát hiện sửa đổi, cận trên tham số, lược đồ JSON, nhận diện ô.
- Dart (`test/vault_autofill_test.dart`): tên miền (cùng fixture), punycode, lược đồ JSON, mã hóa hai chiều + vector chung, cận tham số, bộ tạo mật khẩu, yếu / dùng lại, CSV, đồng bộ (xung đột, mất mạng, không bản rõ), trang Két.

## 6. Việc chủ sở hữu làm trên điện thoại

1. Mở LiMa → Cài đặt → Két mật khẩu, mở két một lần (để tải bản sao offline về máy).
2. Bật "Mở bằng sinh trắc" nếu muốn mở két bằng vân tay khi điền.
3. Ở thẻ "Tự động điền", bấm "Chọn LiMa để tự động điền" → chọn "LiMa - Két mật khẩu" → OK.
4. Chrome: Cài đặt → Dịch vụ tự động điền → "Tự động điền bằng dịch vụ khác" (Chrome 135+), rồi khởi động lại Chrome.
5. (Tùy chọn) Nhập từ Google Password Manager: passwords.google.com → Cài đặt → Xuất mật khẩu → trong Két bấm "Nhập từ tệp CSV" → sau đó bấm "Xóa tệp CSV".
