import Foundation

/** The state of one chat connector inside the helper. */
struct ConnectorStatus: Decodable, Equatable, Identifiable {
    var name: String
    var state: String
    var detail: String?
    var qr: String?

    var id: String { name }

    var label: String {
        switch name {
        case "slack": return "Slack"
        case "teams": return "Teams"
        case "whatsapp": return "WhatsApp"
        default: return name
        }
    }
}

struct DiscoveredConversation: Decodable, Equatable, Identifiable {
    var id: String
    var name: String
    var kind: ConversationKind?
}

private struct WatchEmpty: Encodable {}

private struct StatusesResult: Decodable {
    var statuses: [ConnectorStatus]
}

private struct ConversationsResult: Decodable {
    var conversations: [DiscoveredConversation]
}

private struct OutcomeResult: Decodable {
    var outcome: String
}

private struct PasteParams: Encodable {
    var organizationId: String
    var projectId: String?
    var text: String
}

private struct NextStepsParams: Encodable {
    var day: String
    var limit: Int
}

private struct SlackListParams: Encodable {
    var workspace: String
}

private struct TeamsListParams: Encodable {
    var account: String
}

extension AppModel {
    static let nextStepsDayKey = "fourcus.nextSteps.lastDay"
    static let nextStepsRetrySeconds: TimeInterval = 3600
    static let nextStepsTimeoutSeconds: TimeInterval = 300
    static let pasteTimeoutSeconds: TimeInterval = 120

    /** True when at least one enabled conversation exists, a key is saved, and listeners are not paused. */
    var shouldRunWatchers: Bool {
        let settings = workspace.settings
        guard !settings.listenersPaused else { return false }
        guard hasWatchKey else { return false }
        return workspace.mappings.contains { $0.enabled && [.slack, .teams, .whatsapp].contains($0.provider) }
    }

    var hasWatchKey: Bool {
        !(secrets.get(workspace.settings.watchProvider.secretName) ?? "").trimmed.isEmpty
    }

    /** Called once at launch. Starts the helper when there is something to listen to. */
    func startWatchers() {
        watchersActive = true
        refreshIntegrationEnvironment()
        Task { @MainActor in
            await refreshWatchers()
            await runNextStepsIfDue()
        }
    }

    /** Asks the helper to reload its configuration shortly after settings, keys, or mappings change. */
    func watchConfigChanged() {
        guard watchersActive else { return }
        watchChangeCount += 1
        watchRefreshTask?.cancel()
        watchRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { return }
            self?.refreshIntegrationEnvironment()
            await self?.refreshWatchers()
        }
    }

    /** Starts the helper when listening is wanted and tells a running helper to reload its configuration. */
    func refreshWatchers() async {
        guard watchersActive else { return }
        if !helper.isRunning {
            guard shouldRunWatchers else {
                connectorStatuses = []
                return
            }
            do {
                try await ensureHelper()
            } catch {
                report(error)
                return
            }
        }
        do {
            let data = try await helper.request("watch.refresh", WatchEmpty())
            connectorStatuses = try JSONDecoder().decode(StatusesResult.self, from: data).statuses
        } catch {
            report(error)
        }
    }

    /** Reloads the helper's configuration when the allowlist or the watch settings changed between two workspace states. */
    func reactToWatchChanges(from previous: Workspace) {
        let before = previous.settings
        let after = workspace.settings
        let settingsChanged = before.watchProvider != after.watchProvider || before.watchModelID != after.watchModelID
            || before.pollSeconds != after.pollSeconds || before.listenersPaused != after.listenersPaused
            || before.agentDirectory != after.agentDirectory || before.nodePath != after.nodePath
        if settingsChanged || previous.mappings != workspace.mappings { watchConfigChanged() }
    }

    /** Applies the connector list pushed by the helper. */
    func handleWatchStatus(_ params: Data) {
        guard let result = try? JSONDecoder().decode(StatusesResult.self, from: params) else { return }
        connectorStatuses = result.statuses
    }

    /** Pauses or resumes all listeners. */
    func setListenersPaused(_ paused: Bool) {
        updateSettings { $0.listenersPaused = paused }
        show(paused ? "Listeners paused" : "Listeners resumed")
    }

    /** Asks the model for next-step cards on a few tasks, at most once per day. */
    func runNextStepsIfDue() async {
        guard watchersActive, !workspace.settings.listenersPaused, hasWatchKey, !nextStepsInFlight else { return }
        let started = Date()
        if let last = nextStepsAttempt, started.timeIntervalSince(last) < Self.nextStepsRetrySeconds { return }
        let today = Formatters.isoDay(started, calendar: calendar)
        guard UserDefaults.standard.string(forKey: Self.nextStepsDayKey) != today else { return }
        let candidates = NextStepSelector.candidates(workspace: workspace, now: started, calendar: calendar)
        guard !candidates.isEmpty else { return }

        nextStepsInFlight = true
        nextStepsAttempt = started
        defer { nextStepsInFlight = false }
        do {
            try await ensureHelper()
            let params = NextStepsParams(day: today, limit: NextStepSelector.maximum)
            _ = try await helper.request("review.nextSteps", params, timeout: Self.nextStepsTimeoutSeconds)
            UserDefaults.standard.set(today, forKey: Self.nextStepsDayKey)
        } catch {
            report(error)
        }
    }

    /** Sends a pasted thread to the model and reports what happened. */
    func pasteThread(text: String, organizationID: UUID, projectID: UUID?) {
        let body = text.trimmed
        guard !body.isEmpty else { return }
        guard hasWatchKey else {
            show("Add an API key in Settings under Watch first")
            return
        }
        watchersActive = true
        show("Reviewing the pasted thread")
        Task { @MainActor in
            do {
                try await ensureHelper()
                let params = PasteParams(organizationId: organizationID.uuidString, projectId: projectID?.uuidString, text: body)
                let data = try await helper.request("review.paste", params, timeout: Self.pasteTimeoutSeconds)
                let outcome = try JSONDecoder().decode(OutcomeResult.self, from: data).outcome
                show(Self.pasteMessage(outcome))
            } catch {
                report(error)
            }
        }
    }

    /** The status line for each review outcome. */
    static func pasteMessage(_ outcome: String) -> String {
        switch outcome {
        case "filed": return "A review card was added"
        case "ignored": return "The model found nothing to act on"
        case "duplicate": return "This thread was already reviewed"
        case "dropped": return "Listeners are paused or no key is saved"
        case "gave-up": return "The model failed three times on this thread"
        default: return "The review failed. Try again"
        }
    }

    /** Lists the conversations of one account so a mapping can be picked instead of typed. */
    func discoverConversations(provider: SourceProvider, account: String) async throws -> [DiscoveredConversation] {
        watchersActive = true
        try await ensureHelper()
        _ = try await helper.request("watch.refresh", WatchEmpty())
        let data: Data
        switch provider {
        case .slack: data = try await helper.request("slack.conversations", SlackListParams(workspace: account))
        case .teams: data = try await helper.request("teams.conversations", TeamsListParams(account: account))
        case .whatsapp: data = try await helper.request("whatsapp.conversations", WatchEmpty())
        case .planner, .paste: return []
        }
        return try JSONDecoder().decode(ConversationsResult.self, from: data).conversations
    }
}
