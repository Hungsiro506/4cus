import Foundation

/** The slice of work a queue screen shows: everything, the unassigned inbox, one organization, or one project. */
enum WorkScope: Hashable, Sendable {
    case all
    case inbox
    case organization(UUID)
    case project(UUID)

    /** True when a task belongs to the scope. */
    func includes(_ task: WorkTask, in workspace: Workspace) -> Bool {
        switch self {
        case .all:
            return true
        case .inbox:
            return task.projectID == nil
        case .organization(let id):
            return workspace.project(task.projectID)?.organizationID == id
        case .project(let id):
            return task.projectID == id
        }
    }

    /** True when a review card belongs to the scope. */
    func includes(_ card: ReviewCard) -> Bool {
        switch self {
        case .all:
            return true
        case .inbox:
            return card.projectID == nil
        case .organization(let id):
            return card.organizationID == id
        case .project(let id):
            return card.projectID == id
        }
    }
}

extension Workspace {
    /** A copy that keeps only the tasks and review cards inside the scope. The organizations and projects are unchanged. */
    func filtered(by scope: WorkScope) -> Workspace {
        guard scope != .all else { return self }
        var copy = self
        copy.tasks = tasks.filter { scope.includes($0, in: self) }
        copy.reviews = reviews.filter { scope.includes($0) }
        return copy
    }
}
