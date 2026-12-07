import Foundation

/** Everything the app shows, loaded from the database as one value. */
struct Workspace: Equatable, Sendable {
    var organizations: [Organization] = []
    var projects: [Project] = []
    var tasks: [WorkTask] = []
    var reviews: [ReviewCard] = []
    var sessions: [WorkSession] = []
    var mappings: [WatchMapping] = []
    var focusIntervals: [FocusInterval] = []
    var calendarAccounts: [CalendarAccount] = []
    var calendarSources: [CalendarSource] = []
    var busyIntervals: [BusyInterval] = []
    var ignored: [IgnoredMessage] = []
    var settings = AppSettings()

    var tasksByID: [UUID: WorkTask] {
        Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
    }

    /** Looks up a project by id. */
    func project(_ id: UUID?) -> Project? {
        guard let id else { return nil }
        return projects.first { $0.id == id }
    }

    /** Looks up an organization by id. */
    func organization(_ id: UUID?) -> Organization? {
        guard let id else { return nil }
        return organizations.first { $0.id == id }
    }

    /** The organization a task belongs to through its project. */
    func organization(of task: WorkTask) -> Organization? {
        organization(project(task.projectID)?.organizationID)
    }

    /**
     The organization a Claude session may see for a task.
     A task with no project falls back to the organization of the review card it came from, then to Personal, so a session is never unscoped.
     */
    func sessionOrganizationID(for task: WorkTask) -> UUID {
        if let id = organization(of: task)?.id { return id }
        let origin = reviews.first { $0.resultTaskID == task.id }?.organizationID
        if let origin, organization(origin) != nil { return origin }
        return Organization.personalID
    }

    /** "Organization / Project" for display, or "Inbox" when the task has no project. */
    func locationLabel(of task: WorkTask) -> String {
        placeLabel(projectID: task.projectID)
    }

    /** "Organization / Project" for a project id, or "Inbox" when there is none. */
    func placeLabel(projectID: UUID?) -> String {
        guard let project = project(projectID) else { return "Inbox" }
        let organizationName = organization(project.organizationID)?.name ?? ""
        return organizationName.isEmpty ? project.name : "\(organizationName) / \(project.name)"
    }

    /** The busy time that comes from calendars the user enabled. */
    func enabledBusyBlocks() -> [TimeBlock] {
        let enabled = Set(calendarSources.filter(\.enabled).map(\.id))
        return busyIntervals.filter { enabled.contains($0.sourceID) }.map(\.block)
    }

    /** Where a task came from: the provider of the review card it was accepted from, or else its first source. */
    func origin(of task: WorkTask) -> SourceProvider? {
        if let card = reviews.first(where: { $0.resultTaskID == task.id && $0.status == .accepted }) {
            return card.provider
        }
        return task.context.sources.first?.provider
    }

    /** Looks up the sessions attached to a task, newest first. */
    func sessions(for taskID: UUID) -> [WorkSession] {
        sessions.filter { $0.taskID == taskID }.sorted { $0.updatedAt > $1.updatedAt }
    }
}
