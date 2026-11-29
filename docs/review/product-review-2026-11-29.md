# Đánh giá sản phẩm MoMa — 29/11/2026

Người đánh giá: reviewer sản phẩm + UX độc lập. Phạm vi: `apps/android/lib/features/**`, các API và SQL phía sau
(`apps/api/src`, `supabase/migrations`), tài liệu `docs/`. LiMa không thuộc phạm vi. Đây là bản đánh giá, không sửa code.

Các việc **đang làm** nên không báo là thiếu, nhưng vẫn góp ý thiết kế nếu thấy trong code: sửa đầy đủ giao dịch, sửa
ảnh chứng từ, lọc giao dịch đã hủy, đưa tiền chưa phân loại vào tổng, các mục bảo mật trong `docs/security/audit-2026-11-29.md`.
Dòng nào trùng với các việc đó được ghi **(đang làm)**.

## Tóm tắt

- **Tính tiền vẫn có chỗ sai do thiết kế.** Có 4 cơ chế tự động cùng xử lý một giao dịch: ghép chuyển khoản/gộp trùng,
  tự gạch nợ, định kỳ và chia tiền, tự phân loại. Cơ chế nào "nhận" giao dịch trước thì khóa nó lại, nên cơ chế khác không gộp
  hay ghép được nữa. Ví dụ: trả tiền điện từ TPBank qua MoMo, khoản TPBank đã được quy tắc định kỳ nhận thì thông báo MoMo
  thành khoản chi thứ hai. Ghi cho vay hoặc thu nợ luôn tạo khoản tiền mới, nên khoản ngân hàng đã tự ghi vẫn còn và bị tính hai lần.
- **Màn Giao dịch tính tổng sai.** Bộ lọc, tìm kiếm và thẻ Thu/Chi chỉ chạy trên 50 giao dịch đã tải. Màn Báo cáo lấy số tổng
  từ sổ cái nhưng biểu đồ lại tính trên điện thoại, nên hai con số trên cùng một màn có thể không khớp.
- **Vẫn phải làm tay nhiều chỗ:** chọn tài khoản mỗi lần ghi, gõ lý do hủy, gõ số tài khoản người nhận. Màn Chọn loại nhanh
  chỉ cho chọn danh mục, không có lựa chọn "chuyển giữa tài khoản của tôi" hay "trả nợ".
- **Máy Xiaomi:** MoMa không phát hiện khi MIUI tắt trình đọc thông báo. Tự động ghi có thể ngừng âm thầm.
- **Thông báo dồn dập:** một khoản tiền có thể sinh 2–4 thông báo, chưa kể thông báo của chính app ngân hàng. Mặc định có khoảng
  7 nhắc mỗi ngày và không có giới hạn chung.
- **Quy tắc hiển thị chưa đạt:** khoảng 80 chỗ dùng "·", tiền rút gọn "20k"/"2,1tr" ở chip, dự toán, thông báo và tiện ích.
  Có 22 cỡ chữ khác nhau, khoảng cách lệch lưới 4 px, còn dùng nhiều widget Material thô và màu viết cứng.

| Mức độ | Số mục |
|---|---|
| Phải sửa | 15 |
| Nên sửa | 40 |
| Gợi ý | 19 |

## 1. Tính tiền và thứ tự các cơ chế tự động

Thứ tự hiện tại cho mỗi khoản tiền từ SePay hay thông báo (`http.ts:305-309`, `:523-531`): gửi push "Tiền ra" → ghép
chuyển khoản, gộp trùng → gạch nợ hoặc đề xuất mục tiêu → định kỳ và chia tiền → phân loại. Mỗi bước chạy ngay khi mới có
**một chiều** của giao dịch. Bước nào đã gắn vào giao dịch thì các bước sau loại giao dịch đó ra.

| ID | Mức độ | Màn hình / tính năng | Vấn đề | Vì sao không ổn với chủ app | Đề xuất sửa | File:line | Effort |
|---|---|---|---|---|---|---|---|
| AUTO-01 | Phải sửa | Gộp trùng, ghép chuyển khoản | Giao dịch đã gắn định kỳ, chia tiền hoặc nợ thì không bao giờ được gộp với bản trùng hay ghép với chiều kia. | Trả hóa đơn bằng TPBank qua MoMo: khoản TPBank được quy tắc "tiền điện" nhận, thông báo MoMo thành khoản chi thứ hai. Chi tiêu bị tính đôi, đúng lỗi chủ app ghét nhất. | Chỉ yêu cầu **bản trùng** (bên bị gộp) phải "sạch". Bên giữ lại được phép đã gắn định kỳ/chia/nợ. Khi gộp, chuyển liên kết sang bên giữ. Với ghép chuyển khoản: khi một chiều đã gắn định kỳ thì vẫn đề xuất "Đây là chuyển nội bộ?" và tự gỡ liên kết sai nếu chủ app đồng ý. | `supabase/migrations/20261128000018_same_payment.sql:88-101`; `20261128000010_transfer_pairing.sql:51-62`; `20261128000019_collect_goals.sql:127-138` | M |
| AUTO-02 | Phải sửa | Thứ tự tự động hóa | Tự gạch nợ và chia tiền định kỳ chạy AUTO ngay khi mới có một chiều, trước khi chiều kia của chuyển khoản hoặc bản trùng kịp tới (tối đa 15 phút). | Chuyển 1.600.000 ₫ từ VCB sang MoMo đúng kỳ tiền nhà có thể bị ghi thành "tiền nhà" và tạo nợ cho Nam, Lan. Sau đó ghép chuyển khoản bị chặn. | Viết một "bộ xử lý khoản tiền" duy nhất theo thứ tự: gộp trùng → ghép chuyển khoản → gạch nợ → định kỳ/chia → phân loại. Khoản BANK/NOTIFICATION có thể là một chiều của chuyển nội bộ thì gạch nợ và chia chỉ được **đề xuất** trong 15 phút đầu; lượt cron sau 15 phút mới được tự ghi. Phân loại vẫn chạy ngay. | `apps/api/src/entrypoints/http.ts:305-309`, `:523-531`; `routes-collect.ts:86-125`; `routes-splits.ts:84-140` | M |
| AUTO-03 | Phải sửa | Công nợ (Thêm công nợ, Ghi thu/trả), Trợ lý "Nam mượn 500k" | `DEBT_CREATE`/`DEBT_REPAY` luôn tạo khoản tiền mới. Không có cách biến khoản ngân hàng đã tự ghi thành gốc nợ hay lần trả. | Chuyển cho Nam vay qua VCB thì SePay hoặc thông báo đã ghi đó là chi tiêu. Ghi thêm công nợ làm số dư bị trừ hai lần và chi tiêu phồng lên. Chủ app phải tự đi hủy khoản ngân hàng. | Thêm `from_tx_id` cho DEBT_CREATE/DEBT_REPAY, làm giống `collect_apply`: đảo giao dịch đã bắt rồi ghi lại thành gốc nợ hoặc lần trả, cùng tài khoản, giờ và số tiền. Form công nợ có mục "Từ giao dịch đã có", gợi ý sẵn các khoản cùng số tiền ±2 ngày. Bước LEND/BORROW của Trợ lý nhận trường `tx` như EXPENSE. Chi tiết giao dịch có nút "Đây là cho vay/trả nợ". | `apps/api/src/modules/ledger/command-schemas.ts:63-82`; `apps/android/lib/features/planning/debts_view.dart:767-787`; `apps/api/src/modules/ai/agent.ts:85` | M |
| AUTO-04 | Phải sửa | Chi tiết giao dịch → Hủy giao dịch | Cho phép hủy giao dịch từ ngân hàng/thông báo và cả chuyển khoản đã tự ghép. Hủy chuyển khoản đã ghép làm mất cả hai chiều. | Tiền thật đã đi. Hủy làm số dư MoMa lệch ngân hàng, sinh "chênh lệch số dư" và sai báo cáo. Chủ app muốn "sửa thành đúng" chứ không muốn xóa tiền. | Với nguồn BANK/NOTIFICATION, đổi nút thành "Khoản này sai?" mở sheet một chạm: *Trùng với khoản khác* (gộp) / *Chuyển giữa tài khoản của tôi* (ghép) / *Không tính vào thu chi* / *Sửa số tiền, loại*. Chuyển khoản đã ghép chỉ có "Tách ra". Máy chủ chặn TX_REVERSE trên `transfer_tx` của cặp AUTO/CONFIRMED (mã lỗi mới `TRANSFER_PAIRED`). **(đang làm** phần sửa giao dịch). | `apps/android/lib/features/transactions/tx_detail_page.dart:413-422`; không có chặn trong `20261128000010_transfer_pairing.sql` | M |
| AUTO-05 | Nên sửa | Thông báo đẩy theo giao dịch | Push "Tiền ra -200.000 đ" gửi trước khi các bước tự động chạy, sau đó mỗi bước lại gửi push riêng (chưa rõ loại, đã gạch nợ, đã chia). | Một lần trả tiền thành 2–4 thông báo, cộng thông báo của app ngân hàng. Push đầu còn có thể sai, ví dụ thực ra là chuyển nội bộ. | Gửi **một** push sau khi bộ xử lý xong (dùng `waitUntil`), ghi kết quả cuối, ví dụ "Ăn uống -45.000 ₫ - VCB", "Nam trả nợ 535.000 ₫", "Chưa rõ loại" kèm 2 nút loại gợi ý. Thêm tùy chọn tắt push tiền vào/ra cho tài khoản mà app ngân hàng đã tự báo. | `http.ts:305`, `:581-592`; `routes-classify.ts:240+`; `routes-collect.ts:94-110`; `routes-splits.ts:128-138` | M |
| AUTO-06 | Nên sửa | Nhắc nhở | Không có giới hạn thông báo chung mỗi ngày. Mặc định bật 3 nhắc bữa, kiểm tra tiền mặt 21:30, tổng kết 22:00, nhịp chi, nhắc khoản quen, gợi ý mục tiêu. | Chủ app muốn trợ lý "không spam". Hai thông báo tối chỉ cách nhau 30 phút. | Giới hạn chung tối đa 5 thông báo không phải giao dịch mỗi ngày. Gộp 21:30 và 22:00 thành một "Tổng kết tối". Bỏ nhắc bữa khi bữa đó đã có khoản ăn uống tự ghi. | `apps/api/src/modules/reminders/settings.ts:38-48` | S |
| AUTO-07 | Gợi ý | Giờ im lặng | Logic giờ im lặng viết lại 3–4 lần ở các module khác nhau. | Dễ lệch nhau, thông báo lọt vào ban đêm. | Dùng một hàm `vnQuiet(now)` chung. | `routes-collect.ts` (isQuiet), `routes-plans.ts:334`, `routes-classify.ts` (vnParts) | S |
| AUTO-08 | Nên sửa | Trợ lý ghi chi | Trợ lý chỉ điền vào khoản đã có khi khoản đó "chưa rõ loại". Khoản ngân hàng đã được AI phân loại thì Trợ lý ghi mới. | "Trưa ăn phở 50k" sau khi VCB đã ghi 50.000 ₫ Ăn uống tạo ra khoản trùng. Gộp trùng chỉ đề xuất, và chỉ khi cùng tài khoản. | Tìm khoản tự ghi cùng số tiền trong ±2 giờ dù đã phân loại hay chưa. Có thì dùng TX_ANNOTATE (thêm ghi chú/nơi chi), không ghi mới. | `apps/api/src/modules/ai/agent.ts:83`, `:179-200` | S |

## 2. Giao dịch (danh sách, chi tiết, sửa, hủy)

| ID | Mức độ | Màn hình / tính năng | Vấn đề | Vì sao không ổn với chủ app | Đề xuất sửa | File:line | Effort |
|---|---|---|---|---|---|---|---|
| TX-01 | Phải sửa | Giao dịch: lọc, tìm, thẻ tổng | Bộ lọc, tìm kiếm và thẻ Thu/Chi/Chênh lệch chỉ tính trên các trang đã tải (50 khoản). API không lọc theo gì cả. | Lọc "Tháng trước" ra thiếu, tổng tiền sai mà không hề báo. | `GET /v1/transactions` nhận `from,to,kind,category,account,q,status`, trả kèm `totals` tính từ sổ cái. App gửi bộ lọc lên máy chủ và tải thêm khi cuộn. | `apps/android/lib/features/transactions/transactions_page.dart:95-122`; `apps/api/src/entrypoints/http.ts:207-215` | M |
| TX-02 | Phải sửa | Giao dịch: thẻ tổng, số trên chip | Thẻ tổng và số đếm trên chip cộng cả khoản đã hủy và bản gốc của khoản đã sửa. Tổng theo ngày thì đã loại các khoản này. | Hai con số trên cùng màn khác nhau, và sửa một khoản là bị tính đôi. **(đang làm** lọc khoản đã hủy). | Loại `isVoid` ở mọi tổng và mọi số đếm. Mặc định ẩn khoản đã hủy, có chip bật/tắt. | `transactions_page.dart:117-122`, `:196`, so với `:688-693` | S |
| TX-03 | Phải sửa | Chi tiết giao dịch | `txKindLabel` thiếu EXPENSE/INCOME, nên dòng "Loại" hiện "Giao dịch" và tiêu đề khoản chưa có danh mục cũng là "Giao dịch". | Thông tin cơ bản nhất bị sai. | Thêm `'EXPENSE' => 'Chi tiêu'`, `'INCOME' => 'Thu nhập'`. | `transactions_page.dart:884-910`; `tx_detail_page.dart:230`, `:358` | S |
| TX-04 | Phải sửa | Mở giao dịch từ thông báo đẩy | Trang chi tiết chỉ tìm trong danh sách đã tải. Không có API lấy một giao dịch. | Chạm push của khoản cũ, hoặc khi danh sách chưa làm mới, thì thấy "Không tìm thấy giao dịch", tức là đi vào ngõ cụt. Khoản đã bị ghép hoặc gộp thì mở ra thấy "Đã hủy". | Thêm `GET /v1/transactions/:id` trả kèm khoản thay thế (`related`, `transfer_tx`, `keep_tx`) và một provider theo id. Mở tới khoản cuối cùng có hiệu lực. | `tx_detail_page.dart:79-99`, `:184-191` | S |
| TX-05 | Nên sửa | Hủy giao dịch | Phải gõ lý do (ô điền sẵn "Nhập nhầm"). Hộp thoại là `AlertDialog` riêng, không có vòng icon chuẩn. | Bắt gõ một việc hệ thống tự đoán được. Không đúng mẫu hộp thoại chuẩn. | Dùng `showConfirmDialog` kèm chip lý do: Nhập nhầm / Trùng / Không phải của tôi / Khác (Khác mới mở ô nhập). | `tx_detail_page.dart:604-680`; bản trùng ở `tx_sheets.dart:37-65` | S |
| TX-06 | Nên sửa | Chi tiết giao dịch | Nút "Hủy giao dịch" vẫn hiện với hóa đơn đã chia, bấm xong mới báo lỗi SPLIT_LINKED. Với khoản công nợ thì nút xám mà không giải thích ngay cạnh nút. | Bấm xong mới biết là không làm được. | Ẩn nút, hoặc hiện kèm ⓘ "Hoàn tác chia tiền trước", có nút "Hoàn tác chia" ngay đó. | `tx_detail_page.dart:396-422` | S |
| TX-07 | Nên sửa | Dòng giao dịch | Dòng phụ ghép giờ, tài khoản, trạng thái bằng " • ". | Vi phạm quy tắc "mỗi dòng một ý, không dùng chấm giữa". | Giờ và tài khoản để một dòng, nối bằng " - ". Trạng thái (Chờ đồng bộ/Đã hủy/Đã sửa) làm thành huy hiệu riêng. | `transactions_page.dart:820-863` | S |
| TX-08 | Nên sửa | Sheet bộ lọc | Nút "Xóa lọc" nằm ở góc và nút còn lại là "Đóng", không theo mẫu Đặt lại/Áp dụng. "Loại" bị lặp với chip ngoài màn. Huy hiệu không đếm Loại. Lựa chọn dùng dropdown thay vì chip. | Sai mẫu bộ lọc chủ app đã định. | Chân sheet có hai nút bằng nhau "Đặt lại" và "Áp dụng". Thời gian, danh mục, tài khoản là chip. Bỏ Loại trong sheet hoặc đếm nó vào huy hiệu. | `transactions_page.dart:418-583`, `:318-322` | S |
| TX-09 | Gợi ý | Tìm giao dịch | Chỉ tìm theo nơi chi, ghi chú, danh mục. Không tìm được theo số tiền, tài khoản, nội dung chuyển khoản. | Tìm "535000" hay "VCB" không ra gì. | Làm cùng tham số `q` phía máy chủ ở TX-01. | `transactions_page.dart:21-28` | S |
| TX-10 | Nên sửa | Danh sách giao dịch | Dùng `ListView(children:)` nên mọi nhóm ngày được dựng cùng lúc. "Tải thêm" phải bấm tay. | Tải nhiều trang thì giật. Thêm một thao tác thừa. | Dùng `ListView.builder` hoặc Sliver, tự tải khi cuộn gần cuối. | `transactions_page.dart:127-259` | S |
| TX-11 | Gợi ý | Danh sách giao dịch | Chưa có lọc nhanh "Chưa rõ loại" và "Chờ đồng bộ". | Phải vào màn khác mới xử lý được. | Thêm 2 chip trạng thái cạnh chip "Đã hủy" **(đang làm)**. | `transactions_page.dart:180-205` | S |
| TX-12 | Gợi ý | Mã nguồn | `TxDetailSheet` không còn được dùng ở đâu, lặp lại trang chi tiết (có cả nút hủy riêng). | Dễ sửa nhầm chỗ, giao diện lệch nhau. | Xóa. | `tx_sheets.dart:29-170` | S |
| TX-13 | Nên sửa | Thuật ngữ loại giao dịch | "Chuyển khoản" là tên loại "chuyển giữa tài khoản của mình", màn ghi nhanh lại viết "Chuyển". | Người Việt gọi chuyển cho bạn bè cũng là "chuyển khoản", trong khi khoản đó là chi tiêu. Dễ chọn nhầm, sai tiền. | Đổi thành "Chuyển nội bộ" (hoặc "Giữa tài khoản của tôi") ở mọi nơi. | `transactions_page.dart:188`, `:887`; `quick_entry_page.dart:267`; `tx_detail_page.dart:330` | S |
| TX-14 | Gợi ý | Chi tiết khoản đã hủy | Không hiện lý do và thời điểm hủy. | Không đối chiếu lại được. | Thêm dòng "Lý do hủy" và giờ hủy. | `tx_detail_page.dart:275-281` | S |

## 3. Ghi nhanh (trong app và ngoài app)

| ID | Mức độ | Màn hình / tính năng | Vấn đề | Vì sao không ổn với chủ app | Đề xuất sửa | File:line | Effort |
|---|---|---|---|---|---|---|---|
| QE-01 | Phải sửa | Thêm giao dịch | Không chọn sẵn tài khoản và danh mục, lần nào cũng phải chọn. Khung ghi nhanh ngoài app thì nhớ tài khoản cuối. | Hỏi lại thứ hệ thống đã biết, ngược với "tự động trước". | Mặc định tài khoản dùng gần nhất hoặc nhiều nhất theo buổi (tiền mặt buổi sáng...). Danh mục xếp theo tần suất, hiện 8 cái đầu kèm "Khác". Dùng chung logic với khung ngoài app. | `apps/android/lib/features/transactions/quick_entry_page.dart:42-44`; `widgets/quick_entry_overlay.dart:148-167` | S |
| QE-02 | Nên sửa | Thêm giao dịch | Không chọn được giờ. Đổi ngày thì giờ lấy theo hiện tại. | Ghi bữa tối hôm qua vào lúc 08:00 sáng nay sai giờ, và nhắc bữa ăn bị lệch theo. | Ô "Ngày và giờ" cùng các chip nhanh "Sáng nay", "Trưa nay", "Tối qua". | `quick_entry_page.dart:375-395` | S |
| QE-03 | Nên sửa | Mô tả nhanh | Chỉ đọc câu khi bấm Enter. Lỗi chứa ví dụ "vd 65k, 1,5tr". Bộ đọc câu ở máy khác với Trợ lý. | Gõ xong không thấy form tự điền. Có ví dụ và định dạng rút gọn mà chủ app đã cấm. | Đọc ngay khi gõ (debounce), dùng chung bộ đọc với Trợ lý/máy chủ. Lỗi chỉ ghi "Chưa thấy số tiền". | `quick_entry_page.dart:205-223` | S |
| QE-04 | Nên sửa | Lưu giao dịch | Một `commandId` dùng cho cả form. Nếu máy chủ từ chối, sửa lại rồi lưu thì gửi lại cùng mã với nội dung khác, có thể bị DUPLICATE_KEY_MISMATCH. | Lỗi khó hiểu đúng lúc đang sửa. | Giữ nguyên mã chỉ khi lỗi mạng hoặc hết thời gian. Lỗi nghiệp vụ thì tạo mã mới khi nội dung đổi. | `quick_entry_page.dart:52`, `:165-200` | S |
| QE-05 | Nên sửa | Hai bản ghi nhanh | `QuickEntryPage` và `QuickEntryOverlay` là hai bản riêng, hành vi lệch nhau. Bản trong app dùng `AppBar`, `ChoiceChip`, `FilledButton` thô và nút Lưu không dính đáy màn. | Hai trải nghiệm khác nhau cho cùng một việc. Sai chuẩn thành phần riêng và nút dính đáy. | Tách một `QuickEntryForm` dùng chung, nút chính dính đáy. | `quick_entry_page.dart:231-417`; `quick_entry_overlay.dart` | M |
| QE-06 | Gợi ý | Chuyển nội bộ | Không có ô phí. Danh sách "Đến tài khoản" có cả tài khoản gửi. | Phí chuyển khoản là chi tiêu (BR-15) nhưng không ghi được. | Thêm ô phí tùy chọn, loại tài khoản gửi khỏi danh sách nhận. | `quick_entry_page.dart:313-324` | S |

## 4. Trang chủ

| ID | Mức độ | Màn hình / tính năng | Vấn đề | Vì sao không ổn với chủ app | Đề xuất sửa | File:line | Effort |
|---|---|---|---|---|---|---|---|
| HOME-01 | Nên sửa | 3 ô Thu nhập, Chi tiêu, Tiết kiệm | Không ghi kỳ. "Tiết kiệm" bị kẹp ≥ 0 nên chi vượt thu vẫn hiện 0 ₫. | Che mất tín hiệu quan trọng nhất là đang tiêu lố. | Ghi "Tháng 11/2026". Khi âm thì hiện "Chi vượt thu -x ₫" màu đỏ. | `apps/android/lib/features/dashboard/dashboard_page.dart:78-127` | S |
| HOME-02 | Nên sửa | Thẻ tỷ lệ tiết kiệm | Mốc 40% viết cứng, hiện "Chưa đạt mục tiêu 40%". Đầu tháng chưa có thu nhập thì hiện 0% suốt. | Không hợp với sinh viên sống bằng trợ cấp, dễ gây nản. | Mục tiêu học từ lịch sử hoặc cho đặt. Ẩn thẻ khi thu nhập tháng bằng 0. Thêm ⓘ giải thích. | `dashboard_page.dart:511-576` | S |
| HOME-03 | Nên sửa | Bố cục trang chủ | Khoảng 11 khối xếp chồng. Hai thẻ cùng hỏi chuyện ăn: chip món quen và "Bữa ăn hôm nay". | Quá dài và lặp. Việc cần xử lý bị chìm. | Gom thành một thẻ "Việc cần bạn" (số việc và việc đầu tiên, gồm ghép chuyển khoản, chưa rõ loại, trùng, nợ). Gộp bữa ăn vào chip món quen. | `dashboard_page.dart:89-139` | M |
| HOME-04 | Gợi ý | Danh sách tài khoản | Hiện tên và tên ngân hàng lặp nhau ("VCB" / "Vietcombank"). | Một dòng thừa. | Dòng phụ hiện 4 số cuối hoặc nguồn đồng bộ. | `dashboard_page.dart:202-215` | S |
| HOME-05 | Gợi ý | Ẩn số tiền | Trạng thái ẩn không được nhớ giữa các lần mở app. | Lần nào mở cũng phải bấm lại. | Lưu tùy chọn này (theo khóa app). | `dashboard_page.dart:34` | S |

## 5. Thông báo trong app và việc cần xử lý

| ID | Mức độ | Màn hình / tính năng | Vấn đề | Vì sao không ổn với chủ app | Đề xuất sửa | File:line | Effort |
|---|---|---|---|---|---|---|---|
| NOTI-01 | Nên sửa | Chuông "Cần xử lý" | Thiếu đề xuất ghép chuyển khoản (chỉ có ở trang chủ). Chênh lệch số dư chỉ nằm trên máy. | Không có một chỗ duy nhất để xử lý hết việc. | Một provider tổng hợp mọi việc chờ quyết định, dùng chung cho huy hiệu chuông, thẻ trang chủ và hộp thư. | `apps/android/lib/features/notifications/notifications.dart:57-260`; `dashboard_page.dart:89` | S |
| NOTI-02 | Nên sửa | Nội dung push và hộp thư | Định dạng tiền khác với app: "1.500.000 đ", "-200.000đ", "535.000đ", "Bánh mì 20k", "~850k… 2,1tr". Ý nối bằng "•" hoặc "·". | Vi phạm định dạng chuẩn "1.020.000 ₫" ngay ở nơi chủ app nhìn nhiều nhất. | Dùng chung `shared/money.ts formatVnd` (đã ra "x ₫"), cấm k/tr. Thay "·" bằng xuống dòng hoặc " - ". | `apps/api/src/modules/push/onesignal.ts:95-112`; `routes-classify.ts:229`; `modules/collect/collect.ts:3-6`, `:114-147`; `modules/ai/routine.ts:135-137`; `routes-plans.ts:355-417`; `modules/plans/estimate.ts:159-165`; `routes-agent.ts:510-570`; `modules/split/split.ts:280-297` | S |

## 6. Chọn loại nhanh và phân loại

| ID | Mức độ | Màn hình / tính năng | Vấn đề | Vì sao không ổn với chủ app | Đề xuất sửa | File:line | Effort |
|---|---|---|---|---|---|---|---|
| CLS-01 | Phải sửa | Chọn loại nhanh, thẻ "Khoản chi này là gì?" | Chỉ cho chọn danh mục chi hoặc thu. Không có "Chuyển giữa tài khoản của tôi", "Cho X vay", "X trả nợ", "Không tính". | Khoản "chưa rõ" hay chính là chuyển nội bộ hoặc trả nợ. Chủ app buộc phải chọn một danh mục chi/thu nên tổng bị sai. | Thêm hàng lựa chọn thứ hai: *Chuyển nội bộ* (chọn tài khoản kia rồi ghép) / *Cho vay, trả nợ* (chọn người, theo AUTO-03) / *Không tính vào thu chi*. | `apps/android/lib/features/classify/classify_page.dart:420-440`; `tx_detail_page.dart:429-498` | M |
| CLS-02 | Nên sửa | Thẻ chọn loại | Nội dung gốc bị cắt ở 4 dòng bằng "…" và nối bằng "·". Ô ghi chú có gợi ý "Ví dụ: …". | Nội dung chuyển khoản là căn cứ để chọn loại mà lại bị cắt. Vi phạm quy tắc gợi ý trong ô. | Hiện đủ nội dung (thu gọn và có nút mở rộng). Gợi ý ô đổi thành "Nhập ghi chú". | `classify_page.dart:371`, `:392`, `:405-407`, `:470` | S |
| CLS-03 | Gợi ý | Chi tiết giao dịch | Thẻ chọn loại dùng `ActionChip` thô, khác lưới 2 cột ở màn Chọn loại nhanh. | Hai giao diện cho cùng một việc. | Dùng chung widget thẻ chọn loại. | `tx_detail_page.dart:475-492` | S |

## 7. Công nợ và đòi nợ

| ID | Mức độ | Màn hình / tính năng | Vấn đề | Vì sao không ổn với chủ app | Đề xuất sửa | File:line | Effort |
|---|---|---|---|---|---|---|---|
| DEBT-01 | Nên sửa | Thuật ngữ nợ | "Xóa nợ" (không đòi nữa, tính là mất tiền) và "Xóa khoản nợ" (gỡ khoản nhập nhầm) gần như cùng chữ mà nghĩa ngược nhau. | Bấm nhầm là sai tiền. | Dùng "Không đòi nữa" (nợ khó đòi) và "Xóa khoản nhập nhầm". Loại giao dịch đổi thành "Nợ khó đòi" và "Được bỏ qua nợ". | `apps/android/lib/features/planning/debts_view.dart:182`, `:229`, `:672`; `transactions_page.dart:904-907` | S |
| DEBT-02 | Nên sửa | Ghi thu/trả nợ | Không chọn sẵn tài khoản. | Thêm một bước chọn thừa. | Mặc định là tài khoản của khoản gốc hoặc tài khoản hay dùng. | `debts_view.dart` (`_DebtActionSheetState._accountId`, khoảng `:588-600`) | S |
| DEBT-03 | Nên sửa | Trả ngay | Phải gõ số tài khoản và tên chủ tài khoản (gợi ý "VD: LE VAN HUNG"). | Hệ thống đọc được QR và ảnh nhưng vẫn bắt gõ. | Cho chia sẻ hoặc quét ảnh QR của người nhận (đã có OCR và giải mã VietQR), hoặc lấy từ lần chuyển gần nhất cho người đó. | `apps/android/lib/features/collect/collect.dart:741-770` | M |
| DEBT-04 | Gợi ý | Thêm công nợ | Phải chọn giữa "Người đã có" và "Người mới" rồi mới nhập. | Thêm một bước. | Một ô chọn có tìm kiếm, kèm dòng "Thêm 'X'". | `debts_view.dart:816-855` | S |

## 8. Thông báo ngân hàng trên máy, SePay, tài khoản

| ID | Mức độ | Màn hình / tính năng | Vấn đề | Vì sao không ổn với chủ app | Đề xuất sửa | File:line | Effort |
|---|---|---|---|---|---|---|---|
| SYNC-01 | Phải sửa | Trình đọc thông báo trên Xiaomi/MIUI | Không xử lý `onListenerDisconnected`/`requestRebind`. Không lưu "lần cuối đọc được". Không hướng dẫn bật Tự khởi chạy và "Không hạn chế pin" cho MIUI. | MIUI hay tắt trình đọc thông báo. VCB và MoMo ngừng tự ghi mà chủ app không biết, tức là mất dữ liệu âm thầm. | Lưu `last_seen` theo từng app. Cảnh báo trong chuông khi quá 24 giờ không đọc được gì mà vẫn có hoạt động. Thêm nút mở trang Autostart của MIUI (`com.miui.securitycenter`) và cài đặt pin. Gọi `requestRebind`. | `apps/android/android/app/src/main/kotlin/vn/moma/app/MomaNotificationListener.kt:16-48`; `features/notify_capture/notify_capture_page.dart` | M |
| SYNC-02 | Nên sửa | Sửa tài khoản | "Ngân hàng hoặc ví" là ô gõ tự do (gợi ý "Ví dụ: Vietcombank, MoMo"). | Logo và việc khớp thông báo dựa vào thương hiệu. Gõ "VCB" hay "Vietcombank" cho kết quả khác nhau. | Chọn từ danh sách thương hiệu có logo (`brand_data`). | `apps/android/lib/features/accounts/accounts_page.dart:452-466` | S |
| SYNC-03 | Gợi ý | Chênh lệch số dư | Chỉ lưu trên máy. | Mất khi cài lại app, không vào hộp việc chung. | Đẩy lên máy chủ thành một loại việc cần xử lý. | `features/notify_capture/notify_capture_service.dart:273-297` | M |

## 9. Báo cáo

| ID | Mức độ | Màn hình / tính năng | Vấn đề | Vì sao không ổn với chủ app | Đề xuất sửa | File:line | Effort |
|---|---|---|---|---|---|---|---|
| RPT-01 | Phải sửa | Báo cáo tháng | Số tổng lấy từ sổ cái (hóa đơn đã chia chỉ tính phần của mình, gồm phí và nợ khó đòi). Biểu đồ theo ngày/tuần và "thu nhập theo danh mục" lại tính trên máy từ danh sách giao dịch (cộng nguyên hóa đơn đã chia, cộng khoản chưa rõ loại, bỏ phí). | Hai con số trên cùng một màn không khớp, nên mất niềm tin vào cả báo cáo. | Thêm `GET /v1/reports/month` trả số theo ngày, tuần, danh mục thu/chi, tính từ sổ cái bằng cùng logic với `pf_read_dashboard`. | `apps/android/lib/features/reports/report_data.dart:58-118`; `dashboard/reports_page.dart:243` | M |
| RPT-02 | Nên sửa | Đổi tháng | Mỗi lần đổi tháng tải tới 30 trang × 100 giao dịch. | Chậm, tốn quota gói miễn phí. | Hết khi làm RPT-01. | `report_data.dart:11-12`, `:65-86` | — |
| RPT-03 | Nên sửa | Trục biểu đồ | Nhãn trục "350k", "1,2tr". | Vi phạm định dạng chuẩn. | Ghi đơn vị trục "nghìn ₫" và số đầy đủ có dấu chấm, ví dụ "1.200". | `apps/android/lib/core/ui/charts/bar_chart.dart:7-20` | S |
| RPT-04 | Gợi ý | Danh mục trong báo cáo | Chạm vào danh mục không mở danh sách giao dịch của danh mục đó. | Phải tự sang màn Giao dịch lọc lại. | Mở màn Giao dịch đã lọc sẵn (cần TX-01). | `reports_page.dart:650-800` | S |

## 10. Trợ lý tài chính

| ID | Mức độ | Màn hình / tính năng | Vấn đề | Vì sao không ổn với chủ app | Đề xuất sửa | File:line | Effort |
|---|---|---|---|---|---|---|---|
| AI-01 | Nên sửa | ⓘ "Tự động ghi" | Ghi rằng "công nợ, ngân sách… luôn chờ bạn xác nhận". Theo D-023 các việc đó đã tự chạy. | Chủ app hiểu sai Trợ lý được tự làm những gì (liên quan M-01 trong báo cáo bảo mật, **đang làm**). | Viết lại theo đúng hạng rủi ro thật sau khi sửa M-01. | `apps/android/lib/features/assistant/assistant_page.dart:811` | S |
| AI-02 | Nên sửa | Câu trả lời của Trợ lý | Câu lệnh hệ thống không quy định định dạng tiền và giờ, nên model có thể viết "350k", "7h30". | Vi phạm định dạng chuẩn ngay trong chat. | Thêm một dòng quy tắc định dạng vào câu lệnh hệ thống và một bước hậu xử lý bằng regex trước khi hiện. | `apps/api/src/modules/ai/agent.ts:68-104` | S |
| AI-03 | Nên sửa | Tên gọi | Tab, thao tác nhanh và 13 chỗ khác ghi "Trợ lý AI", trong khi tên đúng là "Trợ lý tài chính". | Không đúng tên chủ app đã chọn. | Đổi thống nhất thành "Trợ lý" (tab) và "Trợ lý tài chính" (tiêu đề). | `apps/android/lib/features/home/home_shell.dart:63`; `dashboard_page.dart:153` | S |
| AI-04 | Gợi ý | Hiệu năng | `assistant_page.dart` dài 1.898 dòng, gần như một widget. | Toàn màn dựng lại theo từng tin nhắn. | Tách danh sách tin nhắn, ô nhập và thẻ hành động thành widget riêng. | `assistant_page.dart` | M |

## 11. Kế hoạch: ngân sách, mục tiêu, định kỳ, dự toán

| ID | Mức độ | Màn hình / tính năng | Vấn đề | Vì sao không ổn với chủ app | Đề xuất sửa | File:line | Effort |
|---|---|---|---|---|---|---|---|
| PLAN-01 | Phải sửa | Dự toán, kế hoạch lớn | Dùng "~850k", "2,1tr", và phần trăm "7.5%". | Vi phạm định dạng chuẩn ở cả màn. | Dùng `formatVnd`, phần trăm có dấu phẩy ("7,5%"). Xóa `shortVnd`. | `apps/android/lib/features/plans/plans_models.dart:496-505`; `plans_view.dart:165-392`; `plan_pages.dart:258-495` | S |
| PLAN-02 | Nên sửa | Thuật ngữ | "Tiết kiệm" vừa là số (thu trừ chi) ở trang chủ, vừa là tab mục tiêu. Có cả "Mục tiêu tiết kiệm", "Mục tiêu" và "Tiết kiệm". Có cả "Thu chi định kỳ" và "Định kỳ". Có cả "Kế hoạch & Dự toán" và "Dự toán". | Cùng một thứ mang nhiều tên, khác thứ lại trùng tên. | Thống nhất: "Còn dư" (thu − chi), "Mục tiêu", "Định kỳ", "Dự toán". | `apps/android/lib/features/planning/planning_page.dart:44-48`; `settings/settings_page.dart:88-111`; `dashboard_page.dart:121`, `:164` | S |
| PLAN-03 | Gợi ý | Rút tiền khỏi mục tiêu | Danh sách tài khoản không cho biết mỗi tài khoản đang giữ bao nhiêu cho mục tiêu. | Chọn sai tài khoản thì bị lỗi. | Hiện "đang giữ x ₫" theo từng tài khoản. Chỉ một tài khoản thì chọn sẵn. | `apps/android/lib/features/planning/goals_view.dart:291-305` | S |
| PLAN-04 | Gợi ý | Gợi ý trích tiền vào mục tiêu | Ngưỡng khoản về là ≥ 3.000.000 ₫ và ≥ 40% thu nhập. | Trợ cấp sinh viên nhỏ có thể không bao giờ kích hoạt. | Học ngưỡng từ lịch sử thu nhập. | `apps/api/src/entrypoints/routes-collect.ts:127-150` (D-025) | S |

## 12. Offline

| ID | Mức độ | Màn hình / tính năng | Vấn đề | Vì sao không ổn với chủ app | Đề xuất sửa | File:line | Effort |
|---|---|---|---|---|---|---|---|
| OFF-01 | Nên sửa | Ghi khi mất mạng | Chỉ TX_CREATE được xếp hàng. Chọn loại, sửa, hủy, ghi trả nợ, trích mục tiêu khi mất mạng đều bật hộp lỗi. | Chưa đúng "offline trước". | Hàng đợi chung cho các lệnh có mã chống trùng (TX_ANNOTATE, TX_REVERSE, DEBT_REPAY, GOAL_ALLOCATE…), giao diện cập nhật ngay. | `quick_entry_page.dart:179`; `widgets/quick_entry_overlay.dart:301`; `widgets/routine_quick.dart:166` | M |
| OFF-02 | Nên sửa | Hàng đợi đồng bộ | Hiện mã lệnh thô "TX_CREATE · 65000". Lệnh lỗi chỉ có nút "Bỏ". | Không đọc được là khoản gì. Bỏ đi là mất dữ liệu. | Hiện kiểu "Chi 65.000 ₫ - Ăn uống - 12:30". Thêm nút "Sửa" (mở form với dữ liệu cũ) và "Thử lại". | `apps/android/lib/features/home/home_shell.dart:111-166` | S |

## 13. Điều hướng và thuật ngữ chung

| ID | Mức độ | Màn hình / tính năng | Vấn đề | Vì sao không ổn với chủ app | Đề xuất sửa | File:line | Effort |
|---|---|---|---|---|---|---|---|
| NAV-01 | Nên sửa | Thanh điều hướng | Công nợ, mục tiêu, ngân sách, định kỳ nằm trong **Cài đặt**. Dự toán không có lối vào ở Cài đặt. | Các tính năng tài chính cốt lõi bị giấu trong cài đặt. | Đổi tab "Cài đặt" thành "Kế hoạch". Chuyển Cài đặt vào ảnh đại diện ở đầu trang. | `settings_page.dart:85-111`; `home_shell.dart:60-66` | M |
| NAV-02 | Nên sửa | "Hủy" và "Xóa" | Giao dịch dùng "Hủy" (giữ lịch sử), nợ dùng "Xóa" (cũng giữ lịch sử), kế hoạch có cả "Hủy kế hoạch" và "Xóa kế hoạch". Nút phụ mặc định của hộp xác nhận là "Hủy". | Cùng một hành động mang hai tên. Hộp "Hủy giao dịch?" có nguy cơ có hai nút cùng chữ "Hủy". | Quy ước: "Xóa" là bỏ khỏi danh sách và tổng (vẫn giữ lịch sử), "Hủy" chỉ dùng để dừng thao tác đang làm. Nút phụ mặc định đổi thành "Không" hoặc "Giữ lại". | `apps/android/lib/core/widgets.dart:293`; `plans/plan_pages.dart:45-50`, `:302-307`; `tx_detail_page.dart:627-673` | S |
| NAV-03 | Gợi ý | "Tách ra" | Cùng một chữ dùng cho bỏ ghép chuyển khoản và bỏ gộp trùng. | Dễ hiểu nhầm, nhưng chấp nhận được. | "Bỏ ghép" và "Bỏ gộp". | `transfers/transfer_pair_section.dart`; `transfers/duplicates.dart:299-305` | S |

## 14. Quy tắc giao diện

| ID | Mức độ | Màn hình / tính năng | Vấn đề | Vì sao không ổn với chủ app | Đề xuất sửa | File:line | Effort |
|---|---|---|---|---|---|---|---|
| UI-01 | Phải sửa | Chip món quen, thanh ghi nhanh, đề xuất ngân sách, ô Cài đặt nhanh | Tiền rút gọn "Bánh mì 20k", "1,5tr". | Vi phạm trực tiếp quy tắc định dạng. | Một hàm `formatVnd` duy nhất (Dart, TS và Kotlin), xóa các bản `shortVnd`. | `features/assistant/routine_chips.dart:29-38`; `budgets/budget_plan.dart:180-190`; `widgets/routine_quick.dart:45-55`; `android/.../QuickSurfaces.kt:90-96` | S |
| UI-02 | Phải sửa | Toàn app | Khoảng 60 chỗ trong app, 20 chỗ trong API và 5 chỗ trong tiện ích Kotlin dùng "·" làm dấu ngăn. | Vi phạm quy tắc "không dùng ·, mỗi dòng một ý". | Thêm helper `facts([...])` để mỗi ý một dòng, hoặc nối bằng " - ". Thêm kiểm tra CI cấm "·" trong chuỗi giao diện. | ví dụ `collect/collect.dart:231-283`, `:948`; `planning/debts_view.dart:158`, `:295`, `:329`, `:430`; `splits/split_models.dart:291-298`; `settings/capacity_page.dart:260-317`; `core/ui/offline.dart:64`; `widgets/widget_settings_page.dart:62-80`; `MomaWidgetProvider.kt:132-195` | M |
| UI-03 | Nên sửa | Cỡ chữ | Có 22 cỡ chữ khác nhau (12,5 / 13 / 13,5 / 14,5 / 15 / 15,5 / 17 / 19…), khoảng 400 chỗ viết cứng `fontSize`. 17 chỗ dùng 11 hoặc 11,5 (dưới mức chú thích 12). | Không theo thang chủ app định: tiêu đề 18–22, nội dung 14, chú thích 12. | Định nghĩa token `TextTheme` (tiêu đề 20, tiêu đề nhỏ 16, nội dung 14, chú thích 12) và thêm lint cấm `fontSize:` ngoài theme. | toàn `lib/` | M |
| UI-04 | Nên sửa | Khoảng cách | Các giá trị 10 (139 lần), 14 (137 lần), 6 (94 lần), 18, 22 lệch lưới 4 px. `UX-STANDARD.md` còn quy định "chip cách 6", mâu thuẫn với quy tắc 4 px. | Không nhất quán, nhìn "sát" nhau. | Dùng token `Gap.xs/s/m/l` (4/8/12/16/24). Sửa `UX-STANDARD.md`. | toàn `lib/`; `docs/UX-STANDARD.md` | M |
| UI-05 | Nên sửa | Thành phần giao diện | Ngoài `core/` còn khoảng 56 `FilledButton`, 39 `OutlinedButton`, 53 `TextButton`, 21 Chip, 25 `ListTile`, 7 `AppBar`, 6 `AlertDialog`, 11 `showModalBottomSheet` gọi trực tiếp. | Chủ app muốn thành phần riêng, nhất quán. | Tạo `MomaButton`, `MomaChip`, `MomaTile`, `MomaSheet` và lint cấm dùng trực tiếp ngoài `core/ui`. | toàn `features/` | L |
| UI-06 | Nên sửa | Màu và giao diện tối | Khoảng 120 màu `Color(0xFF…)` viết cứng (`settings_page.dart` 20, `goal_insights.dart` 14, `tx_detail_page.dart` 10) và 69 chỗ `Colors.white/black`. | Màu nhấn không có bản cho giao diện tối, độ tương phản có thể thấp. | Thêm màu nhấn vào `palette` (blue, violet, amber, teal…) có biến thể tối. | `settings/settings_page.dart:87-241`; `tx_detail_page.dart:223-370`; `goals/goal_insights.dart:61-114` | M |
| UI-07 | Nên sửa | Gợi ý trong ô | Có ví dụ trong gợi ý: "vd Nhậu với nhóm Nam", "Vd: Tiền nhà", "Vd: CO HOA", "Ví dụ: nc đậu", "VD: LE VAN HUNG". Một số ô ghi "Không bắt buộc" thay vì "Nhập …". | Vi phạm quy tắc "Nhập …/Chọn …, không ví dụ". | Đổi hết sang "Nhập …". Thông tin "không bắt buộc" đưa vào nhãn ô. | `plans/plans_view.dart:550`, `:734`; `splits/recurring_split_sheet.dart:191`, `:322`; `assistant/memory_page.dart:369`; `accounts/accounts_page.dart:455`, `:471`; `notify_capture/balance_gap_sheet.dart:157`; `notify_capture/share_capture.dart:457` | S |
| UI-08 | Nên sửa | Số thập phân | Dùng dấu chấm cho phần thập phân: "1.23%", "1.5 MB", "1.5%", "7.5%". | Sai định dạng Việt Nam. | Helper `decimalVi()` dùng dấu phẩy. | `plans/plan_pages.dart:476`, `:495`; `news/news_widgets.dart:365`; `settings/capacity_page.dart:120-124`, `:251`; `settings/offline_data_page.dart:43-44`; `update/update_sheet.dart:209` | S |
| UI-09 | Gợi ý | Chữ bị cắt | 29 chỗ `TextOverflow.ellipsis`, có chỗ cắt thông tin chính (nội dung chuyển khoản, chân trang đề xuất ghép, thẻ đồng bộ tài khoản). Chữ "đang tải" lúc dùng "..." lúc dùng "…". | Mất thông tin quan trọng. | Rà từng chỗ: thông tin chính thì cho xuống dòng. Thống nhất "…". | `transfers/transfer_suggestions.dart`; `accounts/sync/account_sync_card.dart`; `classify/classify_page.dart:405` | S |
| UI-10 | Gợi ý | Định dạng ngày giờ | 6–7 hàm định dạng ngày giờ viết trùng nhau (`txWhenLabel`, `_when`, `_dayLabel`, `TxFilter._d`, `_hm`, `eventWhen`…). | Dễ lệch định dạng. | Một file `core/format.dart` (gồm cả "1 giờ 30 phút"). | `tx_detail_page.dart:51-61`; `classify_page.dart:134-142`; `transactions_page.dart:707-714`; `plans/plans_view.dart:42-44` | S |

## 15. Phát hành và tài liệu

| ID | Mức độ | Màn hình / tính năng | Vấn đề | Vì sao không ổn với chủ app | Đề xuất sửa | File:line | Effort |
|---|---|---|---|---|---|---|---|
| DOC-01 | Nên sửa | Số phiên bản | `VERSION`, `pubspec` (1.1.0+5) và `package.json` vẫn là 1.1.0, trong khi CHANGELOG đã có 1.2.0 ngày 29/11. `decision-log` ghi D-025 đến D-028 là "1.3.0" nhưng CHANGELOG xếp vào 1.2.0. | Kiểm tra cập nhật trong app có thể báo sai. Lịch sử khó tra. | Tăng lên 1.2.0+6 ở cả 3 nơi trước khi phát hành. Sửa nhãn phiên bản trong `decision-log`. | `VERSION`; `apps/android/pubspec.yaml:19`; `apps/api/package.json:3`; `docs/decision-log.md:164-268` | S |
| DOC-02 | Gợi ý | Mã nguồn | `features/news/*` không được màn nào dùng. | Mã chết hoặc thuộc LiMa. | Chuyển sang LiMa hoặc xóa khỏi MoMa. | `apps/android/lib/features/news/` | S |

## Thứ tự làm đề xuất

1. **Tính tiền đúng:** AUTO-01, AUTO-02, AUTO-03, AUTO-04, TX-01, TX-02, RPT-01, CLS-01.
2. **Không còn ngõ cụt hay thông tin sai:** TX-03, TX-04, SYNC-01.
3. **Bớt thao tác tay:** QE-01, QE-02, DEBT-02, DEBT-03, TX-05.
4. **Bớt thông báo:** AUTO-05, AUTO-06, NOTI-01.
5. **Quét quy tắc giao diện một lượt** (gần như máy móc, làm được bằng helper và lint): UI-01, UI-02, NOTI-02, PLAN-01, UI-07, UI-08, rồi đến token UI-03, UI-04, UI-06 và thành phần UI-05.
