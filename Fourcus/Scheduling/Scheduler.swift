import Foundation

/**
 Proposes a timeline for the open work.

 Pinned and in-progress tasks stay where they are. Parked, inbox, and done tasks are left alone.
 Deep work mode places tasks one after another, grouped by project, with deep tasks inside focus time.
 Parallel mode places deadline-bound work first, then gives every project a slice of each day in turn.
 */
struct Scheduler {
    private enum Readiness {
        case blocked
        case free(Date)
    }

    private struct Progress {
        var task: WorkTask
        var notBefore: Date
        var remaining: Int
        var blocks: [TimeBlock]
    }

    private let input: SchedulerInput
    private let known: Set<UUID>
    private let finished: Set<UUID>
    private let fixedEnds: [UUID: Date]
    private let horizonEnd: Date
    private var book: SlotBook
    private var placed: [UUID: [TimeBlock]] = [:]
    private var placements: [Placement] = []
    private var unplaced: [Unplaced] = []

    /** Runs the planner and returns its proposal. */
    static func plan(_ input: SchedulerInput) -> SchedulePlan {
        var scheduler = Scheduler(input)
        return scheduler.run()
    }

    private init(_ input: SchedulerInput) {
        self.input = input
        known = Set(input.tasks.map(\.id))
        finished = Set(input.tasks.filter { $0.status == .done }.map(\.id))

        let fixed = input.tasks.filter { Scheduler.isFixed($0) }
        var ends: [UUID: Date] = [:]
        for task in fixed {
            ends[task.id] = task.blocks.map(\.end).max() ?? .distantPast
        }
        fixedEnds = ends

        let earliest = Scheduler.roundedUp(input.now)
        horizonEnd = input.calendar.date(byAdding: .day, value: max(input.config.horizonDays, 0), to: input.calendar.startOfDay(for: earliest)) ?? earliest
        book = SlotBook(
            workingHours: input.workingHours,
            focusIntervals: input.focusIntervals,
            occupied: input.busy + fixed.flatMap(\.blocks),
            earliest: earliest,
            horizonDays: input.config.horizonDays,
            calendar: input.calendar
        )
    }

    private static func isFixed(_ task: WorkTask) -> Bool {
        task.status == .doing || (task.status == .scheduled && task.pinned)
    }

    private static func isEligible(_ task: WorkTask) -> Bool {
        guard !task.isParked else { return false }
        switch task.status {
        case .ready: return true
        case .scheduled: return !task.pinned
        case .inbox, .doing, .done: return false
        }
    }

    /** Rounds an instant up to the next quarter hour. */
    static func roundedUp(_ date: Date) -> Date {
        let step: TimeInterval = 15 * 60
        let reference = date.timeIntervalSinceReferenceDate
        return Date(timeIntervalSinceReferenceDate: (reference / step).rounded(.up) * step)
    }

    private mutating func run() -> SchedulePlan {
        let ordered = input.tasks.filter(Scheduler.isEligible).sorted(by: QueueQueries.isOrderedBefore)
        var leftover: [WorkTask]

        switch input.config.mode {
        case .deepWork:
            leftover = placeSequentially(groupedByProject(ordered))
        case .parallel:
            let urgentIDs = urgentClosure(of: ordered)
            let urgent = ordered.filter { urgentIDs.contains($0.id) }
            let rest = ordered.filter { !urgentIDs.contains($0.id) }
            leftover = placeSequentially(urgent)
            leftover += placeInterleaved(rest)
        }

        for task in leftover where !unplaced.contains(where: { $0.taskID == task.id }) {
            switch readiness(of: task) {
            case .blocked: unplaced.append(Unplaced(taskID: task.id, reason: .blockedByDependency))
            case .free: unplaced.append(Unplaced(taskID: task.id, reason: .noCapacity))
            }
        }
        return SchedulePlan(placements: placements, unplaced: unplaced)
    }

    private func groupedByProject(_ ordered: [WorkTask]) -> [WorkTask] {
        let deadlined = ordered.filter { $0.deadline != nil }
        let open = ordered.filter { $0.deadline == nil }
        var rank: [UUID?: Int] = [:]
        for task in open where rank[task.projectID] == nil {
            rank[task.projectID] = rank.count
        }
        let grouped = open.enumerated().sorted { lhs, rhs in
            let left = rank[lhs.element.projectID] ?? 0
            let right = rank[rhs.element.projectID] ?? 0
            return left == right ? lhs.offset < rhs.offset : left < right
        }
        return deadlined + grouped.map(\.element)
    }

    private func urgentClosure(of ordered: [WorkTask]) -> Set<UUID> {
        let byID = Dictionary(uniqueKeysWithValues: ordered.map { ($0.id, $0) })
        var urgent = Set<UUID>()
        var stack = ordered.filter { task in
            guard let deadline = task.deadline else { return false }
            return deadline <= horizonEnd
        }
        while let task = stack.popLast() {
            guard urgent.insert(task.id).inserted else { continue }
            for dependency in task.dependsOn {
                if let upstream = byID[dependency] {
                    stack.append(upstream)
                }
            }
        }
        return urgent
    }

    private func readiness(of task: WorkTask) -> Readiness {
        var latest = input.now
        for dependency in task.dependsOn {
            guard known.contains(dependency) else { continue }
            if finished.contains(dependency) { continue }
            if let blocks = placed[dependency] {
                latest = max(latest, blocks.map(\.end).max() ?? latest)
            } else if let end = fixedEnds[dependency] {
                latest = max(latest, end)
            } else {
                return .blocked
            }
        }
        return .free(latest)
    }

    private func minutes(of task: WorkTask) -> Int {
        max(task.estimateMinutes ?? input.config.defaultEstimateMinutes, 1)
    }

    private func rules(for task: WorkTask) -> [FocusRule] {
        guard book.hasFocusTime else { return [.any] }
        return task.attention == .deep ? [.focusOnly, .any] : [.preferOutside, .any]
    }

    private func interleaveRule(for task: WorkTask) -> FocusRule {
        guard book.hasFocusTime else { return .any }
        return task.attention == .deep ? .focusOnly : .preferOutside
    }

    private func minimumChunk(for task: WorkTask, remaining: Int) -> Int {
        let floor = task.attention == .deep ? input.config.minimumDeepChunkMinutes : input.config.minimumChunkMinutes
        return min(floor, remaining)
    }

    private mutating func placeSequentially(_ tasks: [WorkTask]) -> [WorkTask] {
        var pending = tasks
        while let index = pending.firstIndex(where: { if case .free = readiness(of: $0) { return true } else { return false } }) {
            let task = pending.remove(at: index)
            guard case .free(let notBefore) = readiness(of: task) else { continue }
            if let blocks = placeWhole(task, notBefore: notBefore) {
                record(task, blocks: blocks)
            } else {
                unplaced.append(Unplaced(taskID: task.id, reason: .noCapacity))
            }
        }
        return pending
    }

    private mutating func placeWhole(_ task: WorkTask, notBefore: Date) -> [TimeBlock]? {
        var candidates: [(book: SlotBook, blocks: [TimeBlock])] = []
        for rule in rules(for: task) {
            guard let candidate = attempt(task, notBefore: notBefore, rule: rule) else { continue }
            let meetsDeadline = task.deadline.map { deadline in candidate.blocks.allSatisfy { $0.end <= deadline } } ?? true
            if meetsDeadline {
                book = candidate.book
                return candidate.blocks
            }
            candidates.append(candidate)
        }
        guard let best = candidates.min(by: { ($0.blocks.map(\.end).max() ?? .distantFuture) < ($1.blocks.map(\.end).max() ?? .distantFuture) }) else {
            return nil
        }
        book = best.book
        return best.blocks
    }

    private func attempt(_ task: WorkTask, notBefore: Date, rule: FocusRule) -> (book: SlotBook, blocks: [TimeBlock])? {
        var trial = book
        let total = minutes(of: task)
        if let whole = trial.fit(minutes: total, notBefore: notBefore, rule: rule, window: nil) {
            trial.reserve(whole)
            return (trial, [whole])
        }

        var blocks: [TimeBlock] = []
        var remaining = total
        while remaining > 0 {
            let floor = minimumChunk(for: task, remaining: remaining)
            guard let piece = trial.partialFit(wanted: remaining, minimum: floor, notBefore: notBefore, rule: rule, window: nil) else {
                return nil
            }
            trial.reserve(piece)
            blocks.append(piece)
            remaining -= piece.minutes
        }
        return (trial, blocks.sorted { $0.start < $1.start })
    }

    private mutating func record(_ task: WorkTask, blocks: [TimeBlock]) {
        let sorted = blocks.sorted { $0.start < $1.start }
        placed[task.id] = sorted
        let misses = task.deadline.map { deadline in sorted.contains { $0.end > deadline } } ?? false
        placements.append(Placement(taskID: task.id, blocks: sorted, missesDeadline: misses))
    }

    private mutating func placeInterleaved(_ tasks: [WorkTask]) -> [WorkTask] {
        var projectOrder: [UUID?] = []
        var queues: [UUID?: [WorkTask]] = [:]
        for task in tasks {
            if queues[task.projectID] == nil {
                projectOrder.append(task.projectID)
            }
            queues[task.projectID, default: []].append(task)
        }
        var current: [UUID?: Progress] = [:]

        for offset in 0..<max(input.config.horizonDays, 0) {
            guard
                let day = input.calendar.date(byAdding: .day, value: offset, to: input.calendar.startOfDay(for: input.now)),
                let next = input.calendar.date(byAdding: .day, value: 1, to: day)
            else { continue }
            let window = TimeBlock(start: day, end: next)
            var closed = Set<UUID?>()

            var progressed = true
            while progressed {
                progressed = false
                for key in projectOrder where !closed.contains(key) {
                    if current[key] == nil {
                        current[key] = startNext(in: &queues, key: key)
                    }
                    guard var progress = current[key] else {
                        closed.insert(key)
                        continue
                    }

                    let task = progress.task
                    let cap = task.attention == .deep ? input.config.parallelDeepChunkMinutes : input.config.parallelChunkMinutes
                    let wanted = min(progress.remaining, cap)
                    let floor = minimumChunk(for: task, remaining: progress.remaining)
                    guard let piece = book.partialFit(wanted: wanted, minimum: floor, notBefore: progress.notBefore, rule: interleaveRule(for: task), window: window) else {
                        closed.insert(key)
                        continue
                    }

                    book.reserve(piece)
                    progress.blocks.append(piece)
                    progress.remaining -= piece.minutes
                    progressed = true

                    if progress.remaining <= 0 {
                        record(task, blocks: progress.blocks)
                        current[key] = nil
                        closed.removeAll()
                    } else {
                        current[key] = progress
                    }
                }
            }
        }

        var leftover: [WorkTask] = []
        for key in projectOrder {
            if let progress = current[key] {
                unplaced.append(Unplaced(taskID: progress.task.id, reason: .noCapacity))
                leftover.append(progress.task)
            }
            leftover += queues[key] ?? []
        }
        return leftover
    }

    private func startNext(in queues: inout [UUID?: [WorkTask]], key: UUID?) -> Progress? {
        guard let queue = queues[key] else { return nil }
        for (index, task) in queue.enumerated() {
            guard case .free(let notBefore) = readiness(of: task) else { continue }
            queues[key]?.remove(at: index)
            return Progress(task: task, notBefore: notBefore, remaining: minutes(of: task), blocks: [])
        }
        return nil
    }
}
