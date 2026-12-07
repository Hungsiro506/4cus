import Foundation

/** A task that deserves another look, with the reasons it came back. */
struct RecallItem: Identifiable, Equatable {
    enum Reason: Equatable {
        case parked(String)
        case deadline(Date)
    }

    var task: WorkTask
    var reasons: [Reason]

    var id: UUID { task.id }
}

enum QueueQueries {
    /** Ordering for the Remaining list: deadline, then priority, then shorter estimate, then age. */
    static func isOrderedBefore(_ lhs: WorkTask, _ rhs: WorkTask) -> Bool {
        switch (lhs.deadline, rhs.deadline) {
        case let (left?, right?) where left != right:
            return left < right
        case (.some, .none):
            return true
        case (.none, .some):
            return false
        default:
            break
        }
        if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
        switch (lhs.estimateMinutes, rhs.estimateMinutes) {
        case let (left?, right?) where left != right:
            return left < right
        case (.some, .none):
            return true
        case (.none, .some):
            return false
        default:
            break
        }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    /** Ready tasks that are still off the timeline, with parked tasks at the end. */
    static func remaining(_ tasks: [WorkTask]) -> [WorkTask] {
        tasks
            .filter { $0.status == .ready }
            .sorted { lhs, rhs in
                if lhs.isParked != rhs.isParked { return !lhs.isParked }
                return isOrderedBefore(lhs, rhs)
            }
    }

    /** Tasks that have no project yet. */
    static func inbox(_ tasks: [WorkTask]) -> [WorkTask] {
        tasks.filter { $0.status == .inbox }.sorted { $0.createdAt < $1.createdAt }
    }

    /** Scheduled work that touches the day, plus anything already in progress. */
    static func today(_ tasks: [WorkTask], now: Date, calendar: Calendar) -> [WorkTask] {
        let dayStart = calendar.startOfDay(for: now)
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart
        let day = TimeBlock(start: dayStart, end: dayEnd)

        func firstStart(_ task: WorkTask) -> Date {
            task.blocks.filter { $0.overlaps(day) }.map(\.start).min() ?? .distantPast
        }

        return tasks
            .filter { task in
                switch task.status {
                case .doing: return true
                case .scheduled: return task.blocks.contains { $0.overlaps(day) }
                case .inbox, .ready, .done: return false
                }
            }
            .sorted { firstStart($0) < firstStart($1) }
    }

    /**
     Parked tasks whose recall time has arrived, plus open tasks whose deadline is inside the window or already past.
     A task can come back for both reasons.
     */
    static func recall(_ tasks: [WorkTask], now: Date, windowDays: Int, calendar: Calendar) -> [RecallItem] {
        let horizon = calendar.date(byAdding: .day, value: windowDays, to: now) ?? now
        var items: [RecallItem] = []
        for task in tasks where task.status.isOpen {
            var reasons: [RecallItem.Reason] = []
            if let reason = task.parkedReason, let recallAt = task.recallAt, recallAt <= now {
                reasons.append(.parked(reason))
            }
            if let deadline = task.deadline, deadline <= horizon {
                reasons.append(.deadline(deadline))
            }
            if !reasons.isEmpty {
                items.append(RecallItem(task: task, reasons: reasons))
            }
        }
        return items.sorted { lhs, rhs in
            let left = lhs.task.deadline ?? lhs.task.recallAt ?? .distantFuture
            let right = rhs.task.deadline ?? rhs.task.recallAt ?? .distantFuture
            if left != right { return left < right }
            return isOrderedBefore(lhs.task, rhs.task)
        }
    }

    /** Open review cards, oldest first so nothing waits behind newer noise. */
    static func openReviews(_ reviews: [ReviewCard]) -> [ReviewCard] {
        reviews.filter { $0.status == .open }.sorted { $0.createdAt < $1.createdAt }
    }
}
