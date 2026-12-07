import Foundation

/** Every action reachable from the command palette. */
enum AppCommand: String, CaseIterable, Identifiable {
    case goToday
    case goRemaining
    case goInbox
    case goReview
    case goIntegrations
    case goWeek
    case goDay
    case newTask
    case editTask
    case markDone
    case parkTask
    case startTask
    case toggleAttention
    case deleteTask
    case acceptReview
    case dismissReview
    case scheduleTask
    case pinTask
    case unscheduleTask
    case proposeDeepWorkPlan
    case proposeParallelPlan
    case addFocusInterval
    case refreshCalendars
    case pasteThread
    case pauseListeners
    case resumeListeners
    case saveSnapshot
    case restoreSnapshot
    case openSettings
    case newOrganization
    case newProject
    case moveToProject
    case showShortcuts
    case askClaude
    case setUpSlack

    var id: String { rawValue }

    var title: String {
        switch self {
        case .goToday: return "Go to Today"
        case .goRemaining: return "Go to Remaining"
        case .goInbox: return "Go to Inbox"
        case .goReview: return "Go to Review: AI cards and ignored messages"
        case .goIntegrations: return "Go to Integrations: Slack, Teams, WhatsApp, Claude"
        case .goWeek: return "Go to Week timeline"
        case .goDay: return "Go to Day timeline"
        case .newTask: return "New task"
        case .editTask: return "Edit task and context"
        case .markDone: return "Mark task done"
        case .parkTask: return "Park task for later"
        case .startTask: return "Start task"
        case .toggleAttention: return "Toggle deep or shallow attention"
        case .deleteTask: return "Delete task"
        case .acceptReview: return "Accept review or acknowledge recall"
        case .dismissReview: return "Dismiss review"
        case .scheduleTask: return "Place task on the timeline"
        case .pinTask: return "Pin or unpin scheduled task"
        case .unscheduleTask: return "Remove task from the timeline"
        case .proposeDeepWorkPlan: return "Plan: deep work, one project at a time"
        case .proposeParallelPlan: return "Plan: parallel, every project each day"
        case .addFocusInterval: return "Edit focus intervals"
        case .refreshCalendars: return "Refresh calendars"
        case .saveSnapshot: return "Save snapshot"
        case .restoreSnapshot: return "Restore from snapshot"
        case .pasteThread: return "Review a pasted thread"
        case .pauseListeners: return "Pause chat listeners"
        case .resumeListeners: return "Resume chat listeners"
        case .openSettings: return "Open settings"
        case .newOrganization: return "New organization"
        case .newProject: return "New project"
        case .moveToProject: return "Move to project"
        case .showShortcuts: return "Keyboard shortcuts"
        case .askClaude: return "Ask Claude about the selected task"
        case .setUpSlack: return "Set up Slack"
        }
    }

    var hint: String {
        switch self {
        case .goToday: return "g t"
        case .goRemaining: return "g q"
        case .goInbox: return "g i"
        case .goReview: return "g r"
        case .goIntegrations: return "g n"
        case .goWeek: return "g w"
        case .goDay: return "g d"
        case .newTask: return "n"
        case .editTask: return "c"
        case .markDone: return "x"
        case .parkTask: return "r"
        case .startTask: return "b"
        case .toggleAttention: return "m"
        case .deleteTask: return ""
        case .acceptReview: return "a"
        case .dismissReview: return "u"
        case .scheduleTask: return "s"
        case .pinTask: return "p"
        case .unscheduleTask: return "u"
        case .proposeDeepWorkPlan: return ""
        case .proposeParallelPlan: return ""
        case .addFocusInterval: return "f"
        case .refreshCalendars: return ""
        case .saveSnapshot: return "Cmd-S"
        case .restoreSnapshot: return ""
        case .pasteThread: return ""
        case .pauseListeners: return ""
        case .resumeListeners: return ""
        case .openSettings: return "Cmd-,"
        case .newOrganization, .newProject: return ""
        case .moveToProject: return "o"
        case .showShortcuts: return "?"
        case .askClaude: return "i"
        case .setUpSlack: return ""
        }
    }

    var keywords: String {
        switch self {
        case .goToday: return "home review recall"
        case .goRemaining: return "queue list backlog"
        case .goInbox: return "unassigned"
        case .goReview: return "ai cards accept dismiss ignored model inbox"
        case .goIntegrations: return "setup connect slack teams whatsapp claude helper key status listeners"
        case .goWeek: return "gantt calendar"
        case .goDay: return "gantt calendar"
        case .newTask: return "add capture create"
        case .editTask: return "context estimate deadline project"
        case .markDone: return "complete finish"
        case .parkTask: return "later recall waiting blocked"
        case .startTask: return "doing begin"
        case .toggleAttention: return "deep shallow focus"
        case .deleteTask: return "remove"
        case .acceptReview: return "approve file"
        case .dismissReview: return "reject ignore"
        case .scheduleTask: return "schedule place time block calendar"
        case .pinTask: return "lock fix keep"
        case .unscheduleTask: return "queue back remove"
        case .proposeDeepWorkPlan: return "schedule plan auto focus algorithm week"
        case .proposeParallelPlan: return "schedule plan auto parallel algorithm week"
        case .addFocusInterval: return "focus time raycast deep block"
        case .refreshCalendars: return "google microsoft teams outlook busy sync"
        case .saveSnapshot: return "backup export git commit persist"
        case .restoreSnapshot: return "import backup git load"
        case .pasteThread: return "slack teams whatsapp message summarize review context"
        case .pauseListeners: return "stop watch slack teams whatsapp mute"
        case .resumeListeners: return "start watch slack teams whatsapp unmute"
        case .openSettings: return "preferences organizations"
        case .newOrganization: return "company client create add"
        case .newProject: return "create add organization"
        case .moveToProject: return "move assign project organization mark"
        case .showShortcuts: return "keys hotkeys help shortcuts"
        case .askClaude: return "ai session assistant work on task"
        case .setUpSlack: return "connect token integration scopes manifest workspace"
        }
    }

    /** True when the command makes sense for the current selection. */
    @MainActor
    func isAvailable(in model: AppModel) -> Bool {
        switch self {
        case .editTask, .markDone, .parkTask, .startTask, .toggleAttention, .deleteTask, .askClaude:
            return model.selectedTask != nil
        case .scheduleTask:
            return model.selectedTask != nil
        case .pinTask, .unscheduleTask:
            return model.selectedTask?.status == .scheduled
        case .acceptReview:
            return model.selectedReview != nil || (model.selectedRow?.isRecall == true)
        case .dismissReview:
            return model.selectedReview != nil
        case .pauseListeners:
            return !model.workspace.settings.listenersPaused
        case .resumeListeners:
            return model.workspace.settings.listenersPaused
        case .moveToProject:
            return !model.targetTaskIDs.isEmpty
        case .goToday, .goRemaining, .goInbox, .goReview, .goIntegrations, .setUpSlack, .goWeek, .goDay, .newTask, .proposeDeepWorkPlan, .proposeParallelPlan,
             .addFocusInterval, .refreshCalendars, .pasteThread, .saveSnapshot, .restoreSnapshot, .openSettings,
             .newOrganization, .newProject, .showShortcuts:
            return true
        }
    }

    /** Commands matching a typed query, in definition order. */
    @MainActor
    static func matches(_ query: String, in model: AppModel) -> [AppCommand] {
        let terms = query.lowercased().split(separator: " ").map(String.init)
        return allCases.filter { command in
            guard command.isAvailable(in: model) else { return false }
            let haystack = (command.title + " " + command.keywords).lowercased()
            return terms.allSatisfy { haystack.contains($0) }
        }
    }
}
