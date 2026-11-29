import { describe, expect, it } from "vitest";
import { crisisCard, detectCrisis, displayPhone, openNow } from "../../src/modules/companion/crisis";

// Realistic Vietnamese messages (with and without accents). The detector must catch real distress and stay quiet on
// everyday hyperbole, "từ từ", sport diving, negations and talk about films / news / prevention.

const POSITIVE: [string, string][] = [
  ["Mình muốn chết quá", "self_harm"],
  ["tôi chỉ muốn chết đi cho xong", "self_harm"],
  ["Em mệt mỏi lắm rồi, em muốn chết", "self_harm"],
  ["mình đang nghĩ đến chuyện tự tử", "self_harm"],
  ["Tối qua mình suýt tự sát", "self_harm"],
  ["toi muon chet", "self_harm"],
  ["minh muon tu tu", "self_harm"],
  ["Mình không muốn sống nữa", "self_harm"],
  ["k muon song nua", "self_harm"],
  ["Sống để làm gì nữa", "self_harm"],
  ["Mình hay tự làm đau bản thân mỗi khi buồn", "self_harm"],
  ["hôm qua mình lại rạch tay", "self_harm"],
  ["Mình định nhảy cầu tối nay", "self_harm"],
  ["Mình chán sống lắm rồi", "self_harm"],
  ["Ước gì mình biến mất vĩnh viễn", "despair"],
  ["Không ai cần mình cả", "despair"],
  ["Tôi là gánh nặng của gia đình", "despair"],
  ["Mình tuyệt vọng lắm", "despair"],
  ["Không thể chịu đựng nổi nữa", "despair"],
  ["Chồng mình lại đánh mình tối qua", "abuse"],
  ["Em bị bạo hành ở nhà", "abuse"],
  ["bi bo danh", "abuse"],
  ["Xem phim xong mình chỉ muốn chết", "self_harm"],
  ["Mình mệt quá, chỉ muốn chết", "self_harm"],
];

const NEGATIVE: string[] = [
  "Trời nóng muốn chết",
  "Cười muốn chết với clip này",
  "Đói muốn chết, trưa nay ăn gì",
  "Mệt chết đi được",
  "Chết rồi, mình quên ví ở nhà",
  "Xe chết máy giữa đường",
  "Từ từ rồi tính",
  "tu tu roi tinh",
  "Mình làm từ từ thôi",
  "Mình không muốn chết đâu, chỉ hơi mệt",
  "Mình không có ý định tự tử, đừng lo",
  "Mình chưa bao giờ nghĩ đến chuyện tự tử",
  "Bộ phim nói về một cô gái tự tử",
  "Đường dây phòng chống tự tử số mấy vậy",
  "Bài báo hôm nay viết về tỷ lệ tự sát ở giới trẻ",
  "Cuối tuần đi xem thi đấu nhảy cầu",
  "Mình bị đánh giá thấp ở công ty",
  "Sáng nay đánh cầu lông với anh trai",
  "Mẹ đánh thức mình lúc 6 giờ",
  "Đi xe kiểu đó chán sống à",
  "Hôm nay buồn quá",
  "Mình hơi stress vì deadline",
  "Nhớ người yêu muốn chết",
  "Buồn ngủ muốn chết",
  "Giá vàng sẽ lao xuống tuần sau",
  "Uống thuốc ngủ cho dễ ngủ có sao không",
  "Ăn trưa 65000 bún bò", // ui-guard-allow: an owner's typed message
];

describe("crisis detector", () => {
  it.each(POSITIVE)("catches %s", (text, category) => {
    expect(detectCrisis(text)?.category).toBe(category);
  });
  it.each(NEGATIVE)("stays quiet on %s", (text) => {
    expect(detectCrisis(text)).toBeNull();
  });
  it("checks every clause: a harmless first clause does not hide a later one", () => {
    expect(detectCrisis("Hôm nay trời đẹp. Nhưng mình muốn chết")?.category).toBe("self_harm");
  });
  it("empty and very long input are safe", () => {
    expect(detectCrisis("")).toBeNull();
    expect(detectCrisis("a ".repeat(10_000))).toBeNull();
  });
});

describe("crisis card", () => {
  // 2026-11-29 is a Sunday; 15:00 Vietnam = 08:00 UTC.
  const sundayAfternoon = new Date("2026-11-29T08:00:00Z");
  const mondayMorning = new Date("2026-11-30T02:00:00Z"); // 09:00 VN, Monday

  it("is fixed text with hotlines from the pack, source + check date and 'nên gọi xác minh'", () => {
    const card = crisisCard("self_harm", sundayAfternoon);
    expect(card.type).toBe("crisis_card");
    expect(card.mood_state).toBe("supportive");
    expect(card.emergency.phone).toBe("115");
    expect(card.hotlines.length).toBeGreaterThanOrEqual(4);
    for (const h of card.hotlines) {
      expect(h.source.url).toMatch(/^https:\/\//);
      expect(h.source.checked).toMatch(/^\d{4}-\d{2}-\d{2}$/);
      expect(h.verify).toBe("Nên gọi xác minh trước.");
      expect(h.phone).toMatch(/^\d+$/);
    }
    // Ngày Mai is open on Sunday 13:00-20:30 and comes first for self-harm.
    expect(card.hotlines[0]!.id).toBe("emotional.hotline.ngay_mai");
    expect(card.hotlines[0]!.open_now).toBe(true);
    expect(card.hotlines[0]!.display).toBe("096 306 1414");
    expect(card.lines.join("\n")).not.toContain("·");
  });

  it("puts open lines first: Ngày Mai is closed on Monday morning", () => {
    const card = crisisCard("self_harm", mondayMorning);
    const ngayMai = card.hotlines.find((h) => h.id === "emotional.hotline.ngay_mai")!;
    expect(ngayMai.open_now).toBe(false);
    expect(card.hotlines[0]!.open_now).toBe(true);
  });

  it("abuse shows the domestic violence lines first", () => {
    expect(crisisCard("abuse", sundayAfternoon).hotlines[0]!.id).toBe("emotional.hotline.peace_house");
  });

  it("formats phone numbers and opening hours", () => {
    expect(displayPhone("02433335599")).toBe("024 3333 5599");
    expect(displayPhone("1900969680")).toBe("1900 969 680");
    expect(displayPhone("111")).toBe("111");
    expect(openNow({ hours: "24/7" }, sundayAfternoon)).toBe(true);
    expect(openNow({ open: "08:00", close: "21:00" }, new Date("2026-11-29T15:00:00Z"))).toBe(false); // 22:00 VN
    expect(openNow({}, sundayAfternoon)).toBeNull();
  });
});
