import Foundation
import GRDB

/** Reasons a store operation is refused. */
enum StoreError: Error, Equatable, LocalizedError {
    case notFound
    case personalProtected

    var errorDescription: String? {
        switch self {
        case .notFound: return "That item no longer exists"
        case .personalProtected: return "The Personal organization cannot be deleted"
        }
    }
}

/** The single writer for all app data. Every mutation goes through here. */
final class WorkStore {
    static let ignoredLimit = 100

    let database: AppDatabase

    var queue: DatabaseQueue { database.queue }

    init(database: AppDatabase) {
        self.database = database
    }

    /** Reads every table into one workspace value. */
    static func fetchWorkspace(_ db: Database) throws -> Workspace {
        var workspace = Workspace()
        workspace.organizations = try Organization.order(Column("sortOrder"), Column("name")).fetchAll(db)
        workspace.projects = try Project.order(Column("sortOrder"), Column("name")).fetchAll(db)
        workspace.tasks = try WorkTask.order(Column("createdAt")).fetchAll(db)
        workspace.reviews = try ReviewCard.order(Column("createdAt")).fetchAll(db)
        workspace.sessions = try WorkSession.order(Column("createdAt")).fetchAll(db)
        workspace.mappings = try WatchMapping.order(Column("conversationName")).fetchAll(db)
        workspace.focusIntervals = try FocusInterval.order(Column("startMinute")).fetchAll(db)
        workspace.calendarAccounts = try CalendarAccount.order(Column("createdAt")).fetchAll(db)
        workspace.calendarSources = try CalendarSource.order(Column("name")).fetchAll(db)
        workspace.busyIntervals = try BusyInterval.order(Column("start")).fetchAll(db)
        workspace.ignored = try IgnoredMessage.order(Column("createdAt").desc).limit(Self.ignoredLimit).fetchAll(db)
        workspace.settings = try loadSettings(db)
        return workspace
    }

    /** Loads the current workspace once. */
    func loadWorkspace() throws -> Workspace {
        try queue.read { try Self.fetchWorkspace($0) }
    }

    /** Starts observing all tables and reports a fresh workspace after every change. */
    func observe(onError: @escaping (Error) -> Void, onChange: @escaping (Workspace) -> Void) -> AnyDatabaseCancellable {
        ValueObservation
            .tracking { db in try Self.fetchWorkspace(db) }
            .start(in: queue, onError: onError, onChange: onChange)
    }

    static func loadSettings(_ db: Database) throws -> AppSettings {
        guard
            let record = try SettingRecord.fetchOne(db, key: "app"),
            let data = record.value.data(using: .utf8),
            let settings = try? JSONDecoder().decode(AppSettings.self, from: data)
        else { return AppSettings() }
        return settings
    }

    /** Stores the settings record. */
    func saveSettings(_ settings: AppSettings) throws {
        let data = try JSONEncoder().encode(settings)
        let text = String(decoding: data, as: UTF8.self)
        try queue.write { db in
            try SettingRecord(key: "app", value: text).save(db)
        }
    }

    func settings() throws -> AppSettings {
        try queue.read { try Self.loadSettings($0) }
    }

    /** Creates or updates an organization. */
    func save(_ organization: Organization) throws {
        try queue.write { db in try organization.save(db) }
    }

    /** Deletes an organization and its projects. Personal is protected. */
    func deleteOrganization(id: UUID) throws {
        try queue.write { db in
            guard let organization = try Organization.fetchOne(db, id: id) else { throw StoreError.notFound }
            if organization.isPersonal { throw StoreError.personalProtected }
            try organization.delete(db)
            try Self.repairOrphans(db)
        }
    }

    /** Creates or updates a project. */
    func save(_ project: Project) throws {
        try queue.write { db in try project.save(db) }
    }

    /** Deletes a project. Its tasks return to the Inbox. */
    func deleteProject(id: UUID) throws {
        try queue.write { db in
            guard let project = try Project.fetchOne(db, id: id) else { throw StoreError.notFound }
            try project.delete(db)
            try Self.repairOrphans(db)
        }
    }

    static func repairOrphans(_ db: Database) throws {
        try db.execute(sql: "UPDATE task SET status = 'inbox', blocks = '[]', pinned = 0 WHERE projectID IS NULL AND status IN ('ready', 'scheduled')")
        try db.execute(sql: "UPDATE watchMapping SET projectID = NULL WHERE projectID IS NOT NULL AND projectID NOT IN (SELECT id FROM project)")
        try db.execute(sql: "UPDATE reviewCard SET projectID = NULL WHERE projectID IS NOT NULL AND projectID NOT IN (SELECT id FROM project)")
    }

    /** Creates or updates a task. */
    func save(_ task: WorkTask) throws {
        try queue.write { db in try task.save(db) }
    }

    /** Reads a task, applies a change, and saves it in one transaction so a concurrent writer cannot be overwritten. */
    @discardableResult
    func mutateTask(id: UUID, _ change: (inout WorkTask) throws -> Void) throws -> WorkTask {
        try queue.write { db in
            guard var task = try WorkTask.fetchOne(db, id: id) else { throw StoreError.notFound }
            try change(&task)
            try task.save(db)
            return task
        }
    }

    /** Creates or updates several tasks in one transaction. */
    func save(tasks: [WorkTask]) throws {
        try queue.write { db in
            for task in tasks { try task.save(db) }
        }
    }

    /** Deletes a task and the sessions attached to it. */
    func deleteTask(id: UUID) throws {
        try queue.write { db in
            _ = try WorkTask.deleteOne(db, id: id)
        }
    }

    /** Creates or updates a Claude session record. */
    func save(_ session: WorkSession) throws {
        try queue.write { db in try session.save(db) }
    }

    /** Creates or updates a watch mapping. */
    func save(_ mapping: WatchMapping) throws {
        try queue.write { db in try mapping.save(db) }
    }

    func deleteMapping(id: UUID) throws {
        try queue.write { db in _ = try WatchMapping.deleteOne(db, id: id) }
    }

    /** Creates or updates a focus interval. */
    func save(_ interval: FocusInterval) throws {
        try queue.write { db in try interval.save(db) }
    }

    func deleteFocusInterval(id: UUID) throws {
        try queue.write { db in _ = try FocusInterval.deleteOne(db, id: id) }
    }

    /**
     Files a review card. The card must carry full context and its source message must be new.
     */
    func insertReview(_ card: ReviewCard) throws {
        try card.validate()
        try queue.write { db in
            let exists = try ReviewCard.filter(Column("sourceMessageID") == card.sourceMessageID).fetchCount(db) > 0
            let ignored = try IgnoredMessage.filter(Column("sourceMessageID") == card.sourceMessageID).fetchCount(db) > 0
            if exists || ignored { throw ReviewError.duplicateSource(card.sourceMessageID) }
            try card.insert(db)
        }
    }

    /** True when a message was already turned into a card or judged not to be work. */
    func hasSeen(sourceMessageID: String) throws -> Bool {
        try queue.read { db in
            let card = try ReviewCard.filter(Column("sourceMessageID") == sourceMessageID).fetchCount(db) > 0
            let ignored = try IgnoredMessage.filter(Column("sourceMessageID") == sourceMessageID).fetchCount(db) > 0
            return card || ignored
        }
    }

    /** Remembers that a message was reviewed and found not relevant. */
    func recordIgnored(provider: SourceProvider, sourceMessageID: String, reason: String, now: Date = Date()) throws {
        try queue.write { db in
            let record = IgnoredMessage(sourceMessageID: sourceMessageID, provider: provider, reason: reason, createdAt: now)
            try record.save(db)
        }
    }

    /**
     Accepts an open card. The resulting task is saved and linked to a session that carries the review text.
     */
    @discardableResult
    func acceptReview(id: UUID, now: Date = Date(), calendar: Calendar = .current) throws -> WorkTask {
        try queue.write { db in
            guard var card = try ReviewCard.fetchOne(db, id: id) else { throw StoreError.notFound }
            let settings = try Self.loadSettings(db)
            let tasks = try WorkTask.fetchAll(db)
            let lookup = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
            let outcome = try card.accept(existingTasks: lookup, now: now, recallHour: settings.defaultRecallHour, calendar: calendar)
            let task = outcome.task
            try task.save(db)

            let reviewText = Self.reviewMessage(for: card)
            let message = SessionMessage(role: .assistant, text: reviewText, at: now)
            let existing = try WorkSession
                .filter(Column("taskID") == task.id)
                .order(Column("updatedAt").desc)
                .fetchOne(db)
            if var session = existing {
                session.messages.append(message)
                session.updatedAt = now
                try session.update(db)
            } else {
                let session = WorkSession(taskID: task.id, origin: card.provider, title: task.title, messages: [message], createdAt: now)
                try session.insert(db)
            }

            card.status = .accepted
            card.resolvedAt = now
            card.resultTaskID = task.id
            try card.update(db)
            return task
        }
    }

    /** Dismisses an open card. */
    func dismissReview(id: UUID, now: Date = Date()) throws {
        try queue.write { db in
            guard var card = try ReviewCard.fetchOne(db, id: id) else { throw StoreError.notFound }
            guard card.status == .open else { throw ReviewError.notOpen }
            card.status = .dismissed
            card.resolvedAt = now
            try card.update(db)
        }
    }

    static func reviewMessage(for card: ReviewCard) -> String {
        var lines = [card.summary]
        if !card.context.nextAction.isBlank {
            lines.append("Next step: \(card.context.nextAction)")
        }
        if !card.context.openQuestions.isEmpty {
            lines.append("Open questions: " + card.context.openQuestions.joined(separator: "; "))
        }
        return lines.joined(separator: "\n\n")
    }

    /** Stores a connected account together with its calendars. */
    func save(account: CalendarAccount, sources: [CalendarSource]) throws {
        try queue.write { db in
            try account.save(db)
            for source in sources {
                let existing = try CalendarSource
                    .filter(Column("accountID") == account.id && Column("remoteID") == source.remoteID)
                    .fetchOne(db)
                if var current = existing {
                    current.name = source.name
                    try current.update(db)
                } else {
                    try source.insert(db)
                }
            }
        }
    }

    /** Disconnects an account and drops its calendars and cached busy time. */
    func deleteAccount(id: UUID) throws {
        try queue.write { db in _ = try CalendarAccount.deleteOne(db, id: id) }
    }

    func setSource(id: UUID, enabled: Bool) throws {
        try queue.write { db in
            guard var source = try CalendarSource.fetchOne(db, id: id) else { throw StoreError.notFound }
            source.enabled = enabled
            try source.update(db)
        }
    }

    /** Replaces the cached busy time of one calendar and records when it was refreshed. */
    func replaceBusy(sourceID: UUID, intervals: [BusyInterval], refreshedAt: Date) throws {
        try queue.write { db in
            _ = try BusyInterval.filter(Column("sourceID") == sourceID).deleteAll(db)
            for interval in intervals { try interval.insert(db) }
            if var source = try CalendarSource.fetchOne(db, id: sourceID) {
                source.lastRefreshedAt = refreshedAt
                try source.update(db)
            }
        }
    }
}
