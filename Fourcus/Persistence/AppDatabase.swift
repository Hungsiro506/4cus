import Foundation
import GRDB

/** Owns the SQLite connection, the schema migrations, and the seeded Personal organization. */
final class AppDatabase {
    let queue: DatabaseQueue

    /** Opens or creates the database file and brings the schema up to date. */
    init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        queue = try DatabaseQueue(path: url.path)
        try AppDatabase.migrator.migrate(queue)
    }

    /** Creates a throwaway in-memory database, used by tests. */
    init() throws {
        queue = try DatabaseQueue()
        try AppDatabase.migrator.migrate(queue)
    }

    /** The default location inside Application Support. */
    static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("4cus", isDirectory: true).appendingPathComponent("fourcus.sqlite")
    }

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1_core") { db in
            try db.create(table: "organization") { table in
                table.primaryKey("id", .blob)
                table.column("name", .text).notNull()
                table.column("brief", .text).notNull().defaults(to: "")
                table.column("isPersonal", .boolean).notNull().defaults(to: false)
                table.column("sortOrder", .integer).notNull().defaults(to: 0)
            }

            try db.execute(sql: """
                CREATE TRIGGER organization_keep_personal
                BEFORE DELETE ON organization
                WHEN OLD.isPersonal = 1
                BEGIN
                    SELECT RAISE(ABORT, 'The Personal organization cannot be deleted');
                END
                """)

            try db.create(table: "project") { table in
                table.primaryKey("id", .blob)
                table.column("organizationID", .blob).notNull().indexed().references("organization", onDelete: .cascade)
                table.column("name", .text).notNull()
                table.column("outcome", .text).notNull().defaults(to: "")
                table.column("brief", .text).notNull().defaults(to: "")
                table.column("targetDate", .datetime)
                table.column("sortOrder", .integer).notNull().defaults(to: 0)
            }

            try db.create(table: "task") { table in
                table.primaryKey("id", .blob)
                table.column("title", .text).notNull()
                table.column("projectID", .blob).indexed().references("project", onDelete: .setNull)
                table.column("priority", .integer).notNull()
                table.column("estimateMinutes", .integer)
                table.column("deadline", .datetime)
                table.column("attention", .text).notNull()
                table.column("status", .text).notNull().indexed()
                table.column("context", .text).notNull()
                table.column("blocks", .text).notNull()
                table.column("pinned", .boolean).notNull().defaults(to: false)
                table.column("dependsOn", .text).notNull()
                table.column("recallAt", .datetime)
                table.column("parkedReason", .text)
                table.column("createdAt", .datetime).notNull()
                table.column("updatedAt", .datetime).notNull()
                table.column("completedAt", .datetime)
            }

            try db.create(table: "reviewCard") { table in
                table.primaryKey("id", .blob)
                table.column("kind", .text).notNull()
                table.column("provider", .text).notNull()
                table.column("sourceMessageID", .text).notNull().unique()
                table.column("organizationID", .blob).notNull().indexed().references("organization", onDelete: .cascade)
                table.column("projectID", .blob)
                table.column("summary", .text).notNull()
                table.column("context", .text).notNull()
                table.column("blockingQuestion", .text)
                table.column("existingTaskID", .blob)
                table.column("suggestedTitle", .text).notNull()
                table.column("suggestedPriority", .integer).notNull()
                table.column("suggestedEstimateMinutes", .integer)
                table.column("status", .text).notNull().indexed()
                table.column("createdAt", .datetime).notNull()
                table.column("resolvedAt", .datetime)
                table.column("resultTaskID", .blob)
            }

            try db.create(table: "workSession") { table in
                table.primaryKey("id", .blob)
                table.column("taskID", .blob).notNull().indexed().references("task", onDelete: .cascade)
                table.column("origin", .text).notNull()
                table.column("claudeSessionID", .text)
                table.column("title", .text).notNull()
                table.column("messages", .text).notNull()
                table.column("createdAt", .datetime).notNull()
                table.column("updatedAt", .datetime).notNull()
            }

            try db.create(table: "watchMapping") { table in
                table.primaryKey("id", .blob)
                table.column("provider", .text).notNull()
                table.column("accountLabel", .text).notNull()
                table.column("conversationID", .text).notNull()
                table.column("conversationName", .text).notNull()
                table.column("conversationKind", .text).notNull()
                table.column("organizationID", .blob).notNull().indexed().references("organization", onDelete: .cascade)
                table.column("projectID", .blob)
                table.column("enabled", .boolean).notNull().defaults(to: true)
                table.uniqueKey(["provider", "accountLabel", "conversationID"])
            }

            try db.create(table: "focusInterval") { table in
                table.primaryKey("id", .blob)
                table.column("label", .text).notNull()
                table.column("weekdays", .text).notNull()
                table.column("date", .datetime)
                table.column("startMinute", .integer).notNull()
                table.column("endMinute", .integer).notNull()
            }

            try db.create(table: "calendarAccount") { table in
                table.primaryKey("id", .blob)
                table.column("vendor", .text).notNull()
                table.column("label", .text).notNull()
                table.column("email", .text).notNull()
                table.column("capabilities", .text).notNull()
                table.column("createdAt", .datetime).notNull()
            }

            try db.create(table: "calendarSource") { table in
                table.primaryKey("id", .blob)
                table.column("accountID", .blob).notNull().indexed().references("calendarAccount", onDelete: .cascade)
                table.column("remoteID", .text).notNull()
                table.column("name", .text).notNull()
                table.column("enabled", .boolean).notNull().defaults(to: false)
                table.column("lastRefreshedAt", .datetime)
                table.uniqueKey(["accountID", "remoteID"])
            }

            try db.create(table: "busyInterval") { table in
                table.primaryKey("id", .blob)
                table.column("sourceID", .blob).notNull().indexed().references("calendarSource", onDelete: .cascade)
                table.column("start", .datetime).notNull()
                table.column("end", .datetime).notNull()
            }

            try db.create(table: "ignoredMessage") { table in
                table.primaryKey("sourceMessageID", .text)
                table.column("provider", .text).notNull()
                table.column("reason", .text).notNull()
                table.column("createdAt", .datetime).notNull()
            }

            try db.create(table: "setting") { table in
                table.primaryKey("key", .text)
                table.column("value", .text).notNull()
            }

            try Organization(id: Organization.personalID, name: "Personal", brief: "Personal development and personal life.", isPersonal: true, sortOrder: 0).insert(db)
            try Project(id: Project.developmentID, organizationID: Organization.personalID, name: "Development", outcome: "Grow skills and craft.", sortOrder: 0).insert(db)
            try Project(id: Project.lifeID, organizationID: Organization.personalID, name: "Life", outcome: "Keep personal matters in order.", sortOrder: 1).insert(db)
        }

        return migrator
    }
}
