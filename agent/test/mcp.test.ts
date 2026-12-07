import { chmod, mkdtemp, readFile, rm, stat, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StreamableHTTPClientTransport } from "@modelcontextprotocol/sdk/client/streamableHttp.js";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import type { Bridge } from "../src/bridge.js";
import { type McpEndpoint, SCOPE_MAPPING_HEADER, SCOPE_ORGANIZATION_HEADER, startMcpHttp } from "../src/mcp.js";

interface RecordedCall {
  method: string;
  params: Record<string, unknown>;
}

class FakeBridge implements Bridge {
  readonly calls: RecordedCall[] = [];
  failWith: string | undefined;

  async request<T>(method: string, params?: unknown): Promise<T> {
    this.calls.push({ method, params: params as Record<string, unknown> });
    if (this.failWith) throw new Error(this.failWith);
    return { ok: true, method } as T;
  }
}

let bridge: FakeBridge;
let endpoint: McpEndpoint;
let directory: string;

beforeEach(async () => {
  bridge = new FakeBridge();
  directory = await mkdtemp(join(tmpdir(), "fourcus-mcp-"));
  endpoint = await startMcpHttp({ bridge, tokenFile: join(directory, "helper.json") });
});

afterEach(async () => {
  await endpoint.close();
  await rm(directory, { recursive: true, force: true });
});

async function connect(headers: Record<string, string> = {}): Promise<Client> {
  const transport = new StreamableHTTPClientTransport(new URL(endpoint.url), {
    requestInit: { headers: { Authorization: `Bearer ${endpoint.token}`, ...headers } },
  });
  const client = new Client({ name: "test", version: "0" });
  await client.connect(transport);
  return client;
}

function textOf(result: Awaited<ReturnType<Client["callTool"]>>): string {
  const content = result.content as Array<{ type: string; text: string }>;
  return content[0]?.text ?? "";
}

const completeProposal = {
  title: "Send pricing brief",
  summary: "Dana needs pricing by Friday.",
  situation: "Launch is Monday.",
  whyItMatters: "Sales needs it.",
  doneWhen: "Brief shared.",
  nextAction: "Open the draft.",
};

describe("MCP endpoint", () => {
  it("lists the six tools", async () => {
    const client = await connect();
    const tools = await client.listTools();
    expect(tools.tools.map((tool) => tool.name).sort()).toEqual([
      "attach_source",
      "get_task",
      "list_sessions",
      "list_work",
      "propose_next_action",
      "propose_task",
    ]);
    await client.close();
  });

  it("forwards a call with the organization scope from the header", async () => {
    const client = await connect({ [SCOPE_ORGANIZATION_HEADER]: "org-a" });
    const result = await client.callTool({ name: "list_work", arguments: {} });
    expect(JSON.parse(textOf(result))).toEqual({ ok: true, method: "work.list" });
    expect(bridge.calls[0]).toEqual({ method: "work.list", params: { includeDone: false, scope: { organizationId: "org-a" } } });
    await client.close();
  });

  it("derives the scope of a session token from the grant and ignores spoofed headers", async () => {
    const grant = endpoint.issueSession({ organizationId: "org-a" });
    const transport = new StreamableHTTPClientTransport(new URL(endpoint.url), {
      requestInit: { headers: { Authorization: `Bearer ${grant.token}`, [SCOPE_ORGANIZATION_HEADER]: "org-b", [SCOPE_MAPPING_HEADER]: "map-9" } },
    });
    const client = new Client({ name: "test", version: "0" });
    await client.connect(transport);
    await client.callTool({ name: "list_work", arguments: {} });
    expect(bridge.calls[0]?.params.scope).toEqual({ organizationId: "org-a" });
    await client.close();
  });

  it("refuses a session token once it is released", async () => {
    const grant = endpoint.issueSession({ organizationId: "org-a" });
    grant.release();
    const response = await fetch(endpoint.url, {
      method: "POST",
      body: "{}",
      headers: { "content-type": "application/json", Authorization: `Bearer ${grant.token}` },
    });
    expect(response.status).toBe(401);
  });

  it("replaces a token file that was left readable by others", async () => {
    const file = join(directory, "loose.json");
    await writeFile(file, "old", { mode: 0o644 });
    await chmod(file, 0o644);
    const other = await startMcpHttp({ bridge, tokenFile: file });
    try {
      expect((await stat(file)).mode & 0o777).toBe(0o600);
      expect(JSON.parse(await readFile(file, "utf8")).token).toBe(other.token);
    } finally {
      await other.close();
    }
  });

  it("forwards the mapping scope", async () => {
    const client = await connect({ [SCOPE_MAPPING_HEADER]: "map-1" });
    await client.callTool({ name: "get_task", arguments: { taskId: "t1" } });
    expect(bridge.calls[0]?.params.scope).toEqual({ mappingId: "map-1" });
    await client.close();
  });

  it("rejects a proposal missing the context fields before it reaches the app", async () => {
    const client = await connect();
    const { situation: _situation, ...incomplete } = completeProposal;
    const result = await client.callTool({ name: "propose_task", arguments: incomplete });
    expect(result.isError).toBe(true);
    expect(bridge.calls).toHaveLength(0);
    await client.close();
  });

  it("forwards a complete proposal", async () => {
    const client = await connect();
    const result = await client.callTool({ name: "propose_task", arguments: completeProposal });
    expect(result.isError).toBeFalsy();
    expect(bridge.calls[0]?.method).toBe("task.propose");
    expect(bridge.calls[0]?.params.priority).toBe(3);
    await client.close();
  });

  it("returns bridge failures as tool errors", async () => {
    bridge.failWith = "outside scope";
    const client = await connect();
    const result = await client.callTool({ name: "get_task", arguments: { taskId: "t1" } });
    expect(result.isError).toBe(true);
    expect(textOf(result)).toBe("outside scope");
    await client.close();
  });

  it("refuses requests without the bearer token", async () => {
    const response = await fetch(endpoint.url, { method: "POST", body: "{}", headers: { "content-type": "application/json" } });
    expect(response.status).toBe(401);
    const wrong = await fetch(endpoint.url, {
      method: "POST",
      body: "{}",
      headers: { "content-type": "application/json", Authorization: "Bearer nope" },
    });
    expect(wrong.status).toBe(401);
  });

  it("refuses other paths and methods", async () => {
    const headers = { Authorization: `Bearer ${endpoint.token}` };
    const base = endpoint.url.replace("/mcp", "");
    expect((await fetch(`${base}/other`, { method: "POST", headers, body: "{}" })).status).toBe(404);
    expect((await fetch(endpoint.url, { method: "GET", headers })).status).toBe(405);
  });

  it("writes the token file readable only by the owner", async () => {
    const file = join(directory, "helper.json");
    const info = await stat(file);
    expect(info.mode & 0o777).toBe(0o600);
    const parsed = JSON.parse(await readFile(file, "utf8")) as { url: string; token: string };
    expect(parsed.url).toBe(endpoint.url);
    expect(parsed.token).toBe(endpoint.token);
  });

  it("binds to loopback", () => {
    expect(endpoint.host).toBe("127.0.0.1");
    expect(endpoint.url.startsWith("http://127.0.0.1:")).toBe(true);
  });
});
