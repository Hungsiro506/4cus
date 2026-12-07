import { describe, expect, it } from "vitest";
import { GRAPH_ROOT, type GraphFetch, TeamsConnector, isTeamsTag, parseConversation, plainText } from "../src/connectors/teams.js";
import { config, harness, mapping } from "./helpers.js";

const NOW_MS = Date.parse("2026-11-28T12:00:00Z");
const BASE_MS = Date.parse("2026-11-28T11:00:00Z");
const ME = "me-id";

interface Route {
  match: string;
  status?: number;
  body: unknown;
}

function graph(routes: Route[], calls: string[] = []): GraphFetch {
  return async (url, init) => {
    calls.push(url);
    expect(init.headers.Authorization).toBe("Bearer graph-token");
    const route = routes.find((candidate) => url.includes(candidate.match));
    const status = route?.status ?? (route ? 200 : 404);
    return { ok: status < 300, status, json: async () => route?.body ?? {} };
  };
}

const chatMapping = mapping({
  id: "map-t",
  provider: "teams",
  accountLabel: "Work",
  conversationId: "chat:19:abc@thread.v2",
  conversationName: "Launch chat",
  kind: "group",
});

const message = (id: string, minute: number, overrides: Record<string, unknown> = {}) => ({
  id,
  createdDateTime: new Date(Date.parse("2026-11-28T11:30:00Z") + minute * 60_000).toISOString(),
  messageType: "message",
  from: { user: { id: "u-dana", displayName: "Dana" } },
  body: { contentType: "text", content: "hello" },
  mentions: [],
  webUrl: `https://teams.example/${id}`,
  ...overrides,
});

const mention = { mentioned: { user: { id: ME } } };

function setup(routes: Route[], mappings = [chatMapping], calls: string[] = []) {
  const cfg = config({ mappings });
  const h = harness(cfg);
  const clock = { now: BASE_MS };
  const connector = new TeamsConnector({
    processor: h.processor,
    getToken: async (account) => (await h.app.request<{ token: string }>("teams.token", { account })).token,
    fetchImpl: graph([{ match: "/me?$select=id", body: { id: ME } }, ...routes], calls),
    now: () => clock.now,
  });
  connector.update(cfg);
  clock.now = NOW_MS;
  return { h, connector, calls, clock, cfg };
}

describe("Teams helpers", () => {
  it("strips html and keeps mentions readable", () => {
    expect(plainText({ contentType: "html", content: "<p>Hi <at id=\"0\">Brian</at>&nbsp;can you look?</p><p>Thanks &amp; bye</p>" })).toBe(
      "Hi @Brian can you look?\nThanks & bye",
    );
    expect(plainText({ contentType: "text", content: "  plain  " })).toBe("plain");
  });

  it("tags only mentions of the user, or inbound messages in a one to one chat", () => {
    expect(isTeamsTag(message("1", 0, { mentions: [mention] }), ME, "group")).toBe(true);
    expect(isTeamsTag(message("1", 0), ME, "group")).toBe(false);
    expect(isTeamsTag(message("1", 0), ME, "direct")).toBe(true);
    expect(isTeamsTag(message("1", 0, { from: { user: { id: ME } }, mentions: [mention] }), ME, "group")).toBe(false);
    expect(isTeamsTag(message("1", 0, { messageType: "systemEventMessage", mentions: [mention] }), ME, "group")).toBe(false);
  });

  it("parses chat and channel conversation ids", () => {
    expect(parseConversation("chat:19:abc@thread.v2")).toEqual({ type: "chat", chatId: "19:abc@thread.v2" });
    expect(parseConversation("channel:team1:19:chan@thread.tacv2")).toEqual({ type: "channel", teamId: "team1", channelId: "19:chan@thread.tacv2" });
    expect(parseConversation("nonsense")).toBeUndefined();
  });
});

describe("TeamsConnector", () => {
  it("files only chat messages that mention the user", async () => {
    const { h, connector } = setup([
      {
        match: "/me/chats/",
        body: {
          value: [
            message("m3", 3, { mentions: [mention], body: { contentType: "html", content: "<p><at id=\"0\">Me</at> send pricing?</p>" } }),
            message("m2", 2),
            message("m1", 1, { body: { contentType: "text", content: "Launch is Monday" } }),
          ],
        },
      },
    ]);
    await connector.pollOnce();
    expect(h.modelCalls).toHaveLength(1);
    expect(h.modelCalls[0]?.taggedMessage.text).toBe("@Me send pricing?");
    expect(h.modelCalls[0]?.surrounding.map((entry) => entry.text)).toEqual(["Launch is Monday", "hello"]);
    expect(h.app.files[0]).toMatchObject({ provider: "teams", account: "Work", sourceMessageId: "teams:Work:chat:19:abc@thread.v2:m3", link: "https://teams.example/m3" });
    expect(connector.status().state).toBe("running");
  });

  it("does not look at messages older than the first lookback window", async () => {
    const { h, connector } = setup([
      { match: "/me/chats/", body: { value: [message("old", -120, { mentions: [mention] })] } },
    ]);
    await connector.pollOnce();
    expect(h.modelCalls).toHaveLength(0);
  });

  it("does not file the same message twice", async () => {
    const { h, connector } = setup([{ match: "/me/chats/", body: { value: [message("m3", 3, { mentions: [mention] })] } }]);
    await connector.pollOnce();
    await connector.pollOnce();
    expect(h.modelCalls).toHaveLength(1);
    expect(h.app.files).toHaveLength(1);
  });

  it("treats every inbound message in a listed one to one chat as a tag", async () => {
    const direct = { ...chatMapping, id: "map-d", kind: "direct" as const };
    const { h, connector } = setup(
      [
        { match: "$select=chatType", body: { chatType: "oneOnOne" } },
        { match: "/me/chats/", body: { value: [message("m1", 1), message("m2", 2, { from: { user: { id: ME } } })] } },
      ],
      [direct],
    );
    await connector.pollOnce();
    expect(h.modelCalls).toHaveLength(1);
    expect(h.modelCalls[0]?.taggedMessage.id).toBe("m1");
  });

  it("finds a mention in a channel reply and includes the parent", async () => {
    const channel = mapping({
      id: "map-c",
      provider: "teams",
      accountLabel: "Work",
      conversationId: "channel:team1:chan1",
      conversationName: "Eng / General",
      kind: "channel",
    });
    const parent = message("p1", 1, { body: { contentType: "text", content: "Kickoff notes" } });
    const reply = message("r1", 5, { mentions: [mention], body: { contentType: "text", content: "can you own this?" } });
    const calls: string[] = [];
    const { h, connector } = setup(
      [
        { match: "/messages/p1/replies", body: { value: [reply] } },
        { match: "/teams/team1/channels/chan1/messages", body: { value: [parent] } },
      ],
      [channel],
      calls,
    );
    await connector.pollOnce();
    expect(h.modelCalls).toHaveLength(1);
    expect(h.modelCalls[0]?.taggedMessage.id).toBe("r1");
    expect(h.modelCalls[0]?.surrounding.map((entry) => entry.text)).toEqual(["Kickoff notes"]);
  });

  it("does not treat a group chat or a channel as one to one because the mapping says so", async () => {
    const wrongChat = { ...chatMapping, id: "map-w", kind: "direct" as const };
    const first = setup(
      [
        { match: "$select=chatType", body: { chatType: "group" } },
        { match: "/me/chats/", body: { value: [message("m1", 1), message("m2", 2, { mentions: [mention] })] } },
      ],
      [wrongChat],
    );
    await first.connector.pollOnce();
    expect(first.h.modelCalls.map((call) => call.taggedMessage.id)).toEqual(["m2"]);

    const wrongChannel = mapping({ id: "map-x", provider: "teams", accountLabel: "Work", conversationId: "channel:team1:chan1", conversationName: "Eng / General", kind: "direct" });
    const second = setup([{ match: "/teams/team1/channels/chan1/messages", body: { value: [message("p1", 1)] } }], [wrongChannel]);
    await second.connector.pollOnce();
    expect(second.h.modelCalls).toHaveLength(0);
  });

  it("follows the next page of messages, but only to Graph", async () => {
    const calls: string[] = [];
    const { h, connector } = setup(
      [
        { match: "$skiptoken=2", body: { value: [message("m1", 1, { mentions: [mention] })] } },
        { match: "evil.example", body: { value: [message("x1", 9, { mentions: [mention] })] } },
        {
          match: "/me/chats/",
          body: { value: [message("m3", 3)], "@odata.nextLink": `${GRAPH_ROOT}/me/chats/c/messages?$skiptoken=2` },
        },
      ],
      [chatMapping],
      calls,
    );
    await connector.pollOnce();
    expect(h.modelCalls.map((call) => call.taggedMessage.id)).toEqual(["m1"]);

    const stray: string[] = [];
    const other = setup(
      [
        { match: "evil.example", body: { value: [message("x1", 9, { mentions: [mention] })] } },
        { match: "/me/chats/", body: { value: [message("m3", 3)], "@odata.nextLink": "https://evil.example/steal" } },
      ],
      [chatMapping],
      stray,
    );
    await other.connector.pollOnce();
    expect(stray.some((url) => url.includes("evil.example"))).toBe(false);
    expect(other.h.modelCalls).toHaveLength(0);
  });

  it("finds a mention in a reply under a post that is not among the newest ten", async () => {
    const channel = mapping({ id: "map-c", provider: "teams", accountLabel: "Work", conversationId: "channel:team1:chan1", conversationName: "Eng / General", kind: "channel" });
    const posts = Array.from({ length: 12 }, (_unused, index) => message(`p${index + 1}`, index + 1));
    const reply = message("r1", 20, { mentions: [mention], body: { contentType: "text", content: "can you own this?" } });
    const { h, connector } = setup(
      [
        { match: "/messages/p2/replies", body: { value: [reply] } },
        { match: "/replies", body: { value: [] } },
        { match: "/teams/team1/channels/chan1/messages", body: { value: [...posts].reverse() } },
      ],
      [channel],
    );
    await connector.pollOnce();
    expect(h.modelCalls.map((call) => call.taggedMessage.id)).toEqual(["r1"]);
  });

  it("starts at the current time and forgets its place when stopped", async () => {
    const stale = message("old", -45, { mentions: [mention] });
    const first = setup([{ match: "/me/chats/", body: { value: [stale] } }]);
    await first.connector.pollOnce();
    expect(first.h.modelCalls).toHaveLength(0);

    const during = message("during", 10, { mentions: [mention] });
    const second = setup([{ match: "/me/chats/", body: { value: [during] } }]);
    await second.connector.stop();
    second.clock.now = NOW_MS + 3_600_000;
    await second.connector.start(second.cfg);
    await second.connector.pollOnce();
    await second.connector.stop();
    expect(second.h.modelCalls).toHaveLength(0);
  });

  it("shows a consent problem and still sends nothing", async () => {
    const { h, connector } = setup([{ match: "/me/chats/", status: 403, body: {} }]);
    await connector.pollOnce();
    expect(connector.status().state).toBe("error");
    expect(connector.status().detail).toContain("consent");
    expect(h.modelCalls).toHaveLength(0);
  });

  it("only reads the listed conversations", async () => {
    const calls: string[] = [];
    const { connector } = setup([{ match: "/me/chats/", body: { value: [] } }], [chatMapping], calls);
    await connector.pollOnce();
    const reads = calls.filter((url) => url.includes("/messages"));
    expect(reads).toHaveLength(1);
    expect(reads[0]).toContain(encodeURIComponent("19:abc@thread.v2"));
  });

  it("lists chats and channels for setup", async () => {
    const { connector } = setup([
      {
        match: "/me/chats?",
        body: {
          value: [
            { id: "c1", topic: "Launch chat", chatType: "group", members: [] },
            { id: "c2", topic: null, chatType: "oneOnOne", members: [{ displayName: "Dana", userId: "u-dana" }, { displayName: "Me", userId: ME }] },
          ],
        },
      },
      { match: "/me/joinedTeams", body: { value: [{ id: "team1", displayName: "Eng" }] } },
      { match: "/teams/team1/channels", body: { value: [{ id: "chan1", displayName: "General" }] } },
    ]);
    const list = await connector.listConversations("Work");
    expect(list).toEqual([
      { id: "chat:c1", name: "Launch chat", kind: "group" },
      { id: "chat:c2", name: "Dana", kind: "direct" },
      { id: "channel:team1:chan1", name: "Eng / General", kind: "channel" },
    ]);
  });
});
