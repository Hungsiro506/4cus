import Foundation

/** What a snapshot carries. OAuth tokens, API keys, WhatsApp auth, and all calendar data stay out. */
struct PortableData: Equatable, Sendable {
    static let formatVersion = 1

    var organizations: [Organization]
    var projects: [Project]
    var tasks: [WorkTask]
    var reviews: [ReviewCard]
    var sessions: [WorkSession]
    var mappings: [WatchMapping]
    var focusIntervals: [FocusInterval]
    var ignored: [IgnoredMessage]
    var settings: AppSettings

    /** Builds the portable part of a workspace in a stable order, with machine-specific settings blanked. */
    init(workspace: Workspace, ignored: [IgnoredMessage]) {
        organizations = workspace.organizations.sorted { ($0.sortOrder, $0.name, $0.id.uuidString) < ($1.sortOrder, $1.name, $1.id.uuidString) }
        projects = workspace.projects.sorted { ($0.sortOrder, $0.name, $0.id.uuidString) < ($1.sortOrder, $1.name, $1.id.uuidString) }
        tasks = workspace.tasks.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
        reviews = workspace.reviews.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
        sessions = workspace.sessions.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
        mappings = workspace.mappings.sorted { ($0.conversationName, $0.id.uuidString) < ($1.conversationName, $1.id.uuidString) }
        focusIntervals = workspace.focusIntervals.sorted { ($0.startMinute, $0.label, $0.id.uuidString) < ($1.startMinute, $1.label, $1.id.uuidString) }
        self.ignored = ignored.sorted { $0.sourceMessageID < $1.sourceMessageID }
        settings = Self.portable(workspace.settings)
    }

    init(
        organizations: [Organization],
        projects: [Project],
        tasks: [WorkTask],
        reviews: [ReviewCard],
        sessions: [WorkSession],
        mappings: [WatchMapping],
        focusIntervals: [FocusInterval],
        ignored: [IgnoredMessage],
        settings: AppSettings
    ) {
        self.organizations = organizations
        self.projects = projects
        self.tasks = tasks
        self.reviews = reviews
        self.sessions = sessions
        self.mappings = mappings
        self.focusIntervals = focusIntervals
        self.ignored = ignored
        self.settings = settings
    }

    /** Settings that make sense on another machine. Paths and client IDs stay local. */
    static func portable(_ settings: AppSettings) -> AppSettings {
        var copy = settings
        copy.snapshotDirectory = ""
        copy.sessionDirectory = ""
        copy.agentDirectory = ""
        copy.nodePath = ""
        copy.claudePath = ""
        copy.googleClientID = ""
        copy.microsoftClientID = ""
        copy.microsoftTenant = "common"
        return copy
    }

    /** Settings after a restore: the snapshot's preferences with this machine's paths and client IDs kept. */
    static func merged(restored: AppSettings, local: AppSettings) -> AppSettings {
        var copy = restored
        copy.snapshotDirectory = local.snapshotDirectory
        copy.sessionDirectory = local.sessionDirectory
        copy.agentDirectory = local.agentDirectory
        copy.nodePath = local.nodePath
        copy.claudePath = local.claudePath
        copy.googleClientID = local.googleClientID
        copy.microsoftClientID = local.microsoftClientID
        copy.microsoftTenant = local.microsoftTenant
        return copy
    }

    /** Drops records that point at things the snapshot does not contain, so restoring cannot break foreign keys. */
    func sanitized() -> PortableData {
        var copy = self
        let organizationIDs = Set(organizations.map(\.id))
        copy.projects = projects.filter { organizationIDs.contains($0.organizationID) }
        let projectIDs = Set(copy.projects.map(\.id))

        copy.tasks = tasks.map { task in
            var fixed = task
            if let projectID = fixed.projectID, !projectIDs.contains(projectID) {
                fixed.projectID = nil
            }
            if fixed.projectID == nil, fixed.status == .ready || fixed.status == .scheduled {
                fixed.status = .inbox
                fixed.blocks = []
                fixed.pinned = false
            }
            return fixed
        }
        let taskIDs = Set(copy.tasks.map(\.id))

        copy.reviews = reviews
            .filter { organizationIDs.contains($0.organizationID) }
            .map { card in
                var fixed = card
                if let projectID = fixed.projectID, !projectIDs.contains(projectID) {
                    fixed.projectID = nil
                }
                return fixed
            }
        copy.sessions = sessions.filter { taskIDs.contains($0.taskID) }
        copy.mappings = mappings
            .filter { organizationIDs.contains($0.organizationID) }
            .map { mapping in
                var fixed = mapping
                if let projectID = fixed.projectID, !projectIDs.contains(projectID) {
                    fixed.projectID = nil
                }
                return fixed
            }
        return copy
    }
}
