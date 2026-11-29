<div align="center">

<img src="../../docs/images/lima/logo.png" alt="Logo LiMa" width="112" height="112">

# LiMa - Life Manage

**Trợ lý quản lý thời gian và cuộc sống: tự lập lịch mỗi ngày, hiểu thói quen, nhắc đúng lúc.**

LiMa là ứng dụng Android quản lý thời gian và đời sống cho một chủ sở hữu, anh em với
[MoMa](../../README.md) (quản lý tiền). Bạn chủ yếu nhắn một câu, LiMa tự xếp lịch cả ngày, ghi lại
những gì đã làm và gợi ý cải thiện mỗi tuần. Hai app dùng chung một tài khoản, một máy chủ và một Trợ lý,
nhưng cài đặt tách riêng.

![Android](https://img.shields.io/badge/Android-7.0%2B-3DDC84?logo=android&logoColor=white)
![Flutter](https://img.shields.io/badge/Flutter-02569B?logo=flutter&logoColor=white)
![Cloudflare Workers](https://img.shields.io/badge/Cloudflare%20Workers-F38020?logo=cloudflareworkers&logoColor=white)
![Supabase](https://img.shields.io/badge/Supabase-3FCF8E?logo=supabase&logoColor=white)

[Website](https://nhansamle.github.io/money-manage-app/lima/) -
[MoMa](../../README.md) -
[Kiến trúc chung](../../docs/architecture-life-platform.md)

<br>

<img src="../../docs/images/lima/today-light.png" alt="Màn Hôm nay: tiến độ ngày, việc đã làm buổi sáng, lịch hôm nay" width="240">
<img src="../../docs/images/lima/assistant.png" alt="Trợ lý dựng lịch buổi tối từ một câu nhắn" width="240">
<img src="../../docs/images/lima/today-dark.png" alt="Màn Hôm nay ở giao diện tối" width="240">

<sub>Ảnh là màn hình thiết kế đã duyệt (bản dựng mẫu), không phải ảnh chụp từ dữ liệu thật.</sub>

</div>

---

## Mục lục

- [Tính năng](#tính-năng)
- [Tích hợp](#tích-hợp)
- [Sắp có](#sắp-có)
- [Quyền riêng tư và bảo mật](#quyền-riêng-tư-và-bảo-mật)
- [Kiến trúc](#kiến-trúc)
- [Cài đặt](#cài-đặt)
- [Phát triển](#phát-triển)

## Tính năng

### Lịch cả ngày tự lập

- Khuôn ngày riêng cho **Ngày thường**, **Thứ 7** và **Chủ nhật**: giờ ngủ, đi làm, ăn, di chuyển.
- Lịch ngày mai tự lập lúc 21:30, làm mới lúc 04:30.
- Gộp sự kiện lặp, sự kiện một lần, thói quen và việc cần làm vào một dòng thời gian.
- Việc cần làm tự xếp vào giờ trống theo hạn, độ ưu tiên và giờ bạn tỉnh táo nhất.
- Trùng giờ có đề xuất dời một chạm.
- Việc chưa xong tự chuyển sang hôm sau, không mất việc nào.

<img src="../../docs/images/lima/day-24h.png" alt="Lịch cả ngày 24 giờ với vạch giờ hiện tại và ô trống" width="220">
<img src="../../docs/images/lima/month.png" alt="Lịch tháng với chấm mật độ và tra cứu bận rảnh" width="220">

### Tra cứu bận hay rảnh

- Hỏi kiểu *"thứ 5 có bận không?"* hoặc *"tháng sau có việc gì?"*.
- Tra được tới 400 ngày, gồm cả sự kiện lặp.
- Có cả hạn nợ, hóa đơn định kỳ và kế hoạch đi chơi từ MoMa.
- Ngày tương đối tiếng Việt (mai, cuối tuần, thứ 5 tuần sau, 15/12) được hiểu bằng luật, không tốn AI.

### Nhắn nhanh

- *"12h ăn cơm"*, *"7h30-11h30 làm việc"*, *"tối nay 8h học tiếng Anh 1 tiếng"*.
- Câu rõ ràng được đọc bằng luật; AI chỉ dùng khi câu mơ hồ.
- *"Về nhà muộn 30 phút"*: phần còn lại của ngày tự dời theo.

### Thói quen và tổng kết tuần

- Vòng tiến độ, chuỗi ngày liên tục, bảng 7 ngày.
- Tổng kết tuần: thời gian của bạn đi đâu, kèm 3 gợi ý cho tuần tới.
- Có tín hiệu chi tiêu từ MoMa (ăn khuya, Grab) khi giúp ích.

<img src="../../docs/images/lima/habits.png" alt="Thói quen: chuỗi ngày, vòng tiến độ, bảng tuần" width="220">
<img src="../../docs/images/lima/week-review.png" alt="Tổng kết tuần với gợi ý cho tuần tới" width="220">

### Trợ lý chung với MoMa

- Một Trợ lý cho cả hai app; mở từ LiMa thì ưu tiên thời gian và đời sống.
- Xếp lịch từ một câu, việc nhẹ tự làm kèm **Hoàn tác**, việc quan trọng cần một chạm xác nhận.
- Nội dung từ bên ngoài (email, tin nhắn, ghi chú) không bao giờ tự kích hoạt hành động.

### Nhật ký riêng tư

- Ghi chép, tâm trạng 5 mức, ảnh, địa điểm.
- **Mã hóa đầu-cuối trên máy**; máy chủ chỉ giữ bản mã.
- Tự khóa sau 1 phút, chặn chụp màn hình.

### Check-in và hành trình

- Một chạm lưu nơi bạn đang ở, bản đồ OpenStreetMap.
- Tọa độ làm tròn khoảng 100 m.
- Liên kết khoản chi MoMa trong khoảng 60 phút quanh lúc check-in.

<img src="../../docs/images/lima/journal.png" alt="Nhật ký có nhãn đã mã hóa và chọn tâm trạng" width="220">
<img src="../../docs/images/lima/checkin.png" alt="Bản đồ hành trình hôm nay và nút Check-in" width="220">

## Tích hợp

Tất cả miễn phí, mỗi tích hợp có công tắc riêng, mặc định tắt. Quyền chỉ được xin khi bạn bật.

| Tích hợp | Làm gì |
|---|---|
| Tự check-in theo vùng | Đến hoặc rời Nhà, Công ty, Trường là tự ghi giờ |
| Google Calendar | Nhập lịch qua địa chỉ iCal riêng; xuất lịch LiMa ra link riêng để Google Calendar đăng ký |
| Thời khóa biểu | Nhập từ file .ics hoặc chữ dán vào |
| Thời tiết (Open-Meteo) | Báo mưa trước giờ đi, gợi ý chạy bộ, cộng thêm thời gian đi lại khi mưa |
| Âm lịch và ngày lễ | Rằm, mùng 1, Tết, giỗ theo âm lịch; tính ngay trên máy |
| Gmail: hóa đơn và đặt chỗ | Bộ lọc Gmail chuyển tiếp riêng thư hóa đơn; ghi vào MoMa sau khi bạn xác nhận |
| Gmail: thư cần chú ý | Chấm điểm thông báo Gmail ngay trên máy; thư OTP không bao giờ được lưu |
| Messenger và Zalo | Nhắc trả lời chat 1-1, bỏ qua nhóm công việc; gợi ý trả lời, bạn chạm mới gửi |
| Nói với LiMa | Ô trong thanh kéo xuống và lối tắt giữ biểu tượng app |

## Sắp có

- Tiện ích màn hình chính: Tiếp theo, Hôm nay, Thói quen, Nhắn nhanh, Tâm trạng.
- Học thói quen dùng điện thoại (chỉ số tổng theo ngày, không lấy nội dung).
- Health Connect: bước chân, giấc ngủ, tập luyện.
- Két mật khẩu mã hóa đầu-cuối.
- Mức năng lượng theo giờ và các công cụ tư duy.
- Mở khóa nhật ký bằng vân tay.
- Nhập thời khóa biểu từ ảnh chụp.

## Quyền riêng tư và bảo mật

- **Nhật ký**: mã hóa trên máy (AES-256-GCM, khóa bọc bằng Argon2id), máy chủ chỉ nhận bản mã,
  có mã khôi phục hiện một lần. Mất cả mã chính lẫn mã khôi phục thì không ai mở lại được.
  Két mật khẩu (sắp có) dùng cùng mô hình, với mật khẩu chủ riêng.
- **Tin nhắn**: không lưu và không gửi nội dung tin nhắn; chỉ người gửi, thời điểm và một mã băm để chống trùng.
  Nội dung chỉ đi tới AI khi bạn bật "Gợi ý trả lời" và mở thẻ gợi ý.
- **Xử lý trên máy trước**: chấm điểm thư, đọc âm lịch, nhắc trả lời đều chạy trên điện thoại.
- **Máy chủ**: mọi API cần đăng nhập, đúng chủ tài khoản và đúng thiết bị; cơ sở dữ liệu chỉ máy chủ truy cập được.
- **Android**: thành phần app mặc định không mở cho app khác, chặn sao lưu, chỉ dùng HTTPS, chặn chụp màn hình
  ở màn nhạy cảm.

## Kiến trúc

```
 MoMa (Android, tài chính) ─┐                      ┌─ Supabase Postgres
                            ├─ Cloudflare Worker ──┤   pf_*  tài chính
 LiMa (Android, cuộc sống) ─┘   moma-api           │   lf_*  đời sống
                                 /v1/...            │   kn_*  tri thức
                                 /v1/life/...       └─ R2: ảnh; KV: dữ liệu tạm
```

- Một tài khoản, một máy chủ, một Trợ lý; cài đặt và thiết bị tách riêng cho từng app.
- Chỉ dùng gói miễn phí (Cloudflare, Supabase, R2); chỉ trả tiền AI (DeepSeek) theo lượng dùng.
- Chi tiết: [docs/architecture-life-platform.md](../../docs/architecture-life-platform.md).

## Cài đặt

LiMa chưa phát hành bản cài. Khi phát hành, file APK sẽ có tại
[GitHub Releases](https://github.com/NhanSamLe/money-manage-app/releases) cùng MoMa.
Đăng nhập bằng tài khoản MoMa của bạn.

## Phát triển

```bash
cd apps/lima
flutter pub get
flutter analyze
flutter test
flutter build apk --debug
```

Máy chủ dùng chung với MoMa trong `apps/api`; cơ sở dữ liệu trong `supabase/migrations` (LiMa: 023 trở đi).

**Công nghệ:** Flutter, Riverpod, go_router, flutter_secure_storage, geolocator, flutter_map (OpenStreetMap),
Cloudflare Workers (Hono, zod), Supabase Postgres, Cloudflare R2 và KV, DeepSeek.
