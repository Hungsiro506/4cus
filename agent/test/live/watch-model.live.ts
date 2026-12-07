import { describe, expect, it } from "vitest";
import { reviewMessage } from "../../src/watch-model.js";
import type { ReviewInput, WatchProvider } from "../../src/review-types.js";

interface Vendor {
  provider: WatchProvider;
  keyVariable: string;
  modelVariable: string;
  defaultModel: string;
}

const vendors: Vendor[] = [
  { provider: "gemini", keyVariable: "GEMINI_API_KEY", modelVariable: "FOURCUS_LIVE_GEMINI_MODEL", defaultModel: "gemini-3.5-flash-lite" },
  { provider: "anthropic", keyVariable: "ANTHROPIC_API_KEY", modelVariable: "FOURCUS_LIVE_ANTHROPIC_MODEL", defaultModel: "claude-haiku-5-5" },
  { provider: "openai", keyVariable: "OPENAI_API_KEY", modelVariable: "FOURCUS_LIVE_OPENAI_MODEL", defaultModel: "gpt-6-luna" },
];

const base: Omit<ReviewInput, "taggedMessage"> = {
  kind: "tagged",
  provider: "slack",
  account: "acme",
  thread: "#launch",
  surrounding: [{ id: "m0", author: "Lee", text: "Launch is Monday and nobody has written the pricing page.", time: "2026-11-27T08:55:00Z" }],
  organization: { name: "Acme", brief: "B2B analytics company shipping a portal." },
  project: { name: "Portal launch", brief: "Ship the customer portal by Monday." },
  openTasks: [{ id: "task-1", title: "Write pricing brief" }],
};

const actionable: ReviewInput = {
  ...base,
  taggedMessage: {
    id: "m1",
    author: "Dana",
    text: "@brian can you send the pricing brief to sales by Friday noon? We cannot launch without it.",
    time: "2026-11-27T09:00:00Z",
  },
};

const smallTalk: ReviewInput = {
  ...base,
  surrounding: [],
  taggedMessage: { id: "m2", author: "Lee", text: "@brian thanks, lunch at noon?", time: "2026-11-27T09:10:00Z" },
};

describe.each(vendors)("live watch model: $provider", ({ provider, keyVariable, modelVariable, defaultModel }) => {
  const apiKey = process.env[keyVariable] ?? "";
  const model = process.env[modelVariable] ?? defaultModel;

  it.skipIf(apiKey.length === 0)("turns an actionable tag into a complete decision", async () => {
    const decision = await reviewMessage({ provider, model, apiKey }, actionable);
    expect(decision.relevant).toBe(true);
    if (!decision.relevant) return;
    expect(decision.summary.trim().length).toBeGreaterThan(0);
    expect(decision.suggestedTitle.trim().length).toBeGreaterThan(0);
    expect(decision.context.situation.trim().length).toBeGreaterThan(0);
    expect(decision.context.whyItMatters.trim().length).toBeGreaterThan(0);
    expect(decision.context.doneWhen.trim().length).toBeGreaterThan(0);
    expect(decision.context.nextAction.trim().length).toBeGreaterThan(0);
    expect([1, 2, 3, 4]).toContain(decision.suggestedPriority);
  });

  it.skipIf(apiKey.length === 0)("ignores small talk", async () => {
    const decision = await reviewMessage({ provider, model, apiKey }, smallTalk);
    expect(decision.relevant).toBe(false);
  });

  it.skipIf(apiKey.length === 0)("rejects a bad key without leaking it", async () => {
    const bad = `${apiKey.slice(0, 4)}-invalid-key-for-test`;
    const failure = await reviewMessage({ provider, model, apiKey: bad }, actionable).then(
      () => undefined,
      (error: unknown) => error as Error,
    );
    expect(failure).toBeDefined();
    expect(failure?.message ?? "").not.toContain(bad);
  });
});
