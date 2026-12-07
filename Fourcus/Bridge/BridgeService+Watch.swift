import Foundation

struct WatchModelConfig: Encodable, Equatable {
    var provider: String
    var model: String
    var apiKey: String
}

struct WatchMappingConfig: Encodable, Equatable {
    var id: String
    var provider: String
    var accountLabel: String
    var conversationId: String
    var conversationName: String
    var kind: String
    var organizationId: String
    var projectId: String?
    var enabled: Bool
}

struct SlackWorkspaceConfig: Encodable, Equatable {
    var workspace: String
    var token: String
}

struct WatchConfigResult: Encodable, Equatable {
    var paused: Bool
    var pollSeconds: Int
    var model: WatchModelConfig
    var mappings: [WatchMappingConfig]
    var slackWorkspaces: [SlackWorkspaceConfig]
}

struct ReviewSeenParams: Decodable {
    var sourceMessageId: String
}

struct ReviewSeenResult: Encodable, Equatable {
    var seen: Bool
}

struct ReviewContextParams: Decodable {
    var mappingId: String?
    var organizationId: String?
    var projectId: String?
}

struct BriefInfo: Encodable, Equatable {
    var name: String
    var brief: String
}

struct OpenTaskInfo: Encodable, Equatable {
    var id: String
    var title: String
}

struct ReviewContextResult: Encodable, Equatable {
    var organization: BriefInfo
    var project: BriefInfo?
    var openTasks: [OpenTaskInfo]
}

struct FileReviewParams: Decodable {
    var kind: ReviewKind
    var provider: SourceProvider
    var account: String?
    var thread: String?
    var mappingId: String?
    var organizationId: String?
    var projectId: String?
    var sourceMessageId: String
    var quote: String?
    var link: String?
    var time: Date?
    var existingTaskId: String?
    var summary: String
    var situation: String
    var whyItMatters: String
    var doneWhen: String
    var nextAction: String
    var openQuestions: [String]?
    var blockingQuestion: String?
    var suggestedTitle: String
    var suggestedPriority: Int?
    var suggestedEstimateMinutes: Int?
}

struct FileReviewResult: Encodable, Equatable {
    var reviewId: String?
    var duplicate: Bool
}

struct IgnoredParams: Decodable {
    var provider: SourceProvider
    var sourceMessageId: String
    var reason: String?
}

struct IgnoredResult: Encodable, Equatable {
    var recorded: Bool
}

struct WhatsappAuthValue: Encodable, Equatable {
    var value: String?
}

struct WhatsappAuthParams: Decodable {
    var value: String
}

struct TeamsTokenParams: Decodable {
    var account: String
}

struct TeamsTokenResult: Encodable, Equatable {
    var token: String
}

struct NextStepParams: Decodable {
    var limit: Int?
}

struct NextStepCandidateInfo: Encodable, Equatable {
    var taskId: String
    var title: String
    var organizationId: String
    var projectId: String?
    var description: String
}

struct NextStepResult: Encodable, Equatable {
    var candidates: [NextStepCandidateInfo]
}

extension BridgeService {
    static let contextTaskLimit = 40

    /** The model, keys, mappings, and Slack tokens the watcher needs. Keys are read from the Keychain here and never stored in the database. */
    func watchConfig() throws -> WatchConfigResult {
        let workspace = try store.loadWorkspace()
        let settings = workspace.settings
        let mappings = workspace.mappings
            .filter { [.slack, .teams, .whatsapp].contains($0.provider) }
            .map {
                WatchMappingConfig(
                    id: $0.id.uuidString,
                    provider: $0.provider.rawValue,
                    accountLabel: $0.accountLabel,
                    conversationId: $0.conversationID,
                    conversationName: $0.conversationName,
                    kind: $0.conversationKind.rawValue,
                    organizationId: $0.organizationID.uuidString,
                    projectId: $0.projectID?.uuidString,
                    enabled: $0.enabled
                )
            }
        let slack = SlackWorkspaces.names(in: secrets).compactMap { name -> SlackWorkspaceConfig? in
            guard let token = secrets.get(SecretName.slackToken(workspace: name)), !token.isEmpty else { return nil }
            return SlackWorkspaceConfig(workspace: name, token: token)
        }
        return WatchConfigResult(
            paused: settings.listenersPaused,
            pollSeconds: max(settings.pollSeconds, 30),
            model: WatchModelConfig(
                provider: settings.watchProvider.rawValue,
                model: settings.watchModelID,
                apiKey: secrets.get(settings.watchProvider.secretName) ?? ""
            ),
            mappings: mappings,
            slackWorkspaces: slack
        )
    }

    func reviewSeen(_ params: ReviewSeenParams) throws -> ReviewSeenResult {
        ReviewSeenResult(seen: try store.hasSeen(sourceMessageID: params.sourceMessageId))
    }

    /** Resolves the organization and project named by a mapping or explicit ids, falling back to Personal. */
    func resolveTarget(
        mappingId: String?,
        organizationId: String?,
        projectId: String?,
        in workspace: Workspace
    ) throws -> (organization: Organization, project: Project?) {
        var organizationID: UUID?
        var projectID: UUID?

        if let text = mappingId, !text.isEmpty {
            guard let id = UUID(uuidString: text), let mapping = workspace.mappings.first(where: { $0.id == id }) else {
                throw BridgeFailure.notFound("The mapping")
            }
            organizationID = mapping.organizationID
            projectID = mapping.projectID
        } else {
            if let text = projectId, !text.isEmpty {
                guard let id = UUID(uuidString: text), workspace.project(id) != nil else {
                    throw BridgeFailure.notFound("The project")
                }
                projectID = id
            }
            if let text = organizationId, !text.isEmpty {
                guard let id = UUID(uuidString: text), workspace.organization(id) != nil else {
                    throw BridgeFailure.notFound("The organization")
                }
                organizationID = id
            }
        }

        let project = workspace.project(projectID)
        if let project {
            if let organizationID, organizationID != project.organizationID { throw BridgeFailure.outsideScope }
            organizationID = project.organizationID
        }
        guard let organization = workspace.organization(organizationID ?? Organization.personalID) else {
            throw BridgeFailure.notFound("The organization")
        }
        return (organization, project)
    }

    /** The briefs and open task titles the model sees alongside a tagged message. */
    func reviewContext(_ params: ReviewContextParams) throws -> ReviewContextResult {
        let workspace = try store.loadWorkspace()
        let target = try resolveTarget(
            mappingId: params.mappingId,
            organizationId: params.organizationId,
            projectId: params.projectId,
            in: workspace
        )
        let open = workspace.tasks
            .filter { $0.status.isOpen && organizationID(of: $0, in: workspace) == target.organization.id }
            .sorted(by: QueueQueries.isOrderedBefore)
            .prefix(Self.contextTaskLimit)
            .map { OpenTaskInfo(id: $0.id.uuidString, title: $0.title) }
        return ReviewContextResult(
            organization: BriefInfo(name: target.organization.name, brief: target.organization.brief),
            project: target.project.map { BriefInfo(name: $0.name, brief: $0.brief) },
            openTasks: Array(open)
        )
    }

    /** Files a model-written card. A message that was already seen yields a duplicate result rather than an error. */
    func fileReview(_ params: FileReviewParams) throws -> FileReviewResult {
        let workspace = try store.loadWorkspace()
        let target = try resolveTarget(
            mappingId: params.mappingId,
            organizationId: params.organizationId,
            projectId: params.projectId,
            in: workspace
        )
        let timestamp = now()

        var existingID: UUID?
        if let text = params.existingTaskId, !text.isEmpty {
            if let id = UUID(uuidString: text), let task = workspace.tasksByID[id], task.status.isOpen,
               (organizationID(of: task, in: workspace) ?? Organization.personalID) == target.organization.id {
                existingID = id
            } else if params.kind == .nextStep {
                throw BridgeFailure.notFound("The task")
            }
        }
        if params.kind == .nextStep && existingID == nil {
            throw BridgeFailure.badParameters("A next step needs a task")
        }

        let sources: [SourceRef]
        if params.kind == .tagged {
            sources = [
                SourceRef(
                    provider: params.provider,
                    account: params.account ?? "",
                    thread: params.thread ?? "",
                    quote: params.quote ?? "",
                    link: (params.link ?? "").isEmpty ? nil : params.link,
                    time: params.time ?? timestamp
                )
            ]
        } else {
            sources = []
        }

        let blocker = params.blockingQuestion?.trimmed ?? ""
        let estimate = params.suggestedEstimateMinutes ?? 0
        let card = ReviewCard(
            kind: params.kind,
            provider: params.provider,
            sourceMessageID: params.sourceMessageId,
            organizationID: target.organization.id,
            projectID: target.project?.id,
            summary: params.summary,
            context: TaskContext(
                situation: params.situation,
                whyItMatters: params.whyItMatters,
                doneWhen: params.doneWhen,
                nextAction: params.nextAction,
                openQuestions: params.openQuestions ?? [],
                sources: sources
            ),
            blockingQuestion: blocker.isEmpty ? nil : blocker,
            existingTaskID: existingID,
            suggestedTitle: params.suggestedTitle,
            suggestedPriority: Priority(rawValue: params.suggestedPriority ?? 3) ?? .p3,
            suggestedEstimateMinutes: estimate > 0 ? estimate : nil,
            createdAt: timestamp
        )

        do {
            try store.insertReview(card)
        } catch ReviewError.duplicateSource {
            return FileReviewResult(reviewId: nil, duplicate: true)
        }
        return FileReviewResult(reviewId: card.id.uuidString, duplicate: false)
    }

    func recordIgnored(_ params: IgnoredParams) throws -> IgnoredResult {
        try store.recordIgnored(
            provider: params.provider,
            sourceMessageID: params.sourceMessageId,
            reason: params.reason ?? "",
            now: now()
        )
        return IgnoredResult(recorded: true)
    }

    func whatsappAuthGet() -> WhatsappAuthValue {
        let value = secrets.get(SecretName.whatsappAuth)
        return WhatsappAuthValue(value: (value ?? "").isEmpty ? nil : value)
    }

    /** Stores the linked-device login. An empty value signs the device out. */
    func whatsappAuthSet(_ params: WhatsappAuthParams) throws -> IgnoredResult {
        if params.value.isEmpty {
            secrets.remove(SecretName.whatsappAuth)
        } else {
            try secrets.set(params.value, for: SecretName.whatsappAuth)
        }
        return IgnoredResult(recorded: true)
    }

    /** Fetches a fresh Microsoft access token for one account. */
    func teamsToken(_ params: TeamsTokenParams) async throws -> Data {
        guard let tokenProvider else { throw BridgeFailure.notFound("A Microsoft sign-in") }
        let token = try await tokenProvider(params.account)
        return try encode(TeamsTokenResult(token: token))
    }

    /** Tasks that deserve a suggested next step today, described for the model. */
    func nextStepCandidates(_ params: NextStepParams) throws -> NextStepResult {
        let workspace = try store.loadWorkspace()
        let tasks = NextStepSelector.candidates(
            workspace: workspace,
            now: now(),
            calendar: calendar,
            limit: params.limit ?? NextStepSelector.maximum
        )
        let candidates = tasks.map { task in
            NextStepCandidateInfo(
                taskId: task.id.uuidString,
                title: task.title,
                organizationId: (organizationID(of: task, in: workspace) ?? Organization.personalID).uuidString,
                projectId: task.projectID?.uuidString,
                description: SessionPrompt.brief(for: task, in: workspace, calendar: calendar)
            )
        }
        return NextStepResult(candidates: candidates)
    }
}

/** Finds the Microsoft account that a Teams mapping refers to. */
enum TeamsAccounts {
    /** Matches by label or email, ignoring case. Falls back to the only Teams-capable account when there is exactly one. */
    static func match(_ name: String, in accounts: [CalendarAccount]) -> CalendarAccount? {
        let teams = accounts.filter { $0.vendor == .microsoft && $0.capabilities.contains(.teams) }
        let wanted = name.trimmed.lowercased()
        if let found = teams.first(where: { $0.label.lowercased() == wanted || $0.email.lowercased() == wanted }) {
            return found
        }
        return teams.count == 1 ? teams.first : nil
    }
}
