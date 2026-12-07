import AppKit
import Foundation

/** Facts about keys, Slack tokens, and the helper that cost a Keychain or disk read, so they are read once and cached. */
struct IntegrationEnvironment: Equatable {
    var hasModelKey = false
    var slackWorkspaces: [String] = []
    var helperProblem: String? = "The helper has not been checked yet."
}

extension AppModel {
    /** Re-reads the Keychain and the helper location. Call after keys, tokens, or helper paths change. */
    func refreshIntegrationEnvironment() {
        let next = IntegrationEnvironment(
            hasModelKey: hasWatchKey,
            slackWorkspaces: SlackWorkspaces.names(in: secrets),
            helperProblem: Self.helperProblem(settings: workspace.settings)
        )
        if next != integrationEnvironment { integrationEnvironment = next }
    }

    /** Why the helper cannot start, or nil when it can. */
    static func helperProblem(settings: AppSettings) -> String? {
        do {
            _ = try HelperProcess.plan(settings: settings)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /** The microsoft accounts that were granted Teams access. */
    var teamsAccountLabels: [String] {
        workspace.calendarAccounts.filter { $0.vendor == .microsoft && $0.capabilities.contains(.teams) }.map(\.label)
    }

    /** The current integration state in the form the checklist reads. */
    var integrationInputs: IntegrationInputs {
        IntegrationInputs(
            hasModelKey: integrationEnvironment.hasModelKey,
            modelLabel: workspace.settings.watchProvider.label,
            helperProblem: integrationEnvironment.helperProblem,
            slackWorkspaces: integrationEnvironment.slackWorkspaces,
            teamsAccounts: teamsAccountLabels,
            mappings: workspace.mappings,
            paused: workspace.settings.listenersPaused,
            statuses: connectorStatuses
        )
    }

    /** The one-line state shown in the status bar. */
    var integrationSummary: String {
        IntegrationChecklist.summary(integrationInputs)
    }

    /** Opens the settings window on a tab. */
    func openSettings(tab: SettingsTab) {
        settingsTab = tab
        NSApp.activate(ignoringOtherApps: true)
        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
    }

    /** Runs the button of a setup step. */
    func runIntegration(_ action: IntegrationAction) {
        switch action {
        case .openSettings(let tab): openSettings(tab: tab)
        case .resumeListeners: setListenersPaused(false)
        }
    }

    /** True when an enabled mapping already covers the conversation. */
    func isListening(provider: SourceProvider, account: String, conversationID: String) -> Bool {
        workspace.mappings.contains {
            $0.enabled && $0.provider == provider && $0.accountLabel == account && $0.conversationID == conversationID
        }
    }

    /** Starts listening to a conversation, enabling an existing entry instead of adding a duplicate. */
    func listen(to conversation: DiscoveredConversation, provider: SourceProvider, account: String, organizationID: UUID, projectID: UUID?) throws {
        let existing = workspace.mappings.first {
            $0.provider == provider && $0.accountLabel == account && $0.conversationID == conversation.id
        }
        if var mapping = existing {
            guard !mapping.enabled else {
                show("Already listening to \(conversation.name)")
                return
            }
            mapping.enabled = true
            try store.save(mapping)
            show("Listening to \(conversation.name)")
            return
        }
        let mapping = WatchMapping(
            provider: provider,
            accountLabel: account,
            conversationID: conversation.id,
            conversationName: conversation.name,
            conversationKind: conversation.kind ?? .channel,
            organizationID: organizationID,
            projectID: projectID,
            enabled: true
        )
        try store.save(mapping)
        show("Listening to \(conversation.name)")
    }

    /** Stops listening to a conversation without deleting its entry. */
    func stopListening(provider: SourceProvider, account: String, conversationID: String) throws {
        guard var mapping = workspace.mappings.first(where: {
            $0.provider == provider && $0.accountLabel == account && $0.conversationID == conversationID
        }) else { return }
        mapping.enabled = false
        try store.save(mapping)
    }
}
