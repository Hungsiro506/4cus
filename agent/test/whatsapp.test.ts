import { afterEach, describe, expect, it, vi } from "vitest";
import {
  type WaMessageLike,
  type WaSocketLike,
  type WaSocketOptions,
  WhatsAppConnector,
  isWaTag,
  jidUser,
  normalizeJid,
  parseWaMessage,
} from "../src/connectors/whatsapp.js";
import { loadBridgeAuthState } from "../src/connectors/whatsapp-auth.js";
import { config, FakeApp, harness, mapping, relevantDecision } from "./helpers.js";

const GROUP = "120363000000000001@g.us";
const OTHER_GROUP = "120363000000000002@g.us";
const DIRECT = "84901234567@s.whatsapp.net";

const groupMapping = mapping({ id: "map-g", provider: "whatsapp", accountLabel: "me", conversationId: GROUP, conversationName: "Launch group", kind: "group" });
const directMapping = mapping({ id: "map-d", provider: "whatsapp", accountLabel: "me", conversationId: DIRECT, conversationName: "Dana", kind: "direct" });

function wa(overrides: { chat?: string; id?: string; text?: string; fromMe?: boolean; mentioned?: string[]; push?: string; alt?: string }): WaMessageLike {
  return {
    key: { remoteJid: overrides.chat ?? GROUP, remoteJidAlt: overrides.alt, id: overrides.id ?? "A1", fromMe: overrides.fromMe ?? false, participant: "84900000000@s.whatsapp.net" },
    pushName: overrides.push ?? "Dana",
    messageTimestamp: 1_700_000_000,
    message: { extendedTextMessage: { text: overrides.text ?? "hello", contextInfo: { mentionedJid: overrides.mentioned ?? [] } } },
  };
}

class FakeSocket implements WaSocketLike {
  readonly handlers = new Map<string, (data: never) => void>();
  ended = false;
  user = { id: "84911111111:7@s.whatsapp.net", lid: "999888777:7@lid" };
  readonly ev = {
    on: (event: string, handler: (data: never) => void) => {
      this.handlers.set(event, handler);
    },
  };

  end() {
    this.ended = true;
  }

  async groupFetchAllParticipating() {
    return { [GROUP]: { id: GROUP, subject: "Launch group" } };
  }

  emit(event: string, data: unknown) {
    this.handlers.get(event)?.(data as never);
  }
}

async function setup(mappings = [groupMapping]) {
  const socket = new FakeSocket();
  let options: WaSocketOptions | undefined;
  const cfg = config({ mappings });
  const h = harness(cfg);
  const connector = new WhatsAppConnector({
    bridge: h.app,
    processor: h.processor,
    factory: (given) => {
      options = given;
      return socket;
    },
  });
  await connector.start(cfg);
  return { socket, h, connector, options: () => options as WaSocketOptions };
}

async function flush() {
  await new Promise((resolve) => setTimeout(resolve, 20));
}

afterEach(() => {
  vi.useRealTimers();
});

describe("WhatsApp message helpers", () => {
  it("reads text, mentions, and time", () => {
    const parsed = parseWaMessage(wa({ text: "hi @me", mentioned: ["84911111111@s.whatsapp.net"] }));
    expect(parsed?.text).toBe("hi @me");
    expect(parsed?.mentioned).toEqual(["84911111111@s.whatsapp.net"]);
    expect(parsed?.time.toISOString()).toBe("2023-11-14T22:13:20.000Z");
  });

  it("skips messages without text and reads captions and plain conversations", () => {
    expect(parseWaMessage({ key: { remoteJid: GROUP, id: "x" }, message: { imageMessage: {} } })).toBeUndefined();
    expect(parseWaMessage({ key: { remoteJid: GROUP, id: "x" }, message: { imageMessage: { caption: "look" } } })?.text).toBe("look");
    expect(parseWaMessage({ key: { remoteJid: GROUP, id: "x" }, message: { conversation: "plain" } })?.text).toBe("plain");
    expect(parseWaMessage({ key: { remoteJid: GROUP }, message: { conversation: "no id" } })).toBeUndefined();
  });

  it("reads text wrapped as ephemeral, view once, edited, or a document caption", () => {
    const inner = { extendedTextMessage: { text: "wrapped", contextInfo: { mentionedJid: ["84911111111@s.whatsapp.net"] } } };
    const wrappers = [
      { ephemeralMessage: { message: inner } },
      { viewOnceMessageV2: { message: inner } },
      { editedMessage: { message: inner } },
      { ephemeralMessage: { message: { viewOnceMessage: { message: inner } } } },
    ];
    for (const message of wrappers) {
      const parsed = parseWaMessage({ key: { remoteJid: GROUP, id: "w" }, message });
      expect(parsed?.text).toBe("wrapped");
      expect(parsed?.mentioned).toEqual(["84911111111@s.whatsapp.net"]);
    }
    const document = parseWaMessage({ key: { remoteJid: GROUP, id: "d" }, message: { documentWithCaptionMessage: { message: { documentMessage: { caption: "contract" } } } } });
    expect(document?.text).toBe("contract");
  });

  it("compares accounts without the device suffix", () => {
    expect(normalizeJid("84911111111:7@s.whatsapp.net")).toBe("84911111111@s.whatsapp.net");
    expect(jidUser("84911111111:7@s.whatsapp.net")).toBe("84911111111");
    expect(jidUser(undefined)).toBe("");
  });

  it("tags a group message only when it mentions the account, by phone id or lid", () => {
    const own = ["84911111111:7@s.whatsapp.net", "999888777:7@lid"];
    const base = parseWaMessage(wa({ mentioned: ["84911111111@s.whatsapp.net"] }));
    const byLid = parseWaMessage(wa({ mentioned: ["999888777@lid"] }));
    const other = parseWaMessage(wa({ mentioned: ["84922222222@s.whatsapp.net"] }));
    expect(base && isWaTag(base, "group", own)).toBe(true);
    expect(byLid && isWaTag(byLid, "group", own)).toBe(true);
    expect(other && isWaTag(other, "group", own)).toBe(false);
  });

  it("does not treat a group as a direct chat because the mapping says so", () => {
    const inGroup = parseWaMessage(wa({ chat: GROUP, text: "lunch?" }));
    const mentionInGroup = parseWaMessage(wa({ chat: GROUP, mentioned: ["84911111111@s.whatsapp.net"] }));
    expect(inGroup && isWaTag(inGroup, "direct", ["84911111111@s.whatsapp.net"])).toBe(false);
    expect(mentionInGroup && isWaTag(mentionInGroup, "direct", ["84911111111@s.whatsapp.net"])).toBe(true);
  });

  it("tags every inbound direct message and never the user's own", () => {
    const inbound = parseWaMessage(wa({ chat: DIRECT }));
    const outbound = parseWaMessage(wa({ chat: DIRECT, fromMe: true }));
    expect(inbound && isWaTag(inbound, "direct", [])).toBe(true);
    expect(outbound && isWaTag(outbound, "direct", [])).toBe(false);
  });
});

describe("WhatsAppConnector", () => {
  it("files a group message that mentions the account", async () => {
    const { socket, h } = await setup();
    socket.emit("messages.upsert", { type: "notify", messages: [wa({ text: "@me pricing brief?", mentioned: ["84911111111@s.whatsapp.net"] })] });
    await flush();
    expect(h.modelCalls).toHaveLength(1);
    expect(h.app.files[0]).toMatchObject({ provider: "whatsapp", sourceMessageId: `whatsapp:me:${GROUP}:A1` });
  });

  it("never sends an untagged group message to the model", async () => {
    const { socket, h } = await setup();
    socket.emit("messages.upsert", { type: "notify", messages: [wa({ text: "lunch?" })] });
    await flush();
    expect(h.modelCalls).toHaveLength(0);
  });

  it("never sends a message from a chat that is not listed to the model", async () => {
    const { socket, h } = await setup();
    socket.emit("messages.upsert", { type: "notify", messages: [wa({ chat: OTHER_GROUP, mentioned: ["84911111111@s.whatsapp.net"] }), wa({ chat: "84955555555@s.whatsapp.net", id: "B1" })] });
    await flush();
    expect(h.modelCalls).toHaveLength(0);
  });

  it("ignores history and appended messages", async () => {
    const { socket, h } = await setup();
    socket.emit("messages.upsert", { type: "append", messages: [wa({ mentioned: ["84911111111@s.whatsapp.net"] })] });
    await flush();
    expect(h.modelCalls).toHaveLength(0);
  });

  it("treats every inbound message in a listed direct chat as a tag", async () => {
    const { socket, h } = await setup([directMapping]);
    socket.emit("messages.upsert", { type: "notify", messages: [wa({ chat: DIRECT, text: "got a minute?" }), wa({ chat: DIRECT, id: "A2", fromMe: true, text: "sure" })] });
    await flush();
    expect(h.modelCalls).toHaveLength(1);
    expect(h.modelCalls[0]?.taggedMessage.text).toBe("got a minute?");
  });

  it("matches a direct chat that arrives under its alternate id", async () => {
    const { socket, h } = await setup([directMapping]);
    socket.emit("messages.upsert", { type: "notify", messages: [wa({ chat: "555000111@lid", alt: DIRECT, text: "hi" })] });
    await flush();
    expect(h.modelCalls).toHaveLength(1);
  });

  it("keeps recent messages of the chat as context", async () => {
    const { socket, h } = await setup();
    socket.emit("messages.upsert", {
      type: "notify",
      messages: [wa({ id: "A1", text: "Launch is Monday" }), wa({ id: "A2", text: "@me pricing?", mentioned: ["84911111111@s.whatsapp.net"] })],
    });
    await flush();
    expect(h.modelCalls[0]?.surrounding.map((entry) => entry.text)).toEqual(["Launch is Monday"]);
  });

  it("does not file the same message twice", async () => {
    const { socket, h } = await setup();
    const event = { type: "notify", messages: [wa({ mentioned: ["84911111111@s.whatsapp.net"] })] };
    socket.emit("messages.upsert", event);
    await flush();
    socket.emit("messages.upsert", event);
    await flush();
    expect(h.modelCalls).toHaveLength(1);
  });

  it("asks the library to ignore groups that are not listed", async () => {
    const { options } = await setup();
    expect(options().shouldIgnoreJid(GROUP)).toBe(false);
    expect(options().shouldIgnoreJid(OTHER_GROUP)).toBe(true);
    expect(options().shouldIgnoreJid(DIRECT)).toBe(false);
  });

  it("shows the pairing code and then the running state", async () => {
    const { socket, connector } = await setup();
    socket.emit("connection.update", { qr: "2@abc,def" });
    await flush();
    expect(connector.status()).toMatchObject({ state: "needs-login", qr: "2@abc,def" });
    socket.emit("connection.update", { connection: "open" });
    await flush();
    expect(connector.status()).toMatchObject({ state: "running" });
    expect(connector.status().qr).toBeUndefined();
    expect(await connector.listGroups()).toEqual([{ id: GROUP, name: "Launch group" }]);
  });

  it("clears the stored login when the device is removed", async () => {
    const { socket, h, connector } = await setup();
    h.app.authValue = "stale";
    socket.emit("connection.update", { connection: "close", lastDisconnect: { error: { output: { statusCode: 401 } } } });
    await flush();
    expect(h.app.authValue).toBe("");
    socket.emit("connection.update", { qr: "2@fresh" });
    await flush();
    expect(connector.status()).toMatchObject({ state: "needs-login", qr: "2@fresh" });
    await connector.stop();
  });

  it("stops listening when asked", async () => {
    const { socket, connector } = await setup();
    await connector.stop();
    expect(socket.ended).toBe(true);
    expect(connector.status().state).toBe("off");
  });

  it("does not open a socket when stopped while the login is still loading", async () => {
    const h = harness(config({ mappings: [groupMapping] }));
    let release: () => void = () => undefined;
    const gate = new Promise<void>((resolve) => {
      release = resolve;
    });
    const original = h.app.request.bind(h.app);
    h.app.request = (async (method: string, params?: unknown) => {
      if (method === "whatsapp.auth.get") await gate;
      return original(method, params);
    }) as typeof h.app.request;
    let opened = 0;
    const connector = new WhatsAppConnector({
      bridge: h.app,
      processor: h.processor,
      factory: () => {
        opened += 1;
        return new FakeSocket();
      },
    });
    const starting = connector.start(config({ mappings: [groupMapping] }));
    await connector.stop();
    release();
    await starting;
    expect(opened).toBe(0);
    expect(connector.status().state).toBe("off");
  });

  it("ignores events from a socket that was replaced", async () => {
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
    const sockets: FakeSocket[] = [];
    const cfg = config({ mappings: [groupMapping] });
    const h = harness(cfg);
    const connector = new WhatsAppConnector({
      bridge: h.app,
      processor: h.processor,
      factory: () => {
        const socket = new FakeSocket();
        sockets.push(socket);
        return socket;
      },
    });
    await connector.start(cfg);
    sockets[0]?.emit("connection.update", { connection: "close", lastDisconnect: { error: { output: { statusCode: 515 } } } });
    await vi.advanceTimersByTimeAsync(10);
    expect(sockets).toHaveLength(2);
    expect(sockets[0]?.ended).toBe(true);
    sockets[0]?.emit("messages.upsert", { type: "notify", messages: [wa({ mentioned: ["84911111111@s.whatsapp.net"] })] });
    await vi.advanceTimersByTimeAsync(10);
    expect(h.modelCalls).toHaveLength(0);
    await connector.stop();
  });

  it("keeps retrying when a reconnect cannot load the login", async () => {
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
    const cfg = config({ mappings: [groupMapping] });
    const h = harness(cfg);
    const original = h.app.request.bind(h.app);
    let failures = 0;
    h.app.request = (async (method: string, params?: unknown) => {
      if (method === "whatsapp.auth.get" && failures > 0) {
        failures -= 1;
        throw new Error("app busy");
      }
      return original(method, params);
    }) as typeof h.app.request;
    const sockets: FakeSocket[] = [];
    const connector = new WhatsAppConnector({
      bridge: h.app,
      processor: h.processor,
      factory: () => {
        const socket = new FakeSocket();
        sockets.push(socket);
        return socket;
      },
    });
    await connector.start(cfg);
    failures = 1;
    sockets[0]?.emit("connection.update", { connection: "close", lastDisconnect: { error: { output: { statusCode: 408 } } } });
    await vi.advanceTimersByTimeAsync(5001);
    expect(connector.status()).toMatchObject({ state: "error", detail: "app busy" });
    expect(sockets).toHaveLength(1);
    await vi.advanceTimersByTimeAsync(5001);
    expect(sockets).toHaveLength(2);
    expect(connector.status().state).toBe("starting");
    await connector.stop();
  });

  it("tries a tag again after the model fails and files it once it works", async () => {
    const cfg = config({ mappings: [groupMapping] });
    const h = harness(cfg);
    const socket = new FakeSocket();
    const connector = new WhatsAppConnector({ bridge: h.app, processor: h.processor, factory: () => socket, retryDelayMs: 100 });
    await connector.start(cfg);
    let calls = 0;
    h.setDecision(async () => {
      calls += 1;
      if (calls === 1) throw new Error("503");
      return relevantDecision;
    });
    socket.emit("messages.upsert", { type: "notify", messages: [wa({ text: "@me pricing?", mentioned: ["84911111111@s.whatsapp.net"] })] });
    await flush();
    expect(h.app.files).toHaveLength(0);
    await new Promise((resolve) => setTimeout(resolve, 200));
    expect(h.app.files).toHaveLength(1);
    expect(calls).toBe(2);
    await connector.stop();
  });

  it("stops retrying a tag once the processor gives up and when stopped", async () => {
    const cfg = config({ mappings: [groupMapping] });
    const h = harness(cfg);
    const socket = new FakeSocket();
    const connector = new WhatsAppConnector({ bridge: h.app, processor: h.processor, factory: () => socket, retryDelayMs: 10 });
    await connector.start(cfg);
    let calls = 0;
    h.setDecision(async () => {
      calls += 1;
      throw new Error("503");
    });
    socket.emit("messages.upsert", { type: "notify", messages: [wa({ text: "@me pricing?", mentioned: ["84911111111@s.whatsapp.net"] })] });
    await new Promise((resolve) => setTimeout(resolve, 150));
    const total = calls;
    expect(total).toBe(3);
    await new Promise((resolve) => setTimeout(resolve, 50));
    expect(calls).toBe(total);
    await connector.stop();
  });

  it("drops pending retries when stopped", async () => {
    const cfg = config({ mappings: [groupMapping] });
    const h = harness(cfg);
    const socket = new FakeSocket();
    const connector = new WhatsAppConnector({ bridge: h.app, processor: h.processor, factory: () => socket, retryDelayMs: 30 });
    await connector.start(cfg);
    let calls = 0;
    h.setDecision(async () => {
      calls += 1;
      throw new Error("503");
    });
    socket.emit("messages.upsert", { type: "notify", messages: [wa({ text: "@me pricing?", mentioned: ["84911111111@s.whatsapp.net"] })] });
    await flush();
    await connector.stop();
    await new Promise((resolve) => setTimeout(resolve, 80));
    expect(calls).toBe(1);
  });

  it("has no way to send a message", async () => {
    const { socket } = await setup();
    expect(Object.keys(socket).some((key) => key.toLowerCase().includes("send"))).toBe(false);
  });
});

describe("bridge auth store", () => {
  it("starts with fresh credentials and keeps them across a reload, including binary values", async () => {
    const app = new FakeApp();
    const first = await loadBridgeAuthState(app, 1);
    expect(first.hasLogin).toBe(false);
    await first.state.keys.set({ "pre-key": { "1": { public: Buffer.from([1, 2, 3]), private: Buffer.from([4, 5, 6]) } } });
    await first.persist();
    expect(app.authValue).toBeTruthy();

    const second = await loadBridgeAuthState(app, 1);
    const loaded = await second.state.keys.get("pre-key", ["1", "2"]);
    expect(Buffer.from(loaded["1"]?.public as Uint8Array)).toEqual(Buffer.from([1, 2, 3]));
    expect(loaded["2"]).toBeUndefined();
    expect(second.state.creds.registrationId).toBe(first.state.creds.registrationId);
  });

  it("removes a key when it is set to null", async () => {
    const app = new FakeApp();
    const store = await loadBridgeAuthState(app, 1);
    await store.state.keys.set({ session: { a: new Uint8Array([9]) } });
    await store.state.keys.set({ session: { a: null } });
    const loaded = await store.state.keys.get("session", ["a"]);
    expect(loaded.a).toBeUndefined();
  });

  it("treats a damaged stored value as no login", async () => {
    const app = new FakeApp();
    app.authValue = "{not json";
    const store = await loadBridgeAuthState(app, 1);
    expect(store.hasLogin).toBe(false);
  });

  it("resolves every caller of a coalesced write and writes once", async () => {
    const app = new FakeApp();
    const store = await loadBridgeAuthState(app, 5);
    const before = app.requests.filter((request) => request.method === "whatsapp.auth.set").length;
    await Promise.all([store.persist(), store.persist(), store.persist()]);
    const after = app.requests.filter((request) => request.method === "whatsapp.auth.set").length;
    expect(after - before).toBe(1);
  });

  it("keeps the change pending after a failed write and writes it on the next flush", async () => {
    const app = new FakeApp();
    const store = await loadBridgeAuthState(app, 1);
    const original = app.request.bind(app);
    let fail = true;
    app.request = (async (method: string, params?: unknown) => {
      if (method === "whatsapp.auth.set" && fail) throw new Error("keychain locked");
      return original(method, params);
    }) as typeof app.request;
    await store.state.keys.set({ session: { a: new Uint8Array([1]) } });
    await store.persist();
    expect(app.authValue).toBeNull();
    fail = false;
    await store.flush();
    expect(app.authValue).toContain("session");
  });

  it("writes nothing after the login is cleared", async () => {
    const app = new FakeApp();
    const store = await loadBridgeAuthState(app, 5);
    const pending = store.persist();
    await store.clear();
    await pending;
    expect(app.authValue).toBe("");
  });

  it("clears the stored value", async () => {
    const app = new FakeApp();
    const store = await loadBridgeAuthState(app, 1);
    await store.persist();
    await store.clear();
    expect(app.authValue).toBe("");
  });
});
