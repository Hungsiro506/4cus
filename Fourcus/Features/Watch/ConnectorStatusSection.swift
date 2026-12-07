import SwiftUI

/** Slack workspace tokens, the state of each connector, and the WhatsApp link code. */
struct ConnectorStatusSection: View {
    @Bindable var model: AppModel

    @State private var workspaceName = ""
    @State private var workspaceToken = ""
    @State private var workspaces: [String] = []

    var body: some View {
        Section("Slack workspaces") {
            ForEach(workspaces, id: \.self) { name in
                HStack {
                    Text(name)
                    Spacer()
                    Button("Remove", role: .destructive) { remove(name) }
                }
            }
            HStack {
                TextField("Workspace name", text: $workspaceName)
                SecureField("User token (xoxp)", text: $workspaceToken)
                Button("Save") { save() }
                    .disabled(workspaceName.isBlank || workspaceToken.isBlank)
            }
            Text("Use a user token with channels:history, groups:history, im:history, mpim:history, channels:read, groups:read, im:read, mpim:read, and users:read. Tokens are stored in the macOS Keychain. The name is the account label used by mappings.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onAppear(perform: reload)

        Section("Connectors") {
            if model.connectorStatuses.isEmpty {
                Text(model.shouldRunWatchers ? "Starting" : "Idle. Add a key and at least one enabled conversation to start listening.")
                    .foregroundStyle(.secondary)
            }
            ForEach(model.connectorStatuses) { status in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(status.label)
                        Spacer()
                        Text(status.state)
                            .foregroundStyle(.secondary)
                    }
                    if let detail = status.detail, !detail.isEmpty {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let qr = status.qr, !qr.isEmpty {
                        Text("On your phone open WhatsApp, Linked devices, Link a device, and scan this code.")
                            .font(.caption)
                        QRCodeView(payload: qr)
                    }
                }
            }
        }
    }

    private func reload() {
        workspaces = SlackWorkspaces.names(in: model.secrets)
    }

    private func save() {
        model.attempt {
            try SlackWorkspaces.save(token: workspaceToken.trimmed, workspace: workspaceName, in: model.secrets)
            workspaceName = ""
            workspaceToken = ""
            reload()
            model.watchConfigChanged()
        }
    }

    private func remove(_ name: String) {
        model.attempt {
            try SlackWorkspaces.remove(workspace: name, from: model.secrets)
            reload()
            model.watchConfigChanged()
        }
    }
}
