import { z } from "zod";
import type { NdjsonPeer } from "./bridge.js";
import { SlackConnector, type SlackClientFactory } from "./connectors/slack.js";
import { type GraphFetch, TeamsConnector } from "./connectors/teams.js";
import { WhatsAppConnector, type WaSocketFactory } from "./connectors/whatsapp.js";
import { ListenerManager } from "./listeners.js";
import { WATCH_PROVIDERS } from "./review-types.js";
import {
  type ConnectorStatus,
  type NextStepCandidate,
  type ProcessOutcome,
  type ReviewFunction,
  TagProcessor,
  type WatchConfig,
} from "./watch-core.js";
import { reviewMessage } from "./watch-model.js";

const configSchema = z.object({
  paused: z.boolean(),
  pollSeconds: z.number().int().positive(),
  model: z.object({ provider: z.enum(WATCH_PROVIDERS), model: z.string(), apiKey: z.string() }),
  mappings: z.array(
    z.object({
      id: z.string(),
      provider: z.enum(["slack", "teams", "whatsapp"]),
      accountLabel: z.string(),
      conversationId: z.string(),
      conversationName: z.string(),
      kind: z.enum(["channel", "group", "direct"]),
      organizationId: z.string(),
      projectId: z.string().optional(),
      enabled: z.boolean(),
    }),
  ),
  slackWorkspaces: z.array(z.object({ workspace: z.string(), token: z.string() })),
});

const pasteSchema = z.object({
  organizationId: z.string().min(1),
  projectId: z.string().optional(),
  text: z.string().min(1),
});

const nextStepsSchema = z.object({ day: z.string().min(1), limit: z.number().int().positive().default(3) });
const slackListSchema = z.object({ workspace: z.string().min(1) });
const teamsListSchema = z.object({ account: z.string().min(1) });

const NEXT_STEP_LIMIT = 3;

export interface WatchServiceOptions {
  peer: NdjsonPeer;
  review?: ReviewFunction;
  slackFactory?: SlackClientFactory;
  graphFetch?: GraphFetch;
  waFactory?: WaSocketFactory;
  now?: () => number;
}

/**
 * Owns the chat listeners and the review pipeline inside the helper.
 * The app holds the configuration and the data, so every change in the app triggers a fresh pull of the configuration here.
 */
export class WatchService {
  private readonly peer: NdjsonPeer;
  private config: WatchConfig | undefined;
  private readonly processor: TagProcessor;
  private readonly manager: ListenerManager;
  private readonly slack: SlackConnector;
  private readonly teams: TeamsConnector;
  private readonly whatsapp: WhatsAppConnector;

  constructor(options: WatchServiceOptions) {
    this.peer = options.peer;
    this.processor = new TagProcessor({
      bridge: options.peer,
      review: options.review ?? ((config, input) => reviewMessage(config, input)),
      getConfig: () => this.config,
      onHealth: () => this.sendStatus(),
    });
    this.slack = new SlackConnector({ processor: this.processor, factory: options.slackFactory, now: options.now });
    this.teams = new TeamsConnector({
      processor: this.processor,
      fetchImpl: options.graphFetch,
      now: options.now,
      getToken: async (account) => {
        const result = await options.peer.request<{ token: string }>("teams.token", { account });
        return result.token;
      },
    });
    this.whatsapp = new WhatsAppConnector({
      bridge: options.peer,
      processor: this.processor,
      factory: options.waFactory,
      onStatus: () => this.sendStatus(),
    });
    this.manager = new ListenerManager({
      connectors: [this.slack, this.teams, this.whatsapp],
      notifyStatus: (statuses) => this.publish(statuses),
    });
  }

  /** Registers the requests the app can send to the watch service. */
  register(): void {
    const { peer } = this;
    peer.handle("watch.refresh", async () => {
      await this.refresh();
      return { statuses: this.decorate(this.manager.statuses()) };
    });
    peer.handle("review.paste", async (params) => ({ outcome: await this.paste(pasteSchema.parse(params)) }));
    peer.handle("review.nextSteps", async (params) => ({ outcomes: await this.nextSteps(nextStepsSchema.parse(params)) }));
    peer.handle("slack.conversations", async (params) => ({ conversations: await this.slackConversations(slackListSchema.parse(params).workspace) }));
    peer.handle("teams.conversations", async (params) => ({ conversations: await this.teams.listConversations(teamsListSchema.parse(params).account) }));
    peer.handle("whatsapp.conversations", async () => ({ conversations: await this.whatsapp.listGroups() }));
  }

  /** Pulls the configuration from the app and starts or stops listeners to match it. */
  async refresh(): Promise<void> {
    const raw = await this.peer.request("watch.config");
    this.config = configSchema.parse(raw);
    await this.manager.apply(this.config);
  }

  async stop(): Promise<void> {
    await this.manager.stopAll();
  }

  async paste(request: z.infer<typeof pasteSchema>): Promise<ProcessOutcome> {
    if (!this.config) await this.refresh();
    return this.processor.processPaste(request);
  }

  async nextSteps(request: z.infer<typeof nextStepsSchema>): Promise<ProcessOutcome[]> {
    if (!this.config) await this.refresh();
    if (!this.config || this.config.paused) return [];
    const limit = Math.min(request.limit, NEXT_STEP_LIMIT);
    const response = await this.peer.request<{ candidates: NextStepCandidate[] }>("nextsteps.candidates", { limit });
    const outcomes: ProcessOutcome[] = [];
    for (const candidate of response.candidates.slice(0, limit)) {
      outcomes.push(await this.processor.processNextStep(candidate, request.day));
    }
    return outcomes;
  }

  private async slackConversations(workspace: string) {
    if (!this.config) await this.refresh();
    const entry = this.config?.slackWorkspaces.find((candidate) => candidate.workspace === workspace);
    if (!entry || entry.token.trim().length === 0) throw new Error(`No Slack token is saved for ${workspace}`);
    return this.slack.listConversations(entry.token);
  }

  private decorate(statuses: ConnectorStatus[]): ConnectorStatus[] {
    const failure = this.processor.lastFailure();
    if (!failure) return statuses;
    return statuses.map((status) => (status.state === "running" && !status.detail ? { ...status, detail: failure } : status));
  }

  private publish(statuses: ConnectorStatus[]): void {
    this.peer.notify("watch.status", { statuses: this.decorate(statuses) });
  }

  private sendStatus(): void {
    this.publish(this.manager.statuses());
  }
}
