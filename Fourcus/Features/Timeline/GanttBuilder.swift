import Foundation

/** One rectangle in a day column. */
struct GanttBlock: Identifiable, Equatable {
    enum Style: Equatable {
        case solid
        case ghost
        case draft
    }

    var id: String
    var taskID: UUID?
    var title: String
    var minutes: MinuteRange
    var organizationID: UUID?
    var style: Style
    var pinned: Bool
    var late: Bool
}

/** A labelled stretch of the day, used for focus time. */
struct GanttBand: Identifiable, Equatable {
    var id: String
    var label: String
    var minutes: MinuteRange
}

/** Everything one day column draws. */
struct GanttDay: Identifiable, Equatable {
    var day: Date
    var working: MinuteRange?
    var focus: [GanttBand]
    var busy: [MinuteRange]
    var blocks: [GanttBlock]

    var id: Date { day }
}

/** Turns the workspace into what each day column draws. */
enum GanttBuilder {
    /** Builds the column for one day, including proposed and in-progress placements. */
    static func day(_ day: Date, workspace: Workspace, proposal: ScheduleProposal?, placement: PlacementDraft?, calendar: Calendar) -> GanttDay {
        let working = workspace.settings.workingHours.block(on: day, calendar: calendar)
            .flatMap { TimelineLayout.segment(of: $0, on: day, calendar: calendar) }

        let focus = workspace.focusIntervals.compactMap { interval -> GanttBand? in
            guard let block = interval.block(on: day, calendar: calendar), let part = TimelineLayout.segment(of: block, on: day, calendar: calendar) else { return nil }
            return GanttBand(id: interval.id.uuidString, label: interval.label, minutes: part)
        }

        let busy = workspace.enabledBusyBlocks().compactMap { TimelineLayout.segment(of: $0, on: day, calendar: calendar) }

        var blocks: [GanttBlock] = []
        let hidden = placement?.taskID

        for task in workspace.tasks where task.id != hidden && (task.status == .scheduled || task.status == .doing) {
            for (index, block) in task.blocks.enumerated() {
                guard let part = TimelineLayout.segment(of: block, on: day, calendar: calendar) else { continue }
                blocks.append(GanttBlock(
                    id: "\(task.id.uuidString):\(index)",
                    taskID: task.id,
                    title: task.title,
                    minutes: part,
                    organizationID: workspace.organization(of: task)?.id,
                    style: .solid,
                    pinned: task.pinned,
                    late: task.deadline.map { block.end > $0 } ?? false
                ))
            }
        }

        if let proposal {
            for planned in proposal.plan.placements {
                guard let task = workspace.tasksByID[planned.taskID] else { continue }
                for (index, block) in planned.blocks.enumerated() {
                    guard let part = TimelineLayout.segment(of: block, on: day, calendar: calendar) else { continue }
                    blocks.append(GanttBlock(
                        id: "proposal:\(task.id.uuidString):\(index)",
                        taskID: task.id,
                        title: task.title,
                        minutes: part,
                        organizationID: workspace.organization(of: task)?.id,
                        style: .ghost,
                        pinned: false,
                        late: planned.missesDeadline
                    ))
                }
            }
        }

        if let placement, let task = workspace.tasksByID[placement.taskID],
           let part = TimelineLayout.segment(of: placement.block, on: day, calendar: calendar) {
            blocks.append(GanttBlock(
                id: "draft:\(task.id.uuidString)",
                taskID: task.id,
                title: task.title,
                minutes: part,
                organizationID: workspace.organization(of: task)?.id,
                style: .draft,
                pinned: false,
                late: task.deadline.map { placement.block.end > $0 } ?? false
            ))
        }

        return GanttDay(day: day, working: working, focus: focus, busy: busy, blocks: blocks)
    }

    /** Every block the columns might draw, used to size the visible hours. */
    static func allBlocks(workspace: Workspace, proposal: ScheduleProposal?, placement: PlacementDraft?) -> [TimeBlock] {
        var blocks = workspace.tasks.filter { $0.status == .scheduled || $0.status == .doing }.flatMap(\.blocks)
        blocks += workspace.enabledBusyBlocks()
        blocks += proposal?.plan.placements.flatMap(\.blocks) ?? []
        if let placement {
            blocks.append(placement.block)
        }
        return blocks
    }
}

/** A stable color per organization. */
enum OrgPalette {
    /** The hue for an organization, spread by its position in the list. */
    static func hue(for organizationID: UUID?, organizations: [Organization]) -> Double {
        guard let organizationID, let index = organizations.firstIndex(where: { $0.id == organizationID }) else { return 0.6 }
        let step = 0.618033988749895
        return (Double(index) * step + 0.08).truncatingRemainder(dividingBy: 1)
    }
}
