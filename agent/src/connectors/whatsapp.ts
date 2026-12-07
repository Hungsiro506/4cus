import makeWASocket, { type AuthenticationState, DisconnectReason } from "@whiskeysockets/baileys";
import type { Bridge } from "../bridge.js";
import type { ThreadMessage } from "../review-types.js";
import {
  type Connector,
  type ConnectorState,
  type ConnectorStatus,
  type TagProcessor,
  type TaggedMessage,
  type WatchConfig,
  type WatchMapping,
  enabledMappings,
} from "../watch-core.js";
import { type BridgeAuthState, loadBridgeAuthState } from "./whatsapp-auth.js";

export interface WaContextInfo {
  mentionedJid?: string[] | null;
}

export interface WaMessageLike {
  key: {
    remoteJid?: string | null;
    remoteJidAlt?: string | null;
    id?: string | null;
    fromMe?: boolean | null;
    participant?: string | null;
  };
  pushName?: string | null;
  messageTimestamp?: number | { toNumber(): number } | null;
  message?: WaContent | null;
}

interface WaWrapper {
  message?: WaContent | null;
}

export interface WaContent {
  conversation?: string | null;
  extendedTextMessage?: { text?: string | null; contextInfo?: WaContextInfo | null } | null;
  imageMessage?: { caption?: string | null; contextInfo?: WaContextInfo | null } | null;
  videoMessage?: { caption?: string | null; contextInfo?: WaContextInfo | null } | null;
  documentMessage?: { caption?: string | null; contextInfo?: WaContextInfo | null } | null;
  ephemeralMessage?: WaWrapper | null;
  viewOnceMessage?: WaWrapper | null;
  viewOnceMessageV2?: WaWrapper | null;
  documentWithCaptionMessage?: WaWrapper | null;
  editedMessage?: WaWrapper | null;
}

export interface ParsedWaMessage {
  chatJids: string[];
  id: string;
  fromMe: boolean;
  senderName: string;
  text: string;
  mentioned: string[];
  time: Date;
}

export interface WaSocketLike {
  ev: { on(event: string, handler: (data: never) => void): void };
  user?: { id: string; lid?: string } | undefined;
  end(error: Error | undefined): void;
  groupFetchAllParticipating(): Promise<Record<string, { id: string; subject: string }>>;
}

export interface WaSocketOptions {
  auth: AuthenticationState;
  shouldIgnoreJid: (jid: string) => boolean;
}

export type WaSocketFactory = (options: WaSocketOptions) => WaSocketLike;

const BUFFER_SIZE = 30;
const RECONNECT_DELAY_MS = 5000;
const TAG_RETRY_DELAY_MS = 60_000;
const MAX_PENDING_TAGS = 50;

/** Strips the device part so two forms of the same account compare equal. */
export function normalizeJid(jid: string): string {
  const [user = "", server = ""] = jid.split("@");
  return `${user.split(":")[0] ?? ""}@${server}`;
}

export function jidUser(jid: string | undefined | null): string {
  if (!jid) return "";
  return (jid.split("@")[0] ?? "").split(":")[0] ?? "";
}

const MAX_UNWRAP_DEPTH = 4;

function unwrapContent(content: WaContent | null | undefined): WaContent | undefined {
  let current = content ?? undefined;
  for (let depth = 0; depth < MAX_UNWRAP_DEPTH && current; depth += 1) {
    const inner =
      current.ephemeralMessage?.message ??
      current.viewOnceMessage?.message ??
      current.viewOnceMessageV2?.message ??
      current.documentWithCaptionMessage?.message ??
      current.editedMessage?.message;
    if (!inner) break;
    current = inner;
  }
  return current;
}

function timestampSeconds(value: WaMessageLike["messageTimestamp"]): number {
  if (typeof value === "number") return value;
  if (value && typeof value === "object") return value.toNumber();
  return Math.floor(Date.now() / 1000);
}

/** Reads the parts of a WhatsApp message the watcher needs, or nothing when it carries no text. */
export function parseWaMessage(message: WaMessageLike): ParsedWaMessage | undefined {
  const id = message.key.id;
  const remote = message.key.remoteJid;
  if (!id || !remote) return undefined;
  const body = unwrapContent(message.message);
  const extended = body?.extendedTextMessage;
  const text =
    body?.conversation ??
    extended?.text ??
    body?.imageMessage?.caption ??
    body?.videoMessage?.caption ??
    body?.documentMessage?.caption ??
    "";
  if (text.trim().length === 0) return undefined;
  const context =
    extended?.contextInfo ??
    body?.imageMessage?.contextInfo ??
    body?.videoMessage?.contextInfo ??
    body?.documentMessage?.contextInfo;
  const chatJids = [remote, message.key.remoteJidAlt].filter((jid): jid is string => Boolean(jid)).map(normalizeJid);
  return {
    chatJids,
    id,
    fromMe: Boolean(message.key.fromMe),
    senderName: message.pushName ?? jidUser(message.key.participant ?? remote),
    text: text.trim(),
    mentioned: context?.mentionedJid ?? [],
    time: new Date(timestampSeconds(message.messageTimestamp) * 1000),
  };
}

/**
 * True when the message is addressed to the user: a mention in a group, or any inbound message in a listed direct chat.
 * A group chat id never counts as direct, whatever the mapping says.
 */
export function isWaTag(message: ParsedWaMessage, kind: WatchMapping["kind"], ownJids: Array<string | undefined>): boolean {
  if (message.fromMe) return false;
  if (kind === "direct" && !message.chatJids.some((jid) => jid.endsWith("@g.us"))) return true;
  const own = new Set(ownJids.map((jid) => jidUser(jid)).filter((user) => user.length > 0));
  return message.mentioned.some((jid) => own.has(jidUser(jid)));
}

type BaileysLogger = NonNullable<Parameters<typeof makeWASocket>[0]["logger"]>;

const silentLogger: BaileysLogger = {
  level: "silent",
  child: () => silentLogger,
  trace: () => undefined,
  debug: () => undefined,
  info: () => undefined,
  warn: () => undefined,
  error: () => undefined,
};

/** Opens a linked-device session. The group filter keeps messages from unlisted groups from being decrypted at all. */
export function createBaileysSocket(options: WaSocketOptions): WaSocketLike {
  const socket = makeWASocket({
    auth: options.auth,
    logger: silentLogger,
    browser: ["4cus", "Desktop", "1.0.0"],
    markOnlineOnConnect: false,
    syncFullHistory: false,
    generateHighQualityLinkPreview: false,
    shouldIgnoreJid: options.shouldIgnoreJid,
  });
  return {
    ev: { on: (event, handler) => socket.ev.on(event as "creds.update", handler as never) },
    get user() {
      return socket.user as WaSocketLike["user"];
    },
    end: (error) => socket.end(error),
    groupFetchAllParticipating: () => socket.groupFetchAllParticipating(),
  };
}

interface ConnectionUpdate {
  connection?: "open" | "close" | "connecting";
  qr?: string;
  lastDisconnect?: { error?: { output?: { statusCode?: number } } };
}

interface UpsertEvent {
  type: string;
  messages: WaMessageLike[];
}

/**
 * Listens to the linked WhatsApp account and reports messages in listed chats that are addressed to the user.
 * It only receives. Nothing here can send, and the login stays in the app's Keychain.
 */
export class WhatsAppConnector implements Connector {
  readonly name = "whatsapp" as const;
  private config: WatchConfig | undefined;
  private readonly bridge: Bridge;
  private readonly processor: TagProcessor;
  private readonly factory: WaSocketFactory;
  private socket: WaSocketLike | undefined;
  private auth: BridgeAuthState | undefined;
  private state: ConnectorState = "off";
  private detail: string | undefined;
  private qr: string | undefined;
  private stopped = true;
  private generation = 0;
  private reconnect: NodeJS.Timeout | undefined;
  private readonly buffers = new Map<string, ThreadMessage[]>();
  private readonly pendingTags = new Map<string, TaggedMessage>();
  private retryTimer: NodeJS.Timeout | undefined;
  private readonly retryDelayMs: number;
  private readonly onStatus: (() => void) | undefined;

  constructor(deps: { bridge: Bridge; processor: TagProcessor; factory?: WaSocketFactory; onStatus?: () => void; retryDelayMs?: number }) {
    this.bridge = deps.bridge;
    this.processor = deps.processor;
    this.factory = deps.factory ?? createBaileysSocket;
    this.onStatus = deps.onStatus;
    this.retryDelayMs = deps.retryDelayMs ?? TAG_RETRY_DELAY_MS;
  }

  async start(config: WatchConfig): Promise<void> {
    this.config = config;
    this.stopped = false;
    this.generation += 1;
    await this.connect(this.generation);
  }

  async update(config: WatchConfig): Promise<void> {
    this.config = config;
  }

  async stop(): Promise<void> {
    this.stopped = true;
    this.generation += 1;
    if (this.reconnect) clearTimeout(this.reconnect);
    this.reconnect = undefined;
    if (this.retryTimer) clearTimeout(this.retryTimer);
    this.retryTimer = undefined;
    this.pendingTags.clear();
    this.socket?.end(undefined);
    this.socket = undefined;
    const auth = this.auth;
    this.auth = undefined;
    await auth?.flush().catch(() => undefined);
    this.state = "off";
    this.detail = undefined;
    this.qr = undefined;
    this.buffers.clear();
  }

  status(): ConnectorStatus {
    return { name: this.name, state: this.state, detail: this.detail, qr: this.qr };
  }

  /** Lists the groups the account belongs to. Direct chats are added by phone number. */
  async listGroups(): Promise<Array<{ id: string; name: string }>> {
    if (!this.socket || this.state !== "running") return [];
    const groups = await this.socket.groupFetchAllParticipating();
    return Object.values(groups).map((group) => ({ id: group.id, name: group.subject }));
  }

  private changed(state: ConnectorState, detail?: string, qr?: string): void {
    this.state = state;
    this.detail = detail;
    this.qr = qr;
    this.onStatus?.();
  }

  private mappings(): WatchMapping[] {
    return this.config ? enabledMappings(this.config, "whatsapp") : [];
  }

  private isListedGroup(jid: string): boolean {
    const wanted = normalizeJid(jid);
    return this.mappings().some((mapping) => normalizeJid(mapping.conversationId) === wanted);
  }

  private async connect(generation: number): Promise<void> {
    this.changed("starting");
    const previous = this.auth;
    this.socket?.end(undefined);
    this.socket = undefined;
    await previous?.flush().catch(() => undefined);
    const auth = await loadBridgeAuthState(this.bridge);
    if (this.stopped || generation !== this.generation) return;
    this.auth = auth;
    const socket = this.factory({
      auth: auth.state,
      shouldIgnoreJid: (jid) => jid.endsWith("@g.us") && !this.isListedGroup(jid),
    });
    this.socket = socket;
    const current = (): boolean => this.socket === socket && !this.stopped;

    socket.ev.on("creds.update", ((update: Record<string, unknown>) => {
      if (!current()) return;
      Object.assign(auth.state.creds, update);
      void auth.persist();
    }) as never);

    socket.ev.on("connection.update", ((update: ConnectionUpdate) => {
      if (!current()) return;
      this.onConnection(update, generation).catch((error: unknown) => this.fail(error));
    }) as never);

    socket.ev.on("messages.upsert", ((event: UpsertEvent) => {
      if (!current()) return;
      this.onUpsert(event).catch((error: unknown) => this.fail(error));
    }) as never);
  }

  private fail(error: unknown): void {
    process.stderr.write(`whatsapp: ${error instanceof Error ? error.message : String(error)}\n`);
  }

  private async onConnection(update: ConnectionUpdate, generation: number): Promise<void> {
    if (update.qr) {
      this.changed("needs-login", "Scan the code in WhatsApp under Linked devices", update.qr);
      return;
    }
    if (update.connection === "open") {
      this.changed("running");
      return;
    }
    if (update.connection !== "close" || this.stopped) return;

    const code = update.lastDisconnect?.error?.output?.statusCode;
    if (code === DisconnectReason.loggedOut) {
      await this.auth?.clear();
      this.changed("needs-login", "The linked device was removed. Link it again");
      this.scheduleReconnect(0, generation);
      return;
    }
    this.changed("starting", "Reconnecting");
    this.scheduleReconnect(code === DisconnectReason.restartRequired ? 0 : RECONNECT_DELAY_MS, generation);
  }

  private scheduleReconnect(delay: number, generation: number): void {
    if (this.stopped || generation !== this.generation) return;
    if (this.reconnect) clearTimeout(this.reconnect);
    this.reconnect = setTimeout(() => {
      this.reconnect = undefined;
      if (this.stopped || generation !== this.generation) return;
      this.connect(generation).catch((error: unknown) => {
        this.changed("error", error instanceof Error ? error.message : String(error));
        this.scheduleReconnect(RECONNECT_DELAY_MS, generation);
      });
    }, delay);
    this.reconnect.unref();
  }

  /** Handles a batch of incoming messages. Only live messages in listed chats are looked at. */
  async onUpsert(event: UpsertEvent): Promise<void> {
    if (event.type !== "notify") return;
    const own = [this.socket?.user?.id, this.socket?.user?.lid];
    for (const raw of event.messages) {
      const parsed = parseWaMessage(raw);
      if (!parsed) continue;
      const mapping = this.mappings().find((candidate) => parsed.chatJids.includes(normalizeJid(candidate.conversationId)));
      if (!mapping) continue;

      const buffer = this.buffers.get(mapping.id) ?? [];
      const before = [...buffer];
      buffer.push({
        id: parsed.id,
        author: parsed.fromMe ? "me" : parsed.senderName,
        text: parsed.text,
        time: parsed.time.toISOString(),
      });
      while (buffer.length > BUFFER_SIZE) buffer.shift();
      this.buffers.set(mapping.id, buffer);

      if (!isWaTag(parsed, mapping.kind, own)) continue;
      const tag: TaggedMessage = {
        mapping,
        messageId: parsed.id,
        author: parsed.senderName,
        text: parsed.text,
        time: parsed.time.toISOString(),
        surrounding: before.slice(-10),
      };
      await this.settle(tag);
    }
  }

  /** WhatsApp delivers a message once, so a tag that failed is kept and tried again until it succeeds or is given up. */
  private async settle(tag: TaggedMessage): Promise<void> {
    const outcome = await this.processor.processTag(tag);
    const key = `${tag.mapping.id}:${tag.messageId}`;
    if (outcome !== "failed") {
      this.pendingTags.delete(key);
      return;
    }
    if (this.pendingTags.size >= MAX_PENDING_TAGS && !this.pendingTags.has(key)) {
      const oldest = this.pendingTags.keys().next().value;
      if (oldest !== undefined) this.pendingTags.delete(oldest);
    }
    this.pendingTags.set(key, tag);
    this.scheduleTagRetry();
  }

  private scheduleTagRetry(): void {
    if (this.retryTimer || this.stopped || this.pendingTags.size === 0) return;
    this.retryTimer = setTimeout(() => {
      this.retryTimer = undefined;
      void this.retryTags().catch((error: unknown) => this.fail(error));
    }, this.retryDelayMs);
    this.retryTimer.unref();
  }

  private async retryTags(): Promise<void> {
    for (const tag of [...this.pendingTags.values()]) {
      if (this.stopped) return;
      await this.settle(tag);
    }
    this.scheduleTagRetry();
  }
}
