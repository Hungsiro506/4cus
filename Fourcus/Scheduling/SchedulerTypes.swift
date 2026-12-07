import Foundation

/** Tunable limits for the planner. */
struct SchedulerConfig: Equatable, Sendable {
    var mode: ScheduleMode
    var horizonDays: Int
    var defaultEstimateMinutes = 30
    var minimumChunkMinutes = 15
    var minimumDeepChunkMinutes = 60
    var parallelChunkMinutes = 60
    var parallelDeepChunkMinutes = 90
}

/** Everything the planner needs, with no reference to storage or the clock. */
struct SchedulerInput: Sendable {
    var tasks: [WorkTask]
    var workingHours: WorkingHours
    var focusIntervals: [FocusInterval]
    var busy: [TimeBlock]
    var now: Date
    var calendar: Calendar
    var config: SchedulerConfig

    /** Builds the input from the current workspace. Review cards are never read, so unaccepted suggestions are never planned. */
    init(workspace: Workspace, now: Date, calendar: Calendar, mode: ScheduleMode? = nil) {
        self.tasks = workspace.tasks
        self.workingHours = workspace.settings.workingHours
        self.focusIntervals = workspace.focusIntervals
        self.busy = workspace.enabledBusyBlocks()
        self.now = now
        self.calendar = calendar
        self.config = SchedulerConfig(mode: mode ?? workspace.settings.scheduleMode, horizonDays: workspace.settings.horizonDays)
    }

    init(tasks: [WorkTask], workingHours: WorkingHours, focusIntervals: [FocusInterval], busy: [TimeBlock], now: Date, calendar: Calendar, config: SchedulerConfig) {
        self.tasks = tasks
        self.workingHours = workingHours
        self.focusIntervals = focusIntervals
        self.busy = busy
        self.now = now
        self.calendar = calendar
        self.config = config
    }
}

/** Where the planner proposes to do a task. */
struct Placement: Equatable, Sendable {
    var taskID: UUID
    var blocks: [TimeBlock]
    var missesDeadline: Bool
}

/** Why a task could not be placed. */
enum UnplacedReason: Equatable, Sendable {
    case noCapacity
    case blockedByDependency
}

/** A task the planner left off the timeline. */
struct Unplaced: Equatable, Sendable {
    var taskID: UUID
    var reason: UnplacedReason
}

/** The planner's proposal. Nothing is applied until the user accepts it. */
struct SchedulePlan: Equatable, Sendable {
    var placements: [Placement]
    var unplaced: [Unplaced]

    /** The placement for a task, if it got one. */
    func placement(for taskID: UUID) -> Placement? {
        placements.first { $0.taskID == taskID }
    }
}
