import type { ThreadMessage } from "../review-types.js";
import { PollLoop } from "../listeners.js";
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

export interface GraphResponse {
  ok: boolean;
  status: number;
  json(): Promise<unknown>;
}

export type GraphFetch = (url: string, init: { headers: Record<string, string> }) => Promise<GraphResponse>;

export interface TeamsConversation {
  id: string;
  name: string;
  kind: "channel" | "group" | "direct";
}

export interface TeamsDeps {
  processor: TagProcessor;
  getToken: (accountLabel: string) => Promise<string>;
  fetchImpl?: GraphFetch;
  now?: () => number;
}

interface GraphMessage {
  id: string;
  createdDateTime: string;
  lastModifiedDateTime?: string | null;
  messageType?: string;
  from?: { user?: { id?: string; displayName?: string } };
  body?: { contentType?: string; content?: string };
  mentions?: Array<{ mentioned?: { user?: { id?: string } } }>;
  webUrl?: string;
}

export const GRAPH_ROOT = "https://graph.microsoft.com/v1.0";
const PAGE_SIZE = 30;
const REPLY_FETCH_LIMIT = 30;
const MAX_PAGES = 5;
const RECENT_THREADS = 10;
const WINDOW_BEFORE = 10;

class GraphError extends Error {
  readonly status: number;

  constructor(status: number, message: string) {
    super(message);
    this.name = "GraphError";
    this.status = status;
  }
}

function stamp(value: string): number {
  return Date.parse(value);
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null;
}

/** Reduces a Teams message body to plain text. */
export function plainText(body: GraphMessage["body"]): string {
  const content = body?.content ?? "";
  if (body?.contentType !== "html") return content.trim();
  return content
    .replace(/<at[^>]*>(.*?)<\/at>/gi, "@$1")
    .replace(/<br\s*\/?>/gi, "\n")
    .replace(/<\/p>/gi, "\n")
    .replace(/<[^>]+>/g, "")
    .replaceAll("&nbsp;", " ")
    .replaceAll("&amp;", "&")
    .replaceAll("&lt;", "<")
    .replaceAll("&gt;", ">")
    .replaceAll("&quot;", '"')
    .trim();
}

/** True when a message is addressed to the user: a mention that names them, or any inbound message in a one to one chat. */
export function isTeamsTag(message: GraphMessage, userId: string, kind: WatchMapping["kind"]): boolean {
  if (message.messageType && message.messageType !== "message") return false;
  const sender = message.from?.user?.id;
  if (!sender || sender === userId) return false;
  if (kind === "direct") return true;
  return (message.mentions ?? []).some((mention) => mention.mentioned?.user?.id === userId);
}

interface ConversationRef {
  type: "chat" | "channel";
  chatId?: string;
  teamId?: string;
  channelId?: string;
}

/** Reads a mapping's conversation id: `chat:<id>` or `channel:<teamId>:<channelId>`. */
export function parseConversation(conversationId: string): ConversationRef | undefined {
  if (conversationId.startsWith("chat:")) return { type: "chat", chatId: conversationId.slice(5) };
  const parts = conversationId.split(":");
  if (parts[0] === "channel" && parts.length >= 3 && parts[1] && parts[2]) {
    return { type: "channel", teamId: parts[1], channelId: parts.slice(2).join(":") };
  }
  return undefined;
}

/**
 * Reads only the listed Teams chats and channels with delegated Graph access.
 * A tenant that has not granted consent shows an error for those conversations, and pasting the thread still works.
 */
export class TeamsConnector implements Connector {
  readonly name = "teams" as const;
  private config: WatchConfig | undefined;
  private readonly deps: TeamsDeps;
  private readonly fetchImpl: GraphFetch;
  private readonly now: () => number;
  private readonly users = new Map<string, string>();
  private readonly cursors = new Map<string, string>();
  private readonly chatKinds = new Map<string, WatchMapping["kind"]>();
  private state: ConnectorState = "off";
  private detail: string | undefined;
  private readonly loop: PollLoop;

  constructor(deps: TeamsDeps) {
    this.deps = deps;
    this.fetchImpl = deps.fetchImpl ?? ((url, init) => fetch(url, init) as unknown as Promise<GraphResponse>);
    this.now = deps.now ?? (() => Date.now());
    this.loop = new PollLoop(
      () => this.pollOnce(),
      () => (this.config?.pollSeconds ?? 180) * 1000,
    );
  }

  async start(config: WatchConfig): Promise<void> {
    this.config = config;
    this.state = "starting";
    this.syncCursors(config);
    this.loop.start();
  }

  async update(config: WatchConfig): Promise<void> {
    this.config = config;
    this.syncCursors(config);
  }

  async stop(): Promise<void> {
    this.loop.stop();
    this.cursors.clear();
    this.chatKinds.clear();
    this.state = "off";
    this.detail = undefined;
  }

  status(): ConnectorStatus {
    return { name: this.name, state: this.state, detail: this.detail };
  }

  private async get(path: string, token: string): Promise<unknown> {
    const url = path.startsWith("http") ? path : `${GRAPH_ROOT}${path}`;
    const response = await this.fetchImpl(url, { headers: { Authorization: `Bearer ${token}` } });
    if (!response.ok) {
      const hint = response.status === 403 ? "consent for Teams messages is missing" : `Graph answered ${response.status}`;
      throw new GraphError(response.status, hint);
    }
    return response.json();
  }

  private async userId(accountLabel: string, token: string): Promise<string> {
    const cached = this.users.get(accountLabel);
    if (cached) return cached;
    const me = await this.get("/me?$select=id", token);
    const id = isRecord(me) && typeof me.id === "string" ? me.id : "";
    if (!id) throw new GraphError(0, "Could not read the signed-in user");
    this.users.set(accountLabel, id);
    return id;
  }

  private syncCursors(config: WatchConfig): void {
    const active = new Set(enabledMappings(config, "teams").map((mapping) => mapping.id));
    for (const id of [...this.cursors.keys()]) {
      if (!active.has(id)) {
        this.cursors.delete(id);
        this.chatKinds.delete(id);
      }
    }
    for (const id of active) {
      if (!this.cursors.has(id)) this.cursors.set(id, new Date(this.now()).toISOString());
    }
  }

  private async list<T>(path: string, token: string): Promise<T[]> {
    return this.pages<T>(path, token, () => false);
  }

  /** Follows the next page link while the caller wants more, never sending the token anywhere but Graph. */
  private async pages<T>(path: string, token: string, wantsMore: (page: T[]) => boolean): Promise<T[]> {
    const found: T[] = [];
    let next: string | undefined = path;
    for (let page = 0; page < MAX_PAGES && next; page += 1) {
      const payload = await this.get(next, token);
      if (!isRecord(payload) || !Array.isArray(payload.value)) break;
      const items = payload.value as T[];
      found.push(...items);
      const link = payload["@odata.nextLink"];
      next = typeof link === "string" && link.startsWith(`${GRAPH_ROOT}/`) ? link : undefined;
      if (!wantsMore(items)) break;
    }
    return found;
  }

  private async effectiveKind(mapping: WatchMapping, ref: ConversationRef, token: string): Promise<WatchMapping["kind"]> {
    if (mapping.kind !== "direct") return mapping.kind;
    if (ref.type !== "chat") return "channel";
    const known = this.chatKinds.get(mapping.id);
    if (known) return known;
    const chat = await this.get(`/me/chats/${encodeURIComponent(ref.chatId ?? "")}?$select=chatType`, token);
    const kind = isRecord(chat) && chat.chatType === "oneOnOne" ? "direct" : "group";
    this.chatKinds.set(mapping.id, kind);
    return kind;
  }

  /** Lists chats, and the channels of joined teams, for choosing what to listen to. */
  async listConversations(accountLabel: string): Promise<TeamsConversation[]> {
    const token = await this.deps.getToken(accountLabel);
    const me = await this.userId(accountLabel, token);
    const found: TeamsConversation[] = [];

    const chats = await this.list<{
      id: string;
      topic?: string | null;
      chatType?: string;
      members?: Array<{ displayName?: string; userId?: string }>;
    }>("/me/chats?$expand=members&$top=50", token);
    for (const chat of chats) {
      const others = (chat.members ?? []).filter((member) => member.userId !== me).map((member) => member.displayName ?? "");
      const name = chat.topic || others.filter((entry) => entry.length > 0).join(", ") || chat.id;
      found.push({ id: `chat:${chat.id}`, name, kind: chat.chatType === "oneOnOne" ? "direct" : "group" });
    }

    const teams = await this.list<{ id: string; displayName?: string }>("/me/joinedTeams", token);
    for (const team of teams.slice(0, 20)) {
      const channels = await this.list<{ id: string; displayName?: string }>(`/teams/${team.id}/channels`, token);
      for (const channel of channels) {
        found.push({
          id: `channel:${team.id}:${channel.id}`,
          name: `${team.displayName ?? "Team"} / ${channel.displayName ?? channel.id}`,
          kind: "channel",
        });
      }
    }
    return found;
  }

  /** Reads each listed conversation once and files the tags it finds. */
  async pollOnce(): Promise<void> {
    const config = this.config;
    if (!config) return;
    const problems: string[] = [];
    let connected = 0;

    for (const mapping of enabledMappings(config, "teams")) {
      try {
        await this.pollConversation(mapping);
        connected += 1;
      } catch (error) {
        problems.push(`${mapping.conversationName}: ${error instanceof Error ? error.message : String(error)}`);
      }
    }

    if (problems.length > 0 && connected === 0) {
      this.state = "error";
      this.detail = problems[0];
    } else {
      this.state = "running";
      this.detail = problems.length > 0 ? problems[0] : undefined;
    }
  }

  private toThread(message: GraphMessage, userId: string): ThreadMessage {
    const sender = message.from?.user;
    return {
      id: message.id,
      author: sender?.id === userId ? "me" : (sender?.displayName ?? "unknown"),
      text: plainText(message.body),
      time: message.createdDateTime,
    };
  }

  private async pollConversation(mapping: WatchMapping): Promise<void> {
    const ref = parseConversation(mapping.conversationId);
    if (!ref) throw new GraphError(0, "The conversation id is not a chat or channel");
    const token = await this.deps.getToken(mapping.accountLabel);
    const userId = await this.userId(mapping.accountLabel, token);
    const since = this.cursors.get(mapping.id) ?? new Date(this.now()).toISOString();
    const kind = await this.effectiveKind(mapping, ref, token);

    const base =
      ref.type === "chat"
        ? `/me/chats/${encodeURIComponent(ref.chatId ?? "")}/messages`
        : `/teams/${ref.teamId}/channels/${encodeURIComponent(ref.channelId ?? "")}/messages`;
    const query = ref.type === "chat" ? `?$top=${PAGE_SIZE}&$orderby=createdDateTime desc` : `?$top=${PAGE_SIZE}`;
    const activity = (entry: GraphMessage): number => stamp(entry.lastModifiedDateTime ?? entry.createdDateTime);
    const page = await this.pages<GraphMessage>(`${base}${query}`, token, (items) =>
      items.some((entry) => (ref.type === "chat" ? stamp(entry.createdDateTime) : activity(entry)) > stamp(since)),
    );
    const ordered = [...page].sort((a, b) => stamp(a.createdDateTime) - stamp(b.createdDateTime));

    const replies = new Map<string, GraphMessage[]>();
    const pending: Array<{ message: GraphMessage; parent?: GraphMessage }> = [];
    for (const message of ordered) {
      if (stamp(message.createdDateTime) > stamp(since)) pending.push({ message });
    }
    if (ref.type === "channel") {
      const newestFirst = [...ordered].reverse();
      const recent = new Set(newestFirst.slice(0, RECENT_THREADS).map((entry) => entry.id));
      const worthReading = newestFirst
        .filter((entry) => recent.has(entry.id) || activity(entry) > stamp(since))
        .slice(0, REPLY_FETCH_LIMIT);
      for (const parent of worthReading) {
        const children = await this.pages<GraphMessage>(`${base}/${encodeURIComponent(parent.id)}/replies?$top=${PAGE_SIZE}`, token, () => true);
        const sorted = children.sort((a, b) => stamp(a.createdDateTime) - stamp(b.createdDateTime));
        replies.set(parent.id, sorted);
        for (const reply of sorted) {
          if (stamp(reply.createdDateTime) > stamp(since)) pending.push({ message: reply, parent });
        }
      }
    }
    pending.sort((a, b) => stamp(a.message.createdDateTime) - stamp(b.message.createdDateTime));

    let holdAt: string | undefined;
    let newest = since;
    for (const { message, parent } of pending) {
      if (stamp(message.createdDateTime) > stamp(newest)) newest = message.createdDateTime;
      if (!isTeamsTag(message, userId, kind)) continue;

      let surrounding: ThreadMessage[];
      if (parent) {
        const siblings = (replies.get(parent.id) ?? []).filter((entry) => stamp(entry.createdDateTime) < stamp(message.createdDateTime));
        surrounding = [parent, ...siblings].map((entry) => this.toThread(entry, userId));
      } else {
        surrounding = ordered
          .filter((entry) => stamp(entry.createdDateTime) < stamp(message.createdDateTime))
          .slice(-WINDOW_BEFORE)
          .map((entry) => this.toThread(entry, userId));
      }
      const tag: TaggedMessage = {
        mapping,
        messageId: message.id,
        author: message.from?.user?.displayName ?? "unknown",
        text: plainText(message.body),
        time: message.createdDateTime,
        link: message.webUrl,
        surrounding,
      };
      const outcome = await this.deps.processor.processTag(tag);
      if (outcome === "failed" && holdAt === undefined) holdAt = message.createdDateTime;
    }

    if (holdAt !== undefined) {
      this.cursors.set(mapping.id, new Date(new Date(holdAt).getTime() - 1).toISOString());
    } else {
      this.cursors.set(mapping.id, newest);
    }
  }
}
