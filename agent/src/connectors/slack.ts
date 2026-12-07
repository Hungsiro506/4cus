import { WebClient } from "@slack/web-api";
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

export interface SlackMessage {
  ts: string;
  user?: string;
  text?: string;
  thread_ts?: string;
  latest_reply?: string;
  subtype?: string;
  bot_id?: string;
}

export interface SlackConversation {
  id: string;
  name: string;
  kind: "channel" | "group" | "direct";
}

export interface SlackClientLike {
  authTest(): Promise<{ userId: string }>;
  history(channel: string, options: { oldest?: string; latest?: string; limit: number; maxMessages?: number }): Promise<SlackMessage[]>;
  replies(channel: string, threadTs: string, options: { oldest?: string; latest?: string; maxMessages: number }): Promise<SlackMessage[]>;
  permalink(channel: string, ts: string): Promise<string | undefined>;
  userName(userId: string): Promise<string>;
  conversations(): Promise<SlackConversation[]>;
}

export type SlackClientFactory = (token: string) => SlackClientLike;

const THREAD_HORIZON_SECONDS = 24 * 3600;
const WINDOW_BEFORE = 10;
const THREAD_LIMIT = 40;
const THREAD_MAX = 1000;
const HISTORY_LIMIT = 100;
const HISTORY_MAX = 500;
const PAGE_LIMIT = 200;
const DIRECT_PREFIX = "D";
const SKIPPED_SUBTYPES = new Set([
  "channel_join",
  "channel_leave",
  "channel_topic",
  "channel_purpose",
  "channel_name",
  "channel_archive",
  "group_join",
  "group_leave",
  "pinned_item",
  "message_deleted",
  "message_changed",
]);

function toNumber(ts: string): number {
  return Number.parseFloat(ts);
}

function toIso(ts: string): string {
  return new Date(toNumber(ts) * 1000).toISOString();
}

function slackTs(seconds: number): string {
  return seconds.toFixed(6);
}

/** Wraps the Slack Web API for the calls the connector needs. */
export function createSlackClient(token: string): SlackClientLike {
  const web = new WebClient(token);
  const names = new Map<string, string>();
  return {
    async authTest() {
      const result = await web.auth.test();
      return { userId: String(result.user_id ?? "") };
    },
    async history(channel, options) {
      const wanted = options.maxMessages ?? options.limit;
      const found: SlackMessage[] = [];
      let cursor: string | undefined;
      do {
        const result = await web.conversations.history({
          channel,
          oldest: options.oldest,
          latest: options.latest,
          limit: Math.min(options.limit, PAGE_LIMIT),
          cursor,
        });
        found.push(...((result.messages ?? []) as SlackMessage[]));
        cursor = result.has_more ? result.response_metadata?.next_cursor || undefined : undefined;
      } while (cursor && found.length < wanted);
      return found.slice(0, wanted);
    },
    async replies(channel, threadTs, options) {
      const found: SlackMessage[] = [];
      let cursor: string | undefined;
      do {
        const result = await web.conversations.replies({
          channel,
          ts: threadTs,
          oldest: options.oldest,
          latest: options.latest,
          limit: PAGE_LIMIT,
          cursor,
        });
        found.push(...((result.messages ?? []) as SlackMessage[]));
        cursor = result.has_more ? result.response_metadata?.next_cursor || undefined : undefined;
      } while (cursor && found.length < options.maxMessages);
      return found.slice(0, options.maxMessages);
    },
    async permalink(channel, ts) {
      const result = await web.chat.getPermalink({ channel, message_ts: ts });
      return result.permalink;
    },
    async userName(userId) {
      const cached = names.get(userId);
      if (cached) return cached;
      const result = await web.users.info({ user: userId });
      const name = result.user?.profile?.display_name || result.user?.real_name || result.user?.name || userId;
      names.set(userId, name);
      return name;
    },
    async conversations() {
      const found: SlackConversation[] = [];
      let cursor: string | undefined;
      for (let page = 0; page < 5; page += 1) {
        const result = await web.users.conversations({
          types: "public_channel,private_channel,mpim,im",
          exclude_archived: true,
          limit: 200,
          cursor,
        });
        for (const entry of result.channels ?? []) {
          if (!entry.id) continue;
          if (entry.is_im) {
            const name = entry.user ? await this.userName(entry.user) : entry.id;
            found.push({ id: entry.id, name: `DM ${name}`, kind: "direct" });
          } else if (entry.is_mpim) {
            found.push({ id: entry.id, name: entry.name ?? entry.id, kind: "group" });
          } else {
            found.push({ id: entry.id, name: `#${entry.name ?? entry.id}`, kind: "channel" });
          }
        }
        cursor = result.response_metadata?.next_cursor || undefined;
        if (!cursor) break;
      }
      return found;
    },
  };
}

/**
 * True when the message is addressed to the user: a direct mention, or any inbound message in a direct chat.
 * A conversation counts as direct only when its id is a direct message id, whatever the mapping says.
 */
export function isSlackTag(message: SlackMessage, userId: string, kind: WatchMapping["kind"], channel?: string): boolean {
  if (!message.user || message.user === userId) return false;
  if (message.subtype && SKIPPED_SUBTYPES.has(message.subtype)) return false;
  const direct = kind === "direct" && (channel === undefined || channel.startsWith(DIRECT_PREFIX));
  if (direct) return true;
  return (message.text ?? "").includes(`<@${userId}>`);
}

interface ConversationCursor {
  ts: string;
}

/**
 * Reads only the listed Slack conversations and reports messages that mention the user.
 * It uses the history of each listed conversation, so it needs no workspace-wide search access.
 */
export class SlackConnector implements Connector {
  readonly name = "slack" as const;
  private config: WatchConfig | undefined;
  private readonly processor: TagProcessor;
  private readonly factory: SlackClientFactory;
  private readonly now: () => number;
  private readonly clients = new Map<string, { client: SlackClientLike; userId: string }>();
  private readonly cursors = new Map<string, ConversationCursor>();
  private state: ConnectorState = "off";
  private detail: string | undefined;
  private readonly loop: PollLoop;

  constructor(deps: { processor: TagProcessor; factory?: SlackClientFactory; now?: () => number }) {
    this.processor = deps.processor;
    this.factory = deps.factory ?? createSlackClient;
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
    this.clients.clear();
    this.syncCursors(config);
  }

  async stop(): Promise<void> {
    this.loop.stop();
    this.clients.clear();
    this.cursors.clear();
    this.state = "off";
    this.detail = undefined;
  }

  status(): ConnectorStatus {
    return { name: this.name, state: this.state, detail: this.detail };
  }

  /** Lists the conversations the workspace's user belongs to, for choosing what to listen to. */
  async listConversations(token: string): Promise<SlackConversation[]> {
    return this.factory(token).conversations();
  }

  private async clientFor(workspace: string): Promise<{ client: SlackClientLike; userId: string } | undefined> {
    const cached = this.clients.get(workspace);
    if (cached) return cached;
    const entry = this.config?.slackWorkspaces.find((candidate) => candidate.workspace === workspace);
    if (!entry || entry.token.trim().length === 0) return undefined;
    const client = this.factory(entry.token);
    const { userId } = await client.authTest();
    const value = { client, userId };
    this.clients.set(workspace, value);
    return value;
  }

  /** Reads each listed conversation once and files the tags it finds. */
  async pollOnce(): Promise<void> {
    const config = this.config;
    if (!config) return;
    const problems: string[] = [];
    let connected = 0;

    for (const mapping of enabledMappings(config, "slack")) {
      try {
        const entry = await this.clientFor(mapping.accountLabel);
        if (!entry) {
          problems.push(`No token for workspace ${mapping.accountLabel}`);
          continue;
        }
        await this.pollConversation(mapping, entry.client, entry.userId);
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

  private syncCursors(config: WatchConfig): void {
    const active = new Set(enabledMappings(config, "slack").map((mapping) => mapping.id));
    for (const id of [...this.cursors.keys()]) {
      if (!active.has(id)) this.cursors.delete(id);
    }
    for (const id of active) {
      if (!this.cursors.has(id)) this.cursors.set(id, { ts: slackTs(this.now() / 1000) });
    }
  }

  private cursorFor(mapping: WatchMapping): ConversationCursor {
    const existing = this.cursors.get(mapping.id);
    if (existing) return existing;
    const created = { ts: slackTs(this.now() / 1000) };
    this.cursors.set(mapping.id, created);
    return created;
  }

  private async pollConversation(mapping: WatchMapping, client: SlackClientLike, userId: string): Promise<void> {
    const cursor = this.cursorFor(mapping);
    const channel = mapping.conversationId;
    const cursorValue = toNumber(cursor.ts);
    const threadHorizon = this.now() / 1000 - THREAD_HORIZON_SECONDS;
    const window = await client.history(channel, {
      oldest: slackTs(Math.min(cursorValue, threadHorizon)),
      limit: HISTORY_LIMIT,
      maxMessages: HISTORY_MAX,
    });

    const candidates = new Map<string, SlackMessage>();
    for (const message of window) {
      if (toNumber(message.ts) > cursorValue) candidates.set(message.ts, message);
    }
    for (const message of window) {
      const isParent = message.thread_ts === message.ts;
      if (isParent && message.latest_reply && toNumber(message.latest_reply) > cursorValue) {
        const replies = await client.replies(channel, message.ts, { oldest: slackTs(cursorValue), maxMessages: THREAD_MAX });
        for (const reply of replies) {
          if (reply.ts !== message.ts && toNumber(reply.ts) > cursorValue) candidates.set(reply.ts, reply);
        }
      }
    }
    const ordered = [...candidates.values()].sort((a, b) => toNumber(a.ts) - toNumber(b.ts));

    let holdAt: number | undefined;
    let newest = cursorValue;

    for (const message of ordered) {
      newest = Math.max(newest, toNumber(message.ts));
      if (!isSlackTag(message, userId, mapping.kind, channel)) continue;
      const author = message.user ? await client.userName(message.user).catch(() => "unknown") : "unknown";
      const tag: TaggedMessage = {
        mapping,
        messageId: message.ts,
        author,
        text: this.cleanText(message.text ?? "", userId),
        time: toIso(message.ts),
        link: await client.permalink(channel, message.ts).catch(() => undefined),
        surrounding: await this.surroundingFor(client, channel, message, userId).catch(() => []),
      };
      const outcome = await this.processor.processTag(tag);
      if (outcome === "failed" && holdAt === undefined) holdAt = toNumber(message.ts);
    }

    cursor.ts = holdAt !== undefined ? slackTs(holdAt - 0.000001) : slackTs(newest);
  }

  private cleanText(text: string, userId: string): string {
    return text.replaceAll(`<@${userId}>`, "@me");
  }

  private async surroundingFor(
    client: SlackClientLike,
    channel: string,
    message: SlackMessage,
    userId: string,
  ): Promise<ThreadMessage[]> {
    const toThread = async (entry: SlackMessage): Promise<ThreadMessage> => ({
      id: entry.ts,
      author: entry.user ? (entry.user === userId ? "me" : await client.userName(entry.user).catch(() => "unknown")) : "unknown",
      text: this.cleanText(entry.text ?? "", userId),
      time: toIso(entry.ts),
    });

    const parentTs = message.thread_ts;
    if (parentTs) {
      const thread = await client.replies(channel, parentTs, { latest: message.ts, maxMessages: THREAD_MAX });
      const others = thread
        .filter((entry) => entry.ts !== message.ts && toNumber(entry.ts) <= toNumber(message.ts))
        .sort((a, b) => toNumber(a.ts) - toNumber(b.ts));
      const nearest = others.length > THREAD_LIMIT ? [others[0], ...others.slice(-(THREAD_LIMIT - 1))] : others;
      return Promise.all(nearest.filter((entry): entry is SlackMessage => entry !== undefined).map(toThread));
    }
    const before = await client.history(channel, { latest: message.ts, limit: WINDOW_BEFORE });
    const prior = before.filter((entry) => entry.ts !== message.ts && toNumber(entry.ts) < toNumber(message.ts));
    return Promise.all(prior.sort((a, b) => toNumber(a.ts) - toNumber(b.ts)).map(toThread));
  }
}
