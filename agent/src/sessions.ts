import type { Options, SDKMessage } from "@anthropic-ai/claude-agent-sdk";
import { MCP_SERVER_NAME, type McpScope, type SessionGrant } from "./mcp.js";

export type QueryFn = (params: { prompt: string; options?: Options }) => AsyncIterable<SDKMessage>;

export interface SessionRequest {
  taskId: string;
  prompt: string;
  cwd: string;
  resume?: string;
  organizationId: string;
  model?: string;
}

export type SessionEvent =
  | { taskId: string; kind: "started"; claudeSessionId: string }
  | { taskId: string; kind: "text"; text: string }
  | { taskId: string; kind: "tool"; name: string }
  | { taskId: string; kind: "done"; claudeSessionId: string; costUsd: number }
  | { taskId: string; kind: "error"; message: string };

export interface McpConnection {
  url: string;
  issue(scope: McpScope): SessionGrant;
}

export interface SessionDependencies {
  queryFn: QueryFn;
  mcp: () => McpConnection;
  emit: (event: SessionEvent) => void;
  claudeExecutable?: string;
}

export const SESSION_INSTRUCTIONS = [
  "You are working on one task from the user's 4cus planner. The task context is in the first message.",
  "Use the fourcus MCP tools to read related work and sources.",
  "When you learn something that changes the plan, call propose_next_action so the user can accept it in the app. Do not assume it is accepted.",
  "When you find new work, call propose_task with the situation, why it matters, done when, and next action filled in.",
  "Write clearly and keep answers short.",
].join("\n");

export class SessionBusyError extends Error {
  constructor(taskId: string) {
    super(`A session is already running for task ${taskId}`);
    this.name = "SessionBusyError";
  }
}

/**
 * Runs Claude conversations on tasks through the Agent SDK.
 * A task has at most one running turn, and a stored Claude session id lets the next turn resume it.
 */
export class SessionManager {
  private readonly running = new Map<string, AbortController>();
  private readonly deps: SessionDependencies;

  constructor(deps: SessionDependencies) {
    this.deps = deps;
  }

  isRunning(taskId: string): boolean {
    return this.running.has(taskId);
  }

  /** Aborts the running turn for a task, if any. */
  stop(taskId: string): boolean {
    const controller = this.running.get(taskId);
    if (!controller) return false;
    controller.abort();
    return true;
  }

  /** Aborts every running turn. */
  stopAll(): void {
    for (const controller of this.running.values()) controller.abort();
  }

  /** Runs one turn to its end and reports progress as events. */
  async send(request: SessionRequest): Promise<void> {
    if (this.running.has(request.taskId)) throw new SessionBusyError(request.taskId);
    const controller = new AbortController();
    this.running.set(request.taskId, controller);
    const { emit } = this.deps;
    let claudeSessionId = request.resume ?? "";
    const connection = this.deps.mcp();
    const grant = connection.issue({ organizationId: request.organizationId });
    try {
      const stream = this.deps.queryFn({ prompt: request.prompt, options: this.buildOptions(request, controller, connection.url, grant.token) });
      for await (const message of stream) {
        if (message.type === "system" && message.subtype === "init") {
          claudeSessionId = message.session_id;
          emit({ taskId: request.taskId, kind: "started", claudeSessionId });
        } else if (message.type === "assistant" && message.parent_tool_use_id === null) {
          for (const block of message.message.content) {
            if (block.type === "text" && block.text.trim().length > 0) {
              emit({ taskId: request.taskId, kind: "text", text: block.text });
            } else if (block.type === "tool_use") {
              emit({ taskId: request.taskId, kind: "tool", name: block.name });
            }
          }
        } else if (message.type === "result") {
          claudeSessionId = message.session_id;
          if (message.is_error) {
            const detail = message.subtype === "success" ? message.result : message.errors.join("; ");
            emit({ taskId: request.taskId, kind: "error", message: detail || "The session ended with an error" });
          } else {
            emit({ taskId: request.taskId, kind: "done", claudeSessionId, costUsd: message.total_cost_usd });
          }
        }
      }
    } catch (error) {
      if (controller.signal.aborted) {
        emit({ taskId: request.taskId, kind: "error", message: "The session was stopped" });
      } else {
        emit({ taskId: request.taskId, kind: "error", message: error instanceof Error ? error.message : String(error) });
      }
    } finally {
      grant.release();
      this.running.delete(request.taskId);
    }
  }

  private buildOptions(request: SessionRequest, controller: AbortController, url: string, token: string): Options {
    const options: Options = {
      mcpServersDelivery: "initialize",
      cwd: request.cwd,
      abortController: controller,
      permissionMode: "acceptEdits",
      allowedTools: [`mcp__${MCP_SERVER_NAME}`],
      mcpServers: { [MCP_SERVER_NAME]: { type: "http", url, headers: { Authorization: `Bearer ${token}` } } },
      systemPrompt: { type: "preset", preset: "claude_code", append: SESSION_INSTRUCTIONS },
    };
    if (request.resume) options.resume = request.resume;
    if (request.model) options.model = request.model;
    if (this.deps.claudeExecutable) options.pathToClaudeCodeExecutable = this.deps.claudeExecutable;
    return options;
  }
}
