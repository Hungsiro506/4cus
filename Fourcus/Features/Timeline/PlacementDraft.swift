import Foundation

/** A block the user is moving around the timeline before committing it. */
struct PlacementDraft: Equatable {
    enum Conflict: Equatable {
        case busy
        case task(UUID)
        case outsideWorkingHours
        case inThePast
    }

    static let stepMinutes = 15

    var taskID: UUID
    var start: Date
    var minutes: Int

    var block: TimeBlock {
        TimeBlock(start: start, end: start.addingTimeInterval(TimeInterval(minutes) * 60))
    }

    /** The draft moved earlier or later by a number of minutes. */
    func moved(byMinutes delta: Int) -> PlacementDraft {
        var copy = self
        copy.start = start.addingTimeInterval(TimeInterval(delta) * 60)
        return copy
    }

    /** The draft moved to another day at the same clock time. */
    func moved(byDays delta: Int, calendar: Calendar) -> PlacementDraft {
        var copy = self
        copy.start = calendar.date(byAdding: .day, value: delta, to: start) ?? start
        return copy
    }

    /** Everything the block runs into. Conflicts are advisory; the user can still place it. */
    func conflicts(in workspace: Workspace, now: Date, calendar: Calendar) -> [Conflict] {
        var found: [Conflict] = []
        let candidate = block

        if candidate.start < now {
            found.append(.inThePast)
        }

        let day = calendar.startOfDay(for: candidate.start)
        let working = workspace.settings.workingHours.block(on: day, calendar: calendar)
        if let working {
            if candidate.start < working.start || candidate.end > working.end {
                found.append(.outsideWorkingHours)
            }
        } else {
            found.append(.outsideWorkingHours)
        }

        if workspace.enabledBusyBlocks().contains(where: { $0.overlaps(candidate) }) {
            found.append(.busy)
        }

        for task in workspace.tasks where task.id != taskID && (task.status == .scheduled || task.status == .doing) {
            if task.blocks.contains(where: { $0.overlaps(candidate) }) {
                found.append(.task(task.id))
            }
        }
        return found
    }

    /** A short sentence describing the conflicts, or nil when the spot is clear. */
    static func describe(_ conflicts: [Conflict], workspace: Workspace) -> String? {
        guard !conflicts.isEmpty else { return nil }
        let parts = conflicts.map { conflict -> String in
            switch conflict {
            case .busy: return "overlaps calendar busy time"
            case .task(let id): return "overlaps \(workspace.tasksByID[id]?.title ?? "another task")"
            case .outsideWorkingHours: return "outside working hours"
            case .inThePast: return "in the past"
            }
        }
        return parts.joined(separator: ", ")
    }
}

/** A plan the user has not accepted yet. */
struct ScheduleProposal: Equatable {
    var mode: ScheduleMode
    var plan: SchedulePlan
}
