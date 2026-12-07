import Foundation

/** Why a review card exists. */
enum ReviewKind: String, Codable, Sendable {
    case tagged
    case nextStep
}

/** Where a review card is in its life. */
enum ReviewStatus: String, Codable, Sendable {
    case open
    case accepted
    case dismissed
}

/** A model-written summary and next step waiting for the user to accept or dismiss. */
struct ReviewCard: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var kind: ReviewKind
    var provider: SourceProvider
    var sourceMessageID: String
    var organizationID: UUID
    var projectID: UUID?
    var summary: String
    var context: TaskContext
    var blockingQuestion: String?
    var existingTaskID: UUID?
    var suggestedTitle: String
    var suggestedPriority: Priority
    var suggestedEstimateMinutes: Int?
    var status: ReviewStatus
    var createdAt: Date
    var resolvedAt: Date?
    var resultTaskID: UUID?

    init(
        id: UUID = UUID(),
        kind: ReviewKind = .tagged,
        provider: SourceProvider,
        sourceMessageID: String,
        organizationID: UUID,
        projectID: UUID? = nil,
        summary: String,
        context: TaskContext,
        blockingQuestion: String? = nil,
        existingTaskID: UUID? = nil,
        suggestedTitle: String,
        suggestedPriority: Priority = .p3,
        suggestedEstimateMinutes: Int? = nil,
        status: ReviewStatus = .open,
        createdAt: Date = Date(),
        resolvedAt: Date? = nil,
        resultTaskID: UUID? = nil
    ) {
        self.id = id
        self.kind = kind
        self.provider = provider
        self.sourceMessageID = sourceMessageID
        self.organizationID = organizationID
        self.projectID = projectID
        self.summary = summary
        self.context = context
        self.blockingQuestion = blockingQuestion
        self.existingTaskID = existingTaskID
        self.suggestedTitle = suggestedTitle
        self.suggestedPriority = suggestedPriority
        self.suggestedEstimateMinutes = suggestedEstimateMinutes
        self.status = status
        self.createdAt = createdAt
        self.resolvedAt = resolvedAt
        self.resultTaskID = resultTaskID
    }
}

/** Reasons a proposal or card is refused. */
enum ReviewError: Error, Equatable, LocalizedError {
    case missingFields([String])
    case blankTitle
    case blankSummary
    case taskMissing
    case notOpen
    case duplicateSource(String)

    var errorDescription: String? {
        switch self {
        case .missingFields(let fields): return "Missing required context: \(fields.joined(separator: ", "))"
        case .blankTitle: return "A title is required"
        case .blankSummary: return "A summary is required"
        case .taskMissing: return "The task this card refers to no longer exists"
        case .notOpen: return "This card has already been resolved"
        case .duplicateSource(let id): return "A card already exists for source \(id)"
        }
    }
}

/** The result of accepting a review card. */
enum AcceptOutcome: Equatable {
    case created(WorkTask)
    case updated(WorkTask)

    var task: WorkTask {
        switch self {
        case .created(let task), .updated(let task): return task
        }
    }
}

extension ReviewCard {
    /** Checks that the card holds everything a task needs before it can be shown. */
    func validate() throws {
        if suggestedTitle.isBlank { throw ReviewError.blankTitle }
        if summary.isBlank { throw ReviewError.blankSummary }
        let missing = context.missingRequiredFields
        if !missing.isEmpty { throw ReviewError.missingFields(missing) }
    }

    /**
     Accepts the card against the current tasks.
     A card that continues known work updates that task, otherwise a new task is created.
     A blocking question parks the result and sets a recall time.
     */
    func accept(existingTasks: [UUID: WorkTask], now: Date, recallHour: Int, calendar: Calendar) throws -> AcceptOutcome {
        guard status == .open else { throw ReviewError.notOpen }
        let recall = calendar.nextOccurrence(ofHour: recallHour, after: now)
        let blocker = blockingQuestion?.trimmed
        let hasBlocker = !(blocker ?? "").isEmpty

        if let existingID = existingTaskID, var task = existingTasks[existingID], task.status.isOpen {
            if kind == .nextStep {
                var incoming = TaskContext.empty
                incoming.nextAction = context.nextAction
                incoming.openQuestions = context.openQuestions
                task.context.merge(incoming)
            } else {
                task.context.merge(context)
            }
            task.updatedAt = now
            if hasBlocker, let blocker {
                try task.park(reason: blocker, recallAt: recall, now: now)
            }
            return .updated(task)
        }

        if kind == .nextStep { throw ReviewError.taskMissing }

        var task = WorkTask(
            title: suggestedTitle.trimmed,
            projectID: projectID,
            priority: suggestedPriority,
            estimateMinutes: suggestedEstimateMinutes,
            attention: .shallow,
            context: context,
            createdAt: now
        )
        if hasBlocker, let blocker {
            try task.park(reason: blocker, recallAt: recall, now: now)
        }
        return .created(task)
    }
}
