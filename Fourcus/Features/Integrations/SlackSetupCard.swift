import AppKit
import SwiftUI

/** Guided Slack setup: create the app, paste the token, test it, and pick conversations without leaving the screen. */
struct SlackSetupCard: View {
    @Bindable var model: AppModel

    @State private var workspaceName = ""
    @State private var workspaceToken = ""
    @State private var testing: String?
    @State private var message: String?
    @State private var conversations: [String: [DiscoveredConversation]] = [:]
    @State private var filter = ""
    @State private var organizationID = Organization.personalID
    @State private var projectID: UUID?
    @State private var copied: String?
    @State private var tokenFormExpanded = false

    private var workspaces: [String] { model.integrationEnvironment.slackWorkspaces }

    var body: some View {
        IntegrationCard(title: "Slack", status: statusText) {
            if workspaces.isEmpty {
                steps
            }
            ForEach(workspaces, id: \.self) { name in
                workspaceRow(name)
            }
            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !workspaces.isEmpty {
                destination
            }
            ForEach(workspaces.filter { conversations[$0] != nil }, id: \.self) { name in
                conversationList(name)
            }
            if workspaces.isEmpty {
                tokenForm
            } else {
                DisclosureGroup("Add another workspace", isExpanded: $tokenFormExpanded) {
                    tokenForm
                }
            }
            ConnectorLine(model: model, name: "slack")
        }
    }

    private var statusText: String {
        workspaces.isEmpty ? "Not connected" : "\(workspaces.count) \(workspaces.count == 1 ? "workspace" : "workspaces"), " + conversationCount(model, .slack).lowercased()
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Slack needs a token that reads your messages, so you create a small Slack app once. The app asks only for read scopes and never posts.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            stepRow("1", "Copy the app manifest, then open Slack apps, choose Create New App, From a manifest, and paste it.") {
                Button(copied == "manifest" ? "Copied" : "Copy app manifest") { copy(SlackSetup.manifestJSON(), key: "manifest") }
                    .controlSize(.small)
                Link("Open Slack apps", destination: SlackSetup.appsURL)
                    .font(.callout)
            }
            stepRow("2", "Install the app to your workspace. Under OAuth and Permissions, copy the User OAuth Token. It starts with xoxp-.") {
                Button(copied == "scopes" ? "Copied" : "Copy scope list") { copy(SlackSetup.scopeList, key: "scopes") }
                    .controlSize(.small)
            }
            stepRow("3", "Paste the token below, name the workspace, and save. The connection is tested right away.") {
                EmptyView()
            }
        }
    }

    private func stepRow<Actions: View>(_ number: String, _ text: String, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(number)
                .font(.system(.callout, design: .monospaced).weight(.semibold))
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 6) {
                Text(text)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) { actions() }
            }
        }
    }

    private var tokenForm: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Workspace name", text: $workspaceName)
                    .frame(maxWidth: 180)
                SecureField("User OAuth Token (xoxp-)", text: $workspaceToken)
                Button("Save and test") { saveAndTest() }
                    .disabled(workspaceName.isBlank || workspaceToken.isBlank)
            }
            if !workspaceToken.isBlank, let problem = SlackSetup.tokenProblem(workspaceToken) {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Text("The name is only a label. Tokens are stored in the macOS Keychain.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func workspaceRow(_ name: String) -> some View {
        HStack {
            Text(name).font(.callout.weight(.semibold))
            Spacer()
            Button(testing == name ? "Testing" : "Test and list conversations") { test(name) }
                .controlSize(.small)
                .disabled(testing != nil)
            Button("Remove", role: .destructive) { remove(name) }
                .controlSize(.small)
        }
    }

    private var destination: some View {
        HStack {
            Text("New conversations feed")
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker("Organization", selection: $organizationID) {
                ForEach(model.workspace.organizations) { Text($0.name).tag($0.id) }
            }
            .labelsHidden()
            .frame(maxWidth: 180)
            .onChange(of: organizationID) { projectID = nil }
            Picker("Project", selection: $projectID) {
                Text("No project").tag(UUID?.none)
                ForEach(model.workspace.projects.filter { $0.organizationID == organizationID }) {
                    Text($0.name).tag(Optional($0.id))
                }
            }
            .labelsHidden()
            .frame(maxWidth: 180)
        }
    }

    @ViewBuilder
    private func conversationList(_ name: String) -> some View {
        let all = conversations[name] ?? []
        let shown = visible(all)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Conversations in \(name)").font(.caption.weight(.semibold))
                Spacer()
                TextField("Filter", text: $filter)
                    .frame(maxWidth: 160)
                    .controlSize(.small)
            }
            ForEach(shown.prefix(80)) { conversation in
                conversationRow(conversation, workspace: name)
            }
            if shown.count > 80 {
                Text("Showing 80 of \(shown.count). Type in the filter to narrow the list.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func conversationRow(_ conversation: DiscoveredConversation, workspace: String) -> some View {
        let listening = model.isListening(provider: .slack, account: workspace, conversationID: conversation.id)
        return HStack {
            Text(conversation.name).lineLimit(1)
            Text((conversation.kind ?? .channel).rawValue)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button(listening ? "Stop" : "Listen") { toggle(conversation, workspace: workspace, listening: listening) }
                .controlSize(.small)
        }
    }

    private func visible(_ all: [DiscoveredConversation]) -> [DiscoveredConversation] {
        let term = filter.trimmed.lowercased()
        guard !term.isEmpty else { return all }
        return all.filter { $0.name.lowercased().contains(term) }
    }

    private func copy(_ text: String, key: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = key
    }

    private func saveAndTest() {
        let name = workspaceName.trimmed
        if let problem = SlackSetup.tokenProblem(workspaceToken) {
            message = problem
            return
        }
        model.attempt {
            try SlackWorkspaces.save(token: workspaceToken.trimmed, workspace: name, in: model.secrets)
            workspaceName = ""
            workspaceToken = ""
            model.refreshIntegrationEnvironment()
            model.watchConfigChanged()
        }
        test(name)
    }

    private func remove(_ name: String) {
        model.attempt {
            try SlackWorkspaces.remove(workspace: name, from: model.secrets)
            conversations[name] = nil
            model.refreshIntegrationEnvironment()
            model.watchConfigChanged()
        }
    }

    private func test(_ name: String) {
        testing = name
        message = "Connecting to \(name)"
        Task { @MainActor in
            defer { testing = nil }
            do {
                let found = try await model.discoverConversations(provider: .slack, account: name)
                conversations[name] = found
                message = found.isEmpty
                    ? "Connected to \(name), but Slack returned no conversations."
                    : "Connected to \(name). Pick the conversations to listen to."
            } catch {
                conversations[name] = nil
                message = "Could not connect to \(name): \(error.localizedDescription)"
            }
        }
    }

    private func toggle(_ conversation: DiscoveredConversation, workspace: String, listening: Bool) {
        model.attempt {
            if listening {
                try model.stopListening(provider: .slack, account: workspace, conversationID: conversation.id)
            } else {
                try model.listen(to: conversation, provider: .slack, account: workspace, organizationID: organizationID, projectID: projectID)
            }
        }
    }
}
