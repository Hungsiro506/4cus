import { describe, expect, it } from "vitest";
import { SlackConnector, type SlackClientLike, type SlackMessage, isSlackTag } from "../src/connectors/slack.js";
import { config, harness, mapping } from "./helpers.js";

const NOW_MS = 1_700_003_600_000;
const BASE_MS = 1_700_002_900_000;
const ME = "UME";

class FakeSlack implements SlackClientLike {
  readonly historyCalls: string[] = [];
  readonly replyCalls: string[] = [];
  readonly replyOptions: Array<{ oldest?: string; latest?: string; maxMessages: number }> = [];
  failUserNames = false;
  failReplies = false;
  channels: Record<string, SlackMessage[]> = {};
  threads: Record<string, SlackMessage[]> = {};
  users: Record<string, string> = { U1: "Dana", U2: "Lee", [ME]: "Me" };

  async authTest() {
    return { userId: ME };
  }

  async history(channel: string, options: { oldest?: string; latest?: string; limit: number; maxMessages?: number }) {
    this.historyCalls.push(channel);
    const all = this.channels[channel] ?? [];
    return all
      .filter((message) => (options.oldest ? Number(message.ts) > Number(options.oldest) : true))
      .filter((message) => (options.latest ? Number(message.ts) < Number(options.latest) : true))
      .sort((a, b) => Number(b.ts) - Number(a.ts))
      .slice(0, options.maxMessages ?? options.limit);
  }

  async replies(channel: string, threadTs: string, options: { oldest?: string; latest?: string; maxMessages: number }) {
    this.replyCalls.push(`${channel}:${threadTs}`);
    this.replyOptions.push(options);
    if (this.failReplies && options.latest) throw new Error("thread_not_found");
    return (this.threads[`${channel}:${threadTs}`] ?? [])
      .filter((message) => (options.oldest ? Number(message.ts) > Number(options.oldest) : true))
      .filter((message) => (options.latest ? Number(message.ts) <= Number(options.latest) : true))
      .slice(0, options.maxMessages);
  }

  async permalink(channel: string, ts: string) {
    return `https://acme.slack.com/archives/${channel}/p${ts}`;
  }

  async userName(userId: string) {
    if (this.failUserNames) throw new Error("user_not_found");
    return this.users[userId] ?? userId;
  }

  async conversations() {
    return [{ id: "C1", name: "#sales", kind: "channel" as const }];
  }
}

function setup(overrides: { slack?: FakeSlack; mappings?: ReturnType<typeof mapping>[] } = {}) {
  const slack = overrides.slack ?? new FakeSlack();
  const mappings = overrides.mappings ?? [mapping()];
  const cfg = config({ mappings });
  const h = harness(cfg);
  const clock = { now: BASE_MS };
  const connector = new SlackConnector({ processor: h.processor, factory: () => slack, now: () => clock.now });
  connector.update(cfg);
  clock.now = NOW_MS;
  return { slack, h, connector, cfg, clock };
}

const recent = (offset: number) => String(1_700_003_000 + offset);

describe("isSlackTag", () => {
  const message = (overrides: Partial<SlackMessage>): SlackMessage => ({ ts: "1", user: "U1", text: "hi", ...overrides });

  it("needs a direct mention in a channel", () => {
    expect(isSlackTag(message({ text: `<@${ME}> please look` }), ME, "channel")).toBe(true);
    expect(isSlackTag(message({ text: "please look" }), ME, "channel")).toBe(false);
    expect(isSlackTag(message({ text: "<@U2> please look" }), ME, "channel")).toBe(false);
    expect(isSlackTag(message({ text: "<!channel> heads up" }), ME, "channel")).toBe(false);
  });

  it("counts every inbound message in a direct chat, and only when the id is a direct message id", () => {
    expect(isSlackTag(message({ text: "can you check" }), ME, "direct")).toBe(true);
    expect(isSlackTag(message({ text: "can you check" }), ME, "direct", "D123")).toBe(true);
    expect(isSlackTag(message({ text: "can you check" }), ME, "direct", "C123")).toBe(false);
    expect(isSlackTag(message({ text: `<@${ME}> can you check` }), ME, "direct", "C123")).toBe(true);
  });

  it("ignores the user's own messages, system subtypes, and messages without a user", () => {
    expect(isSlackTag(message({ user: ME, text: `<@${ME}>` }), ME, "channel")).toBe(false);
    expect(isSlackTag(message({ subtype: "channel_join", text: `<@${ME}> joined` }), ME, "channel")).toBe(false);
    expect(isSlackTag(message({ user: undefined, text: `<@${ME}>` }), ME, "channel")).toBe(false);
    expect(isSlackTag(message({ user: ME }), ME, "direct")).toBe(false);
  });
});

describe("SlackConnector", () => {
  it("files only messages that mention the user", async () => {
    const { slack, h, connector } = setup();
    slack.channels.C1 = [
      { ts: recent(1), user: "U1", text: "lunch?" },
      { ts: recent(2), user: "U1", text: `<@${ME}> can you send the pricing brief?` },
      { ts: recent(3), user: "U2", text: "<@U1> fyi" },
    ];
    await connector.pollOnce();
    expect(h.modelCalls).toHaveLength(1);
    expect(h.modelCalls[0]?.taggedMessage.text).toBe("@me can you send the pricing brief?");
    expect(h.modelCalls[0]?.taggedMessage.author).toBe("Dana");
    expect(h.app.files).toHaveLength(1);
    expect(h.app.files[0]).toMatchObject({ sourceMessageId: `slack:acme:C1:${recent(2)}`, mappingId: "map-1" });
    expect(connector.status().state).toBe("running");
  });

  it("includes the earlier messages of the conversation as context", async () => {
    const { slack, h, connector } = setup();
    slack.channels.C1 = [
      { ts: recent(1), user: "U2", text: "Launch is Monday" },
      { ts: recent(2), user: "U1", text: `<@${ME}> pricing brief?` },
    ];
    await connector.pollOnce();
    expect(h.modelCalls[0]?.surrounding.map((entry) => entry.text)).toEqual(["Launch is Monday"]);
  });

  it("never reads a conversation that is not listed", async () => {
    const { slack, connector } = setup();
    slack.channels.C1 = [];
    slack.channels.C2 = [{ ts: recent(1), user: "U1", text: `<@${ME}> secret` }];
    await connector.pollOnce();
    expect(slack.historyCalls.every((channel) => channel === "C1")).toBe(true);
    expect(slack.historyCalls).not.toContain("C2");
  });

  it("never sends a tag from a conversation that is not listed to the model", async () => {
    const { slack, h, connector } = setup();
    slack.channels.C1 = [];
    slack.channels.C2 = [{ ts: recent(1), user: "U1", text: `<@${ME}> secret` }];
    await connector.pollOnce();
    expect(h.modelCalls).toHaveLength(0);
  });

  it("does nothing for a disabled mapping", async () => {
    const { slack, h, connector } = setup({ mappings: [mapping({ enabled: false })] });
    slack.channels.C1 = [{ ts: recent(1), user: "U1", text: `<@${ME}> hi` }];
    await connector.pollOnce();
    expect(slack.historyCalls).toHaveLength(0);
    expect(h.modelCalls).toHaveLength(0);
  });

  it("does not file the same message again on the next poll", async () => {
    const { slack, h, connector } = setup();
    slack.channels.C1 = [{ ts: recent(2), user: "U1", text: `<@${ME}> pricing brief?` }];
    await connector.pollOnce();
    await connector.pollOnce();
    expect(h.modelCalls).toHaveLength(1);
    expect(h.app.files).toHaveLength(1);
  });

  it("picks up a new reply in a thread that started before the last poll", async () => {
    const { slack, h, connector } = setup();
    const parent: SlackMessage = { ts: recent(1), user: "U2", text: "Kickoff", thread_ts: recent(1), latest_reply: recent(1) };
    slack.channels.C1 = [parent];
    slack.threads[`C1:${recent(1)}`] = [parent];
    await connector.pollOnce();
    expect(h.modelCalls).toHaveLength(0);

    const reply: SlackMessage = { ts: recent(50), user: "U1", text: `<@${ME}> can you own this?`, thread_ts: recent(1) };
    slack.channels.C1 = [{ ...parent, latest_reply: recent(50) }];
    slack.threads[`C1:${recent(1)}`] = [parent, reply];
    await connector.pollOnce();
    expect(h.modelCalls).toHaveLength(1);
    expect(h.modelCalls[0]?.taggedMessage.id).toBe(recent(50));
    expect(h.modelCalls[0]?.surrounding.map((entry) => entry.text)).toEqual(["Kickoff"]);
  });

  it("treats every inbound message in a listed direct chat as a tag", async () => {
    const direct = mapping({ id: "map-d", conversationId: "D1", conversationName: "DM Dana", kind: "direct" });
    const { slack, h, connector } = setup({ mappings: [direct] });
    slack.channels.D1 = [
      { ts: recent(1), user: "U1", text: "got a minute?" },
      { ts: recent(2), user: ME, text: "sure" },
    ];
    await connector.pollOnce();
    expect(h.modelCalls).toHaveLength(1);
    expect(h.modelCalls[0]?.taggedMessage.text).toBe("got a minute?");
  });

  it("retries a message after a model failure on the next poll", async () => {
    const { slack, h, connector } = setup();
    slack.channels.C1 = [{ ts: recent(2), user: "U1", text: `<@${ME}> pricing brief?` }];
    let calls = 0;
    h.setDecision(async () => {
      calls += 1;
      if (calls === 1) throw new Error("429");
      return { relevant: false, ignoreReason: "later" };
    });
    await connector.pollOnce();
    expect(h.app.ignored).toHaveLength(0);
    await connector.pollOnce();
    expect(h.app.ignored).toHaveLength(1);
    expect(calls).toBe(2);
  });

  it("still files a tag when the author or the thread context cannot be read", async () => {
    const { slack, h, connector } = setup();
    const parent: SlackMessage = { ts: recent(1), user: "U2", text: "Kickoff", thread_ts: recent(1), latest_reply: recent(5) };
    const reply: SlackMessage = { ts: recent(5), user: "U1", text: `<@${ME}> own this?`, thread_ts: recent(1) };
    slack.channels.C1 = [parent];
    slack.threads[`C1:${recent(1)}`] = [parent, reply];
    slack.failUserNames = true;
    slack.failReplies = true;
    await connector.pollOnce();
    expect(h.modelCalls).toHaveLength(1);
    expect(h.modelCalls[0]?.taggedMessage.author).toBe("unknown");
    expect(h.modelCalls[0]?.surrounding).toEqual([]);
    expect(h.app.files).toHaveLength(1);
  });

  it("asks only for thread replies newer than the cursor and keeps the replies nearest the tag", async () => {
    const { slack, h, connector } = setup();
    const parent: SlackMessage = { ts: recent(1), user: "U2", text: "Kickoff", thread_ts: recent(1), latest_reply: recent(200) };
    const chatter = Array.from({ length: 60 }, (_unused, index): SlackMessage => ({ ts: recent(2 + index), user: "U2", text: `reply ${index}`, thread_ts: recent(1) }));
    const mention: SlackMessage = { ts: recent(200), user: "U1", text: `<@${ME}> thoughts?`, thread_ts: recent(1) };
    slack.channels.C1 = [parent];
    slack.threads[`C1:${recent(1)}`] = [parent, ...chatter, mention];
    await connector.pollOnce();
    expect(slack.replyOptions[0]?.oldest).toBeDefined();
    expect(h.modelCalls).toHaveLength(1);
    const texts = h.modelCalls[0]?.surrounding.map((entry) => entry.text) ?? [];
    expect(texts).toHaveLength(40);
    expect(texts[0]).toBe("Kickoff");
    expect(texts[texts.length - 1]).toBe("reply 59");
  });

  it("starts a new mapping at the current time, so earlier messages are never sent", async () => {
    const slack = new FakeSlack();
    slack.channels.C1 = [{ ts: recent(1), user: "U1", text: `<@${ME}> before it was listed` }];
    const cfg = config();
    const h = harness(cfg);
    const connector = new SlackConnector({ processor: h.processor, factory: () => slack, now: () => NOW_MS });
    connector.update(cfg);
    await connector.pollOnce();
    expect(h.modelCalls).toHaveLength(0);
  });

  it("forgets its place when stopped, so messages from the pause are never sent", async () => {
    const slack = new FakeSlack();
    const cfg = config();
    const h = harness(cfg);
    const clock = { now: BASE_MS };
    const connector = new SlackConnector({ processor: h.processor, factory: () => slack, now: () => clock.now });
    await connector.start(cfg);
    await connector.stop();
    slack.channels.C1 = [{ ts: recent(1), user: "U1", text: `<@${ME}> during the pause` }];
    clock.now = NOW_MS;
    await connector.start(cfg);
    await connector.pollOnce();
    await connector.stop();
    expect(h.modelCalls).toHaveLength(0);
  });

  it("does not treat a group as direct because the mapping says so", async () => {
    const wrong = mapping({ id: "map-x", conversationId: "C9", conversationName: "#general", kind: "direct" });
    const { slack, h, connector } = setup({ mappings: [wrong] });
    slack.channels.C9 = [
      { ts: recent(1), user: "U1", text: "lunch?" },
      { ts: recent(2), user: "U1", text: `<@${ME}> a real mention` },
    ];
    await connector.pollOnce();
    expect(h.modelCalls).toHaveLength(1);
    expect(h.modelCalls[0]?.taggedMessage.text).toBe("@me a real mention");
  });

  it("reports a missing token without sending anything", async () => {
    const slack = new FakeSlack();
    const cfg = config({ slackWorkspaces: [] });
    const h = harness(cfg);
    const connector = new SlackConnector({ processor: h.processor, factory: () => slack, now: () => NOW_MS });
    connector.update(cfg);
    await connector.pollOnce();
    expect(connector.status().state).toBe("error");
    expect(connector.status().detail).toContain("acme");
    expect(h.modelCalls).toHaveLength(0);
  });

  it("lists conversations for setup", async () => {
    const { connector } = setup();
    expect(await connector.listConversations("xoxp-1")).toEqual([{ id: "C1", name: "#sales", kind: "channel" }]);
  });
});
