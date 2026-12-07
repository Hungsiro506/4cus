import { z } from "zod";

export const SOURCE_PROVIDERS = ["slack", "teams", "whatsapp", "planner", "paste"] as const;
export type SourceProvider = (typeof SOURCE_PROVIDERS)[number];

export const WATCH_PROVIDERS = ["gemini", "anthropic", "openai"] as const;
export type WatchProvider = (typeof WATCH_PROVIDERS)[number];

export type ReviewKind = "tagged" | "nextStep";

export interface ThreadMessage {
  id: string;
  author: string;
  text: string;
  time: string;
}

export interface OpenTaskRef {
  id: string;
  title: string;
}

export interface ReviewInput {
  kind: ReviewKind;
  provider: SourceProvider;
  account: string;
  thread: string;
  link?: string;
  taggedMessage: ThreadMessage;
  surrounding: ThreadMessage[];
  organization: { name: string; brief: string };
  project?: { name: string; brief: string };
  openTasks: OpenTaskRef[];
}

export const reviewDraftJsonSchema = {
  type: "object",
  additionalProperties: false,
  properties: {
    relevant: { type: "boolean" },
    ignoreReason: { type: "string" },
    summary: { type: "string" },
    situation: { type: "string" },
    whyItMatters: { type: "string" },
    doneWhen: { type: "string" },
    nextAction: { type: "string" },
    openQuestions: { type: "array", items: { type: "string" } },
    blockingQuestion: { type: "string" },
    existingTaskId: { type: "string" },
    suggestedTitle: { type: "string" },
    suggestedPriority: { type: "integer", enum: [1, 2, 3, 4] },
    suggestedEstimateMinutes: { type: "integer" },
  },
  required: [
    "relevant",
    "ignoreReason",
    "summary",
    "situation",
    "whyItMatters",
    "doneWhen",
    "nextAction",
    "openQuestions",
    "blockingQuestion",
    "existingTaskId",
    "suggestedTitle",
    "suggestedPriority",
    "suggestedEstimateMinutes",
  ],
} as const;

const rawDraftSchema = z.object({
  relevant: z.boolean(),
  ignoreReason: z.string(),
  summary: z.string(),
  situation: z.string(),
  whyItMatters: z.string(),
  doneWhen: z.string(),
  nextAction: z.string(),
  openQuestions: z.array(z.string()),
  blockingQuestion: z.string(),
  existingTaskId: z.string(),
  suggestedTitle: z.string(),
  suggestedPriority: z.number().int(),
  suggestedEstimateMinutes: z.number().int(),
});

export interface ReviewContext {
  situation: string;
  whyItMatters: string;
  doneWhen: string;
  nextAction: string;
  openQuestions: string[];
}

export type ReviewDecision =
  | { relevant: false; ignoreReason: string }
  | {
      relevant: true;
      summary: string;
      context: ReviewContext;
      blockingQuestion?: string;
      existingTaskId?: string;
      suggestedTitle: string;
      suggestedPriority: 1 | 2 | 3 | 4;
      suggestedEstimateMinutes?: number;
    };

export class ReviewValidationError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "ReviewValidationError";
  }
}

const REQUIRED_TEXT_FIELDS = ["summary", "situation", "whyItMatters", "doneWhen", "nextAction", "suggestedTitle"] as const;

function clampPriority(value: number): 1 | 2 | 3 | 4 {
  if (value === 1) return 1;
  if (value === 2) return 2;
  if (value === 4) return 4;
  return 3;
}

function optionalText(value: string): string | undefined {
  const trimmed = value.trim();
  return trimmed.length > 0 ? trimmed : undefined;
}

/**
 * Parses model output into a decision.
 * A relevant draft must fill every required text field, and an unknown task id is dropped.
 */
export function parseReviewDecision(raw: string, openTasks: OpenTaskRef[]): ReviewDecision {
  let json: unknown;
  try {
    json = JSON.parse(raw);
  } catch {
    throw new ReviewValidationError("The model reply was not valid JSON");
  }
  const parsed = rawDraftSchema.safeParse(json);
  if (!parsed.success) {
    const fields = parsed.error.issues.map((issue) => issue.path.join(".") || "root");
    throw new ReviewValidationError(`The model reply has missing or wrong fields: ${fields.join(", ")}`);
  }
  const draft = parsed.data;

  if (!draft.relevant) {
    return { relevant: false, ignoreReason: draft.ignoreReason.trim() || "Not relevant" };
  }

  const missing = REQUIRED_TEXT_FIELDS.filter((field) => draft[field].trim().length === 0);
  if (missing.length > 0) {
    throw new ReviewValidationError(`A relevant review must fill: ${missing.join(", ")}`);
  }

  const knownTask = openTasks.find((task) => task.id === draft.existingTaskId.trim());
  const estimate = draft.suggestedEstimateMinutes > 0 ? Math.min(draft.suggestedEstimateMinutes, 24 * 60) : undefined;

  return {
    relevant: true,
    summary: draft.summary.trim(),
    context: {
      situation: draft.situation.trim(),
      whyItMatters: draft.whyItMatters.trim(),
      doneWhen: draft.doneWhen.trim(),
      nextAction: draft.nextAction.trim(),
      openQuestions: draft.openQuestions.map((question) => question.trim()).filter((question) => question.length > 0),
    },
    blockingQuestion: optionalText(draft.blockingQuestion),
    existingTaskId: knownTask?.id,
    suggestedTitle: draft.suggestedTitle.trim(),
    suggestedPriority: clampPriority(draft.suggestedPriority),
    suggestedEstimateMinutes: estimate,
  };
}
