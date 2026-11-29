import { describe, expect, it } from "vitest";
import { findPeople, nicknamesOf, onePerson, similarPeople } from "../../src/shared/people";

const people = [
  { id: "1", alias: "Phạm Phúc Duy", note: "Bạn đại học\nBiệt danh: Duy béo, anh Hai" },
  { id: "2", alias: "Trần Khánh Duy", note: null },
  { id: "3", alias: "Tăng Khải Thạnh" },
];

describe("people", () => {
  it("reads nicknames from the note", () => {
    expect(nicknamesOf(people[0]!.note)).toEqual(["Duy béo", "anh Hai"]);
    expect(nicknamesOf("ghi chú thường")).toEqual([]);
  });
  it("matches a full name or a nickname exactly, without accents", () => {
    expect(onePerson("duy beo", people)?.id).toBe("1");
    expect(onePerson("Anh Hai", people)?.id).toBe("1");
    expect(onePerson("tang khai thanh", people)?.id).toBe("3");
  });
  it("asks when a given name fits several people, never guesses", () => {
    const r = findPeople("Duy", people);
    expect(r.exact).toBeNull();
    expect(r.candidates.map((c) => c.id)).toEqual(["1", "2"]);
    expect(onePerson("Duy", people)).toBeNull();
  });
  it("offers a nearly identical name without picking it", () => {
    const saved = [{ id: "4", alias: "Trần Gia Thân" }, ...people];
    expect(onePerson("tran gia than", saved)?.id).toBe("4");
    expect(onePerson("Trần Gia Thiên", saved)).toBeNull();
    expect(similarPeople("Trần Gia Thiên", saved).map((c) => c.id)).toEqual(["4"]);
    expect(similarPeople("Trần Gia Bảo Long", saved)).toEqual([]);
  });
  it("offers the only person a short name can mean, and nobody for a stranger", () => {
    expect(onePerson("Thạnh", people)?.id).toBe("3");
    expect(findPeople("Lan", people)).toEqual({ exact: null, candidates: [] });
  });
});
