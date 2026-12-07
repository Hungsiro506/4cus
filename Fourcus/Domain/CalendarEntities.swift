import Foundation

/** The vendor behind a connected calendar account. */
enum CalendarVendor: String, Codable, CaseIterable, Sendable {
    case google
    case microsoft

    var label: String {
        switch self {
        case .google: return "Google"
        case .microsoft: return "Microsoft"
        }
    }
}

/** What a connected account is allowed to be used for. */
enum AccountCapability: String, Codable, CaseIterable, Sendable {
    case calendar
    case teams
}

/** A signed-in Google or Microsoft account. Tokens live in the Keychain, never here. */
struct CalendarAccount: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var vendor: CalendarVendor
    var label: String
    var email: String
    var capabilities: [AccountCapability]
    var createdAt: Date

    init(id: UUID = UUID(), vendor: CalendarVendor, label: String, email: String = "", capabilities: [AccountCapability] = [.calendar], createdAt: Date = Date()) {
        self.id = id
        self.vendor = vendor
        self.label = label
        self.email = email
        self.capabilities = capabilities
        self.createdAt = createdAt
    }
}

/** One calendar inside an account that may count as busy time. */
struct CalendarSource: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var accountID: UUID
    var remoteID: String
    var name: String
    var enabled: Bool
    var lastRefreshedAt: Date?

    init(id: UUID = UUID(), accountID: UUID, remoteID: String, name: String, enabled: Bool = false, lastRefreshedAt: Date? = nil) {
        self.id = id
        self.accountID = accountID
        self.remoteID = remoteID
        self.name = name
        self.enabled = enabled
        self.lastRefreshedAt = lastRefreshedAt
    }
}

/** A cached stretch of busy time read from a calendar. Event titles are not kept. */
struct BusyInterval: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var sourceID: UUID
    var start: Date
    var end: Date

    init(id: UUID = UUID(), sourceID: UUID, start: Date, end: Date) {
        self.id = id
        self.sourceID = sourceID
        self.start = start
        self.end = end
    }

    var block: TimeBlock { TimeBlock(start: start, end: end) }
}
