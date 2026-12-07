import { query } from "@anthropic-ai/claude-agent-sdk";
import { Console } from "node:console";
import { pathToFileURL } from "node:url";
import type { Readable, Writable } from "node:stream";
import { z } from "zod";
import { NdjsonPeer } from "./bridge.js";
import { type McpEndpoint, startMcpHttp } from "./mcp.js";
import { type QueryFn, type SessionEvent, SessionManager } from "./sessions.js";
import { WatchService, type WatchServiceOptions } from "./watch-service.js";

export const HELPER_VERSION = "0.1.0";

export interface HelperOptions {
  input: Readable;
  output: Writable;
  queryFn: QueryFn;
  tokenFile?: string;
  claudeExecutable?: string;
  watch?: Omit<WatchServiceOptions, "peer">;
  exit?: () => void;
  shutdownTimeoutMs?: number;
}

export interface Helper {
  peer: NdjsonPeer;
  mcp: McpEndpoint;
  sessions: SessionManager;
  watch: WatchService;
  shutdown(): Promise<void>;
}

const sessionRequestSchema = z.object({
  taskId: z.string().min(1),
  prompt: z.string().min(1),
  cwd: z.string().min(1),
  resume: z.string().optional(),
  organizationId: z.string().min(1),
  model: z.string().optional(),
});

const stopSchema = z.object({ taskId: z.string().min(1) });

/**
 * Wires the bridge, the MCP endpoint, and the session manager together.
 * The app is the only writer of work data, so everything here reads and proposes through the bridge.
 */
export async function createHelper(options: HelperOptions): Promise<Helper> {
  const peer = new NdjsonPeer(options.input, options.output);
  const mcp = await startMcpHttp({ bridge: peer, tokenFile: options.tokenFile });

  const sessions = new SessionManager({
    queryFn: options.queryFn,
    mcp: () => ({ url: mcp.url, issue: (scope) => mcp.issueSession(scope) }),
    emit: (event: SessionEvent) => peer.notify("session.event", event),
    claudeExecutable: options.claudeExecutable,
  });

  const watch = new WatchService({ peer, ...options.watch });
  watch.register();

  peer.handle("helper.hello", () => ({ version: HELPER_VERSION, mcpUrl: mcp.url }));

  peer.handle("session.send", (params) => {
    const request = sessionRequestSchema.parse(params);
    if (sessions.isRunning(request.taskId)) {
      throw new Error("A session is already running for this task");
    }
    void sessions.send(request);
    return { accepted: true };
  });

  peer.handle("session.stop", (params) => {
    const { taskId } = stopSchema.parse(params);
    return { stopped: sessions.stop(taskId) };
  });

  const exitHelper = options.exit ?? (() => options.output.write("", () => process.exit(0)));
  let exited = false;
  const exit = (): void => {
    if (exited) return;
    exited = true;
    exitHelper();
  };
  const limit = options.shutdownTimeoutMs ?? 5000;
  let shuttingDown: Promise<void> | undefined;

  const shutdown = (): Promise<void> => {
    shuttingDown ??= (async () => {
      const work = (async () => {
        sessions.stopAll();
        await watch.stop();
        peer.close();
        await mcp.close();
      })();
      const timeout = new Promise<void>((resolve) => setTimeout(resolve, limit).unref());
      await Promise.race([work.catch(() => undefined), timeout]);
      peer.close();
    })();
    return shuttingDown;
  };

  peer.handle("helper.shutdown", () => {
    setImmediate(() => void shutdown().then(exit));
    return { ok: true };
  });

  peer.start();
  peer.notify("helper.ready", { version: HELPER_VERSION, mcpUrl: mcp.url });

  options.input.on("end", () => void shutdown().then(exit));

  return { peer, mcp, sessions, watch, shutdown };
}

function argumentValue(name: string): string | undefined {
  const index = process.argv.indexOf(name);
  return index >= 0 ? process.argv[index + 1] : undefined;
}

async function main(): Promise<void> {
  globalThis.console = new Console({ stdout: process.stderr, stderr: process.stderr });
  await createHelper({
    input: process.stdin,
    output: process.stdout,
    queryFn: query as QueryFn,
    tokenFile: argumentValue("--token-file"),
    claudeExecutable: argumentValue("--claude"),
  });
}

const entry = process.argv[1];
if (entry && import.meta.url === pathToFileURL(entry).href) {
  main().catch((error: unknown) => {
    process.stderr.write(`${error instanceof Error ? error.message : String(error)}\n`);
    process.exit(1);
  });
}
