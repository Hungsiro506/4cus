import Foundation

struct SourceParams: Decodable {
    var provider: SourceProvider
    var account: String?
    var thread: String?
    var quote: String?
    var link: String?
}

struct ProposeParams: Decodable {
    var title: String
    var organizationId: String?
    var projectId: String?
    var summary: String
    var situation: String
    var whyItMatters: String
    var doneWhen: String
    var nextAction: String
    var openQuestions: [String]?
    var blockingQuestion: String?
    var priority: Int?
    var estimateMinutes: Int?
    var sources: [SourceParams]?
    var scope: BridgeScope?
}

struct ProposeNextParams: Decodable {
    var taskId: String
    var summary: String
    var nextAction: String
    var openQuestions: [String]?
    var blockingQuestion: String?
    var situation: String?
    var whyItMatters: String?
    var doneWhen: String?
    var scope: BridgeScope?
}

struct AttachSourceParams: Decodable {
    var taskId: String
    var provider: SourceProvider
    var account: String?
    var thread: String?
    var quote: String?
    var link: String?
    var scope: BridgeScope?
}

struct ProposalResult: Encodable, Equatable {
    var reviewId: String
}

struct AttachResult: Encodable, Equatable {
    var attached: Bool
}

extension BridgeService {
    func makeSource(_ params: SourceParams, now: Date) -> SourceRef {
        SourceRef(
            provider: params.provider,
            account: params.account ?? "",
            thread: params.thread ?? "",
            quote: params.quote ?? "",
            link: params.link,
            time: now
        )
    }

    /**
     Files a proposed task as an open review card.
     The card is refused when any required context field is blank, and it never becomes a task until the user accepts it.
     */
    func propose(_ params: ProposeParams) throws -> ProposalResult {
        let workspace = try store.loadWorkspace()
        let allowed = try allowedOrganizations(params.scope, in: workspace)
        let timestamp = now()

        var organizationID = Organization.personalID
        var projectID: UUID?

        if let projectText = params.projectId, !projectText.isEmpty {
            guard let id = UUID(uuidString: projectText), let project = workspace.project(id) else {
                throw BridgeFailure.notFound("The project")
            }
            projectID = project.id
            organizationID = project.organizationID
        } else if let organizationText = params.organizationId, !organizationText.isEmpty {
            guard let id = UUID(uuidString: organizationText), workspace.organization(id) != nil else {
                throw BridgeFailure.notFound("The organization")
            }
            organizationID = id
        } else if let scope = params.scope, let mappingText = scope.mappingId, let id = UUID(uuidString: mappingText),
                  let mapping = workspace.mappings.first(where: { $0.id == id }) {
            organizationID = mapping.organizationID
            projectID = mapping.projectID
        } else if let scope = params.scope, let organizationText = scope.organizationId, let id = UUID(uuidString: organizationText) {
            organizationID = id
        }

        if let allowed, !allowed.contains(organizationID) {
            throw BridgeFailure.outsideScope
        }

        let context = TaskContext(
            situation: params.situation,
            whyItMatters: params.whyItMatters,
            doneWhen: params.doneWhen,
            nextAction: params.nextAction,
            openQuestions: params.openQuestions ?? [],
            sources: (params.sources ?? []).map { makeSource($0, now: timestamp) }
        )
        let card = ReviewCard(
            kind: .tagged,
            provider: .planner,
            sourceMessageID: "planner:\(UUID().uuidString)",
            organizationID: organizationID,
            projectID: projectID,
            summary: params.summary,
            context: context,
            blockingQuestion: params.blockingQuestion,
            suggestedTitle: params.title,
            suggestedPriority: Priority(rawValue: params.priority ?? 3) ?? .p3,
            suggestedEstimateMinutes: params.estimateMinutes,
            createdAt: timestamp
        )
        try store.insertReview(card)
        return ProposalResult(reviewId: card.id.uuidString)
    }

    /** Files a proposed next step for an existing task as an open review card. */
    func proposeNext(_ params: ProposeNextParams) throws -> ProposalResult {
        let workspace = try store.loadWorkspace()
        let task = try scopedTask(id: params.taskId, scope: params.scope, in: workspace)
        guard task.status.isOpen else { throw BridgeFailure.badParameters("The task is already done") }

        var context = task.context
        if context.situation.isBlank { context.situation = params.situation ?? "" }
        if context.whyItMatters.isBlank { context.whyItMatters = params.whyItMatters ?? "" }
        if context.doneWhen.isBlank { context.doneWhen = params.doneWhen ?? "" }
        context.nextAction = params.nextAction
        context.openQuestions = params.openQuestions ?? []

        let card = ReviewCard(
            kind: .nextStep,
            provider: .planner,
            sourceMessageID: "planner:\(UUID().uuidString)",
            organizationID: organizationID(of: task, in: workspace) ?? Organization.personalID,
            projectID: task.projectID,
            summary: params.summary,
            context: context,
            blockingQuestion: params.blockingQuestion,
            existingTaskID: task.id,
            suggestedTitle: task.title,
            suggestedPriority: task.priority,
            suggestedEstimateMinutes: task.estimateMinutes,
            createdAt: now()
        )
        try store.insertReview(card)
        return ProposalResult(reviewId: card.id.uuidString)
    }

    /** Adds a source to a task's context. A source already attached is not added twice. */
    func attachSource(_ params: AttachSourceParams) throws -> AttachResult {
        let workspace = try store.loadWorkspace()
        let existing = try scopedTask(id: params.taskId, scope: params.scope, in: workspace)
        let timestamp = now()
        let source = makeSource(
            SourceParams(provider: params.provider, account: params.account, thread: params.thread, quote: params.quote, link: params.link),
            now: timestamp
        )
        var attached = false
        try store.mutateTask(id: existing.id) { task in
            let duplicate = task.context.sources.contains {
                $0.provider == source.provider && $0.thread == source.thread && $0.quote == source.quote && $0.link == source.link
            }
            if !duplicate {
                task.context.sources.append(source)
                task.updatedAt = timestamp
                attached = true
            }
        }
        return AttachResult(attached: attached)
    }
}
