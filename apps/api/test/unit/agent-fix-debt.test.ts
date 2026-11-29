import { describe, expect, it } from "vitest";
import { buildAgentMessages, resolveAgentOutput, type AgentContext } from "../../src/modules/ai/agent";

const A = "11111111-1111-4111-8111-111111111111";
const B = "22222222-2222-4222-8222-222222222222";
const ctx = (paid = false): AgentContext =>
  ({
    today: "2026-11-29", nowIso: "2026-11-29T09:00:00.000Z", accounts: [], categories: [], contacts: [], goals: [],
    debts: [
      { id: A, direction: "RECEIVABLE", contact_alias: "Trần Gia Thân", remaining: "238853", principal: "238853", note: "Chia Tiền điện", originated_at: "2026-11-28T10:00:00Z", state: "OPEN", version: 3 },
      { id: B, direction: "RECEIVABLE", contact_alias: "Tăng Khải Thạnh", remaining: "238853", principal: "238853", state: "PARTIAL", version: 1, payments: paid ? [{ id: A, tx_id: A }] : [] },
    ],
  }) as unknown as AgentContext;

describe("fixing recorded debts", () => {
  it("the model is told what each debt was for", () => {
    const { messages } = buildAgentMessages("sửa nợ", [], ctx());
    expect(messages[1]!.content).toContain("Chia Tiền điện");
    expect(messages[1]!.content).toContain('"principal":"238853"');
  });

  it("builds the update with the right version and waits for the owner's tap", () => {
    const r = resolveAgentOutput({ reply: "Mình sửa xong rồi nha.", steps: [{ do: "FIX_DEBT", debt: A, amount: "328280" }, { do: "FIX_DEBT", debt: B, amount: "60000" }] }, ctx());
    const first = r.actions[0] as any;
    expect(first.command).toEqual({ command_type: "DEBT_UPDATE", payload: { debt_id: A, expected_version: 3, principal: "328280" } });
    expect(first.risk).toBe("high");
    expect(r.reply).toContain("chưa thay đổi gì");
  });

  it("never claims success when it could not do it, and says why", () => {
    const r = resolveAgentOutput({ reply: "Mình chỉnh xong hai khoản nợ đó rồi.", steps: [{ do: "FIX_DEBT", debt: B, amount: "60000" }] }, ctx(true));
    expect(r.reply).toBe("Mình chưa thay đổi gì cả.");
    expect((r.actions[0] as any).question).toContain("đã có lần trả");
  });

  it("the same problem is shown once, and an empty claim is corrected", () => {
    const bad = { do: "CMD", type: "DEBT_UPDATE", payload: {} };
    const r = resolveAgentOutput({ reply: "Chuẩn rồi, mình chạy thật luôn đây.", steps: [bad, bad] }, ctx());
    expect(r.actions).toHaveLength(1);
    expect(r.reply).toBe("Mình chưa thay đổi gì cả.");
    expect(resolveAgentOutput({ reply: "Mình đã sửa hai khoản đó.", steps: [] }, ctx()).reply).toContain("chưa thay đổi gì");
  });
});
