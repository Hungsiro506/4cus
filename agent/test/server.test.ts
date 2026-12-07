import { PassThrough } from "node:stream";
import { describe, expect, it } from "vitest";
import type { SDKMessage } from "@anthropic-ai/claude-agent-sdk";
import { NdjsonPeer } from "../src/bridge.js";
import { type Helper, createHelper } from "../src/server.js";
import type { QueryFn, SessionEvent } from "../src/sessions.js";

const messages = [
  { type: "system", subtype: "init", session_id: "c1" },
  { type: "assistant", parent_tool_use_id: null, message: { content: [{ type: "text", text: "Hello" }] } },
  { type: "result", subtype: "success", is_error: false, result: "", session_id: "c1", total_cost_usd: 0 },
] as unknown as SDKMessage[];

async function setup() {
  const toHelper = new PassThrough();
  const fromHelper = new PassThrough();
  const queryFn: QueryFn = () =>
    (async function* () {
      for (const item of messages) yield item;
    })();
  const exits: number[] = [];
  const helper = await createHelper({ input: toHelper, output: fromHelper, queryFn, exit: () => exits.push(1) });
  const app = new NdjsonPeer(fromHelper, toHelper);
  const events: SessionEvent[] = [];
  app.onNotification("session.event", (params) => events.push(params as SessionEvent));
  app.start();
  return { helper, app, events, exits, toHelper, fromHelper };
}

async function waitFor(check: () => boolean): Promise<void> {
  for (let attempt = 0; attempt < 100; attempt += 1) {
    if (check()) return;
    await new Promise((resolve) => setTimeout(resolve, 10));
  }
  throw new Error("Timed out waiting");
}

async function teardown(helper: Helper) {
  await helper.shutdown();
}

describe("helper server", () => {
  it("answers hello with the MCP address", async () => {
    const { helper, app } = await setup();
    const hello = await app.request<{ version: string; mcpUrl: string }>("helper.hello");
    expect(hello.mcpUrl).toBe(helper.mcp.url);
    await teardown(helper);
  });

  it("runs a session and streams events to the app", async () => {
    const { helper, app, events } = await setup();
    const reply = await app.request("session.send", { taskId: "t1", prompt: "Go", cwd: "/tmp", organizationId: "org-a" });
    expect(reply).toEqual({ accepted: true });
    await waitFor(() => events.some((event) => event.kind === "done"));
    expect(events.map((event) => event.kind)).toEqual(["started", "text", "done"]);
    await teardown(helper);
  });

  it("rejects a malformed session request", async () => {
    const { helper, app } = await setup();
    await expect(app.request("session.send", { taskId: "t1" })).rejects.toThrow();
    await teardown(helper);
  });

  it("refuses a session request that names no organization", async () => {
    const { helper, app } = await setup();
    await expect(app.request("session.send", { taskId: "t1", prompt: "Go", cwd: "/tmp" })).rejects.toThrow();
    await expect(app.request("session.send", { taskId: "t1", prompt: "Go", cwd: "/tmp", organizationId: "" })).rejects.toThrow();
    await teardown(helper);
  });

  it("shuts down once and exits once when the app closes the pipe", async () => {
    const { helper, exits, toHelper } = await setup();
    toHelper.end();
    await waitFor(() => exits.length === 1);
    await helper.shutdown();
    await new Promise((resolve) => setTimeout(resolve, 30));
    expect(exits).toEqual([1]);
  });

  it("survives an output pipe that fails", async () => {
    const output = new PassThrough();
    const queryFn: QueryFn = () => (async function* () {})();
    const helper = await createHelper({ input: new PassThrough(), output, queryFn, exit: () => undefined });
    output.emit("error", new Error("EPIPE"));
    helper.peer.notify("late", {});
    await expect(helper.peer.request("anything")).rejects.toThrow("closed");
    await teardown(helper);
  });

  it("stop reports false when nothing runs", async () => {
    const { helper, app } = await setup();
    expect(await app.request("session.stop", { taskId: "none" })).toEqual({ stopped: false });
    await teardown(helper);
  });

  it("serves MCP tools by asking the app through the bridge", async () => {
    const { helper, app } = await setup();
    app.handle("work.list", (params) => ({ organizations: [], seen: params }));
    const response = await fetch(helper.mcp.url, {
      method: "POST",
      headers: {
        "content-type": "application/json",
        accept: "application/json, text/event-stream",
        Authorization: `Bearer ${helper.mcp.token}`,
        "x-fourcus-organization": "org-a",
      },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "list_work", arguments: {} } }),
    });
    const body = (await response.json()) as { result: { content: Array<{ text: string }> } };
    const payload = JSON.parse(body.result.content[0]?.text ?? "{}") as { seen: { scope: { organizationId: string } } };
    expect(payload.seen.scope.organizationId).toBe("org-a");
    await teardown(helper);
  });
});
