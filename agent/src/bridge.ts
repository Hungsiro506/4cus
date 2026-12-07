import { createInterface } from "node:readline";
import type { Readable, Writable } from "node:stream";

export interface Bridge {
  request<T = unknown>(method: string, params?: unknown): Promise<T>;
}

type RequestHandler = (params: unknown) => Promise<unknown> | unknown;
type NotificationHandler = (params: unknown) => void;

interface Pending {
  resolve(value: unknown): void;
  reject(error: Error): void;
  timer: NodeJS.Timeout;
}

export class BridgeError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "BridgeError";
  }
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

/**
 * One end of a newline-delimited JSON channel.
 * Each line is a request, a response, or a notification, and both ends may send requests.
 */
export class NdjsonPeer implements Bridge {
  private readonly output: Writable;
  private readonly input: Readable;
  private readonly pending = new Map<number, Pending>();
  private readonly handlers = new Map<string, RequestHandler>();
  private readonly notifications = new Map<string, NotificationHandler>();
  private nextId = 1;
  private closed = false;
  private readonly requestTimeoutMs: number;

  constructor(input: Readable, output: Writable, requestTimeoutMs = 30_000) {
    this.input = input;
    this.output = output;
    this.requestTimeoutMs = requestTimeoutMs;
  }

  /** Registers the function that answers requests with this method name. */
  handle(method: string, handler: RequestHandler): void {
    this.handlers.set(method, handler);
  }

  /** Registers the function that receives notifications with this method name. */
  onNotification(method: string, handler: NotificationHandler): void {
    this.notifications.set(method, handler);
  }

  /** Begins reading lines from the input. */
  start(): void {
    this.output.on("error", () => this.close());
    const lines = createInterface({ input: this.input });
    lines.on("line", (line) => this.receive(line));
    lines.on("close", () => this.close());
  }

  /** Sends a request and waits for its response. */
  request<T = unknown>(method: string, params?: unknown): Promise<T> {
    if (this.closed) return Promise.reject(new BridgeError("The bridge is closed"));
    const id = this.nextId;
    this.nextId += 1;
    return new Promise<T>((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new BridgeError(`Request ${method} timed out`));
      }, this.requestTimeoutMs);
      this.pending.set(id, { resolve: (value) => resolve(value as T), reject, timer });
      this.write({ id, method, params });
    });
  }

  /** Sends a message that expects no response. */
  notify(method: string, params?: unknown): void {
    if (this.closed) return;
    this.write({ method, params });
  }

  /** Fails every waiting request and stops sending. */
  close(): void {
    if (this.closed) return;
    this.closed = true;
    for (const [id, pending] of this.pending) {
      clearTimeout(pending.timer);
      pending.reject(new BridgeError("The bridge closed before a response arrived"));
      this.pending.delete(id);
    }
  }

  private write(message: Record<string, unknown>): void {
    if (this.closed) return;
    this.output.write(`${JSON.stringify(message)}\n`);
  }

  private receive(line: string): void {
    if (line.trim().length === 0) return;
    let message: unknown;
    try {
      message = JSON.parse(line);
    } catch {
      return;
    }
    if (!isRecord(message)) return;

    const id = typeof message.id === "number" ? message.id : undefined;
    const method = typeof message.method === "string" ? message.method : undefined;

    if (method === undefined && id !== undefined) {
      this.resolve(id, message);
      return;
    }
    if (method !== undefined && id !== undefined) {
      void this.answer(id, method, message.params);
      return;
    }
    if (method !== undefined) {
      this.notifications.get(method)?.(message.params);
    }
  }

  private resolve(id: number, message: Record<string, unknown>): void {
    const pending = this.pending.get(id);
    if (!pending) return;
    this.pending.delete(id);
    clearTimeout(pending.timer);
    if (isRecord(message.error)) {
      const text = typeof message.error.message === "string" ? message.error.message : "Request failed";
      pending.reject(new BridgeError(text));
      return;
    }
    pending.resolve(message.result);
  }

  private async answer(id: number, method: string, params: unknown): Promise<void> {
    const handler = this.handlers.get(method);
    if (!handler) {
      this.write({ id, error: { message: `Unknown method ${method}` } });
      return;
    }
    try {
      const result = await handler(params);
      this.write({ id, result: result ?? null });
    } catch (error) {
      const text = error instanceof Error ? error.message : String(error);
      this.write({ id, error: { message: text } });
    }
  }
}
