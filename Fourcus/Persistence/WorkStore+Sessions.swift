import Foundation
import GRDB

extension WorkStore {
    /** The task's newest session, or a fresh one that is not yet stored. */
    private static func newestSession(for task: WorkTask, in db: Database, now: Date) throws -> WorkSession {
        let existing = try WorkSession
            .filter(Column("taskID") == task.id)
            .order(Column("updatedAt").desc)
            .fetchOne(db)
        return existing ?? WorkSession(taskID: task.id, origin: .planner, title: task.title, createdAt: now)
    }

    /** Records a message on the task's newest session, creating the session when the task has none. */
    @discardableResult
    func appendSessionMessage(
        taskID: UUID,
        role: SessionMessage.Role,
        text: String,
        claudeSessionID: String? = nil,
        now: Date = Date()
    ) throws -> WorkSession {
        try queue.write { db in
            guard let task = try WorkTask.fetchOne(db, id: taskID) else { throw StoreError.notFound }
            var session = try Self.newestSession(for: task, in: db, now: now)
            session.messages.append(SessionMessage(role: role, text: text, at: now))
            if let claudeSessionID, !claudeSessionID.isEmpty { session.claudeSessionID = claudeSessionID }
            session.updatedAt = now
            try session.save(db)
            return session
        }
    }

    /** Remembers the Claude session id on the task's newest session so the next turn can resume it. */
    func setClaudeSessionID(taskID: UUID, claudeSessionID: String, now: Date = Date()) throws {
        guard !claudeSessionID.isEmpty else { return }
        try queue.write { db in
            guard let task = try WorkTask.fetchOne(db, id: taskID) else { throw StoreError.notFound }
            var session = try Self.newestSession(for: task, in: db, now: now)
            session.claudeSessionID = claudeSessionID
            session.updatedAt = now
            try session.save(db)
        }
    }
}
