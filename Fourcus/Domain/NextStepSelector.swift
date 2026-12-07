import Foundation

/** Picks the few tasks worth a next-step suggestion when the app opens. */
enum NextStepSelector {
    static let maximum = 3

    /**
     Recall items first, then unscheduled P1 and P2 tasks.
     A task already named by an open card, or by any card made today, is skipped.
     */
    static func candidates(workspace: Workspace, now: Date, calendar: Calendar, limit: Int = maximum) -> [WorkTask] {
        let cap = min(max(limit, 0), maximum)
        let recall = QueueQueries
            .recall(workspace.tasks, now: now, windowDays: workspace.settings.deadlineWindowDays, calendar: calendar)
            .map(\.task)
        let urgent = workspace.tasks
            .filter { $0.status == .ready && !$0.isParked && $0.priority <= .p2 && $0.blocks.isEmpty }
            .sorted(by: QueueQueries.isOrderedBefore)

        var blocked = Set<UUID>()
        for card in workspace.reviews {
            guard let id = card.existingTaskID else { continue }
            if card.status == .open || calendar.isDate(card.createdAt, inSameDayAs: now) {
                blocked.insert(id)
            }
        }

        var picked: [WorkTask] = []
        var seen = Set<UUID>()
        for task in recall + urgent where !blocked.contains(task.id) && seen.insert(task.id).inserted {
            picked.append(task)
            if picked.count == cap { break }
        }
        return picked
    }
}
