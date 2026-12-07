import Foundation

extension AppModel {
    var timelineDays: [Date] {
        TimelineLayout.days(for: screen, anchor: timelineAnchor, calendar: calendar)
    }

    /** Moves the visible period earlier or later. */
    func shiftTimeline(by steps: Int) {
        timelineAnchor = TimelineLayout.shifted(timelineAnchor, screen: screen, steps: steps, calendar: calendar)
    }

    /** Brings the timeline back to the current day. */
    func jumpToNow() {
        timelineAnchor = Date()
    }

    /** Starts placing the selected task by hand, beginning at its current spot or the earliest free one. */
    func scheduleSelection() {
        guard let task = selectedTask else { return }
        guard task.status == .ready || task.status == .scheduled else {
            show("This task cannot be placed")
            return
        }
        guard !task.isParked else {
            show("Parked tasks cannot be placed. Acknowledge the recall first")
            return
        }

        let start = task.status == .scheduled ? task.scheduledStart : FirstFit.start(for: task, in: workspace, now: Date(), calendar: calendar)
        guard let start else {
            show("No free time in the next two weeks")
            return
        }

        let minutes = task.status == .scheduled && task.scheduledMinutes > 0
            ? task.scheduledMinutes
            : max(task.estimateMinutes ?? 30, PlacementDraft.stepMinutes)

        let taskID = task.id
        if !screen.isTimeline {
            screen = .day
            selectedRowID = rows.first { $0.taskID == taskID }?.id
        }
        timelineAnchor = start
        placement = PlacementDraft(taskID: taskID, start: start, minutes: minutes)
    }

    /** Nudges the block being placed by whole steps. A large step moves by an hour. */
    func movePlacement(steps: Int, large: Bool) {
        guard let draft = placement else { return }
        let unit = large ? 60 : PlacementDraft.stepMinutes
        placement = draft.moved(byMinutes: steps * unit)
        if let moved = placement {
            timelineAnchor = moved.start
        }
    }

    /** Moves the block being placed to another day. */
    func movePlacement(days: Int) {
        guard let draft = placement else { return }
        placement = draft.moved(byDays: days, calendar: calendar)
        if let moved = placement {
            timelineAnchor = moved.start
        }
    }

    /** Changes the length of the block being placed. */
    func resizePlacement(steps: Int) {
        guard var draft = placement else { return }
        draft.minutes = max(draft.minutes + steps * PlacementDraft.stepMinutes, PlacementDraft.stepMinutes)
        placement = draft
    }

    /** Places and pins the task where the draft sits. */
    func commitPlacement() {
        guard let draft = placement, var task = workspace.tasksByID[draft.taskID] else {
            placement = nil
            return
        }
        attempt {
            try task.place(blocks: [draft.block], pinned: true, now: Date())
            try store.save(task)
            show("Placed \(Formatters.dayAndClock(draft.start, calendar: calendar))")
            placement = nil
        }
    }

    /** Drops the placement without changing the task. */
    func cancelPlacement() {
        placement = nil
    }

    /** What the draft collides with, as a sentence for the status line. */
    var placementConflictText: String? {
        guard let draft = placement else { return nil }
        let conflicts = draft.conflicts(in: workspace, now: Date(), calendar: calendar)
        return PlacementDraft.describe(conflicts, workspace: workspace)
    }

    /** Pins or unpins the selected scheduled task so replanning keeps it where it is. */
    func togglePinOnSelection() {
        guard var task = selectedTask, task.status == .scheduled else {
            show("Only scheduled tasks can be pinned")
            return
        }
        attempt {
            task.pinned.toggle()
            task.updatedAt = Date()
            try store.save(task)
            show(task.pinned ? "Pinned" : "Unpinned")
        }
    }

    /** Removes the selected task from the timeline and returns it to the queue. */
    func unscheduleSelection() {
        guard var task = selectedTask, task.status == .scheduled else { return }
        attempt {
            try task.unschedule(now: Date())
            try store.save(task)
            show("Back in the queue")
        }
    }

    /** Computes a plan and shows it on the timeline without applying it. */
    func proposePlan(mode: ScheduleMode) {
        let plan = Scheduler.plan(SchedulerInput(workspace: workspace, now: Date(), calendar: calendar, mode: mode))
        proposal = ScheduleProposal(mode: mode, plan: plan)
        if !screen.isTimeline {
            screen = .week
        }
        timelineAnchor = Date()
        updateSettings { $0.scheduleMode = mode }
    }

    /** Applies the proposed plan: places what it placed and returns unpinned leftovers to the queue. */
    func applyProposal() {
        guard let current = proposal else { return }
        let now = Date()
        let placedIDs = Set(current.plan.placements.map(\.taskID))
        var updated: [WorkTask] = []

        attempt {
            for placement in current.plan.placements {
                guard var task = workspace.tasksByID[placement.taskID] else { continue }
                try task.place(blocks: placement.blocks, pinned: false, now: now)
                updated.append(task)
            }
            for task in workspace.tasks where task.status == .scheduled && !task.pinned && !placedIDs.contains(task.id) {
                var copy = task
                try copy.unschedule(now: now)
                updated.append(copy)
            }
            try store.save(tasks: updated)
            show("Applied \(current.plan.placements.count) placements")
            proposal = nil
        }
    }

    /** Throws the proposal away. */
    func discardProposal() {
        proposal = nil
    }

    /** Opens the focus interval editor. */
    func addFocusIntervalFromSelection() {
        focusEditorOpen = true
    }
}
