import { createHash, randomBytes, timingSafeEqual } from "node:crypto";
import { chmod, rm, writeFile } from "node:fs/promises";
import { type IncomingMessage, type Server, type ServerResponse, createServer } from "node:http";
import type { AddressInfo } from "node:net";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StreamableHTTPServerTransport } from "@modelcontextprotocol/sdk/server/streamableHttp.js";
import { z } from "zod";
import type { Bridge } from "./bridge.js";

export interface McpScope {
  organizationId?: string;
  mappingId?: string;
}

export const SCOPE_ORGANIZATION_HEADER = "x-fourcus-organization";
export const SCOPE_MAPPING_HEADER = "x-fourcus-mapping";
export const MCP_SERVER_NAME = "fourcus";

const MAX_BODY_BYTES = 256 * 1024;

const sourceProvider = z.enum(["slack", "teams", "whatsapp", "planner", "paste"]);

const sourceShape = {
  provider: sourceProvider,
  account: z.string().default(""),
  thread: z.string().default(""),
  quote: z.string().default(""),
  link: z.string().optional(),
};

const proposalShape = {
  title: z.string().min(1).describe("Under 80 characters, starting with a verb"),
  organizationId: z.string().optional().describe("Organization the work belongs to"),
  projectId: z.string().optional().describe("Project the work belongs to"),
  summary: z.string().min(1).describe("Two sentences a busy reader can act on"),
  situation: z.string().min(1).describe("What is going on"),
  whyItMatters: z.string().min(1).describe("The consequence of doing or not doing it"),
  doneWhen: z.string().min(1).describe("An observable finish condition"),
  nextAction: z.string().min(1).describe("One concrete first step"),
  openQuestions: z.array(z.string()).default([]),
  blockingQuestion: z.string().optional().describe("The one missing fact that stops all progress"),
  priority: z.number().int().min(1).max(4).default(3),
  estimateMinutes: z.number().int().positive().optional(),
  sources: z.array(z.object(sourceShape)).default([]),
};

const nextActionShape = {
  taskId: z.string().min(1),
  summary: z.string().min(1),
  nextAction: z.string().min(1),
  openQuestions: z.array(z.string()).default([]),
  blockingQuestion: z.string().optional(),
  situation: z.string().optional(),
  whyItMatters: z.string().optional(),
  doneWhen: z.string().optional(),
};

function textResult(value: unknown) {
  return { content: [{ type: "text" as const, text: JSON.stringify(value, null, 2) }] };
}

function errorResult(error: unknown) {
  const message = error instanceof Error ? error.message : String(error);
  return { isError: true, content: [{ type: "text" as const, text: message }] };
}

/**
 * Builds the MCP server whose tools read work through the bridge.
 * Every call carries the scope so the app can limit what comes back.
 */
export function createMcpServer(bridge: Bridge, scope: McpScope): McpServer {
  const server = new McpServer({ name: MCP_SERVER_NAME, version: "0.1.0" });

  const call = async (method: string, params: Record<string, unknown>) => {
    try {
      return textResult(await bridge.request(method, { ...params, scope }));
    } catch (error) {
      return errorResult(error);
    }
  };

  server.registerTool(
    "list_work",
    {
      description: "List organizations, projects, and open tasks. A scoped call returns that organization plus Personal.",
      inputSchema: { includeDone: z.boolean().default(false) },
    },
    (args) => call("work.list", args),
  );

  server.registerTool(
    "get_task",
    {
      description: "Read one task with its context, sources, and recent sessions.",
      inputSchema: { taskId: z.string().min(1) },
    },
    (args) => call("task.get", args),
  );

  server.registerTool(
    "list_sessions",
    {
      description: "List Claude sessions, optionally for one task.",
      inputSchema: { taskId: z.string().optional() },
    },
    (args) => call("sessions.list", args),
  );

  server.registerTool(
    "propose_task",
    {
      description:
        "Propose new work as a review card. The user accepts or dismisses it in the app. Situation, why it matters, done when, and next action are required.",
      inputSchema: proposalShape,
    },
    (args) => call("task.propose", args),
  );

  server.registerTool(
    "propose_next_action",
    {
      description: "Propose the next step for an existing task as a review card. The user accepts or dismisses it in the app.",
      inputSchema: nextActionShape,
    },
    (args) => call("task.proposeNext", args),
  );

  server.registerTool(
    "attach_source",
    {
      description: "Attach a message or link to a task as a source.",
      inputSchema: { taskId: z.string().min(1), ...sourceShape },
    },
    (args) => call("source.attach", args),
  );

  return server;
}

export interface SessionGrant {
  token: string;
  release(): void;
}

export interface McpEndpoint {
  host: string;
  port: number;
  token: string;
  url: string;
  issueSession(scope: McpScope): SessionGrant;
  close(): Promise<void>;
}

export interface McpHttpOptions {
  bridge: Bridge;
  tokenFile?: string;
  token?: string;
}

function headerValue(req: IncomingMessage, name: string): string | undefined {
  const value = req.headers[name];
  if (Array.isArray(value)) return value[0];
  return value;
}

function bearer(presented: string | undefined): string | undefined {
  if (!presented) return undefined;
  return /^Bearer (.+)$/.exec(presented)?.[1];
}

function tokenMatches(presented: string | undefined, expected: string): boolean {
  const candidate = Buffer.from(bearer(presented) ?? "");
  const wanted = Buffer.from(expected);
  return candidate.length === wanted.length && timingSafeEqual(candidate, wanted);
}

function digest(token: string): string {
  return createHash("sha256").update(token).digest("hex");
}

function readBody(req: IncomingMessage): Promise<unknown> {
  return new Promise((resolve, reject) => {
    const chunks: Buffer[] = [];
    let size = 0;
    req.on("data", (chunk: Buffer) => {
      size += chunk.length;
      if (size > MAX_BODY_BYTES) {
        reject(new Error("Request body too large"));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on("end", () => {
      try {
        resolve(JSON.parse(Buffer.concat(chunks).toString("utf8")));
      } catch {
        reject(new Error("Request body is not JSON"));
      }
    });
    req.on("error", reject);
  });
}

function reply(res: ServerResponse, status: number, message: string): void {
  res.writeHead(status, { "content-type": "application/json" });
  res.end(JSON.stringify({ error: message }));
}

/**
 * Serves the MCP tools over streamable HTTP on loopback only.
 * Requests need the bearer token, and a token file readable only by the user is written when a path is given.
 */
export async function startMcpHttp(options: McpHttpOptions): Promise<McpEndpoint> {
  const host = "127.0.0.1";
  const token = options.token ?? randomBytes(32).toString("hex");
  const grants = new Map<string, McpScope>();

  const server: Server = createServer((req, res) => {
    void handle(req, res);
  });

  const handle = async (req: IncomingMessage, res: ServerResponse): Promise<void> => {
    const port = (server.address() as AddressInfo).port;
    const allowedHosts = new Set([`${host}:${port}`, `localhost:${port}`]);
    const presentedHost = headerValue(req, "host");
    if (!presentedHost || !allowedHosts.has(presentedHost)) {
      reply(res, 403, "Host not allowed");
      return;
    }
    const presented = headerValue(req, "authorization");
    const granted = grants.get(digest(bearer(presented) ?? ""));
    if (!granted && !tokenMatches(presented, token)) {
      reply(res, 401, "Unauthorized");
      return;
    }
    if (req.url !== "/mcp") {
      reply(res, 404, "Not found");
      return;
    }
    if (req.method !== "POST") {
      reply(res, 405, "Method not allowed");
      return;
    }
    let body: unknown;
    try {
      body = await readBody(req);
    } catch (error) {
      reply(res, 400, error instanceof Error ? error.message : "Bad request");
      return;
    }
    const scope: McpScope = granted ?? {
      organizationId: headerValue(req, SCOPE_ORGANIZATION_HEADER),
      mappingId: headerValue(req, SCOPE_MAPPING_HEADER),
    };
    const mcp = createMcpServer(options.bridge, scope);
    const transport = new StreamableHTTPServerTransport({ sessionIdGenerator: undefined, enableJsonResponse: true });
    res.on("close", () => {
      void transport.close();
      void mcp.close();
    });
    try {
      await mcp.connect(transport);
      await transport.handleRequest(req, res, body);
    } catch {
      if (!res.headersSent) reply(res, 500, "Internal error");
    }
  };

  await new Promise<void>((resolve, reject) => {
    server.once("error", reject);
    server.listen(0, host, () => resolve());
  });
  const port = (server.address() as AddressInfo).port;
  const url = `http://${host}:${port}/mcp`;

  if (options.tokenFile) {
    await rm(options.tokenFile, { force: true });
    await writeFile(options.tokenFile, `${JSON.stringify({ url, token })}\n`, { mode: 0o600, flag: "wx" });
    await chmod(options.tokenFile, 0o600);
  }

  return {
    host,
    port,
    token,
    url,
    issueSession: (scope) => {
      const sessionToken = randomBytes(32).toString("hex");
      const key = digest(sessionToken);
      grants.set(key, { ...scope });
      return { token: sessionToken, release: () => void grants.delete(key) };
    },
    close: () =>
      new Promise<void>((resolve) => {
        server.close(() => resolve());
        server.closeAllConnections();
      }),
  };
}
