# Phát hành APK qua GitHub Releases

Bản cài Android được phát hành dưới dạng **GitHub Release** của repo `NhanSamLe/money-manage-app`. Ứng dụng tự kiểm tra bản mới (khi mở Trang chủ, tối đa 12 giờ một lần, và từ Cài đặt > "Kiểm tra cập nhật"), tải APK và mở trình cài đặt của Android. Quy trình ký APK và các bước chung: xem `RELEASING.md`.

## Quy tắc đánh số phiên bản

- Mỗi lần phát hành **luôn** có phiên bản mới. Định dạng `X.Y.Z+N` trong `apps/android/pubspec.yaml`.
- Giai đoạn trước phát hành chính thức: `0.MINOR.PATCH`. Bản công khai hoàn chỉnh đầu tiên là `1.0.0`.
- Có tính năng mới: tăng `MINOR` (`0.2.0` -> `0.3.0`). Chỉ sửa lỗi: tăng `PATCH` (`0.2.0` -> `0.2.1`).
- Số build `+N` luôn tăng đúng 1 mỗi lần phát hành và **không bao giờ đặt lại** (app dựa vào số này để biết có bản mới; Android không cho hạ `versionCode`).
- Tag: `v<X.Y.Z>+<N>` (ví dụ `v0.2.0+2`), tệp đính kèm: `MoMa-<X.Y.Z>+<N>.apk`.

## Chạy script

Cần: `flutter`, `gh` (đã `gh auth login`), `git`, `android/key.properties` (khóa ký phát hành).

```powershell
# Windows
scripts\release.ps1 minor                                 # 0.1.0+1 -> 0.2.0+2
scripts\release.ps1 patch -Notes "Sửa lỗi ngân sách"
scripts\release.ps1 0.3.0 -NotesFile notes.md
scripts\release.ps1 minor -DryRun                         # chỉ kiểm tra + build, không phát hành
```

```bash
# Git Bash / Linux (dùng GNU sed)
scripts/release.sh minor
scripts/release.sh patch --notes "Sửa lỗi ngân sách"
scripts/release.sh 0.3.0 --notes-file notes.md
scripts/release.sh minor --dry-run
```

Script làm theo thứ tự và **dừng, không phát hành** nếu một bước thất bại:

1. Cây git phải sạch (không có thay đổi chưa commit).
2. Tính phiên bản mới; từ chối nếu tag `v<X.Y.Z>+<N>`, bất kỳ tag nào của cùng `X.Y.Z`, hoặc GitHub Release đó đã tồn tại.
3. Chạy `flutter analyze` và `flutter test` trong `apps/android`.
4. Cập nhật phiên bản ở `VERSION`, `apps/api/package.json`, `apps/api/src/shared/version.ts`, `apps/android/pubspec.yaml` và chạy `scripts/check-versions.mjs`.
5. `flutter build apk --release --target-platform android-arm64`, chép ra `dist/MoMa-<X.Y.Z>+<N>.apk` (in SHA-256).
6. Commit `release: MoMa X.Y.Z+N`, push nhánh hiện tại, rồi `gh release create v<X.Y.Z>+<N> <apk> --notes-file ...` trỏ vào commit đó.

Lỗi ở bước 4-5 sẽ khôi phục các file phiên bản. `-DryRun`/`--dry-run` dừng sau bước 5 và khôi phục file.

Ghi chú phát hành: lấy từ `-Notes`/`--notes` hoặc `-NotesFile`/`--notes-file`; nếu không có, script tự tạo danh sách commit kể từ tag gần nhất. Ghi chú hiển thị trong app (đã bỏ ký hiệu markdown), nên viết ngắn, bằng tiếng Việt.

## Địa chỉ API dự phòng (không nằm trong mã nguồn)

Tên miền chính `moma-api.superaicore.indevs.in` bị một số DNS trả SERVFAIL (ví dụ 8.8.8.8), làm app tưởng là mất mạng. Cùng Worker đó có địa chỉ dự phòng `workers.dev`. Địa chỉ này chứa tên tài khoản nên **không commit**: nó chỉ được nạp lúc build.

Tạo một lần trên máy phát hành tệp `C:\Users\Le Dao Nhan Sam\MoMa-keys\api-endpoints.json` (tức `%USERPROFILE%\MoMa-keys\api-endpoints.json`, cạnh khóa ký):

```json
{
  "MOMA_API_FALLBACK": "https://<worker>.<tai-khoan>.workers.dev/v1",
  "LIMA_API_FALLBACK": "https://<worker>.<tai-khoan>.workers.dev/v1"
}
```

- Có tệp: `scripts\release.ps1` và `scripts\release-lima.ps1` (và `scripts/release.sh`, đường dẫn `$HOME/MoMa-keys/api-endpoints.json` hoặc biến `MOMA_API_ENDPOINTS`) thêm cờ `--dart-define-from-file=<đường dẫn tệp>` vào `flutter build apk`. Script dừng nếu tệp không phải JSON hoặc địa chỉ không bắt đầu bằng `https://`.
- Không có tệp, hoặc giá trị rỗng: app không có địa chỉ dự phòng, hoạt động như trước.
- Build tay: `flutter build apk --release --dart-define-from-file="%USERPROFILE%\MoMa-keys\api-endpoints.json"`.
- App nhận giá trị qua `String.fromEnvironment('MOMA_API_FALLBACK')` (MoMa) và `String.fromEnvironment('LIMA_API_FALLBACK')` (LiMa). Thiếu `/v1` thì app tự thêm; địa chỉ không phải `https`, có user/mật khẩu hoặc trùng host với địa chỉ chính bị bỏ qua.

Cách app dùng: một yêu cầu lỗi ở tầng mạng (DNS, từ chối kết nối, TLS, đứt kết nối, hết giờ chờ) trên địa chỉ đang dùng được gửi lại **một lần** sang địa chỉ kia. GET luôn được gửi lại; lệnh có `idempotency-key` cũng vậy; các ghi khác chỉ gửi lại khi lỗi xảy ra trước khi gửi (DNS, kết nối, TLS). Địa chỉ nào trả lời thì thành địa chỉ đang dùng và được nhớ. Khi đang ở địa chỉ dự phòng, app hỏi lại `/v1/health` của địa chỉ chính mỗi 15 phút và khi mở lại app, rồi quay về ngay khi nó trả lời. App chỉ báo offline khi cả hai địa chỉ đều lỗi mạng; lỗi HTTP 5xx không tính là offline. Cài đặt > Giới thiệu > "Kết nối máy chủ" cho biết đang dùng "Máy chủ chính" hay "Máy chủ dự phòng", lần liên lạc thành công gần nhất và loại lỗi mạng gần nhất (không hiện địa chỉ).

## Lưu ý

- APK phải được ký bằng **cùng khóa** với bản đang cài; nếu khác, Android từ chối cài đè.
- API GitHub không xác thực giới hạn 60 lần/giờ cho mỗi IP; app bỏ qua lỗi này khi tự kiểm tra và báo người dùng khi kiểm tra thủ công.
- Không đánh dấu release là pre-release/draft nếu muốn app nhận được: app chỉ đọc `releases/latest`.
