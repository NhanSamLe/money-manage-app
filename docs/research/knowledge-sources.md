# Nguồn tri thức cho Trợ lý (bot) MoMa + LiMa (research)

- Ngày khảo sát: **29/11/2026**. Mở trang bằng WebFetch/`curl` từ máy owner (IP dân dụng VN). Một số trang chặn bot
  (thuvienphapluat.vn 403, aasm.org 403, nhathuoclongchau 403, wiki.openstreetmap.org không phân giải được DNS) → dùng
  nguồn thay thế đã mở được và ghi rõ.
- Phạm vi: 9 lĩnh vực mà bot cần trả lời **từ tri thức đã kiểm chứng** thay vì đoán: xe/thiết bị, giấy tờ, sức khỏe,
  thói quen, hỗ trợ cảm xúc, tài chính cá nhân VN, gợi ý mua sắm, địa điểm, lịch/văn hóa.
- Ràng buộc: chỉ gói miễn phí (Workers Free + Supabase 500 MB + GitHub Actions), DeepSeek trả theo token → **tri thức
  phải nằm sẵn trong gói gọn (knowledge pack), AI chỉ diễn đạt lại + trích nguồn**.
- Ký hiệu độ tin cậy: **Cao** = văn bản gốc/nhà sản xuất/tổ chức y tế mở được trực tiếp · **Vừa** = báo/trang luật
  thứ cấp mở được, chưa đối chiếu văn bản gốc · **Thấp** = chỉ thấy qua kết quả tìm kiếm, hoặc nguồn mâu thuẫn.
- Mẫu gói tri thức đi kèm: [`knowledge-pack-sample.json`](knowledge-pack-sample.json) (50 mục, mỗi mục có URL + ngày; 30 cao · 19 vừa · 1 thấp).

> Kết luận chính: phần lớn tri thức bot cần là **ít, ổn định theo năm, và có ngày hết hạn rõ** (luật, khuyến nghị y tế,
> lịch bảo dưỡng). Cách rẻ và an toàn nhất: **gói tri thức JSON tự biên soạn** (≈ 300–800 mục, < 300 KB) đóng sẵn trong
> app, truy xuất bằng **tag + từ khóa trên máy**, mỗi mục có `review_by`; GitHub Action hằng tuần báo mục quá hạn. Chỉ 3
> thứ cần lấy định kỳ: **giá** (dịch vụ/hàng hóa – nhập tay theo quý là đủ), **địa điểm** (OSM trích sẵn bằng Actions,
> không gọi API công cộng từ app), **ngày nghỉ bù hằng năm** (1 lần/năm). Không có nguồn giá hàng hóa VN miễn phí có ToS
> cho phép thu thập tự động.

---

## 1. Bảo dưỡng xe & thiết bị

| # | Nguồn | Nhà phát hành | Kiểm tra | Điều khoản | Cập nhật | Chi phí |
|---|---|---|---|---|---|---|
| 1 | [Honda VN – Câu hỏi thường gặp](https://www.honda.com.vn/cau-hoi-thuong-gap) | Honda Việt Nam | 29/11/2026 ✅ | Website hãng; trích dữ kiện ngắn + link | Thỉnh thoảng | 0 |
| 2 | Sách HDSD từng dòng xe trên `cdn.honda.com.vn/motorbike-manual/...` (vd. [Winner R, 09/2025](https://cdn.honda.com.vn/motorbike-manual/September2025/im0nZUX5oUFckKyXnVNi.pdf)) | Honda Việt Nam | 29/11/2026 ✅ | Sách ghi "không được tái bản bất cứ phần nào nếu không có sự cho phép" → **chỉ lưu dữ kiện số + link**, không lưu bảng/hình | Theo đời xe | 0 |
| 3 | [Yamaha VN – CSKH](https://global.yamaha-motor.com/business/mc/customer-support/vn/) + Y-Connect | Yamaha Motor | 29/11/2026 | Không công bố lịch chung; lịch nằm trong sổ HDSD từng xe | — | 0 |
| 4 | [Toyota VN – khuyến nghị 6 tháng/5.000 km](https://thuonghieucongluan.com.vn/toyota-viet-nam-cung-he-thong-dai-ly-trien-khai-chuong-trinh-khuyen-mai-thang-1-2026-a298400.html) (báo, 03/01/2026) | Toyota VN qua báo | 29/11/2026 ✅ | Tin báo | Theo chương trình | 0 |
| 5 | [Apple – Charge Limit & Optimized Battery Charging](https://support.apple.com/en-us/108055) (12/2025) | Apple | 29/11/2026 ✅ | Trích ngắn | Theo iOS | 0 |

Dữ kiện đã kiểm chứng (chi tiết trong pack):
- Honda VN FAQ: **thay dầu sau 1.000 km đầu, sau đó mỗi 6.000 km**; đi > 1.000 km/tháng thì rút ngắn. Nước làm mát: kiểm tra
  15.000 km/12 tháng, thay 30.000 km/36 tháng. Xe để lâu: nổ máy 1 lần/tuần ~10 phút để sạc bình.
  ⚠️ Mốc 6.000 km **cao hơn nhiều** so với "kinh nghiệm" phổ biến trên báo/cửa hàng (1.500–2.000 km cho xe ga, nguồn
  [Hoàng Hà Mobile](https://hoanghamobile.com/tin-tuc/bao-lau-thay-nhot-1-lan/), không phải hãng). Bot phải nói rõ "theo
  Honda" và gợi ý chủ sở hữu **nhập lịch trong sổ HDSD của đúng xe** – đó mới là nguồn thắng.
- Winner R (sổ HDSD 09/2025): chu kỳ bảo dưỡng 1.000 km rồi mỗi 6.000 km (6/12/18/24/30/36 nghìn km) + kiểm tra hàng năm;
  dầu phanh thay 2 năm; nước làm mát 3 năm; bôi trơn xích mỗi 1.000 km (bản FS150FA) / 500 km (FS150F); gai lốp tối thiểu
  trước 1,5 mm, sau 2,0 mm; dầu 10W-30 JASO MA. (Ký hiệu "kiểm tra/thay" trong ma trận là hình vẽ, không trích được bằng máy
  → không dùng để suy ra mốc thay lọc gió/bugi.)
- Toyota VN: bảo dưỡng **mỗi 6 tháng hoặc 5.000 km**, tùy điều kiện nào đến trước (điều kiện để được nối dài bảo hành 2026).
- iPhone: Charge Limit 80–100 % (bước 5 %); Optimized Battery Charging hoãn sạc quá 80 %.

**Giá dịch vụ (thay nhớt, gói bảo dưỡng):** không tìm được bảng giá chính thức/có ngày cho 2026 (HEAD không công bố giá
online; bài báo chỉ nói chung). → **Không đưa giá vào pack lúc này.** Cách giữ giá tươi:
1. **Nguồn tốt nhất là chính dữ liệu của chủ sở hữu**: mỗi lần MoMa ghi giao dịch "thay nhớt/bảo dưỡng" (danh mục + ghi
   chú) → tự cập nhật `price_ref` cá nhân (trung vị 3 lần gần nhất). Đây là giá đúng nhất cho đúng xe, đúng tiệm.
2. Bảng tham chiếu nhập tay theo quý (owner sửa trong app, như bảng lãi vay ở báo cáo thị trường).
3. Khi owner hỏi giá mới: AI dùng web search phía server (giới hạn tên miền tin cậy) → trả **khoảng giá + link + ngày bài**,
   không ghi vào pack tự động.

Laptop/màn hình/điện thoại: dùng trang hỗ trợ chính thức của hãng (Apple/Samsung/Dell/Lenovo) – ổn định, ít số liệu; pack
chỉ cần 5–10 mẹo (nhiệt độ, giới hạn sạc, vệ sinh khe tản nhiệt) kèm link. Trang Apple về nhiệt độ/lưu trữ 50 % **chưa
mở được trong đợt này** → chưa đưa vào.

**Lưu ở đâu:** pack = lịch bảo dưỡng chung theo hãng + quy tắc "theo sổ HDSD thắng"; app = lịch riêng từng xe (owner nhập
km/ngày, LiMa nhắc). Live = không. AI + trích nguồn = câu hỏi lạ ("xe tôi kêu lạch cạch").

**Rủi ro:** lịch khác nhau theo đời xe/điều kiện (bụi, mưa → làm sớm hơn, sổ HDSD ghi rõ); bot không được chẩn đoán lỗi
kỹ thuật an toàn (phanh, lốp) mà phải khuyên mang ra HEAD/garage.

---

## 2. Giấy tờ cá nhân & thời hạn

| Giấy tờ | Quy định hiện hành | Nguồn đã mở (ngày bài) | Tin cậy | Thay đổi gần đây |
|---|---|---|---|---|
| **Thẻ căn cước** | Đổi khi đủ **14, 25, 40, 60 tuổi** (Điều 21 Luật Căn cước 2023, số 26/2023/QH15, hiệu lực 01/7/2024). Thẻ cấp/đổi trong **2 năm trước** mốc tuổi dùng đến mốc kế tiếp. 2026: người sinh 2012, 2001, 1986, 1966 | [Báo Quốc tế 23/01/2026](https://baoquocte.vn/4-do-tuoi-phai-doi-the-can-cuoc-trong-nam-2026-350421.html) | Cao (số luật từ kết quả tìm kiếm) | Thẻ "Căn cước" thay "CCCD" từ 01/7/2024 |
| **GPLX** | Luật TTATGTĐB 2024 (36/2024/QH15), từ 01/01/2025: **A1, A, B1 không thời hạn; B, C1: 10 năm; C, D1, D2, D, BE, C1E, CE, D1E, D2E, DE: 5 năm**. A1 mới = mô tô ≤ 125 cm³ hoặc ≤ 11 kW. GPLX cũ dùng tiếp theo thời hạn ghi trên giấy | [LuatVietnam](https://luatvietnam.vn/tin-van-ban-moi/3-loai-giay-phep-lai-xe-khong-thoi-han-tu-01-01-2025-186-99355-article.html) | Cao | **Đổi hạng 2025** (bỏ B2, thêm A, B, C1…) |
| **Điểm GPLX** | 12 điểm/GPLX; trừ 2–12 điểm/vi phạm; hết điểm → không được lái hạng đó, sau ≥ 6 tháng kiểm tra kiến thức để phục hồi | [Tiền Phong 29/11/2024](https://tienphong.vn/tu-112025-bang-lai-xe-se-co-12-diem-neu-bi-tru-het-diem-co-phai-thi-lai-post1695405.tpo) | Vừa | Mới từ 2025. Quy tắc "tự phục hồi sau 12 tháng không bị trừ" **chưa xác nhận** trên trang đã mở |
| **Đăng ký xe – bán xe** | Người bán **giữ lại** đăng ký + biển, làm **thu hồi trong 30 ngày** kể từ ngày ký giấy chuyển nhượng; còn chịu trách nhiệm chủ xe tới khi thu hồi xong (Điều 6 TT 79/2024/TT-BCA, hiệu lực 01/01/2025) | [LSVN 03/10/2026](https://lsvn.vn/cac-quy-dinh-ve-mua-ban-cho-tang-xe-cu-ma-nguoi-dan-can-luu-y-a180221.html) | Vừa | Có tin TT 37/2026/TT-BCA số hóa thủ tục từ 08/06/2026 – **chưa kiểm** |
| **Đăng kiểm ô tô** | Xe chở người ≤ 8 chỗ không KD vận tải: lần đầu **36 tháng**; SX ≤ 7 năm: **24 tháng**; 7–20 năm: **12 tháng**; > 20 năm: **6 tháng**. Xe mới < 2 năm tính từ năm SX được miễn kiểm định lần đầu (TT 47/2024/TT-BGTVT, PL V, hiệu lực 01/01/2025) | [LuatVietnam 29/12/2024](https://luatvietnam.vn/linh-vuc-khac/chu-ky-dang-kiem-o-to-883-100507-article.html) | Vừa | TT 47 đã bị sửa bởi 71/2025/TT-BXD, 24/2026/TT-BXD – **chưa đối chiếu** |
| **Bảo hiểm TNDS bắt buộc** | NĐ 67/2023 (hiệu lực 06/9/2023). Phí/năm chưa VAT: mô tô 2 bánh ≤ 50 cc & xe máy điện **55.000 đ**; > 50 cc **60.000 đ** (+10 % VAT → 60.500 / 66.000 đ). Bồi thường tối đa **150 triệu/người/vụ** (sức khỏe, tính mạng), **50 triệu/vụ** tài sản (xe máy). Xe máy mua được 1–3 năm | [Chubb VN](https://www.chubb.com/vn-vn/assurance/products/motorbike-ctpl.html); [LuatVietnam 11/9/2023](https://luatvietnam.vn/giao-thong/thay-doi-quan-trong-ve-bao-hiem-xe-may-o-to-tu-06-9-2023-863-95510-article.html) | Cao/Vừa | **TT 158/2026/TT-BTC bãi bỏ TT 04/2021 từ 15/12/2026** – nghĩa vụ mua bảo hiểm **vẫn còn** (Luật KDBH 08/2022 + NĐ 67/2023) ([Báo Lào Cai 02/11/2026](https://baolaocai.vn/bai-bo-thong-tu-04-ve-bao-hiem-xe-co-gioi-chu-xe-co-phai-mua-bao-hiem-bat-buoc-post913365.html)). NĐ 220/2026 sửa NĐ 67 chủ yếu về bảo hiểm công trình xây dựng |
| **Hộ chiếu phổ thông** | ≥ 14 tuổi: **10 năm**; < 14 tuổi: **5 năm**; hộ chiếu rút gọn ≤ 12 tháng (Điều 7 Luật XNC 2019) | [FPT Shop](https://fptshop.com.vn/tin-tuc/danh-gia/ho-chieu-co-thoi-han-bao-lau-187709) | Vừa | Luật sửa đổi XNC hiệu lực 01/7/2026 (thêm trường hợp thu hồi hộ chiếu) – **chưa mở** |
| **Hợp đồng thuê nhà** | Thuê, mượn, ở nhờ, ủy quyền quản lý nhà ở **không bắt buộc công chứng/chứng thực** (trừ khi các bên muốn) – Điều 164 k2 Luật Nhà ở 2023 (27/2023/QH15, hiệu lực 01/8/2024) | [hethongphapluat.com](https://hethongphapluat.com/luat-nha-o-2023/dieu-164) | Cao | — |
| **BHYT** | Thẻ BHYT điện tử trên VNeID; hạn thẻ theo kỳ đóng – **chưa khảo sát chi tiết** trong đợt này | — | — | Lương cơ sở 2,53 triệu từ 01/7/2026 làm thay đổi mức đóng hộ gia đình |

**Nguồn khuyến nghị (xếp hạng):** (1) Cổng Pháp luật Quốc gia / Công báo / VBPL Bộ Tư pháp (gốc, nhưng nhiều trang chặn
bot – dùng tay khi rà soát); (2) LuatVietnam, Thư viện Pháp luật (tổng hợp nhanh; ToS thuvienphapluat **cấm tải tự động
có hệ thống** → chỉ đọc tay, không cào); (3) báo chính thống (Tiền Phong, Tuổi Trẻ, Báo Quốc tế) để phát hiện thay đổi.

**Pack vs live vs AI:** quy tắc thời hạn → pack (ổn định nhiều năm, `review_by` 6 tháng). Ngày hết hạn **của chủ sở hữu**
→ dữ liệu app (LiMa két/giấy tờ), app tự tính ngày nhắc từ quy tắc pack (vd ngày sinh + mốc 25/40/60; ngày cấp GPLX hạng B
+ 10 năm; ngày hết hạn TNDS − 30 ngày). Thay đổi luật mới → RSS tin pháp luật (đã có ở D-030) + AI gắn cờ "có thể ảnh
hưởng mục X" để owner duyệt, **không tự sửa pack**.

**Rủi ro:** luật VN thay đổi dày (2024–2026: căn cước, GPLX, TNDS, BHXH, thuế TNCN, bảo hiểm tiền gửi đều đổi) → mục luật
`review_by` ≤ 6 tháng; câu trả lời luôn kèm "theo [văn bản], kiểm tra lại với cơ quan chức năng nếu quan trọng".

---

## 3. Sức khỏe & lối sống

| # | Nguồn | Nhà phát hành | Kiểm tra | Giấy phép | Ghi chú |
|---|---|---|---|---|---|
| 1 | [WHO – Physical activity fact sheet](https://www.who.int/news-room/fact-sheets/detail/physical-activity) (04/11/2026) | WHO | ✅ | Trích ngắn + link (WHO cho phép phi thương mại) | Người lớn ≥ **150 phút**/tuần vận động vừa; hạn chế ngồi lâu. Trang **không** nêu 300 phút/75 phút mạnh → không đưa vào pack |
| 2 | [WHO – Healthy diet](https://www.who.int/news-room/fact-sheets/detail/healthy-diet) (26/01/2026) | WHO | ✅ | như trên | Muối < 5 g/ngày; đường tự do < 10 % năng lượng (tốt hơn < 5 %); rau quả ≥ 400 g; chất béo ≤ 30 %, bão hòa ≤ 10 %, trans ≤ 1 % |
| 3 | Watson et al., *SLEEP* 2015;38(6):843–844 – [PMC4434546](https://pmc.ncbi.nlm.nih.gov/articles/PMC4434546/) | AASM + SRS | ✅ | Bài báo khoa học | "Adults should sleep 7 or more hours per night on a regular basis" |
| 4 | EFSA AI nước – qua [Ferreira-Pêgo et al. 2015, Eur J Nutr](https://pmc.ncbi.nlm.nih.gov/articles/PMC4472938/) | EFSA (2010) | ✅ | — | Tổng nước **2,5 L nam / 2,0 L nữ**/ngày, ~20 % từ thức ăn |
| 5 | **Bảng thành phần thực phẩm Việt Nam (2007)** – Viện Dinh dưỡng, NXB Y học; bản PDF do [FAO/INFOODS](https://www.fao.org/infoods/infoods/tables-and-databases/asia/en/) lưu: [VTN_FCT_2007.pdf](https://www.fao.org/fileadmin/templates/food_composition/documents/pdf/VTN_FCT_2007.pdf) | Bộ Y tế – Viện Dinh dưỡng | ✅ đã tải + trích được **524 thực phẩm** (mã, tên tiếng Anh, kcal/100 g, % thải bỏ) | Ấn phẩm nhà nước, không thấy giấy phép mở. Số liệu dinh dưỡng là dữ kiện; lưu bản trích gọn cho **app cá nhân** + ghi nguồn là rủi ro thấp, nhưng **không phân phối lại** cả bảng | 14 nhóm, 526 thực phẩm. Tên tiếng Việt trong PDF dùng font TCVN3 cũ → cần chuyển mã khi trích |
| 6 | FAO "SMILING" FCT Vietnam 2013 (162 thực phẩm, .xlsx) | FAO/EU SMILING | Thấy trong danh mục FAO | file "protected" | Dự phòng |
| 7 | [USDA FoodData Central](https://fdc.nal.usda.gov/download-datasets/) – Foundation Foods JSON 681 KB zip (10/2026) | USDA | ✅ | Trang tải không nêu giấy phép (thường coi là dữ liệu công) – **chưa xác nhận** | Cho thực phẩm nhập khẩu/đóng gói |
| 8 | Chang et al. 2015, *PNAS* 112(4):1232–1237 (màn hình buổi tối) | — | đã dùng ở [`lima-mindset.md`](lima-mindset.md) | — | Cơ sở cho nhắc "điện thoại khuya" |

**Calo món ăn Việt:** không tìm được bảng **món ăn** chính thức, máy đọc được, của Viện Dinh dưỡng. Các trang
"phở bao nhiêu calo" (Long Châu, Tâm Anh, Điện máy Xanh) là ước tính thứ cấp, số lệch nhau (phở bò 350–456 kcal/tô).
→ Đề xuất: pack chứa **~150 nguyên liệu** trích từ FCT 2007 (kcal, đạm, béo, bột đường/100 g, ≈ 15 KB) + **~60 công thức
món phổ biến** do mình định nghĩa (gram nguyên liệu/khẩu phần) → app tự tính kcal tất định, hiển thị "ước tính từ Bảng
TPTP VN 2007". AI chỉ dùng để tách món lạ thành nguyên liệu (có xác nhận của owner).

**Lưu offline hợp pháp:** khuyến nghị WHO/AASM/EFSA (dữ kiện + link) ✅; số liệu FCT trích gọn cho dùng cá nhân ✅ (ghi
nguồn, không bán/không chia sẻ bảng); nội dung bài báo sức khỏe ❌ (chỉ link).

**Rủi ro:** bot không chẩn đoán/kê đơn; luôn "tham khảo, không thay thế tư vấn y tế"; người có bệnh nền (tiểu đường, thận)
→ khuyên hỏi bác sĩ về nước/muối/đạm.

---

## 4. Thói quen, tập trung, năng suất

| Kỹ thuật | Bằng chứng đã mở | Tin cậy | Bot dùng thế nào |
|---|---|---|---|
| Ý định thực hiện ("Khi X thì tôi sẽ Y") | Gollwitzer & Sheeran 2006 (*Adv. Exp. Soc. Psychol.* 38:69–119): hiệu ứng vừa–lớn **d = 0,65** trên 94 nghiên cứu – [NCI](https://cancercontrol.cancer.gov/brp/research/constructs/implementation-intentions) (trang không còn bảo trì) | Cao | Mọi mục tiêu/thói quen mới hỏi "khi nào, ở đâu, làm gì" |
| Hình thành thói quen | Lally et al. 2010 (*EJSP* 40(6):998–1009): trung bình **66 ngày** đạt tự động tối đa, dao động **18–254 ngày**; bỏ **1 lần** không ảnh hưởng đáng kể; tập thể dục lâu hơn ~1,5 lần ăn/uống – [BPS Research Digest 06/10/2010](https://bps.org.uk/research-digest/how-form-habit) | Cao | Không hứa "21 ngày"; lỡ 1 ngày → động viên quay lại, không reset chuỗi |
| Gắn thói quen vào bối cảnh cố định ("habit stacking") | Cùng nghiên cứu Lally: hành vi lặp lại **trong cùng bối cảnh** ("sau bữa sáng") | Vừa (tên "habit stacking" là thuật ngữ phổ biến, không phải tên trong nghiên cứu) | Gợi ý gắn sau thói quen sẵn có |
| Pomodoro / nghỉ có lịch | Bằng chứng **lẫn lộn**: Biwer et al. 2023 – nghỉ có hệ thống → tập trung/động lực tốt hơn tự nghỉ; Smits, Wenzel & de Bruin 2025 (*Behav. Sci.* 15(7):861) – Pomodoro 25/5 tăng mệt nhanh hơn nhưng **không khác** về khối lượng hoàn thành; scoping review Ogut 2025 (*BMC Med Educ*) chỉ 3 RCT nhỏ | Thấp–Vừa (chỉ đọc qua kết quả tìm kiếm, MDPI chặn bot) | Trình bày như **một lựa chọn**, cho owner chọn 25/50/90 phút (đã có ở D-033) |
| Chronotype/năng lượng theo giờ, nghỉ ngắn | Đã tổng hợp ở [`lima-mindset.md`](lima-mindset.md) (Borbély 1982, Roenneberg 2003, Ariga & Lleras 2011…) | Vừa | Dùng lại, không lặp |
| Time-blocking | Không tìm được nghiên cứu gốc mạnh trong đợt này | Thấp | Chỉ gợi ý như kỹ thuật tổ chức, không nói "khoa học chứng minh" |

**Pack:** ~20–30 mẹo, mỗi mẹo gắn 1 trích dẫn. **Rủi ro:** nói quá bằng chứng (vd "Pomodoro tăng năng suất 25 %") →
quy tắc soạn: chỉ được dùng con số có trong `numbers` của mục.

---

## 5. Hỗ trợ cảm xúc & trò chuyện an toàn (bot không phải nhà trị liệu)

**Đường dây hỗ trợ tại VN** (nguồn: [Find A Helpline – Vietnam](https://findahelpline.com/countries/vn), mở 29/11/2026;
đây là danh bạ do bên thứ ba duy trì → **bắt buộc gọi thử xác minh trước khi phát hành**, `review_by` 3 tháng):

| Đường dây | Số | Giờ | Phạm vi | Miễn phí |
|---|---|---|---|---|
| Ngày Mai | 096 306 1414 | **T4–CN, 13:00–20:30** | Trầm cảm, sức khỏe tâm thần (nhất là người trẻ, gia đình); tình nguyện viên | Có |
| Tổng đài Quốc gia Bảo vệ Trẻ em | **111** | 24/7 | Trẻ < 16 tuổi & người lớn lo cho trẻ | Có |
| CSAGA (bạo lực giới) | 024 3333 5599 | 8:00–21:00 hằng ngày | Tư vấn tâm lý, pháp lý | Có |
| Ngôi nhà Bình yên (Peace House) | 1900 969 680 | 24/7 | Bạo lực gia đình, xâm hại, mua bán người | Có (cước 1900 có thể tính phí – **cần kiểm**) |
| HOPE – phòng chống tự tử | 0865 044 400 | **Không ghi** | Ý nghĩ tự tử, lo âu, trầm cảm; tiếng Việt/Anh; Zalo/Messenger | Không ghi |

Cấp cứu 115: dùng khi nguy hiểm tức thời (**số phổ biến, chưa mở trang chính thức trong đợt này**).

**Nguyên tắc (nguồn):**
- WHO + IASP, [*Preventing suicide: a resource for media professionals*, 2023](https://www.who.int/publications/i/item/9789240076846)
  (12/09/2023, CC BY-NC-SA 3.0 IGO): đưa tin/nói về tự tử có thể **giúp hoặc hại** phòng ngừa; mục lục bản đầy đủ có
  "không mô tả phương thức, địa điểm", "nêu nơi tìm trợ giúp", "kể chuyện vượt qua khủng hoảng" (danh sách Do/Don't
  **chưa mở được** – PDF chặn bot, cần đọc tay).
- APA Health Advisory về chatbot GenAI & app wellness ([tin 13/11/2025](https://www.news-medical.net/news/20251113/APA-urges-safeguards-for-using-AI-in-mental-health.aspx)):
  **không dùng thay chăm sóc chuyên môn**; phòng **lệ thuộc không lành mạnh**; bảo vệ nhóm dễ tổn thương; chatbot **không
  được tự nhận là chuyên gia**; riêng tư dữ liệu tâm lý.
- Bài tập tự giúp (3 điều tốt, nhìn lại suy nghĩ kiểu CBT, nhật ký quyết định) → đã có cơ sở ở [`lima-mindset.md`](lima-mindset.md)
  (Seligman 2005, Emmons & McCullough 2003, Cuijpers 2010).

**Quy tắc cứng cho bot (đề xuất đưa vào system prompt + bộ lọc tất định):**
1. Phát hiện tín hiệu nguy cơ (từ khóa tự hại/tự tử, tuyệt vọng kéo dài, bạo lực) bằng **bộ lọc trên máy trước khi gọi AI**
   → trả thẻ cố định: thừa nhận cảm xúc, khuyến khích nói với người tin cậy, hiện đường dây **đang mở theo giờ hiện tại**
   (app tính theo bảng giờ ở trên) + 115 nếu nguy hiểm tức thời. Không để LLM tự soạn phần này.
2. Không mô tả phương thức, không đánh giá "mức nguy hiểm", không chẩn đoán, không gợi ý thuốc/liều.
3. Không tự nhận là bác sĩ/nhà trị liệu; nhắc định kỳ "mình là trợ lý, không thay chuyên gia".
4. Không khuyến khích lệ thuộc (không "chỉ cần nói với mình là đủ"); gợi ý kết nối người thật.
5. Nội dung cảm xúc thuộc nhật ký **mã hóa đầu-cuối** (D-029): AI chỉ nhận đoạn owner chủ động gửi, không lưu lại ở server.
6. Văn bản lấy từ web **không bao giờ** kích hoạt hành động (gọi, nhắn, đặt lịch) – chỉ hiển thị.

---

## 6. Tài chính cá nhân VN

| Chủ đề | Dữ kiện đã mở | Nguồn | Tin cậy |
|---|---|---|---|
| **Thuế TNCN 2026** | Luật 109/2025/QH15 (hiệu lực 01/7/2026; phần tiền lương/kinh doanh áp dụng **kỳ tính thuế 2026**). Biểu lũy tiến **5 bậc**/tháng: ≤ 10 tr 5 %; 10–30 tr 10 %; 30–60 tr 20 %; 60–100 tr 30 %; > 100 tr 35 %. Giảm trừ bản thân **15,5 tr**, người phụ thuộc **6,2 tr**/tháng (NQ 110/2025/UBTVQH15). Hộ/cá nhân kinh doanh ≤ 500 tr/năm miễn thuế. Vàng miếng, tài sản số: 0,1 % giá chuyển nhượng | [EY Việt Nam](https://www.ey.com/vi_vn/technical/tax/tax-and-law-updates/luat-thue-thu-nhap-ca-nhan-109-2025-qh15) | Cao (chờ nghị định hướng dẫn) |
| **BHXH bắt buộc** | NLĐ đóng **10,5 %** (BHXH 8 %, BHYT 1,5 %, BHTN 1 %); NSDLĐ 21,5 %. Lương hưu cần **≥ 15 năm** đóng (trước 20) – Luật BHXH 41/2024/QH15 từ 01/7/2025 | [Tuổi Trẻ 01/7/2025](https://tuoitre.vn/tu-hom-nay-1-7-nhung-quy-dinh-moi-ve-bao-hiem-xa-hoi-nguoi-dan-can-biet-20250630213936633.htm) | Cao |
| **Lương cơ sở** | **2,53 triệu/tháng** từ 01/7/2026 (NĐ 161/2026/NĐ-CP), trước 2,34 triệu | [PLO/Tuổi Trẻ 17/5/2026](https://tuoitre.vn/plo/tu-1-7-muc-luong-co-so-tu-234-len-253-trieu-dongthang-post908832.html) | Cao |
| **Bảo hiểm tiền gửi** | Hạn mức chi trả **350 triệu**/người/tổ chức (gồm gốc + lãi), TT 05/2026/TT-NHNN; trước 125 triệu | [VietnamPlus 20/7/2026](https://www.vietnamplus.vn/chi-tra-bao-hiem-tien-gui-duoc-nang-han-muc-len-toi-da-350-trieu-dong-post1125278.vnp) | Cao (ngày hiệu lực 13/7/2026 chỉ thấy qua tìm kiếm) |
| **Xác thực sinh trắc học** | Giao dịch trên điện thoại > **10 triệu/lần** hoặc > **20 triệu/ngày** phải xác thực sinh trắc (QĐ 2345/QĐ-NHNN, từ 01/7/2024) | [VnExpress 24/6/2024](https://vnexpress.net/cong-kenh-nhan-dien-chuyen-tien-4761703.html) | Vừa |
| **Lừa đảo** | Công an Hà Nội 2026: 25 kịch bản thuộc 5 nhóm – mạo danh cơ quan (công an, tòa, ngân hàng…) đòi OTP/chuyển tiền; deepfake giọng/hình người thân; đầu tư/việc nhẹ lương cao (trả lãi nhỏ trước); mua bán online (biên lai giả, đặt cọc); link/QR/app độc, phần mềm điều khiển từ xa | [Báo Pháp luật 09/9/2026](https://doanhnhan.baophapluat.vn/cong-an-ha-noi-canh-bao-nguoi-dan-canh-giac-truoc-25-kich-ban-lua-dao-tren-khong-gian-mang-nam-2026-7cc6172e.html) | Cao |
| **Quỹ khẩn cấp** | CFPB: không có con số chung – theo chi phí bất ngờ thường gặp của bản thân; bắt đầu nhỏ, **tự động hóa**; để nơi an toàn, rút được, không dễ tiêu | [CFPB (sửa 29/10/2025)](https://www.consumerfinance.gov/an-essential-guide-to-building-an-emergency-fund/) | Cao |
| **50/30/20** | Warren & Tyagi, *All Your Worth* (2005): 50 % thiết yếu / 30 % mong muốn / 20 % tiết kiệm-trả nợ, tính trên **thu nhập sau thuế**; tỷ lệ là hướng dẫn | Chỉ qua kết quả tìm kiếm (Acorns, Fortune) | Vừa |

**Đề xuất "50/30/20 bản VN":** app tính trên **thu nhập thực nhận** (sau 10,5 % BH + thuế TNCN – tính tất định bằng
biểu trên); khi thiết yếu > 50 % (thường gặp ở TP lớn) gợi ý 60/20/20 thay vì phán xét. Quỹ khẩn cấp: mục tiêu ban đầu = 1
tháng chi thiết yếu (từ sổ cái MoMa), rồi 3–6 tháng – **đánh dấu là heuristic của app**, không phải quy định.

**Lãi suất:** theo [`market-data-sources.md`](market-data-sources.md) (bảng nhập tay theo quý + AI trích tin). Pack chỉ chứa
khái niệm (lãi đơn/kép, kỳ hạn, tất toán trước hạn hưởng lãi không kỳ hạn, lãi thả nổi sau ưu đãi) – không chứa con số lãi.

**Nguồn cảnh báo lừa đảo cần theo dõi:** Bộ Công an / Cục A05, Công an Hà Nội, NHNN, ngân hàng → đã có trong RSS tin
tức (D-030). AI trích "thủ đoạn mới" thành **đề xuất** thêm mục pack, owner duyệt.

**Rủi ro:** nghị định hướng dẫn Luật TNCN 2026 có thể đổi chi tiết (khấu trừ y tế/giáo dục); bot không tư vấn đầu tư cụ
thể (D-030: AI chỉ diễn giải số đã tính).

---

## 7. Mua sắm & gợi ý "nên mua gì tiếp"

- **Không có nguồn giá hàng hóa VN miễn phí, có ToS cho phép lấy tự động.** Trang so sánh giá (websosanh…) không công bố
  API; điều khoản chưa tìm thấy. Shopee/Lazada/Tiki: API chỉ cho người bán/affiliate (affiliate = có thiên lệch hoa hồng
  → trái yêu cầu). Thư Viện Pháp Luật là ví dụ ToS VN **cấm tải dữ liệu có hệ thống** – giả định mặc định cho site thương mại.
- **Đề xuất cách gợi ý không thiên lệch:**
  1. **Đồ thị bổ trợ tự soạn** trong pack (vd bàn làm việc → đèn, giá đỡ laptop, bàn phím; xe máy → mũ đạt chuẩn, áo mưa,
     khóa đĩa; tủ đồ cơ bản) – chỉ là **loại món**, không thương hiệu/link bán.
  2. Chỉ gợi ý khi có **tín hiệu thật** từ dữ liệu owner (vừa mua xe → mũ bảo hiểm + TNDS; đồ sắp hết bảo hành; món
     trong danh sách mong muốn) và **kèm ngân sách** từ MoMa ("30 % mong muốn tháng này còn 1,2 tr").
  3. Giá: lịch sử giao dịch của chính owner + khoảng giá nhập tay; khi owner hỏi giá thị trường → AI web search phía server,
     trả khoảng giá + link + ngày, **không mua/đặt hàng tự động**, không dùng link affiliate.
- **Rủi ro:** trang thương mại chèn prompt injection vào mô tả sản phẩm → văn bản web chỉ được hiển thị/tóm tắt, không có
  quyền gọi công cụ.

---

## 8. Địa điểm (tiệm sửa xe, rửa xe, điện thoại…)

| Nguồn | Điều khoản / giới hạn (đã mở) | Probe 29/11/2026 | Đánh giá |
|---|---|---|---|
| **Nominatim** công cộng ([chính sách](https://operations.osmfoundation.org/policies/nominatim/)) | Tối đa **1 request/giây** (cộng dồn mọi người dùng app); bắt buộc User-Agent/Referer riêng; **cấm autocomplete**; cấm geocoding hàng loạt/lưới reverse; phải cache; ghi công ODbL. LLM chỉ được gợi ý dịch vụ nếu nêu rõ chính sách | — | Chỉ dùng cho **tìm địa chỉ thủ công, hiếm**, qua Worker có cache KV |
| **Overpass API** công cộng ([manual](https://dev.overpass-api.de/overpass-doc/en/preface/commons.html)) | ~**10.000 query/ngày**, ~**1 GB/ngày**; 429 khi quá slot, 504 khi tải cao; không dùng làm backend cho app phổ thông; nhu cầu lớn → tự host / planet dump | overpass-api.de trả **502 "at capacity… intended for browser-based and human-operated tools"**; truy vấn bán kính 3 km Hoàn Kiếm: `shop=mobile_phone` = **46** điểm, các tag khác timeout. kumi.systems/private.coffee không trả kết quả | **Không gọi từ app.** Không đáng tin làm đường chính |
| **Geofabrik extract Việt Nam** ([trang](https://download.geofabrik.de/asia/vietnam.html)) | ODbL 1.0, "© OpenStreetMap contributors"; **319 MB** `.osm.pbf`, dữ liệu tới ~1 ngày trước | ✅ | **Đề xuất chính:** GitHub Action hằng tuần tải PBF → `osmium tags-filter` lấy POI dịch vụ (shop=motorcycle_repair/car_repair/mobile_phone/tyres, amenity=car_wash/fuel…) cho **thành phố của owner** → JSON vài trăm KB → KV/R2 → app tải 1 lần, tìm gần **offline** |
| **Vietmap Maps API** ([giới hạn](https://maps.vietmap.vn/docs/map-api/console/usage-limitation/)) | Trial miễn phí: 500 request/ngày/API (Nearby, Geocode…), 200/phút; autocomplete không trần ngày; muốn nâng phải trả tiền; **ToS lưu cache chưa rõ** | — | Dự phòng tốt cho độ phủ VN (dữ liệu thương mại địa phương) – dùng cho tra cứu thủ công, cache ngắn |
| Goong | Bảng giá "$0 free credit/month" | — | Loại (không có miễn phí) |
| Google Places | Trả phí | — | Loại |

**Độ phủ OSM ở VN:** không đồng đều; [OSM Vietnam Mapping Guide](https://wiki.openstreetmap.org/wiki/Vietnam_Mapping_Guide)
(qua kết quả tìm kiếm) nêu ảnh vệ tinh độ phân giải thấp, công trình nhỏ khó vẽ. Tiệm sửa xe vỉa hè phần lớn **không có**
trên OSM. → Nguồn bổ sung tốt nhất là **dữ liệu của chính owner**: LiMa check-in (D-029/D-031) + giao dịch MoMa (tên tiệm)
→ "tiệm quen" ưu tiên hơn mọi API. Ghi công "© OpenStreetMap contributors" ở màn hình bản đồ/kết quả.

---

## 9. Lịch & văn hóa

- **Âm lịch:** đã có thuật toán Hồ Ngọc Đức (UTC+7) chạy trên máy + server, kiểm thử Tết 2023–2027 và tháng nhuận (D-031,
  `apps/api/src/modules/integrations/lunar.ts`). Trang gốc của tác giả ([calrules](https://informatik.uni-leipzig.de/%7Educ/amlich/calrules_en.html))
  **404 khi mở 29/11/2026** → giữ bản cài đặt hiện tại làm nguồn; thêm kiểm thử so với lịch Nhà nước mỗi năm (có báo cáo
  lệch 1 ngày ở vài năm với các bản port). Không cần nguồn online.
- **Ngày nghỉ lễ:** Điều 112 BLLĐ 2019 – **11 ngày** hưởng nguyên lương (Tết DL 1, Tết ÂL 5, Giỗ Tổ 10/3 ÂL 1, 30/4 1,
  1/5 1, Quốc khánh 2) ([Tiền Phong 13/01/2026](https://tienphong.vn/nam-2026-co-26-ngay-nghi-le-post1812567.html)).
  2026: Tết Bính Ngọ nghỉ 14–22/02; Giỗ Tổ 26/4 (CN) nghỉ bù 27/4; Quốc khánh 29/8–2/9.
  **Mới 2026:** **24/11 – Ngày Văn hóa Việt Nam** được nghỉ 1 ngày (2026: thứ Ba 24/11, theo Công văn 10065/VPCP,
  [CafeF 02/10/2026](https://cafef.vn/nguoi-lao-dong-duoc-nghi-1-ngay-dip-ngay-van-hoa-viet-nam-2026-188261002183619242.chn));
  cơ sở pháp lý được báo nêu là NQ 28/2026/QH16 (hiệu lực 01/7/2026) – **chưa mở văn bản**.
- **Nguồn cập nhật:** lịch nghỉ bù/hoán đổi công bố mỗi năm (Bộ Nội vụ/VPCP, thường tháng 10–12) → **1 lần/năm** owner
  (hoặc AI trích tin RSS, owner duyệt) cập nhật `holidays-<năm>.json` trong pack. Quy tắc cố định (dương lịch + âm lịch)
  tính bằng code.
- **Mốc văn hóa để nhắc:** mùng 1/rằm (âm lịch), Tết Nguyên đán, Giỗ Tổ, ông Công ông Táo (23/12 ÂL), Vu Lan (15/7 ÂL), Trung
  thu (15/8 ÂL), giỗ cá nhân (owner nhập) – tính bằng thuật toán, không cần nguồn ngoài; ngày lễ dương lịch (8/3, 20/10,
  20/11…) là quy ước xã hội, đưa vào pack dạng danh sách.

---

## 10. Thiết kế Knowledge Pack

### 10.1 Schema (mỗi dòng = 1 dữ kiện nguyên tử)

```jsonc
{
  "id": "doc.gplx.validity",            // domain.chủ-đề.khía-cạnh – ổn định, bot trích id này
  "domain": "documents",                // vehicle|device|documents|health|nutrition|habits|emotional|finance|shopping|places|calendar
  "tags": ["gplx", "bằng lái", "thời hạn"],   // tiếng Việt có dấu; bộ đánh chỉ mục tự bỏ dấu
  "title_vi": "Thời hạn giấy phép lái xe",
  "text_vi": "Từ 01/01/2025: hạng A1, A, B1 không thời hạn; B và C1 có thời hạn 10 năm; ...",
  "numbers": { "B_years": 10, "C_years": 5 },   // chỉ số đã có trong nguồn; bot không được dùng số ngoài đây
  "applies_to": "Công dân VN; GPLX cấp từ 01/01/2025",
  "kind": "law",                        // law|manufacturer|guideline|research|hotline|heuristic|reference_data
  "source": {
    "url": "https://…", "publisher": "LuatVietnam", "title": "…",
    "published": "2024-12-29",          // null nếu trang không ghi
    "checked": "2026-11-29",
    "primary": "Luật 36/2024/QH15, Điều 57"   // văn bản gốc nếu biết
  },
  "valid_from": "2025-01-01",
  "valid_until": null,                  // ngày hết hiệu lực đã biết (vd lịch nghỉ 2026)
  "review_by": "2027-05-29",            // hạn rà soát; hotline 3 tháng, luật 6 tháng, khuyến nghị y tế 12 tháng
  "confidence": "high",                 // high|medium|low
  "confidence_note": "…",               // bắt buộc nếu không phải high
  "safety": { "medical": false, "crisis": false, "legal": true }   // để bot thêm câu miễn trừ phù hợp
}
```
File = `{ "pack_version", "generated", "schema", "facts": [...] }`. Dữ liệu bảng lớn (FCT nguyên liệu, POI) **không** nằm
trong `facts` mà ở file riêng (`nutrition-vn-fct2007.json`, `poi-<city>.json`) có cùng khối `source`.

### 10.2 Nơi lưu

1. **Nguồn thật:** `packages/knowledge/` trong repo (JSON chia theo domain, review qua PR như code).
2. **Đóng gói vào app** (MoMa + LiMa) lúc build → chạy offline 100 %.
3. **Làm mới tùy chọn:** GitHub Action khi merge → đẩy `pack.json` (gzip) vào Workers KV khóa `kn:pack:<version>` + khóa
   `kn:pack:latest` (2 lần ghi/lần phát hành, xa dưới 1.000/ngày). App gọi `GET /v1/knowledge/pack/version` 1 lần/ngày, chỉ
   tải khi khác phiên bản. Pack ký HMAC/ed25519 trong Action, app kiểm chữ ký trước khi thay → không ai chèn tri thức giả.
4. Supabase: **không** lưu pack (tiết kiệm 500 MB); chỉ lưu dữ liệu cá nhân (lịch xe, giấy tờ – đã mã hóa theo D-029/D-033).

### 10.3 Truy xuất rẻ

- Trên máy: chỉ mục ngược `tag/từ khóa (bỏ dấu) → id` dựng lúc build (~20–40 KB). Câu hỏi → chuẩn hóa → chấm điểm BM25
  đơn giản + ưu tiên `domain` theo màn hình đang mở (đang ở Xe → vehicle) → lấy **top 3–5 mục**.
- Gửi DeepSeek chỉ `id + text_vi + numbers + source.publisher/url` (≈ 150 token/mục → < 800 token/lượt) trong khung
  "TRI THỨC ĐÃ KIỂM CHỨNG"; system prompt: chỉ trả lời từ khối này, trích `[id]`, nếu không có → nói "mình chưa có thông tin
  kiểm chứng" và (tùy chọn) đề nghị tra web có nguồn. App đổi `[id]` thành chip nguồn bấm được.
- Nhiều câu không cần AI: nhắc hạn giấy tờ, lịch bảo dưỡng, ngày lễ → **tất định trong code** từ pack, 0 token.
- Embeddings: **không cần** ở quy mô < 1.000 mục. (Workers AI có embedding đa ngữ với hạn mức miễn phí theo ngày – chưa
  kiểm chứng trong đợt này; để dành nếu pack vượt ~2.000 mục.)

### 10.4 Ngân sách kích thước

| Thành phần | Mục tiêu | Trần |
|---|---|---|
| `facts` (≈ 500 mục × ~450 byte) | 230 KB thô / ~60 KB gzip | 400 KB thô |
| Chỉ mục từ khóa | 30 KB | 60 KB |
| FCT nguyên liệu (~150 mục × 6 chất) + 60 công thức món | 25 KB | 60 KB |
| POI thành phố owner (OSM) | 100–300 KB | 1 MB (KV value tối đa 25 MB) |
| Ngày lễ năm hiện tại + năm sau | 2 KB | — |

### 10.5 Nhịp rà soát

- **GitHub Action `knowledge-review` (cron thứ Hai):** kiểm schema (ajv), id trùng, `review_by` < hôm nay+14 ngày → mở/cập
  nhật 1 issue "Tri thức cần rà soát" liệt kê mục; mục quá `valid_until` → bot tự ẩn (app kiểm ngày); hằng tháng HEAD từng
  `source.url` → báo link chết.
- `review_by` theo loại: hotline 3 tháng; luật/phí 6 tháng; hãng xe/thiết bị 12 tháng; khuyến nghị WHO/nghiên cứu 24 tháng;
  lịch nghỉ: `valid_until` = 31/12 năm đó.
- Kích hoạt rà soát ngoài lịch: tin RSS pháp luật có từ khóa trùng `tags` của mục `kind=law` → AI gắn cờ, owner duyệt.
- Chi phí: Action miễn phí (repo công khai); không tốn token AI trừ phần gắn cờ tin (≤ vài lượt/tuần).

---

## 11. Quyết định cần CEO chốt

1. **Ai duyệt pack?** Đề xuất: AI/Researcher soạn PR, **owner duyệt merge** (mục luật/hotline/sức khỏe bắt buộc duyệt tay);
   hay cho phép AI tự cập nhật mục `kind=heuristic`?
2. **Bảng thành phần thực phẩm VN 2007:** đồng ý trích ~150 nguyên liệu (số liệu + ghi nguồn) vào pack cho dùng cá nhân?
   (Không có giấy phép mở rõ ràng; rủi ro thấp khi không phân phối lại.)
3. **Đường dây hỗ trợ:** owner (hoặc người được giao) **gọi thử xác minh** 5 số trước khi phát hành tính năng cảm xúc, và
   cam kết rà soát 3 tháng/lần? Có hiện số HOPE (chưa rõ giờ) hay chỉ hiện số đã xác minh?
4. **Địa điểm:** chọn phương án GitHub Action trích POI từ Geofabrik (offline, ODbL) làm chính, Vietmap trial cho tra cứu tay
   – thay vì gọi Overpass/Nominatim từ app?
5. **Mốc thay nhớt hiển thị mặc định:** theo Honda FAQ (1.000 km đầu, sau đó 6.000 km) hay mốc thận trọng hơn của
   thợ/báo (1.500–2.000 km xe ga)? Đề xuất: mặc định **theo sổ HDSD owner nhập**; nếu chưa nhập thì dùng mốc hãng và ghi
   rõ "theo Honda VN".
6. **Gợi ý mua sắm:** xác nhận **không bao giờ** dùng link affiliate/khuyến mãi của sàn, chỉ gợi ý loại món + ngân sách.
7. **Ký pack (ed25519) + làm mới qua KV:** làm ngay ở P2 hay chỉ đóng gói theo bản phát hành app (đơn giản hơn, cập nhật chậm hơn)?
