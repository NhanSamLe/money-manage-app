import { describe, expect, it } from "vitest";
import { PACK } from "../../src/knowledge/pack.generated";
import { applyCitations, citationOf, factById, hotlines, isActive, promptFact, retrieve } from "../../src/modules/knowledge/retrieve";
import { docTerms, terms } from "../../src/modules/knowledge/tokenize";
import type { KnowledgePack } from "../../src/modules/knowledge/types";

const TODAY = "2026-11-29";
const ids = (q: string, opts: Partial<Parameters<typeof retrieve>[1]> = {}, pack?: KnowledgePack) => retrieve(q, { today: TODAY, ...opts }, pack).map((r) => r.fact.id);

describe("knowledge pack (generated)", () => {
  it("has the 50 seeded facts, unique ids, sources with url + check date", () => {
    expect(PACK.facts.length).toBe(50);
    expect(new Set(PACK.facts.map((f) => f.id)).size).toBe(PACK.facts.length);
    for (const f of PACK.facts) {
      expect(f.source.url).toMatch(/^https:\/\//);
      expect(f.source.checked).toMatch(/^\d{4}-\d{2}-\d{2}$/);
      expect(f.review_by >= f.source.checked).toBe(true);
    }
  });

  it("the index was built with exactly the API tokenizer (build.mjs and tokenize.ts agree)", () => {
    const postings: Record<string, number[]> = {};
    const len: number[] = [];
    PACK.facts.forEach((f, i) => {
      let total = 0;
      for (const [t, n] of [...docTerms(f).entries()].sort((a, b) => a[0].localeCompare(b[0]))) {
        (postings[t] ??= []).push(i, n);
        total += n;
      }
      len.push(total);
    });
    expect(len).toEqual(PACK.index.len);
    expect(Object.keys(postings).sort()).toEqual(Object.keys(PACK.index.postings).sort());
    for (const [t, list] of Object.entries(postings)) expect(PACK.index.postings[t]).toEqual(list);
  });

  it("keeps the owner's oil-change framing: Honda VN 6.000 km with the shop note", () => {
    const f = factById("vehicle.honda.oil_interval")!;
    expect(f.numbers.interval_km).toBe(6000);
    expect(f.note_vi).toContain("Theo Honda VN");
    expect(f.note_vi).toContain("1.500 - 2.000 km");
    expect(promptFact(f).note).toBe(f.note_vi);
  });

  it("stays small enough for the Worker bundle", () => {
    expect(JSON.stringify(PACK).length).toBeLessThan(460 * 1024);
  });
});

describe("tokenizer", () => {
  it("folds diacritics, drops function words and adds bigrams", () => {
    expect(terms("Bao lâu thì THAY NHỚT?")).toEqual(["bao", "bao_lau", "lau", "lau_thi", "thi", "thi_thay", "thay", "thay_nhot", "nhot"]);
    expect(terms("xe của mình")).toEqual(["xe"]);
    expect(terms("Đăng kiểm")).toEqual(["dang", "dang_kiem", "kiem"]);
    expect(terms("là và của")).toEqual([]);
    // Folding collisions stay indexed: đang/đăng, tôi/tối, thể/thẻ, lại/lãi.
    expect(terms("thẻ tối lãi")).toEqual(["the", "the_toi", "toi", "toi_lai", "lai"]);
  });
});

describe("retrieve (BM25 + context boosts)", () => {
  it("finds the right fact with or without accents", () => {
    expect(ids("bao lâu thì thay nhớt xe máy")[0]).toBe("vehicle.honda.oil_interval");
    expect(ids("bao lau thi thay nhot xe may")[0]).toBe("vehicle.honda.oil_interval");
    expect(ids("thuế thu nhập cá nhân 2026 tính sao")[0]).toBe("finance.pit.brackets_2026");
    expect(ids("uống bao nhiêu nước mỗi ngày")[0]).toBe("health.hydration.efsa");
    expect(ids("sạc iphone")[0]).toBe("device.iphone.charge_limit");
    expect(ids("ngủ bao nhiêu tiếng là đủ")[0]).toBe("health.sleep.duration");
  });

  it("returns 3 to 5 facts at most and nothing for chit-chat or plain expenses", () => {
    expect(ids("bằng lái giấy tờ thời hạn hộ chiếu căn cước", { k: 9 }).length).toBeLessThanOrEqual(5);
    expect(ids("hôm nay trời đẹp quá")).toEqual([]);
    expect(ids("cà phê")).toEqual([]);
    expect(ids("")).toEqual([]);
  });

  it("boosts the domain of the current screen and the app", () => {
    const q = "lịch nghỉ thời hạn";
    const plain = retrieve(q, { today: TODAY });
    const onDocs = retrieve(q, { today: TODAY, screen: "documents" });
    const docScore = (r: typeof plain) => r.find((x) => x.fact.domain === "documents")?.score ?? 0;
    expect(docScore(onDocs)).toBeGreaterThan(docScore(plain));
    const money = retrieve("tiết kiệm khẩn cấp", { today: TODAY, app: "moma" })[0]!;
    const life = retrieve("tiết kiệm khẩn cấp", { today: TODAY, app: "lima" })[0]!;
    expect(money.fact.domain).toBe("finance");
    expect(money.score).toBeGreaterThan(life.score);
  });

  it("hides facts past valid_until (and before valid_from)", () => {
    expect(ids("lịch nghỉ lễ 2026")).toContain("calendar.holidays.2026");
    expect(retrieve("lịch nghỉ lễ 2026", { today: "2027-01-01" }).map((r) => r.fact.id)).not.toContain("calendar.holidays.2026");
    expect(isActive({ valid_from: "2027-01-01", valid_until: null }, TODAY)).toBe(false);
    expect(isActive({ valid_from: null, valid_until: "2026-11-29" }, TODAY)).toBe(true);
  });

  it("lists active hotlines for the crisis card", () => {
    const h = hotlines(TODAY);
    expect(h.map((f) => f.id)).toEqual(expect.arrayContaining(["emotional.hotline.ngay_mai", "emotional.hotline.111_child", "emotional.hotline.csaga", "emotional.hotline.peace_house"]));
    expect(h.every((f) => f.kind === "hotline")).toBe(true);
  });
});

describe("citations", () => {
  const oil = factById("vehicle.honda.oil_interval")!;
  const sleep = factById("health.sleep.duration")!;
  it("keeps [id] of facts given this turn and strips anything else", () => {
    const r = applyCitations("Honda khuyên 6.000 km [vehicle.honda.oil_interval]. Ngủ 7 tiếng [health.sleep.duration] [made.up.fact].", [oil]);
    expect(r.text).toBe("Honda khuyên 6.000 km [vehicle.honda.oil_interval]. Ngủ 7 tiếng.");
    expect(r.citations.map((c) => c.id)).toEqual(["vehicle.honda.oil_interval"]);
    expect(r.citations[0]!.note).toContain("Theo Honda VN");
  });
  it("adds the fixed caution line for medical, legal and hotline facts", () => {
    expect(citationOf(sleep).caution).toContain("bác sĩ");
    expect(citationOf(factById("documents.gplx.validity")!).caution).toContain("cơ quan chức năng");
    expect(citationOf(factById("emotional.hotline.ngay_mai")!).caution).toBe("Nên gọi xác minh trước.");
    expect(citationOf(oil).caution).toBeUndefined();
  });
});
