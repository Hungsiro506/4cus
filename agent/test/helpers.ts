import type { Bridge } from "../src/bridge.js";
import type { ReviewDecision, ReviewInput } from "../src/review-types.js";
import { TagProcessor, type ReviewFunction, type WatchConfig, type WatchMapping } from "../src/watch-core.js";

export const relevantDecision: ReviewDecision = {
  relevant: true,
  summary: "Dana wants the pricing brief by Friday.",
  context: {
    situation: "Launch is Monday.",
    whyItMatters: "Sales needs it.",
    doneWhen: "Brief shared.",
    nextAction: "Open the draft.",
    openQuestions: ["Which tiers?"],
  },
  suggestedTitle: "Send pricing brief",
  suggestedPriority: 2,
  suggestedEstimateMinutes: 45,
};

export function mapping(overrides: Partial<WatchMapping> = {}): WatchMapping {
  return {
    id: "map-1",
    provider: "slack",
    accountLabel: "acme",
    conversationId: "C1",
    conversationName: "#sales",
    kind: "channel",
    organizationId: "org-a",
    projectId: "proj-a",
    enabled: true,
    ...overrides,
  };
}

export function config(overrides: Partial<WatchConfig> = {}): WatchConfig {
  return {
    paused: false,
    pollSeconds: 60,
    model: { provider: "gemini", model: "gemini-3.5-flash-lite", apiKey: "key" },
    mappings: [mapping()],
    slackWorkspaces: [{ workspace: "acme", token: "xoxp-1" }],
    ...overrides,
  };
}

export interface RecordedRequest {
  method: string;
  params: Record<string, unknown>;
}

export class FakeApp implements Bridge {
  readonly requests: RecordedRequest[] = [];
  readonly seen = new Set<string>();
  readonly files: Record<string, unknown>[] = [];
  readonly ignored: Record<string, unknown>[] = [];
  authValue: string | null = null;
  tokens: Record<string, string> = { Work: "graph-token" };
  candidates: unknown[] = [];
  failFile = false;

  async request<T>(method: string, params?: unknown): Promise<T> {
    const body = (params ?? {}) as Record<string, unknown>;
    this.requests.push({ method, params: body });
    switch (method) {
      case "review.seen":
        return { seen: this.seen.has(String(body.sourceMessageId)) } as T;
      case "review.context":
        return {
          organization: { name: "Acme", brief: "B2B analytics" },
          project: { name: "Launch", brief: "" },
          openTasks: [{ id: "task-1", title: "Write pricing brief" }],
        } as T;
      case "review.file":
        if (this.failFile) throw new Error("store refused");
        this.files.push(body);
        this.seen.add(String(body.sourceMessageId));
        return { duplicate: false } as T;
      case "ignored.record":
        this.ignored.push(body);
        this.seen.add(String(body.sourceMessageId));
        return { ok: true } as T;
      case "whatsapp.auth.get":
        return { value: this.authValue } as T;
      case "whatsapp.auth.set":
        this.authValue = String(body.value);
        return { ok: true } as T;
      case "teams.token":
        return { token: this.tokens[String(body.account)] ?? "" } as T;
      case "nextsteps.candidates":
        return { candidates: this.candidates } as T;
      default:
        throw new Error(`Unexpected request ${method}`);
    }
  }

  methods(): string[] {
    return this.requests.map((request) => request.method);
  }
}

export interface Harness {
  app: FakeApp;
  processor: TagProcessor;
  modelCalls: ReviewInput[];
  readonly healthChanges: number;
  setConfig(value: WatchConfig | undefined): void;
  setDecision(value: ReviewDecision | (() => Promise<ReviewDecision>)): void;
}

export function harness(initial: WatchConfig | undefined = config()): Harness {
  const app = new FakeApp();
  const modelCalls: ReviewInput[] = [];
  let current: WatchConfig | undefined = initial;
  let decision: ReviewDecision | (() => Promise<ReviewDecision>) = relevantDecision;
  const review: ReviewFunction = async (_config, input) => {
    modelCalls.push(input);
    app.requests.push({ method: "model.review", params: {} });
    return typeof decision === "function" ? decision() : decision;
  };
  const health = { changes: 0 };
  const processor = new TagProcessor({
    bridge: app,
    review,
    getConfig: () => current,
    onHealth: () => {
      health.changes += 1;
    },
  });
  return {
    app,
    processor,
    modelCalls,
    get healthChanges() {
      return health.changes;
    },
    setConfig: (value: WatchConfig | undefined) => {
      current = value;
    },
    setDecision: (value) => {
      decision = value;
    },
  };
}
