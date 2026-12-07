import SwiftUI

/** Teams reads chats with the Microsoft account that was signed in under Calendars. */
struct TeamsCard: View {
    @Bindable var model: AppModel

    var body: some View {
        IntegrationCard(title: "Teams", status: statusText) {
            if model.teamsAccountLabels.isEmpty {
                Text("Sign in with a Microsoft account and allow Teams access. It is the same sign-in the calendar uses. Chats are read with your own permissions and nothing is sent to Teams.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Sign in with Microsoft") { model.openSettings(tab: .calendars) }
            } else {
                Text("Signed in: " + model.teamsAccountLabels.joined(separator: ", "))
                    .font(.callout)
                HStack {
                    Button("Choose conversations") { model.openSettings(tab: .conversations) }
                    Button("Manage accounts") { model.openSettings(tab: .calendars) }
                }
            }
            ConnectorLine(model: model, name: "teams")
        }
    }

    private var statusText: String {
        model.teamsAccountLabels.isEmpty ? "Not connected" : conversationCount(model, .teams)
    }
}

/** WhatsApp links as a second device with a QR code. */
struct WhatsAppCard: View {
    @Bindable var model: AppModel

    var body: some View {
        IntegrationCard(title: "WhatsApp", status: statusText) {
            Text("Link 4cus as a linked device. Only the chats you pick are read, and only messages that mention you or arrive in a direct chat are sent to the model.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let status = model.connectorStatuses.first(where: { $0.name == "whatsapp" }), let qr = status.qr, !qr.isEmpty {
                Text("On your phone open WhatsApp, Linked devices, Link a device, and scan this code.")
                    .font(.caption)
                QRCodeView(payload: qr)
            } else if !model.workspace.mappings.contains(where: { $0.provider == .whatsapp && $0.enabled }) {
                Text("Add a WhatsApp conversation under Conversations to start linking. The code appears here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Choose conversations") { model.openSettings(tab: .conversations) }
            }
            ConnectorLine(model: model, name: "whatsapp")
        }
    }

    private var statusText: String {
        if let status = model.connectorStatuses.first(where: { $0.name == "whatsapp" }) {
            return status.state == "running" ? "Linked" : status.state
        }
        return conversationCount(model, .whatsapp)
    }
}

/** How Claude is used on accepted tasks, with the sessions that exist. */
struct ClaudeCard: View {
    @Bindable var model: AppModel

    var body: some View {
        IntegrationCard(title: "Claude on tasks", status: statusText) {
            Text("Select a task and press i, or click Ask Claude in the task panel. Claude gets the task's context and can propose new tasks and next steps, which arrive as review cards.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let problem = model.integrationEnvironment.helperProblem {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Ask Claude about the selected task") { model.perform(.startSession) }
                    .disabled(model.selectedTask == nil)
                Button("Go to Remaining") { model.screen = .remaining }
            }
            ForEach(recentSessions) { session in
                if let task = model.workspace.tasksByID[session.taskID] {
                    HStack {
                        Text(task.title).lineLimit(1)
                        Text("\(session.messages.count) messages")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if model.runningSessions.contains(task.id) {
                            Text("working").font(.caption).foregroundStyle(.orange)
                        }
                        Button("Open") { model.openSession(for: task.id) }
                            .controlSize(.small)
                    }
                }
            }
        }
    }

    private var recentSessions: [WorkSession] {
        Array(model.workspace.sessions.sorted { $0.updatedAt > $1.updatedAt }.prefix(6))
    }

    private var statusText: String {
        let running = model.runningSessions.count
        let total = model.workspace.sessions.count
        if running > 0 { return "\(running) working" }
        return total == 0 ? "No sessions yet" : "\(total) \(total == 1 ? "session" : "sessions")"
    }
}

/** The path that needs no chat connection: paste a thread and get a review card. */
struct PasteCard: View {
    @Bindable var model: AppModel

    var body: some View {
        IntegrationCard(title: "Paste a thread", status: model.integrationEnvironment.hasModelKey ? "Ready" : "Needs a model key") {
            Text("Copy a conversation from any app and have the model turn it into a review card. This works without connecting any chat service.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Paste a thread") { model.pasteOpen = true }
        }
    }
}

/** One line with the live state of a connector inside the helper. */
struct ConnectorLine: View {
    @Bindable var model: AppModel
    let name: String

    var body: some View {
        if let status = model.connectorStatuses.first(where: { $0.name == name }) {
            HStack(spacing: 8) {
                Text(status.state)
                    .font(.system(.caption, design: .monospaced).weight(.semibold))
                    .foregroundStyle(status.state == "running" ? .green : status.state == "off" ? .secondary : .orange)
                if let detail = status.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/** "3 conversations" or "No conversations" for one service. */
@MainActor
func conversationCount(_ model: AppModel, _ provider: SourceProvider) -> String {
    let count = model.workspace.mappings.filter { $0.provider == provider && $0.enabled }.count
    return count == 0 ? "No conversations" : "\(count) \(count == 1 ? "conversation" : "conversations")"
}
