import Foundation

/** The screens reachable with the g prefix. */
enum Screen: String, CaseIterable, Hashable, Sendable {
    case today
    case remaining
    case inbox
    case review
    case week
    case day
    case integrations

    var title: String {
        switch self {
        case .today: return "Today"
        case .remaining: return "Remaining"
        case .inbox: return "Inbox"
        case .review: return "Review"
        case .week: return "Week"
        case .day: return "Day"
        case .integrations: return "Integrations"
        }
    }

    var isTimeline: Bool { self == .week || self == .day }

    /** True for the screens drawn as a keyboard list with the scope sidebar and inspector. */
    var isQueueList: Bool {
        switch self {
        case .today, .remaining, .inbox, .review: return true
        case .week, .day, .integrations: return false
        }
    }
}

/** One selectable line in a queue screen. */
struct QueueRow: Identifiable, Hashable {
    enum Kind: Hashable {
        case review(UUID)
        case recall(UUID)
        case scheduled(UUID)
        case remaining(UUID)
        case inbox(UUID)
        case ignored(String)
    }

    var kind: Kind

    var id: String {
        switch kind {
        case .review(let id): return "review:\(id.uuidString)"
        case .recall(let id): return "recall:\(id.uuidString)"
        case .scheduled(let id): return "scheduled:\(id.uuidString)"
        case .remaining(let id): return "remaining:\(id.uuidString)"
        case .inbox(let id): return "inbox:\(id.uuidString)"
        case .ignored(let id): return "ignored:\(id)"
        }
    }

    var reviewID: UUID? {
        if case .review(let id) = kind { return id }
        return nil
    }

    var taskID: UUID? {
        switch kind {
        case .review, .ignored: return nil
        case .recall(let id), .scheduled(let id), .remaining(let id), .inbox(let id): return id
        }
    }

    var ignoredID: String? {
        if case .ignored(let id) = kind { return id }
        return nil
    }

    var isRecall: Bool {
        if case .recall = kind { return true }
        return false
    }
}

/** A titled group of rows. */
struct QueueSection: Identifiable, Hashable {
    var id: String
    var title: String
    var rows: [QueueRow]
}

enum QueueRows {
    /** Builds the sections a screen shows. Today carries review, recall, scheduled, and remaining work. */
    static func sections(for screen: Screen, workspace: Workspace, now: Date, calendar: Calendar, anchor: Date? = nil, scope: WorkScope = .all) -> [QueueSection] {
        let queue = screen.isTimeline ? workspace : workspace.filtered(by: scope)
        let reviews = QueueQueries.openReviews(queue.reviews)
        let recall = QueueQueries.recall(queue.tasks, now: now, windowDays: workspace.settings.deadlineWindowDays, calendar: calendar)
        let today = QueueQueries.today(queue.tasks, now: now, calendar: calendar)
        let remaining = QueueQueries.remaining(queue.tasks)
        let inbox = QueueQueries.inbox(queue.tasks)

        let reviewSection = QueueSection(id: "review", title: "Review", rows: reviews.map { QueueRow(kind: .review($0.id)) })
        let recallSection = QueueSection(id: "recall", title: "Recall", rows: recall.map { QueueRow(kind: .recall($0.task.id)) })
        let todaySection = QueueSection(id: "today", title: "Today", rows: today.map { QueueRow(kind: .scheduled($0.id)) })
        let remainingSection = QueueSection(id: "remaining", title: "Remaining", rows: remaining.map { QueueRow(kind: .remaining($0.id)) })
        let inboxSection = QueueSection(id: "inbox", title: "Inbox", rows: inbox.map { QueueRow(kind: .inbox($0.id)) })

        let ignored = scope == .all ? workspace.ignored : []
        let ignoredSection = QueueSection(id: "ignored", title: "Ignored by the model", rows: ignored.map { QueueRow(kind: .ignored($0.sourceMessageID)) })

        switch screen {
        case .today:
            return [reviewSection, recallSection, todaySection, remainingSection]
        case .review:
            return [reviewSection, ignoredSection]
        case .integrations:
            return []
        case .remaining:
            return [remainingSection]
        case .inbox:
            return [inboxSection]
        case .week, .day:
            let range = TimelineLayout.range(for: screen, anchor: anchor ?? now, calendar: calendar)
            let placed = timelineTasks(workspace.tasks, in: range)
            let placedSection = QueueSection(id: "timeline", title: screen.title, rows: placed.map { QueueRow(kind: .scheduled($0.id)) })
            return [placedSection, remainingSection]
        }
    }

    /** Scheduled or in-progress tasks with a block inside the range, ordered by their first block in it. */
    static func timelineTasks(_ tasks: [WorkTask], in range: TimeBlock) -> [WorkTask] {
        func firstStart(_ task: WorkTask) -> Date {
            task.blocks.filter { $0.overlaps(range) }.map(\.start).min() ?? .distantFuture
        }
        return tasks
            .filter { ($0.status == .scheduled || $0.status == .doing) && $0.blocks.contains { $0.overlaps(range) } }
            .sorted { firstStart($0) < firstStart($1) }
    }

    /** The flat list of rows in display order. */
    static func flatten(_ sections: [QueueSection]) -> [QueueRow] {
        sections.flatMap(\.rows)
    }
}
