import Foundation

/** Which part of the workspace a helper call may see. */
struct BridgeScope: Codable, Equatable {
    var organizationId: String?
    var mappingId: String?

    var isEmpty: Bool {
        (organizationId ?? "").isEmpty && (mappingId ?? "").isEmpty
    }
}

/** Reasons a helper request is refused. */
enum BridgeFailure: Error, Equatable, LocalizedError {
    case unknownMethod(String)
    case badParameters(String)
    case outsideScope
    case invalidScope
    case notFound(String)

    var errorDescription: String? {
        switch self {
        case .unknownMethod(let method): return "Unknown method \(method)"
        case .badParameters(let detail): return "Bad parameters: \(detail)"
        case .outsideScope: return "That item is outside the scope of this call"
        case .invalidScope: return "The scope names an organization or mapping that does not exist"
        case .notFound(let what): return "\(what) was not found"
        }
    }
}

/**
 Answers requests that the helper sends to the app.
 The app is the only writer, so proposals become review cards and nothing here schedules work.
 */
final class BridgeService {
    typealias TokenProvider = @Sendable (String) async throws -> String

    let store: WorkStore
    let secrets: SecretStore
    let now: () -> Date
    let calendar: Calendar
    let tokenProvider: TokenProvider?

    init(
        store: WorkStore,
        secrets: SecretStore = InMemorySecretStore(),
        now: @escaping () -> Date = { Date() },
        calendar: Calendar = .current,
        tokenProvider: TokenProvider? = nil
    ) {
        self.store = store
        self.secrets = secrets
        self.now = now
        self.calendar = calendar
        self.tokenProvider = tokenProvider
    }

    /** Runs one request, including the ones that wait on the network. */
    func handleAsync(method: String, params: Data) async throws -> Data {
        if method == "teams.token" { return try await teamsToken(try decode(TeamsTokenParams.self, params)) }
        return try handle(method: method, params: params)
    }

    /** Runs one request and returns its JSON result. */
    func handle(method: String, params: Data) throws -> Data {
        switch method {
        case "work.list": return try encode(listWork(try decode(WorkListParams.self, params)))
        case "task.get": return try encode(getTask(try decode(TaskGetParams.self, params)))
        case "sessions.list": return try encode(listSessions(try decode(SessionsListParams.self, params)))
        case "task.propose": return try encode(propose(try decode(ProposeParams.self, params)))
        case "task.proposeNext": return try encode(proposeNext(try decode(ProposeNextParams.self, params)))
        case "source.attach": return try encode(attachSource(try decode(AttachSourceParams.self, params)))
        case "watch.config": return try encode(watchConfig())
        case "review.seen": return try encode(reviewSeen(try decode(ReviewSeenParams.self, params)))
        case "review.context": return try encode(reviewContext(try decode(ReviewContextParams.self, params)))
        case "review.file": return try encode(fileReview(try decode(FileReviewParams.self, params)))
        case "ignored.record": return try encode(recordIgnored(try decode(IgnoredParams.self, params)))
        case "whatsapp.auth.get": return try encode(whatsappAuthGet())
        case "whatsapp.auth.set": return try encode(whatsappAuthSet(try decode(WhatsappAuthParams.self, params)))
        case "nextsteps.candidates": return try encode(nextStepCandidates(try decode(NextStepParams.self, params)))
        default: throw BridgeFailure.unknownMethod(method)
        }
    }

    func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do {
            return try JSONDecoder.bridge.decode(type, from: data)
        } catch {
            throw BridgeFailure.badParameters(String(describing: error))
        }
    }

    func encode<T: Encodable>(_ value: T) throws -> Data {
        try JSONEncoder.bridge.encode(value)
    }

    /** The organizations a call may see, or nil when the call is not scoped. */
    func allowedOrganizations(_ scope: BridgeScope?, in workspace: Workspace) throws -> Set<UUID>? {
        guard let scope, !scope.isEmpty else { return nil }
        var organizationID: UUID?
        if let mappingText = scope.mappingId, !mappingText.isEmpty {
            guard let id = UUID(uuidString: mappingText), let mapping = workspace.mappings.first(where: { $0.id == id }) else {
                throw BridgeFailure.invalidScope
            }
            organizationID = mapping.organizationID
        } else if let organizationText = scope.organizationId, !organizationText.isEmpty {
            guard let id = UUID(uuidString: organizationText), workspace.organization(id) != nil else {
                throw BridgeFailure.invalidScope
            }
            organizationID = id
        }
        guard let organizationID else { return nil }
        return [organizationID, Organization.personalID]
    }

    /** The organization a task sits in, if it has a project. */
    func organizationID(of task: WorkTask, in workspace: Workspace) -> UUID? {
        workspace.project(task.projectID)?.organizationID
    }

    /** Looks up a task and confirms the scope allows it. */
    func scopedTask(id text: String, scope: BridgeScope?, in workspace: Workspace) throws -> WorkTask {
        guard let id = UUID(uuidString: text), let task = workspace.tasksByID[id] else {
            throw BridgeFailure.notFound("The task")
        }
        if let allowed = try allowedOrganizations(scope, in: workspace) {
            guard let organization = organizationID(of: task, in: workspace), allowed.contains(organization) else {
                throw BridgeFailure.outsideScope
            }
        }
        return task
    }
}

extension JSONDecoder {
    static var bridge: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = BridgeDates.parse(text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not an ISO 8601 date: \(text)"))
        }
        return decoder
    }
}

extension JSONEncoder {
    static var bridge: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

/** Reads ISO 8601 dates with or without fractional seconds. */
enum BridgeDates {
    static func parse(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: text) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: text)
    }
}
