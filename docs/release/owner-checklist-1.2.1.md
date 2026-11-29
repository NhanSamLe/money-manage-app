# Việc chủ app cần làm - MoMa 1.2.1 và LiMa 1.0.0

Tôi (Claude) đã làm sẵn:
- Commit toàn bộ code lên nhánh `dev`.
- Tạo và đặt secret cho Worker: `CRON_TICK_SECRET`, `MAINT_SECRET`, `NEWS_INGEST_SECRET`, `INTEGRATIONS_KEY`.
- Tạo và đặt secret cho GitHub: `MOMA_CRON_TICK_SECRET`, `MOMA_MAINT_SECRET`, `MOMA_NEWS_INGEST_SECRET`.
- Gộp SQL thành một file.

Bạn làm theo thứ tự dưới đây.

## Bước 1 - Chạy SQL (bắt buộc, làm trước tiên)

1. Mở Supabase.
2. Vào SQL Editor.
3. Kiểm tra URL trình duyệt có mã project `dedjaugwvhipnxbwxaav` (đúng project API đang dùng).
   Dán toàn bộ nội dung file:
   `supabase/pending/apply-catchup-013-031-tru-023.sql`
   (DB thật thiếu 013 đến 022, đã có 023. File chạy trong một transaction: lỗi thì không ghi gì.)
4. Bấm Run.
5. Nhắn tôi: "đã chạy SQL".

Sau khi bạn nhắn, tôi sẽ:
- Triển khai API mới.
- Phát hành MoMa 1.2.1.
- Phát hành LiMa 1.0.0.
- Cập nhật nhánh `main` (website LiMa lên mạng).

Không triển khai API trước khi chạy SQL, vì API mới cần bảng và hàm mới.

## Bước 2 - Cập nhật và cài app

1. MoMa: Cài đặt → Kiểm tra cập nhật → Cập nhật ngay.
2. LiMa: tải APK từ trang phát hành tôi gửi, cài đặt.
3. Đăng nhập LiMa bằng đúng tài khoản MoMa.

## Bước 3 - Cấp quyền cho LiMa trên điện thoại

- Thông báo: Cho phép.
- Vị trí: "Luôn cho phép" (check-in nhật ký, nhắc theo địa điểm).
- Truy cập dữ liệu sử dụng: bật cho LiMa (học thói quen dùng điện thoại).
- Quyền đọc thông báo: bật cho LiMa (nhắc trả lời Messenger và Zalo).
- Health Connect: cho phép bước chân, giấc ngủ, nhịp tim, tập luyện.
- Pin: chọn "Không hạn chế" cho cả MoMa và LiMa.

## Bước 4 - Hóa đơn qua email (tùy chọn)

Cloudflare (Email Routing của tên miền superaicore.indevs.in):
1. Bật Email Routing nếu chưa bật.
2. Tạo địa chỉ `receipts@superaicore.indevs.in`.
3. Tạm thời đặt hành động: "Send to an email" → Gmail của bạn.

Gmail:
4. Cài đặt → Chuyển tiếp và POP/IMAP → Thêm địa chỉ chuyển tiếp → `receipts@superaicore.indevs.in`.
5. Mã xác nhận sẽ về hộp thư Gmail của bạn → nhập mã.
6. Tạo bộ lọc:
   - Từ: `shopee.vn OR lazada.vn OR tiki.vn OR grab.com OR evn.com.vn OR evnhcmc.vn OR evnhanoi.vn OR sawaco.com.vn OR fpt.vn OR viettel.com.vn OR vnpt.vn OR vietnamairlines.com OR vietjetair.com OR bambooairways.com OR agoda.com OR booking.com OR cgv.vn OR lottecinemavn.com`
   - Đây đúng là danh sách người gửi LiMa chấp nhận. Thư từ nơi khác bị bỏ qua.
   - Hành động: Chuyển tiếp tới `receipts@superaicore.indevs.in`.

Cloudflare:
7. Sửa địa chỉ `receipts@` → hành động "Send to a Worker" → `moma-api`.

LiMa:
8. Tích hợp → Hóa đơn qua email → nhập địa chỉ Gmail của bạn → Bật.

## Bước 5 - Google Lịch (tùy chọn)

1. Google Lịch trên máy tính → Cài đặt → chọn lịch của bạn.
2. Chép "Địa chỉ bí mật ở định dạng iCal".
3. LiMa → Tích hợp → Lịch → Dán địa chỉ iCal bí mật.

## Bước 6 - Đổi các khóa đã lộ trong chat (nên làm sớm)

Các khóa từng dán trong chat cần đổi:
- DeepSeek API key.
- SePay API token.
- Mật khẩu GitHub.

Sau khi tạo khóa DeepSeek mới:
1. Mở terminal ở thư mục `apps/api`.
2. Chạy `npx wrangler secret put DEEPSEEK_API_KEY`.
3. Dán khóa mới, Enter.

Sau khi tạo SePay token mới: làm tương tự với `SEPAY_API_TOKEN`.

## Bước 7 - Sao lưu khóa ký app (bắt buộc, một lần)

Thư mục `C:\Users\Le Dao Nhan Sam\MoMa-keys` chứa khóa ký MoMa và LiMa (mới tạo `lima-release.jks`).
- Chép cả thư mục vào USB hoặc kho mật khẩu riêng.
- Không đưa lên GitHub, Google Drive công khai hay chat.
- Mất khóa này thì điện thoại không cài được bản cập nhật mới, phải gỡ app và cài lại.

## Bước 8 - Tùy chọn thêm

- Supabase → Authentication → JWT expiry: đặt 900 (15 phút) để phiên đăng nhập bị lộ hết hạn nhanh.
- Giá vàng BTMC: nếu có khóa BTMC, thêm secret GitHub `MOMA_BTMC_KEY`. Không có thì bỏ qua, tin giá vàng vẫn lấy từ nguồn khác.
- Cầu chì chi phí AI: MoMa → Cài đặt → Thiết bị & bảo mật → bật nếu muốn MoMa dừng AI khi chi phí trong ngày tăng bất thường. Mặc định tắt.
