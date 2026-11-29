import { describe, expect, it } from "vitest";
import { AgentRequest, MAX_HISTORY, MAX_REPLY_CHARS, resolveAgentOutput, type AgentContext } from "../../src/modules/ai/agent";

const ctx = (): AgentContext => ({ today: "2026-11-29", nowIso: "2026-11-29T05:00:00.000Z", categories: [], accounts: [], contacts: [], goals: [], debts: [] }) as unknown as AgentContext;

describe("conversation limits", () => {
  it("a long answer is shown, not replaced by 'chưa hiểu'", () => {
    const reply = "Mình giải thích nè. ".repeat(100);
    expect(resolveAgentOutput({ reply, steps: [] }, ctx()).reply).toBe(reply);
    expect(resolveAgentOutput({ reply: "x".repeat(MAX_REPLY_CHARS + 50), steps: [] }, ctx()).reply).toHaveLength(MAX_REPLY_CHARS);
  });
  it("accepts a real conversation as context", () => {
    const history = Array.from({ length: MAX_HISTORY }, (_, i) => ({ role: i % 2 ? "agent" : "user", text: "y".repeat(1500) }));
    expect(AgentRequest.safeParse({ text: "còn cái kia thì sao", history }).success).toBe(true);
  });
});
