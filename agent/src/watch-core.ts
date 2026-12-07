import { createHash } from "node:crypto";
import type { Bridge } from "./bridge.js";
import {
  type OpenTaskRef,
  type ReviewDecision,
  type ReviewInput,
  type ThreadMessage,
  type WatchProvider,
  ReviewValidationError,
} from "./review-types.js";
import { type WatchModelConfig, WatchModelError } from "./watch-model.js";

export type ChatProvider = "slack" | "teams" | "whatsapp";
export type ConversationKind = "channel" | "group" | "direct";

export interface WatchMapping {
  id: string;
  provider: ChatProvider;
  accountLabel: string;
  conversationId: string;
  conversationName: string;
  kind: ConversationKind;
  organizationId: string;
  projectId?: string;
  enabled: boolean;
}

export interface SlackWorkspace {
  workspace: string;
  token: string;
}

export interface WatchConfig {
  paused: boolean;
  pollSeconds: number;
  model: { provider: WatchProvider; model: string; apiKey: string };
  mappings: WatchMapping[];
  slackWorkspaces: SlackWorkspace[];
}

export interface TaggedMessage {
  mapping: WatchMapping;
  messageId: string;
  author: string;
  text: string;
  time: string;
  link?: string;
  surrounding: ThreadMessage[];
}

export interface ReviewContextInfo {
  organization: { name: string; brief: string };
  project?: { name: string; brief: string };
  openTasks: OpenTaskRef[];
}

export interface NextStepCandidate {
  taskId: string;
  title: string;
  organizationId: string;
  projectId?: string;
  description: string;
}

export type ProcessOutcome = "filed" | "ignored" | "duplicate" | "dropped" | "failed" | "gave-up";

export type ReviewFunction = (config: WatchModelConfig, input: ReviewInput) => Promise<ReviewDecision>;

export type ConnectorState = "off" | "starting" | "running" | "needs-login" | "error";

export interface ConnectorStatus {
  name: ChatProvider;
  state: ConnectorState;
  detail?: string;
  qr?: string;
}

export interface Connector {
  readonly name: ChatProvider;
  start(config: WatchConfig): Promise<void>;
  update(config: WatchConfig): Promise<void>;
  stop(): Promise<void>;
  status(): ConnectorStatus;
}

const MAX_ATTEMPTS = 3;

export function sourceMessageId(mapping: WatchMapping, messageId: string): string {
  return `${mapping.provider}:${mapping.accountLabel}:${mapping.conversationId}:${messageId}`;
}

/** Names why a review failed in a few fixed words, never with text from the message or the vendor. */
export function failureCategory(error: unknown): string {
  if (error instanceof WatchModelError) {
    if (error.status === 401 || error.status === 403) return "The model rejected the API key";
    if (error.status === 408) return "The model request timed out";
    if (error.status === 429) return "The model is rate limiting requests";
    if (error.status >= 500) return "The model service is unavailable";
    if (error.status > 0) return `The model answered ${error.status}`;
    return "The model reply could not be used";
  }
  if (error instanceof ReviewValidationError) return "The model reply could not be used";
  return "A review step failed";
}

export function hashText(text: string): string {
  return createHash("sha256").update(text).digest("hex").slice(0, 16);
}

/** The enabled mappings that belong to one chat provider. */
export function enabledMappings(config: WatchConfig, provider: ChatProvider): WatchMapping[] {
  return config.mappings.filter((mapping) => mapping.enabled && mapping.provider === provider);
}

/**
 * Takes tagged messages from the connectors, asks the watch model about each, and files the result through the app.
 * A message outside the allowlist, a paused listener, or a message seen before never reaches the model.
 */
export class TagProcessor {
  private readonly bridge: Bridge;
  private readonly review: ReviewFunction;
  private readonly getConfig: () => WatchConfig | undefined;
  private readonly onHealth: (() => void) | undefined;
  private readonly attempts = new Map<string, number>();
  private readonly inFlight = new Set<string>();
  private modelSignature: string | undefined;
  private failure: string | undefined;

  constructor(deps: { bridge: Bridge; review: ReviewFunction; getConfig: () => WatchConfig | undefined; onHealth?: () => void }) {
    this.bridge = deps.bridge;
    this.review = deps.review;
    this.getConfig = deps.getConfig;
    this.onHealth = deps.onHealth;
  }

  /** The reason the latest review failed, or nothing when the latest one worked. */
  lastFailure(): string | undefined {
    return this.failure;
  }

  private setFailure(value: string | undefined): void {
    if (this.failure === value) return;
    this.failure = value;
    this.onHealth?.();
  }

  private syncModel(): void {
    const model = this.getConfig()?.model;
    const signature = model ? `${model.provider}|${model.model}|${model.apiKey}` : undefined;
    if (signature === this.modelSignature) return;
    this.modelSignature = signature;
    this.attempts.clear();
    this.setFailure(undefined);
  }

  private live(check: (config: WatchConfig) => boolean): WatchConfig | undefined {
    const config = this.getConfig();
    if (!config || config.model.apiKey.trim().length === 0) return undefined;
    return check(config) ? config : undefined;
  }

  private modelConfig(config: WatchConfig): WatchModelConfig {
    return { provider: config.model.provider, model: config.model.model, apiKey: config.model.apiKey };
  }

  private allowed(config: WatchConfig, mapping: WatchMapping): boolean {
    if (config.paused) return false;
    return config.mappings.some(
      (candidate) =>
        candidate.enabled &&
        candidate.id === mapping.id &&
        candidate.provider === mapping.provider &&
        candidate.conversationId === mapping.conversationId,
    );
  }

  /** Reviews one tag from an allowlisted conversation. */
  async processTag(tag: TaggedMessage): Promise<ProcessOutcome> {
    const stillAllowed = (config: WatchConfig): boolean => this.allowed(config, tag.mapping);
    if (!this.live(stillAllowed)) return "dropped";

    const id = sourceMessageId(tag.mapping, tag.messageId);
    return this.run(id, true, async () => {
      const context = await this.bridge.request<ReviewContextInfo>("review.context", { mappingId: tag.mapping.id });
      const input: ReviewInput = {
        kind: "tagged",
        provider: tag.mapping.provider,
        account: tag.mapping.accountLabel,
        thread: tag.mapping.conversationName,
        link: tag.link,
        taggedMessage: { id: tag.messageId, author: tag.author, text: tag.text, time: tag.time },
        surrounding: tag.surrounding,
        organization: context.organization,
        project: context.project,
        openTasks: context.openTasks,
      };
      const beforeReview = this.live(stillAllowed);
      if (!beforeReview) return "dropped";
      const decision = await this.review(this.modelConfig(beforeReview), input);
      if (!this.live(stillAllowed)) return "dropped";
      if (!decision.relevant) {
        await this.bridge.request("ignored.record", {
          provider: tag.mapping.provider,
          sourceMessageId: id,
          reason: decision.ignoreReason,
        });
        return "ignored";
      }
      await this.bridge.request("review.file", {
        kind: "tagged",
        provider: tag.mapping.provider,
        account: tag.mapping.accountLabel,
        thread: tag.mapping.conversationName,
        mappingId: tag.mapping.id,
        sourceMessageId: id,
        quote: tag.text,
        link: tag.link,
        time: tag.time,
        ...decisionFields(decision),
      });
      return "filed";
    });
  }

  /** Reviews pasted text for an organization and project, the same way as a tag. */
  async processPaste(request: { organizationId: string; projectId?: string; text: string }): Promise<ProcessOutcome> {
    const hasKey = (): WatchConfig | undefined => this.live(() => true);
    if (!hasKey()) return "dropped";
    const id = `paste:${hashText(request.text)}`;
    return this.run(id, false, async () => {
      const context = await this.bridge.request<ReviewContextInfo>("review.context", {
        organizationId: request.organizationId,
        projectId: request.projectId,
      });
      const time = new Date().toISOString();
      const input: ReviewInput = {
        kind: "tagged",
        provider: "paste",
        account: "",
        thread: "pasted thread",
        taggedMessage: { id, author: "pasted", text: request.text, time },
        surrounding: [],
        organization: context.organization,
        project: context.project,
        openTasks: context.openTasks,
      };
      const current = hasKey();
      if (!current) return "dropped";
      const decision = await this.review(this.modelConfig(current), input);
      if (!decision.relevant) {
        await this.bridge.request("ignored.record", { provider: "paste", sourceMessageId: id, reason: decision.ignoreReason });
        return "ignored";
      }
      await this.bridge.request("review.file", {
        kind: "tagged",
        provider: "paste",
        account: "",
        thread: "pasted thread",
        organizationId: request.organizationId,
        projectId: request.projectId,
        sourceMessageId: id,
        quote: request.text.slice(0, 1500),
        time,
        ...decisionFields(decision),
      });
      return "filed";
    });
  }

  /** Suggests a next step for a task that needs attention, filed as a review card on the task. */
  async processNextStep(candidate: NextStepCandidate, day: string): Promise<ProcessOutcome> {
    const unpaused = (): WatchConfig | undefined => this.live((config) => !config.paused);
    if (!unpaused()) return "dropped";
    const id = `nextstep:${candidate.taskId}:${day}`;
    return this.run(id, true, async () => {
      const context = await this.bridge.request<ReviewContextInfo>("review.context", {
        organizationId: candidate.organizationId,
        projectId: candidate.projectId,
      });
      const time = new Date().toISOString();
      const input: ReviewInput = {
        kind: "nextStep",
        provider: "planner",
        account: "",
        thread: candidate.title,
        taggedMessage: { id, author: "planner", text: candidate.description, time },
        surrounding: [],
        organization: context.organization,
        project: context.project,
        openTasks: context.openTasks.some((task) => task.id === candidate.taskId)
          ? context.openTasks
          : [{ id: candidate.taskId, title: candidate.title }, ...context.openTasks],
      };
      const current = unpaused();
      if (!current) return "dropped";
      const decision = await this.review(this.modelConfig(current), input);
      if (!unpaused()) return "dropped";
      if (!decision.relevant) {
        await this.bridge.request("ignored.record", { provider: "planner", sourceMessageId: id, reason: decision.ignoreReason });
        return "ignored";
      }
      await this.bridge.request("review.file", {
        kind: "nextStep",
        provider: "planner",
        account: "",
        thread: candidate.title,
        organizationId: candidate.organizationId,
        projectId: candidate.projectId,
        sourceMessageId: id,
        quote: "",
        time,
        ...decisionFields({ ...decision, existingTaskId: candidate.taskId }),
      });
      return "filed";
    });
  }

  private async run(id: string, limited: boolean, work: () => Promise<ProcessOutcome>): Promise<ProcessOutcome> {
    this.syncModel();
    if (this.inFlight.has(id)) return "duplicate";
    if (limited && (this.attempts.get(id) ?? 0) >= MAX_ATTEMPTS) return "gave-up";
    this.inFlight.add(id);
    try {
      const seen = await this.bridge.request<{ seen: boolean }>("review.seen", { sourceMessageId: id });
      if (seen.seen) return "duplicate";
      const outcome = await work();
      this.attempts.delete(id);
      if (outcome === "filed" || outcome === "ignored") this.setFailure(undefined);
      return outcome;
    } catch (error) {
      this.setFailure(failureCategory(error));
      if (!limited) return "failed";
      const count = (this.attempts.get(id) ?? 0) + 1;
      this.attempts.set(id, count);
      return count >= MAX_ATTEMPTS ? "gave-up" : "failed";
    } finally {
      this.inFlight.delete(id);
    }
  }
}

type RelevantDecision = Extract<ReviewDecision, { relevant: true }>;

function decisionFields(decision: RelevantDecision) {
  return {
    summary: decision.summary,
    situation: decision.context.situation,
    whyItMatters: decision.context.whyItMatters,
    doneWhen: decision.context.doneWhen,
    nextAction: decision.context.nextAction,
    openQuestions: decision.context.openQuestions,
    blockingQuestion: decision.blockingQuestion,
    existingTaskId: decision.existingTaskId,
    suggestedTitle: decision.suggestedTitle,
    suggestedPriority: decision.suggestedPriority,
    suggestedEstimateMinutes: decision.suggestedEstimateMinutes,
  };
}
