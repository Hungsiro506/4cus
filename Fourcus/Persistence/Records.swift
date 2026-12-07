import Foundation
import GRDB

extension Organization: FetchableRecord, PersistableRecord {
    static let databaseTableName = "organization"
}

extension Project: FetchableRecord, PersistableRecord {
    static let databaseTableName = "project"
}

extension WorkTask: FetchableRecord, PersistableRecord {
    static let databaseTableName = "task"
}

extension ReviewCard: FetchableRecord, PersistableRecord {
    static let databaseTableName = "reviewCard"
}

extension WorkSession: FetchableRecord, PersistableRecord {
    static let databaseTableName = "workSession"
}

extension WatchMapping: FetchableRecord, PersistableRecord {
    static let databaseTableName = "watchMapping"
}

extension FocusInterval: FetchableRecord, PersistableRecord {
    static let databaseTableName = "focusInterval"
}

extension CalendarAccount: FetchableRecord, PersistableRecord {
    static let databaseTableName = "calendarAccount"
}

extension CalendarSource: FetchableRecord, PersistableRecord {
    static let databaseTableName = "calendarSource"
}

extension BusyInterval: FetchableRecord, PersistableRecord {
    static let databaseTableName = "busyInterval"
}

/** Remembers a message the model judged not to be work, so it is never sent again. */
struct IgnoredMessage: Codable, Equatable, Identifiable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "ignoredMessage"

    var sourceMessageID: String
    var provider: SourceProvider
    var reason: String
    var createdAt: Date

    var id: String { sourceMessageID }
}

/** One key and JSON value in the settings table. */
struct SettingRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "setting"

    var key: String
    var value: String
}
