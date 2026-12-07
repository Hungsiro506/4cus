import { PassThrough } from "node:stream";
import { describe, expect, it } from "vitest";
import { NdjsonPeer } from "../src/bridge.js";
import { ListenerManager } from "../src/listeners.js";
import type { Connector, ConnectorStatus, WatchConfig } from "../src/watch-core.js";
import { WatchService } from "../src/watch-service.js";
import { WatchModelError } from "../src/watch-model.js";
import { config, mapping, relevantDecision } from "./helpers.js";
import type { SlackClientLike } from "../src/connectors/slack.js";

class FakeConnector implements Connector {
  started = 0;
  updated = 0;
  stopped = 0;
  constructor(readonly name: "slack" | "teams" | "whatsapp") {}
  async start() {
    this.started += 1;
  }
  async update() {
    this.updated += 1;
  }
  async stop() {
    this.stopped += 1;
  }
  status(): ConnectorStatus {
    return { name: this.name, state: "off" };
  }
}

function manager() {
  const connectors = [new FakeConnector("slack"), new FakeConnector("teams"), new FakeConnector("whatsapp")];
  const reports: ConnectorStatus[][] = [];
  const instance = new ListenerManager({ connectors, notifyStatus: (statuses) => reports.push(statuses) });
  return { connectors, instance, reports };
}

describe("ListenerManager", () => {
  it("starts only the connectors that have an enabled mapping", async () => {
    const { connectors, instance } = manager();
    await instance.apply(config());
    expect(connectors.map((connector) => connector.started)).toEqual([1, 0, 0]);
  });

  it("stays silent when the list is empty", async () => {
    const { connectors, instance } = manager();
    await instance.apply(config({ mappings: [] }));
    expect(connectors.every((connector) => connector.started === 0)).toBe(true);
  });

  it("stays silent when every mapping is disabled", async () => {
    const { connectors, instance } = manager();
    await instance.apply(config({ mappings: [mapping({ enabled: false })] }));
    expect(connectors[0]?.started).toBe(0);
  });

  it("stays silent without a model key", async () => {
    const { connectors, instance } = manager();
    await instance.apply(config({ model: { provider: "gemini", model: "m", apiKey: "" } }));
    expect(connectors[0]?.started).toBe(0);
  });

  it("stops everything when paused and starts again when resumed", async () => {
    const { connectors, instance } = manager();
    await instance.apply(config());
    await instance.apply(config({ paused: true }));
    expect(connectors[0]?.stopped).toBe(1);
    expect(instance.isRunning("slack")).toBe(false);
    await instance.apply(config());
    expect(connectors[0]?.started).toBe(2);
  });

  it("updates a running connector instead of restarting it", async () => {
    const { connectors, instance } = manager();
    await instance.apply(config());
    await instance.apply(config({ pollSeconds: 120 }));
    expect(connectors[0]?.started).toBe(1);
    expect(connectors[0]?.updated).toBe(1);
  });

  it("stops a connector whose last mapping was removed", async () => {
    const { connectors, instance } = manager();
    await instance.apply(config());
    await instance.apply(config({ mappings: [] }));
    expect(connectors[0]?.stopped).toBe(1);
  });

  it("reports status after each change and stops all on shutdown", async () => {
    const { connectors, instance, reports } = manager();
    await instance.apply(config());
    expect(reports).toHaveLength(1);
    await instance.stopAll();
    expect(connectors[0]?.stopped).toBe(1);
    expect(reports).toHaveLength(2);
  });
});

interface Wired {
  service: WatchService;
  app: NdjsonPeer;
  modelCalls: number;
  statuses: ConnectorStatus[][];
  cfg: { current: WatchConfig };
  requests: string[];
}

function wire(reviewOverride?: () => Promise<typeof relevantDecision>): Wired {
  const toHelper = new PassThrough();
  const fromHelper = new PassThrough();
  const peer = new NdjsonPeer(toHelper, fromHelper);
  const app = new NdjsonPeer(fromHelper, toHelper);
  const wired: Wired = { service: undefined as never, app, modelCalls: 0, statuses: [], cfg: { current: config({ mappings: [] }) }, requests: [] };
  const slack: SlackClientLike = {
    authTest: async () => ({ userId: "UME" }),
    history: async () => [],
    replies: async () => [],
    permalink: async () => undefined,
    userName: async (id) => id,
    conversations: async () => [{ id: "C1", name: "#sales", kind: "channel" }],
  };
  wired.service = new WatchService({
    peer,
    slackFactory: () => slack,
    review: async () => {
      wired.modelCalls += 1;
      return reviewOverride ? reviewOverride() : relevantDecision;
    },
  });
  wired.service.register();
  app.handle("watch.config", () => wired.cfg.current);
  app.handle("review.seen", () => ({ seen: false }));
  app.handle("review.context", () => ({ organization: { name: "Acme", brief: "" }, openTasks: [] }));
  app.handle("review.file", (params) => {
    wired.requests.push(JSON.stringify(params));
    return { duplicate: false };
  });
  app.handle("ignored.record", () => ({ ok: true }));
  app.handle("nextsteps.candidates", () => ({
    candidates: [1, 2, 3, 4, 5].map((index) => ({ taskId: `t${index}`, title: `Task ${index}`, organizationId: "org-a", description: "d" })),
  }));
  app.onNotification("watch.status", (params) => wired.statuses.push((params as { statuses: ConnectorStatus[] }).statuses));
  peer.start();
  app.start();
  return wired;
}

describe("WatchService", () => {
  it("pulls the configuration and reports status when the app asks for a refresh", async () => {
    const w = wire();
    w.cfg.current = config({ mappings: [] });
    const result = await w.app.request<{ statuses: ConnectorStatus[] }>("watch.refresh");
    expect(result.statuses.map((status) => status.name)).toEqual(["slack", "teams", "whatsapp"]);
    expect(w.statuses.length).toBeGreaterThan(0);
    await w.service.stop();
  });

  it("shows why reviews fail on the running connectors and clears it after a success", async () => {
    let failing = true;
    const w = wire(async () => {
      if (failing) throw new WatchModelError("status 401: private body", 401);
      return relevantDecision;
    });
    w.cfg.current = config({ mappings: [mapping()] });
    await w.app.request("watch.refresh");
    await new Promise((resolve) => setTimeout(resolve, 60));
    const paste = { organizationId: "org-a", text: "Dana: pricing by Friday?" };
    await w.app.request("review.paste", paste);
    await new Promise((resolve) => setTimeout(resolve, 30));
    const failed = w.statuses[w.statuses.length - 1]?.find((status) => status.name === "slack");
    expect(failed).toMatchObject({ state: "running", detail: "The model rejected the API key" });
    failing = false;
    await w.app.request("review.paste", paste);
    await new Promise((resolve) => setTimeout(resolve, 30));
    const recovered = w.statuses[w.statuses.length - 1]?.find((status) => status.name === "slack");
    expect(recovered?.detail).toBeUndefined();
    await w.service.stop();
  });

  it("rejects a malformed configuration", async () => {
    const w = wire();
    w.cfg.current = { ...config(), pollSeconds: -1 } as WatchConfig;
    await expect(w.app.request("watch.refresh")).rejects.toThrow();
  });

  it("reviews pasted text through the model and files a card", async () => {
    const w = wire();
    w.cfg.current = config({ mappings: [] });
    const result = await w.app.request<{ outcome: string }>("review.paste", { organizationId: "org-a", text: "Dana: pricing by Friday?" });
    expect(result.outcome).toBe("filed");
    expect(w.modelCalls).toBe(1);
    expect(w.requests).toHaveLength(1);
  });

  it("reviews at most three next steps", async () => {
    const w = wire();
    const result = await w.app.request<{ outcomes: string[] }>("review.nextSteps", { day: "2026-11-28", limit: 10 });
    expect(result.outcomes).toEqual(["filed", "filed", "filed"]);
    expect(w.modelCalls).toBe(3);
  });

  it("does no next step review while listeners are paused", async () => {
    const w = wire();
    w.cfg.current = config({ paused: true, mappings: [] });
    const result = await w.app.request<{ outcomes: string[] }>("review.nextSteps", { day: "2026-11-28" });
    expect(result.outcomes).toEqual([]);
    expect(w.modelCalls).toBe(0);
  });

  it("lists Slack conversations with the saved workspace token", async () => {
    const w = wire();
    w.cfg.current = config({ mappings: [] });
    const result = await w.app.request<{ conversations: Array<{ id: string }> }>("slack.conversations", { workspace: "acme" });
    expect(result.conversations[0]?.id).toBe("C1");
    await expect(w.app.request("slack.conversations", { workspace: "missing" })).rejects.toThrow("No Slack token");
  });
});
