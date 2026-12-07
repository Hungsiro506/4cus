import { describe, expect, it } from "vitest";
import { type FetchLike, WatchModelError, buildUserPrompt, reviewMessage } from "../src/watch-model.js";
import { type ReviewInput, reviewDraftJsonSchema } from "../src/review-types.js";

const input: ReviewInput = {
  kind: "tagged",
  provider: "slack",
  account: "acme",
  thread: "#launch",
  taggedMessage: { id: "m1", author: "Dana", text: "@me can you send the pricing brief by Friday?", time: "2026-11-27T09:00:00Z" },
  surrounding: [{ id: "m0", author: "Lee", text: "Launch is Monday", time: "2026-11-27T08:55:00Z" }],
  organization: { name: "Acme", brief: "B2B analytics" },
  project: { name: "Launch", brief: "" },
  openTasks: [{ id: "task-1", title: "Write pricing brief" }],
};

const relevantDraft = {
  relevant: true,
  ignoreReason: "",
  summary: "Dana wants the pricing brief by Friday.",
  situation: "Launch is Monday and pricing is unwritten.",
  whyItMatters: "Sales needs it before launch.",
  doneWhen: "Brief shared in #launch.",
  nextAction: "Open the pricing draft.",
  openQuestions: ["Which tiers?"],
  blockingQuestion: "",
  existingTaskId: "task-1",
  suggestedTitle: "Send pricing brief",
  suggestedPriority: 2,
  suggestedEstimateMinutes: 45,
};

interface Captured {
  url: string;
  headers: Record<string, string>;
  body: Record<string, unknown>;
}

function fakeFetch(replies: Array<{ status?: number; body: unknown }>, captured: Captured[] = []): FetchLike {
  let index = 0;
  return async (url, init) => {
    captured.push({ url, headers: init.headers, body: JSON.parse(init.body) as Record<string, unknown> });
    const reply = replies[Math.min(index, replies.length - 1)];
    index += 1;
    const status = reply?.status ?? 200;
    return { ok: status < 300, status, text: async () => JSON.stringify(reply?.body) };
  };
}

function geminiReply(draft: unknown) {
  return { candidates: [{ content: { parts: [{ text: JSON.stringify(draft) }] } }] };
}

describe("watch model providers", () => {
  it("calls Gemini with the key header, schema, and minimal thinking", async () => {
    const captured: Captured[] = [];
    const decision = await reviewMessage(
      { provider: "gemini", model: "gemini-3.5-flash-lite", apiKey: "g-key" },
      input,
      fakeFetch([{ body: geminiReply(relevantDraft) }], captured),
    );
    expect(captured[0]?.url).toContain("gemini-3.5-flash-lite:generateContent");
    expect(captured[0]?.headers["x-goog-api-key"]).toBe("g-key");
    const config = captured[0]?.body.generationConfig as Record<string, unknown>;
    expect(config.responseMimeType).toBe("application/json");
    expect(config.thinkingConfig).toEqual({ thinkingLevel: "minimal" });
    expect(decision.relevant).toBe(true);
    if (decision.relevant) {
      expect(decision.existingTaskId).toBe("task-1");
      expect(decision.suggestedPriority).toBe(2);
      expect(decision.suggestedEstimateMinutes).toBe(45);
      expect(decision.blockingQuestion).toBeUndefined();
    }
  });

  it("calls Anthropic with output_config json_schema", async () => {
    const captured: Captured[] = [];
    const decision = await reviewMessage(
      { provider: "anthropic", model: "claude-haiku-5-5", apiKey: "a-key" },
      input,
      fakeFetch([{ body: { content: [{ type: "text", text: JSON.stringify(relevantDraft) }] } }], captured),
    );
    expect(captured[0]?.url).toBe("https://api.anthropic.com/v1/messages");
    expect(captured[0]?.headers["x-api-key"]).toBe("a-key");
    expect(captured[0]?.headers["anthropic-version"]).toBe("2023-06-01");
    const outputConfig = captured[0]?.body.output_config as { format: { type: string } };
    expect(outputConfig.format.type).toBe("json_schema");
    expect(decision.relevant).toBe(true);
  });

  it("calls OpenAI responses with a strict schema", async () => {
    const captured: Captured[] = [];
    const decision = await reviewMessage(
      { provider: "openai", model: "gpt-6-luna", apiKey: "o-key" },
      input,
      fakeFetch(
        [{ body: { output: [{ type: "message", content: [{ type: "output_text", text: JSON.stringify(relevantDraft) }] }] } }],
        captured,
      ),
    );
    expect(captured[0]?.url).toBe("https://api.openai.com/v1/responses");
    expect(captured[0]?.headers.authorization).toBe("Bearer o-key");
    const text = captured[0]?.body.text as { format: { strict: boolean; type: string } };
    expect(text.format.type).toBe("json_schema");
    expect(text.format.strict).toBe(true);
    expect(decision.relevant).toBe(true);
  });
});

describe("watch model validation", () => {
  const config = { provider: "gemini" as const, model: "m", apiKey: "k" };

  it("returns an ignore decision when not relevant", async () => {
    const draft = { ...relevantDraft, relevant: false, ignoreReason: "Just thanks", summary: "" };
    const decision = await reviewMessage(config, input, fakeFetch([{ body: geminiReply(draft) }]));
    expect(decision).toEqual({ relevant: false, ignoreReason: "Just thanks" });
  });

  it("retries once when a relevant draft misses required fields", async () => {
    const captured: Captured[] = [];
    const incomplete = { ...relevantDraft, doneWhen: "" };
    const decision = await reviewMessage(
      config,
      input,
      fakeFetch([{ body: geminiReply(incomplete) }, { body: geminiReply(relevantDraft) }], captured),
    );
    expect(captured).toHaveLength(2);
    const retryPrompt = JSON.stringify(captured[1]?.body.contents);
    expect(retryPrompt).toContain("doneWhen");
    expect(decision.relevant).toBe(true);
  });

  it("fails after two unusable replies", async () => {
    const incomplete = { ...relevantDraft, nextAction: "" };
    await expect(
      reviewMessage(config, input, fakeFetch([{ body: geminiReply(incomplete) }])),
    ).rejects.toBeInstanceOf(WatchModelError);
  });

  it("drops an existing task id that is not open", async () => {
    const draft = { ...relevantDraft, existingTaskId: "ghost" };
    const decision = await reviewMessage(config, input, fakeFetch([{ body: geminiReply(draft) }]));
    expect(decision.relevant && decision.existingTaskId).toBeFalsy();
  });

  it("keeps a blocking question", async () => {
    const draft = { ...relevantDraft, blockingQuestion: "Which tiers?", suggestedEstimateMinutes: 0 };
    const decision = await reviewMessage(config, input, fakeFetch([{ body: geminiReply(draft) }]));
    expect(decision.relevant).toBe(true);
    if (decision.relevant) {
      expect(decision.blockingQuestion).toBe("Which tiers?");
      expect(decision.suggestedEstimateMinutes).toBeUndefined();
    }
  });

  it("maps an out of range priority to normal instead of urgent", async () => {
    for (const value of [0, -2, 9]) {
      const draft = { ...relevantDraft, suggestedPriority: value };
      const decision = await reviewMessage(config, input, fakeFetch([{ body: geminiReply(draft) }]));
      expect(decision.relevant && decision.suggestedPriority).toBe(3);
    }
    const low = await reviewMessage(config, input, fakeFetch([{ body: geminiReply({ ...relevantDraft, suggestedPriority: 4 }) }]));
    expect(low.relevant && low.suggestedPriority).toBe(4);
  });

  it("restricts the priority in the response schema", () => {
    expect(reviewDraftJsonSchema.properties.suggestedPriority.enum).toEqual([1, 2, 3, 4]);
  });

  it("keeps the whole pasted thread but still clips an ordinary message", () => {
    const long = `${"a".repeat(6000)} END`;
    const pasted = buildUserPrompt({ ...input, provider: "paste", taggedMessage: { ...input.taggedMessage, text: long } });
    expect(pasted).toContain("END");
    const tagged = buildUserPrompt({ ...input, taggedMessage: { ...input.taggedMessage, text: long } });
    expect(tagged).not.toContain("END");
    expect(tagged).toContain("[truncated]");
  });

  it("gives up on a stalled request with a timeout error and passes an abort signal", async () => {
    let signal: AbortSignal | undefined;
    const stalled: FetchLike = (_url, init) => {
      signal = init.signal;
      return new Promise((_resolve, reject) => {
        init.signal?.addEventListener("abort", () => reject(init.signal?.reason));
      });
    };
    await expect(reviewMessage(config, input, stalled, 20)).rejects.toMatchObject({ name: "WatchModelError", status: 408 });
    expect(signal).toBeDefined();
  });

  it("surfaces http failures without retrying", async () => {
    const captured: Captured[] = [];
    await expect(
      reviewMessage(config, input, fakeFetch([{ status: 429, body: { error: "quota" } }], captured)),
    ).rejects.toMatchObject({ status: 429 });
    expect(captured).toHaveLength(1);
  });

  it("refuses to call the model without a key", async () => {
    await expect(reviewMessage({ ...config, apiKey: " " }, input, fakeFetch([]))).rejects.toBeInstanceOf(WatchModelError);
  });
});

describe("prompt building", () => {
  it("includes only the bounded thread, briefs, and open tasks", () => {
    const prompt = buildUserPrompt(input);
    expect(prompt).toContain("Organization: Acme");
    expect(prompt).toContain("task-1: Write pricing brief");
    expect(prompt).toContain("Launch is Monday");
    expect(prompt).toContain("@me can you send the pricing brief");
  });

  it("truncates long messages and limits surrounding messages", () => {
    const long: ReviewInput = {
      ...input,
      taggedMessage: { ...input.taggedMessage, text: "x".repeat(5000) },
      surrounding: Array.from({ length: 80 }, (_, index) => ({ id: `s${index}`, author: "A", text: `line-${index}`, time: "t" })),
    };
    const prompt = buildUserPrompt(long);
    expect(prompt).toContain("[truncated]");
    expect(prompt).not.toContain("A: line-10\n");
    expect(prompt).toContain("A: line-79");
    expect(prompt).toContain("A: line-50\n");
    expect(prompt).not.toContain("A: line-49\n");
  });
});
