import Foundation

/** Reasons a requested state change is refused. */
enum TransitionError: Error, Equatable, LocalizedError {
    case invalid(action: String, from: TaskStatus)
    case parked
    case noBlocks

    var errorDescription: String? {
        switch self {
        case .invalid(let action, let status): return "Cannot \(action) a task that is \(status.rawValue)"
        case .parked: return "This task is parked until its question is answered"
        case .noBlocks: return "A schedule needs at least one time block"
        }
    }
}

extension WorkTask {
    /** Moves a ready or scheduled task into doing. */
    mutating func start(now: Date) throws {
        guard status == .ready || status == .scheduled else {
            throw TransitionError.invalid(action: "start", from: status)
        }
        if isParked { throw TransitionError.parked }
        status = .doing
        updatedAt = now
    }

    /** Marks an open task done and clears its schedule. */
    mutating func complete(now: Date) throws {
        guard status != .done else { throw TransitionError.invalid(action: "complete", from: status) }
        status = .done
        completedAt = now
        updatedAt = now
        pinned = false
        recallAt = nil
        parkedReason = nil
    }

    /** Brings a done task back to the queue. */
    mutating func reopen(now: Date) throws {
        guard status == .done else { throw TransitionError.invalid(action: "reopen", from: status) }
        status = projectID == nil ? .inbox : .ready
        completedAt = nil
        blocks = []
        pinned = false
        updatedAt = now
    }

    /** Returns the task to the queue and records what is missing and when to look again. */
    mutating func park(reason: String, recallAt: Date, now: Date) throws {
        guard status != .done else { throw TransitionError.invalid(action: "park", from: status) }
        if status != .inbox { status = .ready }
        blocks = []
        pinned = false
        parkedReason = reason.trimmed.isEmpty ? "Waiting for more information" : reason.trimmed
        self.recallAt = recallAt
        updatedAt = now
    }

    /** Clears the parked state once the user has seen the recall. */
    mutating func acknowledgeRecall(now: Date) {
        parkedReason = nil
        recallAt = nil
        updatedAt = now
    }

    /** Places the task on the timeline. */
    mutating func place(blocks newBlocks: [TimeBlock], pinned isPinned: Bool, now: Date) throws {
        guard status == .ready || status == .scheduled else {
            throw TransitionError.invalid(action: "schedule", from: status)
        }
        if isParked { throw TransitionError.parked }
        guard !newBlocks.isEmpty else { throw TransitionError.noBlocks }
        blocks = newBlocks.sorted { $0.start < $1.start }
        pinned = isPinned
        status = .scheduled
        updatedAt = now
    }

    /** Removes the task from the timeline and returns it to the queue. */
    mutating func unschedule(now: Date) throws {
        guard status == .scheduled else { throw TransitionError.invalid(action: "unschedule", from: status) }
        blocks = []
        pinned = false
        status = .ready
        updatedAt = now
    }

    /** Assigns a project, which moves an inbox task into the ready queue. */
    mutating func assign(projectID newProject: UUID?, now: Date) {
        projectID = newProject
        if status == .inbox, newProject != nil {
            status = .ready
        }
        if status == .ready, newProject == nil {
            status = .inbox
        }
        updatedAt = now
    }
}
