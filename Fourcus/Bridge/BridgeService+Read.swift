import Foundation

struct WorkListParams: Decodable {
    var includeDone: Bool?
    var scope: BridgeScope?
}

struct TaskGetParams: Decodable {
    var taskId: String
    var scope: BridgeScope?
}

struct SessionsListParams: Decodable {
    var taskId: String?
    var scope: BridgeScope?
}

struct OrganizationDTO: Encodable, Equatable {
    var id: String
    var name: String
    var brief: String
    var isPersonal: Bool
}

struct ProjectDTO: Encodable, Equatable {
    var id: String
    var organizationId: String
    var name: String
    var outcome: String
    var brief: String
    var targetDate: Date?
}

struct TaskSummaryDTO: Encodable, Equatable {
    var id: String
    var title: String
    var projectId: String?
    var organizationId: String?
    var priority: Int
    var status: String
    var deadline: Date?
    var estimateMinutes: Int?
    var parked: Bool
    var parkedReason: String?
    var nextAction: String
}

struct SourceDTO: Encodable, Equatable {
    var provider: String
    var account: String
    var thread: String
    var quote: String
    var link: String?
    var time: Date
}

struct ContextDTO: Encodable, Equatable {
    var situation: String
    var whyItMatters: String
    var doneWhen: String
    var nextAction: String
    var openQuestions: [String]
    var sources: [SourceDTO]
}

struct SessionSummaryDTO: Encodable, Equatable {
    var id: String
    var taskId: String
    var title: String
    var origin: String
    var claudeSessionId: String?
    var updatedAt: Date
    var messageCount: Int
    var lastMessage: String
}

struct WorkListResult: Encodable, Equatable {
    var organizations: [OrganizationDTO]
    var projects: [ProjectDTO]
    var tasks: [TaskSummaryDTO]
}

struct TaskDetailResult: Encodable, Equatable {
    var task: TaskSummaryDTO
    var context: ContextDTO
    var sessions: [SessionSummaryDTO]
}

struct SessionsListResult: Encodable, Equatable {
    var sessions: [SessionSummaryDTO]
}

extension BridgeService {
    func summary(of task: WorkTask, in workspace: Workspace) -> TaskSummaryDTO {
        TaskSummaryDTO(
            id: task.id.uuidString,
            title: task.title,
            projectId: task.projectID?.uuidString,
            organizationId: organizationID(of: task, in: workspace)?.uuidString,
            priority: task.priority.rawValue,
            status: task.status.rawValue,
            deadline: task.deadline,
            estimateMinutes: task.estimateMinutes,
            parked: task.isParked,
            parkedReason: task.parkedReason,
            nextAction: task.context.nextAction
        )
    }

    func summary(of session: WorkSession) -> SessionSummaryDTO {
        SessionSummaryDTO(
            id: session.id.uuidString,
            taskId: session.taskID.uuidString,
            title: session.title,
            origin: session.origin.rawValue,
            claudeSessionId: session.claudeSessionID,
            updatedAt: session.updatedAt,
            messageCount: session.messages.count,
            lastMessage: String((session.messages.last?.text ?? "").prefix(400))
        )
    }

    func contextDTO(_ context: TaskContext) -> ContextDTO {
        ContextDTO(
            situation: context.situation,
            whyItMatters: context.whyItMatters,
            doneWhen: context.doneWhen,
            nextAction: context.nextAction,
            openQuestions: context.openQuestions,
            sources: context.sources.map {
                SourceDTO(provider: $0.provider.rawValue, account: $0.account, thread: $0.thread, quote: $0.quote, link: $0.link, time: $0.time)
            }
        )
    }

    func listWork(_ params: WorkListParams) throws -> WorkListResult {
        let workspace = try store.loadWorkspace()
        let allowed = try allowedOrganizations(params.scope, in: workspace)
        let includeDone = params.includeDone ?? false

        let organizations = workspace.organizations.filter { allowed?.contains($0.id) ?? true }
        let visibleOrganizations = Set(organizations.map(\.id))
        let projects = workspace.projects.filter { visibleOrganizations.contains($0.organizationID) }
        let visibleProjects = Set(projects.map(\.id))

        let tasks = workspace.tasks.filter { task in
            if !includeDone && !task.status.isOpen { return false }
            guard allowed != nil else { return true }
            guard let projectID = task.projectID else { return false }
            return visibleProjects.contains(projectID)
        }

        return WorkListResult(
            organizations: organizations.map {
                OrganizationDTO(id: $0.id.uuidString, name: $0.name, brief: $0.brief, isPersonal: $0.isPersonal)
            },
            projects: projects.map {
                ProjectDTO(id: $0.id.uuidString, organizationId: $0.organizationID.uuidString, name: $0.name, outcome: $0.outcome, brief: $0.brief, targetDate: $0.targetDate)
            },
            tasks: tasks.map { summary(of: $0, in: workspace) }
        )
    }

    func getTask(_ params: TaskGetParams) throws -> TaskDetailResult {
        let workspace = try store.loadWorkspace()
        let task = try scopedTask(id: params.taskId, scope: params.scope, in: workspace)
        return TaskDetailResult(
            task: summary(of: task, in: workspace),
            context: contextDTO(task.context),
            sessions: workspace.sessions(for: task.id).prefix(3).map { summary(of: $0) }
        )
    }

    func listSessions(_ params: SessionsListParams) throws -> SessionsListResult {
        let workspace = try store.loadWorkspace()
        if let taskText = params.taskId, !taskText.isEmpty {
            let task = try scopedTask(id: taskText, scope: params.scope, in: workspace)
            return SessionsListResult(sessions: workspace.sessions(for: task.id).map { summary(of: $0) })
        }
        let allowed = try allowedOrganizations(params.scope, in: workspace)
        let sessions = workspace.sessions.filter { session in
            guard let allowed else { return true }
            guard let task = workspace.tasksByID[session.taskID], let organization = organizationID(of: task, in: workspace) else { return false }
            return allowed.contains(organization)
        }
        return SessionsListResult(sessions: sessions.sorted { $0.updatedAt > $1.updatedAt }.map { summary(of: $0) })
    }
}
