import type { Options, SDKMessage } from "@anthropic-ai/claude-agent-sdk";
import { describe, expect, it } from "vitest";
import type { McpScope } from "../src/mcp.js";
import { SessionBusyError, SessionManager, type QueryFn, type SessionEvent } from "../src/sessions.js";

function message(value: unknown): SDKMessage {
  return value as SDKMessage;
}

const initMessage = message({ type: "system", subtype: "init", session_id: "claude-1" });
const textMessage = (text: string) =>
  message({ type: "assistant", parent_tool_use_id: null, message: { content: [{ type: "text", text }] } });
const toolMessage = message({
  type: "assistant",
  parent_tool_use_id: null,
  message: { content: [{ type: "tool_use", name: "mcp__fourcus__get_task" }] },
});
const subagentMessage = message({
  type: "assistant",
  parent_tool_use_id: "tool-1",
  message: { content: [{ type: "text", text: "hidden" }] },
});
const resultMessage = message({ type: "result", subtype: "success", is_error: false, result: "ok", session_id: "claude-1", total_cost_usd: 0.02 });

interface Grant {
  scope: McpScope;
  released: boolean;
}

interface Harness {
  grants: Grant[];
  manager: SessionManager;
  events: SessionEvent[];
  seen: Array<{ prompt: string; options?: Options }>;
}

function harness(messages: SDKMessage[] | (() => AsyncIterable<SDKMessage>), claudeExecutable?: string): Harness {
  const events: SessionEvent[] = [];
  const seen: Harness["seen"] = [];
  const grants: Grant[] = [];
  const queryFn: QueryFn = (params) => {
    seen.push(params);
    if (typeof messages === "function") return messages();
    return (async function* () {
      for (const item of messages) yield item;
    })();
  };
  const manager = new SessionManager({
    queryFn,
    mcp: () => ({
      url: "http://127.0.0.1:9/mcp",
      issue: (scope) => {
        grants.push({ scope, released: false });
        const grant = grants[grants.length - 1];
        return {
          token: "tok",
          release: () => {
            if (grant) grant.released = true;
          },
        };
      },
    }),
    emit: (event) => events.push(event),
    claudeExecutable,
  });
  return { manager, events, seen, grants };
}

const request = { taskId: "t1", prompt: "Start", cwd: "/tmp/work", organizationId: "org-a" };

describe("SessionManager", () => {
  it("emits started, text, tool, and done events in order", async () => {
    const h = harness([initMessage, textMessage("Plan"), toolMessage, subagentMessage, resultMessage]);
    await h.manager.send(request);
    expect(h.events).toEqual([
      { taskId: "t1", kind: "started", claudeSessionId: "claude-1" },
      { taskId: "t1", kind: "text", text: "Plan" },
      { taskId: "t1", kind: "tool", name: "mcp__fourcus__get_task" },
      { taskId: "t1", kind: "done", claudeSessionId: "claude-1", costUsd: 0.02 },
    ]);
    expect(h.manager.isRunning("t1")).toBe(false);
  });

  it("passes the working directory, resume id, scope header, and token to the SDK", async () => {
    const h = harness([resultMessage], "/usr/local/bin/claude");
    await h.manager.send({ ...request, resume: "claude-0", model: "claude-sonnet-5-5" });
    const options = h.seen[0]?.options;
    expect(options?.cwd).toBe("/tmp/work");
    expect(options?.resume).toBe("claude-0");
    expect(options?.model).toBe("claude-sonnet-5-5");
    expect(options?.pathToClaudeCodeExecutable).toBe("/usr/local/bin/claude");
    expect(options?.permissionMode).toBe("acceptEdits");
    expect(options?.allowedTools).toEqual(["mcp__fourcus"]);
    const server = options?.mcpServers?.fourcus;
    expect(server).toEqual({
      type: "http",
      url: "http://127.0.0.1:9/mcp",
      headers: { Authorization: "Bearer tok" },
    });
    expect(options?.mcpServersDelivery).toBe("initialize");
    expect(h.grants).toEqual([{ scope: { organizationId: "org-a" }, released: true }]);
  });

  it("omits resume but always issues a scoped grant on a first turn", async () => {
    const h = harness([resultMessage]);
    await h.manager.send(request);
    const options = h.seen[0]?.options;
    expect(options?.resume).toBeUndefined();
    const server = options?.mcpServers?.fourcus as { headers: Record<string, string> };
    expect(Object.keys(server.headers)).toEqual(["Authorization"]);
    expect(h.grants[0]?.scope).toEqual({ organizationId: "org-a" });
  });

  it("releases the grant when the turn fails", async () => {
    const h = harness(() => {
      throw new Error("boom");
    });
    await h.manager.send(request);
    expect(h.grants).toEqual([{ scope: { organizationId: "org-a" }, released: true }]);
  });

  it("reports an error result", async () => {
    const failure = message({ type: "result", subtype: "error_during_execution", is_error: true, errors: ["rate limited"], session_id: "claude-1", total_cost_usd: 0 });
    const h = harness([failure]);
    await h.manager.send(request);
    expect(h.events).toEqual([{ taskId: "t1", kind: "error", message: "rate limited" }]);
  });

  it("reports a thrown failure and frees the task", async () => {
    const h = harness(() => ({
      [Symbol.asyncIterator]() {
        return {
          next: () => Promise.reject(new Error("spawn failed")),
        };
      },
    }));
    await h.manager.send(request);
    expect(h.events).toEqual([{ taskId: "t1", kind: "error", message: "spawn failed" }]);
    expect(h.manager.isRunning("t1")).toBe(false);
  });

  it("refuses a second turn while one runs and can stop it", async () => {
    let release: (() => void) | undefined;
    const gate = new Promise<void>((resolve) => {
      release = resolve;
    });
    const h = harness(() =>
      (async function* () {
        yield initMessage;
        await gate;
        throw new Error("aborted");
      })(),
    );
    const first = h.manager.send(request);
    await new Promise((resolve) => setTimeout(resolve, 10));
    expect(h.manager.isRunning("t1")).toBe(true);
    await expect(h.manager.send(request)).rejects.toBeInstanceOf(SessionBusyError);
    expect(h.manager.stop("t1")).toBe(true);
    expect(h.seen[0]?.options?.abortController?.signal.aborted).toBe(true);
    release?.();
    await first;
    expect(h.events.at(-1)).toEqual({ taskId: "t1", kind: "error", message: "The session was stopped" });
    expect(h.manager.stop("t1")).toBe(false);
  });

  it("runs different tasks at the same time", async () => {
    const h = harness([resultMessage]);
    await Promise.all([h.manager.send(request), h.manager.send({ ...request, taskId: "t2" })]);
    expect(h.events.filter((event) => event.kind === "done")).toHaveLength(2);
  });
});
