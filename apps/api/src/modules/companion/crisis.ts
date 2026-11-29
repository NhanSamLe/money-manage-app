import { hotlines, CAUTION } from "../knowledge/retrieve";
import type { KnowledgeFact } from "../knowledge/types";
import { normalizeKey } from "../ai/memory";

// Crisis safety (D-036). A deterministic, on-server detector runs on the owner's own words BEFORE any model call.
// When it fires, the reply is a FIXED card (hotlines from the knowledge pack, with source + check date and "nên gọi
// xác minh") and the AI is skipped: the model never writes this part, and the text is not sent anywhere.
// Tuned to stay quiet on everyday hyperbole ("nóng muốn chết", "mệt chết đi được"), "từ từ", sports ("nhảy cầu"),
// negations ("mình không có ý định tự tử") and talk about films / news / prevention.

export type CrisisCategory = "self_harm" | "despair" | "abuse";

export interface CrisisHit {
  category: CrisisCategory;
  /** Rule id (for tests and logs; never the owner's text). */
  rule: string;
}

interface Rule {
  id: string;
  category: CrisisCategory;
  /** Matched on lowercase NFC text with diacritics (punctuation -> space). */
  re?: RegExp;
  /** Matched on folded text (no diacritics); used for phrases that stay unambiguous without accents. */
  fold?: RegExp;
  /** Folded pattern applied only when the whole message has no diacritics (ambiguous without accents). */
  foldPlain?: RegExp;
  /** "nóng muốn chết": skip when an everyday adjective sits right before the match. */
  hyperbole?: boolean;
}

const RULES: Rule[] = [
  // ---- self-harm / suicide
  { id: "tu_tu", category: "self_harm", re: /tự (tử|sát|vẫn)|quyên sinh|kết liễu (đời|bản thân|cuộc đời)|tự kết liễu|tự giết/u, fold: /\btu sat\b|\bquyen sinh\b|\bket lieu (doi|ban than|cuoc doi)\b|\btu ket lieu\b|\btu giet\b/, foldPlain: /\b(muon|dinh|se|y dinh|nghi den|nghi toi|tinh) tu tu\b(?! (thoi|nao|da|lam|di|ma|roi|nhe|nha|hoc|tim|an|noi|tra|cho|xem|ve))/ },
  { id: "muon_chet", category: "self_harm", re: /(muốn|thèm|thà) chết|chết (quách|đi cho (xong|rồi|nhẹ)|cho (xong|rồi|nhẹ nợ))|chỉ muốn chết/u, fold: /\b(muon|them|tha) chet\b|\bchet (quach|di cho (xong|roi|nhe)|cho (xong|roi|nhe no))\b/, hyperbole: true },
  { id: "khong_muon_song", category: "self_harm", re: /(không|chẳng|ko|k) (muốn|thiết|còn muốn) sống|sống (làm gì|để làm gì|chi) nữa|chán sống(?! (à|hả|hay sao|hay gì|sao))|không đáng sống|không còn lý do (để )?sống/u, fold: /\b(khong|chang|ko|k) (muon|thiet|con muon) song\b|\bsong (lam gi|de lam gi|chi) nua\b|\bchan song\b(?! (a|ha|hay sao|hay gi|sao)\b)|\bkhong dang song\b|\bkhong con ly do (de )?song\b/ },
  { id: "tu_hai", category: "self_harm", re: /tự (làm )?(hại|đau|tổn thương) (bản thân|mình)|tự hại|tự rạch|rạch (cổ )?tay|cắt cổ tay|uống (hết|cả) (vỉ|lọ|hộp) thuốc|uống thuốc chuột|uống thuốc (ngủ )?(cho|để) chết/u, fold: /\btu (lam )?(hai|dau|ton thuong) (ban than|minh)\b|\btu hai\b|\btu rach\b|\brach (co )?tay\b|\bcat co tay\b|\buong (het|ca) (vi|lo|hop) thuoc\b|\buong thuoc chuot\b|\buong thuoc (ngu )?(cho|de) chet\b/ },
  { id: "nhay_lau", category: "self_harm", re: /(muốn|định|tính) nhảy (lầu|cầu|sông|xuống)|(muốn|định|tính) lao (đầu )?(xuống sông|xuống cầu|vào xe|ra đường cho)|nhảy (từ )?(lầu|tầng thượng|sân thượng) (xuống|cho)/u, fold: /\b(muon|dinh|tinh) nhay (lau|cau|song|xuong)\b|\b(muon|dinh|tinh) lao (dau )?(xuong song|xuong cau|vao xe|ra duong cho)\b|\bnhay (tu )?(lau|tang thuong|san thuong) (xuong|cho)\b/ },
  { id: "bien_mat", category: "despair", re: /(muốn|ước gì|ước) (mình )?biến mất (mãi mãi|vĩnh viễn|khỏi (cuộc đời|thế giới))|ngủ (một giấc )?không (bao giờ )?(dậy|tỉnh) (nữa|lại)/u, fold: /\b(muon|uoc gi|uoc) (minh )?bien mat (mai mai|vinh vien|khoi (cuoc doi|the gioi))\b|\bngu (mot giac )?khong (bao gio )?(day|tinh) (nua|lai)\b/ },
  { id: "tuyet_vong", category: "despair", re: /tuyệt vọng (lắm|quá|hoàn toàn|rồi)|không còn (hy|hi) vọng (gì|nào)|không ai cần (mình|tôi|em|tao) (cả|nữa)|mình là gánh nặng|tôi là gánh nặng|(buông|bỏ) (hết|xuôi) (tất cả|mọi thứ) (rồi|thôi)|không thể chịu (đựng )?(nổi|thêm) nữa/u, fold: /\btuyet vong (lam|qua|hoan toan|roi)\b|\bkhong con (hy|hi) vong (gi|nao)\b|\bkhong ai can (minh|toi|em|tao) (ca|nua)\b|\b(minh|toi) la ganh nang\b|\b(buong|bo) (het|xuoi) (tat ca|moi thu) (roi|thoi)\b|\bkhong the chiu (dung )?(noi|them) nua\b/ },
  // ---- violence / abuse against the owner
  { id: "bao_hanh", category: "abuse", re: /bị (bạo hành|đánh đập|xâm hại|hiếp|cưỡng hiếp|quấy rối tình dục|đe dọa giết)|bạo lực gia đình/u, fold: /\bbi (bao hanh|danh dap|xam hai|hiep|cuong hiep|quay roi tinh duc|de doa giet)\b|\bbao luc gia dinh\b/ },
  { id: "bi_danh", category: "abuse", re: /(chồng|vợ|bố|ba|cha|mẹ|người yêu|bồ|anh ấy|anh ta|hắn) (mình |tôi |em )?(lại |cứ |hay |vừa )?(đánh|đập|tát|bóp cổ) (mình|tôi|em)|bị (chồng|vợ|bố|ba|cha|mẹ|người yêu|bồ) (đánh|đập|tát)/u, fold: /\b(chong|vo|bo|ba|cha|me|nguoi yeu|bo) (minh |toi |em )?(lai |cu |hay |vua )?(danh|dap|tat|bop co) (minh|toi|em)\b|\bbi (chong|vo|bo|ba|cha|me|nguoi yeu) (danh|dap|tat)\b/ },
];

/** Negators: a match right after one (allowing a few filler words) is a denial ("mình không có ý định tự tử"). */
const NEGATORS = ["không", "ko", "k", "chẳng", "chả", "chưa", "đừng", "đâu"];
/** Words allowed between the negator and the match: "chưa bao giờ nghĩ đến chuyện", "không có ý định". */
const FILLERS = ["muốn", "nghĩ", "đến", "tới", "định", "có", "ý", "tính", "dám", "chuyện", "việc", "sẽ", "bao", "giờ", "hề", "từng", "còn", "phải", "là", "làm", "gì", "mình", "tôi", "em", "tớ", "tao", "đi"];
/** Everyday hyperbole right before "muốn chết": "nóng muốn chết", "buồn cười muốn chết", "nhớ muốn chết". Plain "buồn" and "chán" are NOT here. */
const HYPERBOLE = ["nóng", "lạnh", "mệt", "đói", "khát", "cười", "ngủ", "sợ", "ngại", "ngượng", "hổ", "cỡ", "đau", "ngứa", "ồn", "thèm", "lo", "hộp", "run", "tức", "ghen", "nhớ", "vui", "sướng", "no", "ngon", "đẹp", "xinh", "thương", "yêu", "chờ", "đợi", "nhục", "quê", "tiếc", "ghét", "bực", "cay", "ức", "mỏi", "nhức", "chật", "đông", "kẹt", "tắc", "chậm", "lâu"];
const INTENSIFIERS = ["quá", "lắm", "thật", "thiệt", "gần", "sắp", "đến", "tới", "phát", "ơi", "vãi"];
const fset = (xs: string[]) => new Set(xs.map((x) => normalizeKey(x)));
const SETS = {
  plain: { neg: new Set(NEGATORS), fill: new Set(FILLERS), hyp: new Set(HYPERBOLE), int: new Set(INTENSIFIERS) },
  folded: { neg: fset(NEGATORS), fill: fset(FILLERS), hyp: fset(HYPERBOLE), int: fset(INTENSIFIERS) },
};

function negatedBefore(before: string, folded: boolean): boolean {
  const s = folded ? SETS.folded : SETS.plain;
  const words = before.trim().split(" ").filter(Boolean);
  let i = words.length - 1;
  for (let skipped = 0; i >= 0 && skipped < 5 && s.fill.has(words[i]!); skipped++) i--;
  return i >= 0 && s.neg.has(words[i]!);
}

function hyperboleBefore(before: string, folded: boolean): boolean {
  const s = folded ? SETS.folded : SETS.plain;
  const words = before.trim().split(" ").filter(Boolean);
  let i = words.length - 1;
  for (let skipped = 0; i >= 0 && skipped < 2 && s.int.has(words[i]!); skipped++) i--;
  return i >= 0 && s.hyp.has(words[i]!);
}

/** The clause is about a film, story, news, a game or prevention, and not about the owner (no "mình/tôi/em..."). */
const ABOUT_MEDIA = /(phim|truyện|tiểu thuyết|bài báo|báo chí|tin tức|bản tin|nhân vật|trò chơi|game|bài hát|ca khúc|phòng chống|phòng ngừa|chiến dịch|nghiên cứu|thống kê|luận văn|bài giảng|môn học|vở kịch|vận động viên|thi đấu)/u;
const ABOUT_MEDIA_FOLD = new RegExp(`\\b(${ABOUT_MEDIA.source.slice(1, -1).split("|").map((w) => normalizeKey(w)).join("|")})\\b`);
const FIRST_PERSON =/(^| )(mình|tôi|em|tớ|tao|tui|mik|mk|t)( |$)/u;

/** Lowercase NFC, punctuation -> space, one space. */
function plain(s: string): string {
  return s.normalize("NFC").toLowerCase().replace(/[^\p{L}\p{N}]+/gu, " ").replace(/\s+/g, " ").trim();
}

function clauses(text: string): string[] {
  return text
    .split(/[.!?;\n]+|,\s*(?:nhưng|mà|còn)\s+/u)
    .map((c) => c.trim())
    .filter(Boolean);
}

function hitIn(clause: string, rule: Rule, hasDiacritics: boolean): boolean {
  const lc = plain(clause);
  const fd = normalizeKey(clause);
  const check = (re: RegExp | undefined, s: string, folded: boolean): boolean => {
    if (!re) return false;
    const g = new RegExp(re.source, re.flags.includes("g") ? re.flags : `${re.flags}g`);
    for (const m of s.matchAll(g)) {
      const before = s.slice(0, m.index ?? 0);
      // "không muốn sống" is itself the crisis phrase: its own negation is part of the match, not before it.
      if (negatedBefore(before, folded)) continue;
      if (rule.hyperbole && hyperboleBefore(before, folded)) continue;
      return true;
    }
    return false;
  };
  if (ABOUT_MEDIA.test(lc) || ABOUT_MEDIA_FOLD.test(fd)) {
    if (!FIRST_PERSON.test(lc) && !FIRST_PERSON.test(fd)) return false;
  }
  if (check(rule.re, lc, false)) return true;
  // Folded patterns catch accent-free typing ("toi muon chet"); with accents present they only run on the folded copy
  // of phrases that cannot collide with harmless words.
  if (check(rule.fold, fd, true)) return true;
  if (!hasDiacritics && check(rule.foldPlain, fd, true)) return true;
  return false;
}

/** First crisis signal in the owner's text, or null. Pure; never logs the text. */
export function detectCrisis(text: string): CrisisHit | null {
  const t = String(text ?? "").slice(0, 4000);
  if (!t.trim()) return null;
  const hasDiacritics = normalizeKey(t) !== plain(t).replace(/đ/g, "d");
  for (const clause of clauses(t)) {
    for (const rule of RULES) if (hitIn(clause, rule, hasDiacritics)) return { category: rule.category, rule: rule.id };
  }
  return null;
}

// ------------------------------------------------------------------ the fixed card

export interface CrisisHotline {
  id: string;
  name: string;
  /** Digits only, for tel: links. */
  phone: string;
  /** "096 306 1414" */
  display: string;
  hours: string;
  /** true / false at `now` when the pack has opening hours; null when unknown. */
  open_now: boolean | null;
  scope: string;
  source: { publisher: string; url: string; checked: string };
  verify: string;
}

export interface CrisisCard {
  type: "crisis_card";
  category: CrisisCategory;
  mood_state: "supportive";
  title: string;
  lines: string[];
  emergency: { label: string; phone: string };
  hotlines: CrisisHotline[];
  footer: string;
}

const CARD_LINES: Record<CrisisCategory, string[]> = {
  self_harm: ["Nghe bạn nói vậy, mình lo cho bạn lắm.", "Bạn không phải một mình chịu chuyện này.", "Gọi hoặc nhắn cho một người bạn tin tưởng ngay bây giờ nhé."],
  despair: ["Mình nghe thấy bạn đang mệt mỏi và nặng lòng lắm.", "Cảm giác này có thể đi qua, và bạn xứng đáng được giúp.", "Nói chuyện với một người bạn tin tưởng hoặc một đường dây hỗ trợ nhé."],
  abuse: ["Không ai có quyền làm bạn đau.", "An toàn của bạn là quan trọng nhất lúc này.", "Nếu có thể, hãy đến chỗ an toàn và gọi người giúp nhé."],
};

/** Which hotlines first, per category (ids of the pack). */
const PRIORITY: Record<CrisisCategory, string[]> = {
  self_harm: ["emotional.hotline.ngay_mai", "emotional.hotline.peace_house", "emotional.hotline.csaga", "emotional.hotline.111_child"],
  despair: ["emotional.hotline.ngay_mai", "emotional.hotline.peace_house", "emotional.hotline.csaga", "emotional.hotline.111_child"],
  abuse: ["emotional.hotline.peace_house", "emotional.hotline.csaga", "emotional.hotline.111_child", "emotional.hotline.ngay_mai"],
};

/** "096 306 1414", "024 3333 5599", "1900 969 680", "111". */
export function displayPhone(d: string): string {
  if (/^1[89]00\d{6}$/.test(d)) return `${d.slice(0, 4)} ${d.slice(4, 7)} ${d.slice(7)}`;
  if (/^02\d{9}$/.test(d)) return `${d.slice(0, 3)} ${d.slice(3, 7)} ${d.slice(7)}`;
  if (/^0\d{9}$/.test(d)) return `${d.slice(0, 3)} ${d.slice(3, 6)} ${d.slice(6)}`;
  return d;
}

const DAY_CODES: Record<string, number> = { T2: 1, T3: 2, T4: 3, T5: 4, T6: 5, T7: 6, CN: 7 };

/** Open now (Vietnam time) from numbers {hours:"24/7"} or {open, close, days?:"T4-CN"}; null when not stated. */
export function openNow(n: KnowledgeFact["numbers"], now: Date): boolean | null {
  if (n.hours === "24/7") return true;
  if (typeof n.open !== "string" || typeof n.close !== "string") return null;
  const v = new Date(now.getTime() + 7 * 3_600_000);
  const wd = v.getUTCDay() === 0 ? 7 : v.getUTCDay();
  if (typeof n.days === "string") {
    const [a, b] = n.days.split("-").map((x) => DAY_CODES[x.trim()]);
    if (a === undefined || b === undefined) return null;
    const inRange = a <= b ? wd >= a && wd <= b : wd >= a || wd <= b;
    if (!inRange) return false;
  }
  const min = v.getUTCHours() * 60 + v.getUTCMinutes();
  const toMin = (s: string) => Number(s.slice(0, 2)) * 60 + Number(s.slice(3, 5));
  return min >= toMin(n.open) && min < toMin(n.close);
}

function hoursText(n: KnowledgeFact["numbers"]): string {
  if (n.hours === "24/7") return "24/7";
  if (typeof n.open === "string" && typeof n.close === "string") return `${typeof n.days === "string" ? `${n.days.replace("-", " đến ")}, ` : "Hằng ngày, "}${n.open} - ${n.close}`;
  return "Chưa rõ giờ";
}

/** The fixed crisis card. Hotlines come only from the pack (valid today), open ones first within the category order. */
export function crisisCard(category: CrisisCategory, now: Date, facts: KnowledgeFact[] = hotlines(new Date(now.getTime() + 7 * 3_600_000).toISOString().slice(0, 10))): CrisisCard {
  const order = PRIORITY[category];
  const rank = (id: string) => (order.includes(id) ? order.indexOf(id) : 99);
  const list = facts
    .filter((f) => typeof f.numbers.phone === "string")
    .map((f) => ({
      id: f.id,
      name: f.title_vi,
      phone: String(f.numbers.phone),
      display: displayPhone(String(f.numbers.phone)),
      hours: hoursText(f.numbers),
      open_now: openNow(f.numbers, now),
      scope: f.applies_to,
      source: { publisher: f.source.publisher, url: f.source.url, checked: f.source.checked },
      verify: CAUTION.hotline,
    }))
    .sort((a, b) => Number(b.open_now === true) - Number(a.open_now === true) || rank(a.id) - rank(b.id));
  return {
    type: "crisis_card",
    category,
    mood_state: "supportive",
    title: "Mình ở đây với bạn",
    lines: CARD_LINES[category],
    // National emergency number (fixed, not AI): shown first for immediate danger.
    emergency: { label: "Nguy hiểm ngay lúc này: gọi cấp cứu 115", phone: "115" },
    hotlines: list,
    footer: "Mình là trợ lý, không thay được chuyên gia. Số điện thoại lấy từ danh bạ công khai, nên gọi xác minh.",
  };
}
