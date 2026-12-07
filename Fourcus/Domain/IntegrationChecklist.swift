import Foundation

/** The tabs of the settings window, so other screens can open one directly. */
enum SettingsTab: String, CaseIterable, Hashable, Sendable {
    case organizations
    case calendars
    case watch
    case conversations
    case data
    case general
}

/** How far along one setup step is. */
enum IntegrationStepState: Equatable, Sendable {
    case done
    case todo
    case attention

    var label: String {
        switch self {
        case .done: return "Done"
        case .todo: return "To do"
        case .attention: return "Check"
        }
    }
}

/** What the button on a setup step does. */
enum IntegrationAction: Equatable, Sendable {
    case openSettings(SettingsTab)
    case resumeListeners
}

/** One line of the setup checklist. */
struct IntegrationStep: Identifiable, Equatable, Sendable {
    var id: String
    var title: String
    var detail: String
    var state: IntegrationStepState
    var action: IntegrationAction?
    var actionLabel: String = ""
}

/** Everything the checklist needs to know about this machine and this workspace. */
struct IntegrationInputs: Equatable {
    var hasModelKey = false
    var modelLabel = "Gemini"
    var helperProblem: String?
    var slackWorkspaces: [String] = []
    var teamsAccounts: [String] = []
    var mappings: [WatchMapping] = []
    var paused = false
    var statuses: [ConnectorStatus] = []
}

/** Turns the raw integration state into an ordered setup checklist and a one-line summary. */
enum IntegrationChecklist {
    /** The number of enabled conversations the listeners will read. */
    static func enabledConversations(_ inputs: IntegrationInputs) -> Int {
        inputs.mappings.filter(\.enabled).count
    }

    /** The chat services that have credentials or a live link. */
    static func connectedServices(_ inputs: IntegrationInputs) -> [SourceProvider] {
        var services: [SourceProvider] = []
        if !inputs.slackWorkspaces.isEmpty { services.append(.slack) }
        if !inputs.teamsAccounts.isEmpty { services.append(.teams) }
        if inputs.statuses.contains(where: { $0.name == "whatsapp" && $0.state == "running" }) { services.append(.whatsapp) }
        return services
    }

    /** True when listeners have a key, a working helper, and at least one conversation to read. */
    static func isReady(_ inputs: IntegrationInputs) -> Bool {
        inputs.hasModelKey && inputs.helperProblem == nil && enabledConversations(inputs) > 0
    }

    /** Connectors that report a problem the user can act on. */
    static func troubled(_ inputs: IntegrationInputs) -> [ConnectorStatus] {
        inputs.statuses.filter { $0.state == "error" || $0.state == "needs-login" }
    }

    /** The ordered setup steps. */
    static func steps(_ inputs: IntegrationInputs) -> [IntegrationStep] {
        [keyStep(inputs), helperStep(inputs), serviceStep(inputs), conversationStep(inputs), listeningStep(inputs)]
    }

    /** A short sentence for the status bar. */
    static func summary(_ inputs: IntegrationInputs) -> String {
        if inputs.paused { return "Listeners paused" }
        if !isReady(inputs) {
            let untouched = !inputs.hasModelKey && inputs.mappings.isEmpty && connectedServices(inputs).isEmpty
            return untouched ? "Integrations not set up" : "Integrations need setup"
        }
        if let problem = troubled(inputs).first { return "\(problem.label) needs attention" }
        let running = inputs.statuses.filter { $0.state == "running" }
        if running.isEmpty { return "Starting listeners" }
        let count = enabledConversations(inputs)
        return "Listening to \(count) \(count == 1 ? "conversation" : "conversations")"
    }

    /** What the empty Review list tells the user, based on how far setup got. */
    static func reviewHint(_ inputs: IntegrationInputs) -> String {
        if inputs.paused { return "Listeners are paused. Press g n to resume them." }
        if !inputs.hasModelKey && enabledConversations(inputs) == 0 {
            return "No AI cards yet. Press g n to connect Slack, Teams or WhatsApp, or press Cmd-K and choose Review a pasted thread."
        }
        if !isReady(inputs) { return "Setup is not finished, so no cards can arrive. Press g n to see what is missing." }
        return "Nothing waiting. The model files a card only when a message tags you."
    }

    private static func keyStep(_ inputs: IntegrationInputs) -> IntegrationStep {
        if inputs.hasModelKey {
            return IntegrationStep(id: "key", title: "Watch model key", detail: "\(inputs.modelLabel) key saved in the Keychain.", state: .done)
        }
        return IntegrationStep(
            id: "key",
            title: "Watch model key",
            detail: "Add a \(inputs.modelLabel) API key. The model reads only messages that tag you.",
            state: .todo,
            action: .openSettings(.watch),
            actionLabel: "Add key"
        )
    }

    private static func helperStep(_ inputs: IntegrationInputs) -> IntegrationStep {
        guard let problem = inputs.helperProblem else {
            return IntegrationStep(id: "helper", title: "Helper", detail: "Built and ready. It runs the listeners and Claude sessions.", state: .done)
        }
        return IntegrationStep(
            id: "helper",
            title: "Helper",
            detail: problem,
            state: .todo,
            action: .openSettings(.watch),
            actionLabel: "Open Watch settings"
        )
    }

    private static func serviceStep(_ inputs: IntegrationInputs) -> IntegrationStep {
        let services = connectedServices(inputs)
        if services.isEmpty {
            return IntegrationStep(
                id: "service",
                title: "Connect a chat service",
                detail: "Connect Slack, Teams, or WhatsApp in the cards below.",
                state: .todo
            )
        }
        return IntegrationStep(
            id: "service",
            title: "Connect a chat service",
            detail: services.map(\.displayName).joined(separator: ", ") + " connected.",
            state: .done
        )
    }

    private static func conversationStep(_ inputs: IntegrationInputs) -> IntegrationStep {
        let count = enabledConversations(inputs)
        if count > 0 {
            return IntegrationStep(
                id: "conversations",
                title: "Choose conversations",
                detail: "\(count) \(count == 1 ? "conversation is" : "conversations are") listened to. Nothing else is read.",
                state: .done,
                action: .openSettings(.conversations),
                actionLabel: "Edit"
            )
        }
        return IntegrationStep(
            id: "conversations",
            title: "Choose conversations",
            detail: "Pick the channels and chats to listen to, and the organization each one feeds.",
            state: .todo,
            action: .openSettings(.conversations),
            actionLabel: "Choose"
        )
    }

    private static func listeningStep(_ inputs: IntegrationInputs) -> IntegrationStep {
        if inputs.paused {
            return IntegrationStep(
                id: "listening",
                title: "Listening",
                detail: "Listeners are paused.",
                state: .attention,
                action: .resumeListeners,
                actionLabel: "Resume"
            )
        }
        if !isReady(inputs) {
            return IntegrationStep(id: "listening", title: "Listening", detail: "Starts when the steps above are done.", state: .todo)
        }
        let troubled = troubled(inputs)
        if !troubled.isEmpty {
            let detail = troubled.map { status in
                status.detail.map { "\(status.label): \($0)" } ?? "\(status.label): \(status.state)"
            }
            .joined(separator: "  ")
            return IntegrationStep(id: "listening", title: "Listening", detail: detail, state: .attention)
        }
        if inputs.statuses.contains(where: { $0.state == "running" }) {
            return IntegrationStep(id: "listening", title: "Listening", detail: summary(inputs) + ".", state: .done)
        }
        return IntegrationStep(id: "listening", title: "Listening", detail: "Starting the helper.", state: .todo)
    }
}
