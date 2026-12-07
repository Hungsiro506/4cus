import { describe, expect, it } from "vitest";
import { type TaggedMessage, failureCategory, sourceMessageId } from "../src/watch-core.js";
import { ReviewValidationError } from "../src/review-types.js";
import { WatchModelError } from "../src/watch-model.js";
import { config, harness, mapping, relevantDecision } from "./helpers.js";

function tag(overrides: Partial<TaggedMessage> = {}): TaggedMessage {
  return {
    mapping: mapping(),
    messageId: "1700000000.000100",
    author: "Dana",
    text: "@me can you send the pricing brief?",
    time: "2026-11-27T09:00:00.000Z",
    link: "https://acme.slack.com/archives/C1/p1700000000000100",
    surrounding: [{ id: "0", author: "Lee", text: "Launch is Monday", time: "2026-11-27T08:55:00.000Z" }],
    ...overrides,
  };
}

describe("TagProcessor", () => {
  it("sends a tag to the model before any card is filed", async () => {
    const h = harness();
    expect(await h.processor.processTag(tag())).toBe("filed");
    const methods = h.app.methods();
    expect(methods.indexOf("model.review")).toBeGreaterThan(-1);
    expect(methods.indexOf("model.review")).toBeLessThan(methods.indexOf("review.file"));
    expect(h.modelCalls).toHaveLength(1);
    expect(h.modelCalls[0]?.taggedMessage.text).toContain("pricing brief");
    expect(h.modelCalls[0]?.organization.name).toBe("Acme");
    expect(h.modelCalls[0]?.openTasks).toEqual([{ id: "task-1", title: "Write pricing brief" }]);
  });

  it("files the card with the decision, source, and mapping", async () => {
    const h = harness();
    await h.processor.processTag(tag());
    const filed = h.app.files[0];
    expect(filed).toMatchObject({
      kind: "tagged",
      provider: "slack",
      account: "acme",
      mappingId: "map-1",
      sourceMessageId: "slack:acme:C1:1700000000.000100",
      summary: relevantDecision.relevant ? relevantDecision.summary : "",
      suggestedTitle: "Send pricing brief",
      suggestedPriority: 2,
      link: "https://acme.slack.com/archives/C1/p1700000000000100",
    });
  });

  it("creates no card when the model says the message is not relevant", async () => {
    const h = harness();
    h.setDecision({ relevant: false, ignoreReason: "Just thanks" });
    expect(await h.processor.processTag(tag())).toBe("ignored");
    expect(h.app.files).toHaveLength(0);
    expect(h.app.ignored).toEqual([{ provider: "slack", sourceMessageId: "slack:acme:C1:1700000000.000100", reason: "Just thanks" }]);
  });

  it("does not create a second card for the same source message", async () => {
    const h = harness();
    expect(await h.processor.processTag(tag())).toBe("filed");
    expect(await h.processor.processTag(tag())).toBe("duplicate");
    expect(h.app.files).toHaveLength(1);
    expect(h.modelCalls).toHaveLength(1);
  });

  it("does not ask the model again about a message already judged not relevant", async () => {
    const h = harness();
    h.setDecision({ relevant: false, ignoreReason: "Noise" });
    await h.processor.processTag(tag());
    expect(await h.processor.processTag(tag())).toBe("duplicate");
    expect(h.modelCalls).toHaveLength(1);
  });

  it("drops a tag whose mapping is not in the allowlist", async () => {
    const h = harness();
    const outsider = mapping({ id: "map-x", conversationId: "C999" });
    expect(await h.processor.processTag(tag({ mapping: outsider }))).toBe("dropped");
    expect(h.modelCalls).toHaveLength(0);
    expect(h.app.requests).toHaveLength(0);
  });

  it("drops a tag whose mapping is disabled", async () => {
    const h = harness(config({ mappings: [mapping({ enabled: false })] }));
    expect(await h.processor.processTag(tag())).toBe("dropped");
    expect(h.modelCalls).toHaveLength(0);
  });

  it("drops everything while listeners are paused", async () => {
    const h = harness(config({ paused: true }));
    expect(await h.processor.processTag(tag())).toBe("dropped");
    expect(h.modelCalls).toHaveLength(0);
  });

  it("drops everything when no model key is saved", async () => {
    const h = harness(config({ model: { provider: "gemini", model: "m", apiKey: " " } }));
    expect(await h.processor.processTag(tag())).toBe("dropped");
    expect(h.modelCalls).toHaveLength(0);
  });

  it("reports a model failure so the connector can retry, then gives up after three", async () => {
    const h = harness();
    h.setDecision(async () => {
      throw new Error("429");
    });
    expect(await h.processor.processTag(tag())).toBe("failed");
    expect(await h.processor.processTag(tag())).toBe("failed");
    expect(await h.processor.processTag(tag())).toBe("gave-up");
    expect(await h.processor.processTag(tag())).toBe("gave-up");
    expect(h.modelCalls).toHaveLength(3);
    expect(h.app.files).toHaveLength(0);
    expect(h.app.ignored).toHaveLength(0);
  });

  it("does not run the same message twice at the same moment", async () => {
    const h = harness();
    let release: (() => void) | undefined;
    const gate = new Promise<void>((resolve) => {
      release = resolve;
    });
    h.setDecision(async () => {
      await gate;
      return relevantDecision;
    });
    const first = h.processor.processTag(tag());
    await new Promise((resolve) => setTimeout(resolve, 10));
    expect(await h.processor.processTag(tag())).toBe("duplicate");
    release?.();
    expect(await first).toBe("filed");
    expect(h.modelCalls).toHaveLength(1);
  });

  it("builds the source id from provider, account, conversation, and message", () => {
    expect(sourceMessageId(mapping({ provider: "teams", accountLabel: "Work", conversationId: "chat:1" }), "m9")).toBe("teams:Work:chat:1:m9");
  });
});

describe("paste review", () => {
  it("uses the same model review and files a paste card", async () => {
    const h = harness();
    const outcome = await h.processor.processPaste({ organizationId: "org-a", projectId: "proj-a", text: "Dana: can you send pricing by Friday?" });
    expect(outcome).toBe("filed");
    expect(h.modelCalls[0]?.provider).toBe("paste");
    const methods = h.app.methods();
    expect(methods.indexOf("model.review")).toBeLessThan(methods.indexOf("review.file"));
    expect(h.app.files[0]).toMatchObject({ provider: "paste", organizationId: "org-a", projectId: "proj-a" });
  });

  it("does not file the same paste twice", async () => {
    const h = harness();
    const request = { organizationId: "org-a", text: "same text" };
    await h.processor.processPaste(request);
    expect(await h.processor.processPaste(request)).toBe("duplicate");
    expect(h.app.files).toHaveLength(1);
  });

  it("files nothing when the pasted text is not relevant", async () => {
    const h = harness();
    h.setDecision({ relevant: false, ignoreReason: "Chatter" });
    expect(await h.processor.processPaste({ organizationId: "org-a", text: "lol" })).toBe("ignored");
    expect(h.app.files).toHaveLength(0);
  });
});

describe("TagProcessor while the configuration changes", () => {
  it("drops a tag when listeners are paused while the model is still working", async () => {
    const h = harness();
    h.setDecision(async () => {
      h.setConfig(config({ paused: true }));
      return relevantDecision;
    });
    expect(await h.processor.processTag(tag())).toBe("dropped");
    expect(h.app.files).toHaveLength(0);
  });

  it("drops a tag when its conversation is removed while the model is still working", async () => {
    const h = harness();
    h.setDecision(async () => {
      h.setConfig(config({ mappings: [] }));
      return relevantDecision;
    });
    expect(await h.processor.processTag(tag())).toBe("dropped");
    expect(h.app.files).toHaveLength(0);
    expect(h.app.ignored).toHaveLength(0);
  });

  it("does not send to the model when the mapping is removed during the context lookup", async () => {
    const h = harness();
    const original = h.app.request.bind(h.app);
    h.app.request = (async (method: string, params?: unknown) => {
      const result = await original(method, params);
      if (method === "review.context") h.setConfig(config({ paused: true }));
      return result;
    }) as typeof h.app.request;
    expect(await h.processor.processTag(tag())).toBe("dropped");
    expect(h.modelCalls).toHaveLength(0);
  });
});

describe("TagProcessor failures", () => {
  const rejected = () => Promise.reject(new WatchModelError("The model request failed with status 401: secret body", 401));

  it("names the failure in fixed words without vendor text", async () => {
    const h = harness();
    h.setDecision(rejected);
    expect(await h.processor.processTag(tag())).toBe("failed");
    expect(h.processor.lastFailure()).toBe("The model rejected the API key");
    expect(h.processor.lastFailure()).not.toContain("secret");
  });

  it("clears the failure after a review works", async () => {
    const h = harness();
    h.setDecision(rejected);
    await h.processor.processTag(tag());
    h.setDecision(relevantDecision);
    expect(await h.processor.processTag(tag({ messageId: "2" }))).toBe("filed");
    expect(h.processor.lastFailure()).toBeUndefined();
  });

  it("tells the app when the failure changes", async () => {
    const h = harness();
    h.setDecision(rejected);
    await h.processor.processTag(tag());
    expect(h.healthChanges).toBeGreaterThan(0);
  });

  it("retries given up tags once the model settings change", async () => {
    const h = harness();
    h.setDecision(rejected);
    expect(await h.processor.processTag(tag())).toBe("failed");
    expect(await h.processor.processTag(tag())).toBe("failed");
    expect(await h.processor.processTag(tag())).toBe("gave-up");
    expect(await h.processor.processTag(tag())).toBe("gave-up");
    h.setConfig(config({ model: { provider: "gemini", model: "gemini-3.5-flash-lite", apiKey: "fixed-key" } }));
    h.setDecision(relevantDecision);
    expect(await h.processor.processTag(tag())).toBe("filed");
  });

  it("never gives up on a pasted thread", async () => {
    const h = harness();
    h.setDecision(rejected);
    const paste = { organizationId: "org-a", text: "thread" };
    for (let attempt = 0; attempt < 5; attempt += 1) {
      expect(await h.processor.processPaste(paste)).toBe("failed");
    }
    h.setDecision(relevantDecision);
    expect(await h.processor.processPaste(paste)).toBe("filed");
  });

  it("maps each error class to a category", () => {
    expect(failureCategory(new WatchModelError("x", 429))).toBe("The model is rate limiting requests");
    expect(failureCategory(new WatchModelError("x", 503))).toBe("The model service is unavailable");
    expect(failureCategory(new WatchModelError("x", 408))).toBe("The model request timed out");
    expect(failureCategory(new WatchModelError("x", 400))).toBe("The model answered 400");
    expect(failureCategory(new WatchModelError("x"))).toBe("The model reply could not be used");
    expect(failureCategory(new ReviewValidationError("x"))).toBe("The model reply could not be used");
    expect(failureCategory(new Error("socket hang up"))).toBe("A review step failed");
  });
});

describe("next step review", () => {
  const candidate = {
    taskId: "task-9",
    title: "Prepare launch deck",
    organizationId: "org-a",
    projectId: "proj-a",
    description: "Task: Prepare launch deck\nParked because: waiting on numbers",
  };

  it("files a next step card pinned to the task even when the model names no task", async () => {
    const h = harness();
    expect(await h.processor.processNextStep(candidate, "2026-11-28")).toBe("filed");
    expect(h.modelCalls[0]?.kind).toBe("nextStep");
    expect(h.modelCalls[0]?.openTasks[0]).toEqual({ id: "task-9", title: "Prepare launch deck" });
    expect(h.app.files[0]).toMatchObject({ kind: "nextStep", existingTaskId: "task-9", sourceMessageId: "nextstep:task-9:2026-11-28" });
  });

  it("runs at most once per task per day", async () => {
    const h = harness();
    await h.processor.processNextStep(candidate, "2026-11-28");
    expect(await h.processor.processNextStep(candidate, "2026-11-28")).toBe("duplicate");
    expect(await h.processor.processNextStep(candidate, "2026-11-29")).toBe("filed");
  });

  it("does nothing while paused", async () => {
    const h = harness(config({ paused: true }));
    expect(await h.processor.processNextStep(candidate, "2026-11-28")).toBe("dropped");
    expect(h.modelCalls).toHaveLength(0);
  });
});
