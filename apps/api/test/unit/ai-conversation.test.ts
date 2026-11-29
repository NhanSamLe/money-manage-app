import { describe, expect, it } from "vitest";
import { callJson, needsThinking } from "../../src/modules/ai/assistant";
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

describe("thinking", () => {
  it("thinks for questions, not for record commands", () => {
    expect(needsThinking("vì sao tháng này mình tiêu nhiều vậy")).toBe(true);
    expect(needsThinking("có nên mua xe không?")).toBe(true);
    expect(needsThinking("ăn trưa 65k tiền mặt")).toBe(false);
    expect(needsThinking("Nam trả 200k")).toBe(false);
  });
  it("falls back to the plain call when the thinking call fails", async () => {
    const seen: string[] = [];
    const ai = async (body: Record<string, unknown>) => {
      const type = (body.thinking as { type: string }).type;
      seen.push(type);
      if (type === "enabled") throw new Error("slow");
      return { content: '{"reply":"ok"}', usage: { prompt_tokens: 1, completion_tokens: 1 } };
    };
    expect((await callJson(ai, [], { maxTokens: 10, temperature: 0, think: true })).parsed).toEqual({ reply: "ok" });
    expect(seen).toEqual(["enabled", "disabled"]);
  });
});
