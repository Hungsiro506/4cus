import Foundation

/** A company, or the built-in Personal organization. */
struct Organization: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var brief: String
    var isPersonal: Bool
    var sortOrder: Int

    static let personalID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    init(id: UUID = UUID(), name: String, brief: String = "", isPersonal: Bool = false, sortOrder: Int = 0) {
        self.id = id
        self.name = name
        self.brief = brief
        self.isPersonal = isPersonal
        self.sortOrder = sortOrder
    }
}

/** A long-term body of work that belongs to one organization. */
struct Project: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var organizationID: UUID
    var name: String
    var outcome: String
    var brief: String
    var targetDate: Date?
    var sortOrder: Int

    static let developmentID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    static let lifeID = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!

    init(id: UUID = UUID(), organizationID: UUID, name: String, outcome: String = "", brief: String = "", targetDate: Date? = nil, sortOrder: Int = 0) {
        self.id = id
        self.organizationID = organizationID
        self.name = name
        self.outcome = outcome
        self.brief = brief
        self.targetDate = targetDate
        self.sortOrder = sortOrder
    }
}

/** The schedulable unit of work. */
struct WorkTask: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var title: String
    var projectID: UUID?
    var priority: Priority
    var estimateMinutes: Int?
    var deadline: Date?
    var attention: Attention
    var status: TaskStatus
    var context: TaskContext
    var blocks: [TimeBlock]
    var pinned: Bool
    var dependsOn: [UUID]
    var recallAt: Date?
    var parkedReason: String?
    var createdAt: Date
    var updatedAt: Date
    var completedAt: Date?

    init(
        id: UUID = UUID(),
        title: String,
        projectID: UUID? = nil,
        priority: Priority = .p3,
        estimateMinutes: Int? = nil,
        deadline: Date? = nil,
        attention: Attention = .shallow,
        status: TaskStatus? = nil,
        context: TaskContext = .empty,
        blocks: [TimeBlock] = [],
        pinned: Bool = false,
        dependsOn: [UUID] = [],
        recallAt: Date? = nil,
        parkedReason: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date? = nil,
        completedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.projectID = projectID
        self.priority = priority
        self.estimateMinutes = estimateMinutes
        self.deadline = deadline
        self.attention = attention
        self.status = status ?? (projectID == nil ? .inbox : .ready)
        self.context = context
        self.blocks = blocks
        self.pinned = pinned
        self.dependsOn = dependsOn
        self.recallAt = recallAt
        self.parkedReason = parkedReason
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.completedAt = completedAt
    }

    var isParked: Bool { parkedReason != nil }

    var scheduledStart: Date? { blocks.map(\.start).min() }
    var scheduledEnd: Date? { blocks.map(\.end).max() }

    var scheduledMinutes: Int { blocks.reduce(0) { $0 + $1.minutes } }
}

/** A conversation that the user chose to watch, mapped to where its work belongs. */
struct WatchMapping: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var provider: SourceProvider
    var accountLabel: String
    var conversationID: String
    var conversationName: String
    var conversationKind: ConversationKind
    var organizationID: UUID
    var projectID: UUID?
    var enabled: Bool

    init(id: UUID = UUID(), provider: SourceProvider, accountLabel: String, conversationID: String, conversationName: String, conversationKind: ConversationKind = .channel, organizationID: UUID, projectID: UUID? = nil, enabled: Bool = true) {
        self.id = id
        self.provider = provider
        self.accountLabel = accountLabel
        self.conversationID = conversationID
        self.conversationName = conversationName
        self.conversationKind = conversationKind
        self.organizationID = organizationID
        self.projectID = projectID
        self.enabled = enabled
    }
}

/** The shape of a watched conversation, which decides what counts as a tag. */
enum ConversationKind: String, Codable, CaseIterable, Sendable {
    case channel
    case group
    case direct
}

/** One message turn kept with a Claude session. */
struct SessionMessage: Codable, Hashable, Sendable {
    enum Role: String, Codable, Sendable {
        case user
        case assistant
    }

    var role: Role
    var text: String
    var at: Date
}

/** The Claude working conversation attached to an accepted task. */
struct WorkSession: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var taskID: UUID
    var origin: SourceProvider
    var claudeSessionID: String?
    var title: String
    var messages: [SessionMessage]
    var createdAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(), taskID: UUID, origin: SourceProvider, claudeSessionID: String? = nil, title: String, messages: [SessionMessage] = [], createdAt: Date = Date(), updatedAt: Date? = nil) {
        self.id = id
        self.taskID = taskID
        self.origin = origin
        self.claudeSessionID = claudeSessionID
        self.title = title
        self.messages = messages
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }
}

/** A focus interval, either recurring on weekdays or fixed to a single date. */
struct FocusInterval: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var label: String
    var weekdays: [Int]
    var date: Date?
    var startMinute: Int
    var endMinute: Int

    init(id: UUID = UUID(), label: String = "Focus", weekdays: [Int] = [], date: Date? = nil, startMinute: Int, endMinute: Int) {
        self.id = id
        self.label = label
        self.weekdays = weekdays
        self.date = date
        self.startMinute = startMinute
        self.endMinute = endMinute
    }

    var isRecurring: Bool { date == nil }

    /** The concrete block this interval produces on the day, if any. */
    func block(on day: Date, calendar: Calendar) -> TimeBlock? {
        guard endMinute > startMinute else { return nil }
        let dayStart = calendar.startOfDay(for: day)
        if let date {
            guard calendar.isDate(date, inSameDayAs: dayStart) else { return nil }
        } else {
            let weekday = calendar.component(.weekday, from: dayStart)
            guard weekdays.contains(weekday) else { return nil }
        }
        guard
            let start = calendar.date(atMinuteOfDay: startMinute, on: dayStart),
            let end = calendar.date(atMinuteOfDay: endMinute, on: dayStart)
        else { return nil }
        return TimeBlock(start: start, end: end)
    }
}
