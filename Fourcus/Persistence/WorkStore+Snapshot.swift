import Foundation
import GRDB

extension WorkStore {
    /** Messages the watchers decided to ignore, kept so restored data does not resurface them. */
    func ignoredMessages() throws -> [IgnoredMessage] {
        try queue.read { try IgnoredMessage.fetchAll($0) }
    }

    /** The portable part of the current data. */
    func portableData() throws -> PortableData {
        try queue.read { db in
            PortableData(workspace: try Self.fetchWorkspace(db), ignored: try IgnoredMessage.fetchAll(db))
        }
    }

    /**
     Replaces tasks, projects, organizations, reviews, sessions, mappings, focus intervals, and ignored messages with the snapshot's.
     Calendar accounts and busy time are left alone. Personal and its Development and Life projects always survive.
     */
    func restore(_ snapshot: PortableData) throws {
        var data = snapshot.sanitized()
        let personal = data.organizations.filter(\.isPersonal)
        guard personal.allSatisfy({ $0.id == Organization.personalID }) else {
            throw SnapshotError.invalid("more than one Personal organization")
        }
        for index in data.organizations.indices where data.organizations[index].id == Organization.personalID {
            data.organizations[index].isPersonal = true
        }

        try queue.write { db in
            let local = try Self.loadSettings(db)

            _ = try ReviewCard.deleteAll(db)
            _ = try WorkSession.deleteAll(db)
            _ = try WorkTask.deleteAll(db)
            _ = try WatchMapping.deleteAll(db)
            _ = try FocusInterval.deleteAll(db)
            _ = try IgnoredMessage.deleteAll(db)

            try db.execute(sql: "DELETE FROM organization WHERE isPersonal = 0")
            let keep = [Project.developmentID, Project.lifeID] + data.projects.map(\.id)
            _ = try Project.filter(!keep.contains(Column("id"))).deleteAll(db)

            for organization in data.organizations { try organization.save(db) }
            for project in data.projects { try project.save(db) }
            for task in data.tasks { try task.save(db) }
            for card in data.reviews { try card.save(db) }
            for session in data.sessions { try session.save(db) }
            for mapping in data.mappings { try mapping.save(db) }
            for interval in data.focusIntervals { try interval.save(db) }
            for message in data.ignored { try message.save(db) }

            let merged = PortableData.merged(restored: data.settings, local: local)
            let encoded = String(decoding: try JSONEncoder().encode(merged), as: UTF8.self)
            try SettingRecord(key: "app", value: encoded).save(db)

            try Self.repairOrphans(db)
        }
    }
}
