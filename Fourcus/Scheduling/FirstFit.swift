import Foundation

/** Finds the earliest free spot for one task, used when the user starts placing it by hand. */
enum FirstFit {
    /** The earliest start for the task, ignoring its own current blocks. Deep tasks look in focus time first. */
    static func start(for task: WorkTask, in workspace: Workspace, now: Date, calendar: Calendar, horizonDays: Int = 14) -> Date? {
        let minutes = max(task.estimateMinutes ?? SchedulerConfig(mode: .deepWork, horizonDays: 0).defaultEstimateMinutes, 5)
        let held = workspace.tasks
            .filter { $0.id != task.id && ($0.status == .scheduled || $0.status == .doing) }
            .flatMap(\.blocks)
        let earliest = Scheduler.roundedUp(now)
        let book = SlotBook(
            workingHours: workspace.settings.workingHours,
            focusIntervals: workspace.focusIntervals,
            occupied: workspace.enabledBusyBlocks() + held,
            earliest: earliest,
            horizonDays: horizonDays,
            calendar: calendar
        )
        let rules: [FocusRule] = task.attention == .deep && book.hasFocusTime ? [.focusOnly, .any] : [.any]
        for rule in rules {
            if let block = book.fit(minutes: minutes, notBefore: earliest, rule: rule, window: nil) {
                return block.start
            }
        }
        return nil
    }
}
