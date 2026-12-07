import SwiftUI

/** The allowlist: which conversations are listened to and which organization and project each one feeds. */
struct ConversationsSettingsView: View {
    @Bindable var model: AppModel

    @State private var selection: UUID?
    @State private var discovered: [DiscoveredConversation] = []
    @State private var discovering = false
    @State private var discoveryMessage: String?

    private let chatProviders: [SourceProvider] = [.slack, .teams, .whatsapp]

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                List(selection: $selection) {
                    ForEach(model.workspace.mappings) { mapping in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(mapping.conversationName.isBlank ? "Unnamed conversation" : mapping.conversationName)
                            Text("\(mapping.provider.rawValue)  \(destination(of: mapping))" + (mapping.enabled ? "" : "  off"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .tag(mapping.id)
                    }
                }
                Divider()
                HStack {
                    Button("Add") { add() }
                    Spacer()
                    Button("Delete") { deleteSelection() }
                        .disabled(selection == nil)
                }
                .padding(8)
            }
            .frame(minWidth: 240, maxWidth: 300)

            detail
                .frame(minWidth: 400)
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let id = selection, let mapping = model.workspace.mappings.first(where: { $0.id == id }) {
            Form {
                Toggle("Listen to this conversation", isOn: binding(id, \.enabled))
                Picker("Service", selection: binding(id, \.provider)) {
                    ForEach(chatProviders, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                HStack {
                    TextField("Account", text: binding(id, \.accountLabel))
                    Menu("Pick") {
                        ForEach(accountChoices(for: mapping.provider), id: \.self) { choice in
                            Button(choice) { update(id) { $0.accountLabel = choice } }
                        }
                    }
                    .fixedSize()
                }
                TextField("Conversation name", text: binding(id, \.conversationName))
                TextField("Conversation id", text: binding(id, \.conversationID))
                Picker("Shape", selection: binding(id, \.conversationKind)) {
                    ForEach(ConversationKind.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                Picker("Organization", selection: organizationBinding(id)) {
                    ForEach(model.workspace.organizations) { Text($0.name).tag($0.id) }
                }
                Picker("Project", selection: binding(id, \.projectID)) {
                    Text("None").tag(UUID?.none)
                    ForEach(model.workspace.projects.filter { $0.organizationID == mapping.organizationID }) {
                        Text($0.name).tag(Optional($0.id))
                    }
                }
                Text(tagRule(for: mapping.conversationKind))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                discovery(for: mapping)
            }
            .formStyle(.grouped)
        } else {
            Text("Add a conversation to listen to. Nothing else is read.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func discovery(for mapping: WatchMapping) -> some View {
        Section("Browse") {
            HStack {
                Button(discovering ? "Loading" : "List conversations") { discover(mapping) }
                    .disabled(discovering || mapping.accountLabel.isBlank && mapping.provider != .whatsapp)
                if let discoveryMessage {
                    Text(discoveryMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(discovered.prefix(60)) { conversation in
                Button {
                    update(mapping.id) {
                        $0.conversationID = conversation.id
                        $0.conversationName = conversation.name
                        $0.conversationKind = conversation.kind ?? .group
                    }
                } label: {
                    HStack {
                        Text(conversation.name)
                        Spacer()
                        Text(conversation.kind?.rawValue ?? "group")
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func tagRule(for kind: ConversationKind) -> String {
        switch kind {
        case .channel, .group: return "Only messages that mention you are sent to the model."
        case .direct: return "Every message you receive in this direct chat is sent to the model."
        }
    }

    private func destination(of mapping: WatchMapping) -> String {
        let organization = model.workspace.organization(mapping.organizationID)?.name ?? "Unknown"
        guard let project = model.workspace.project(mapping.projectID) else { return organization }
        return "\(organization) / \(project.name)"
    }

    private func accountChoices(for provider: SourceProvider) -> [String] {
        switch provider {
        case .slack:
            return SlackWorkspaces.names(in: model.secrets)
        case .teams:
            return model.workspace.calendarAccounts.filter { $0.vendor == .microsoft && $0.capabilities.contains(.teams) }.map(\.label)
        case .whatsapp:
            return ["whatsapp"]
        case .planner, .paste:
            return []
        }
    }

    private func binding<Value>(_ id: UUID, _ keyPath: WritableKeyPath<WatchMapping, Value>) -> Binding<Value> {
        Binding(
            get: {
                model.workspace.mappings.first { $0.id == id }?[keyPath: keyPath] ?? WatchMapping(
                    provider: .slack, accountLabel: "", conversationID: "", conversationName: "", organizationID: Organization.personalID
                )[keyPath: keyPath]
            },
            set: { value in update(id) { $0[keyPath: keyPath] = value } }
        )
    }

    private func organizationBinding(_ id: UUID) -> Binding<UUID> {
        Binding(
            get: { model.workspace.mappings.first { $0.id == id }?.organizationID ?? Organization.personalID },
            set: { value in
                update(id) {
                    $0.organizationID = value
                    $0.projectID = nil
                }
            }
        )
    }

    private func update(_ id: UUID, _ change: (inout WatchMapping) -> Void) {
        guard var mapping = model.workspace.mappings.first(where: { $0.id == id }) else { return }
        change(&mapping)
        model.attempt { try model.store.save(mapping) }
        model.watchConfigChanged()
    }

    private func add() {
        let mapping = WatchMapping(
            provider: .slack,
            accountLabel: SlackWorkspaces.names(in: model.secrets).first ?? "",
            conversationID: "",
            conversationName: "",
            organizationID: Organization.personalID,
            enabled: false
        )
        model.attempt { try model.store.save(mapping) }
        selection = mapping.id
        discovered = []
        discoveryMessage = nil
    }

    private func deleteSelection() {
        guard let id = selection else { return }
        model.attempt { try model.store.deleteMapping(id: id) }
        selection = nil
        model.watchConfigChanged()
    }

    private func discover(_ mapping: WatchMapping) {
        discovering = true
        discoveryMessage = nil
        Task { @MainActor in
            defer { discovering = false }
            do {
                discovered = try await model.discoverConversations(provider: mapping.provider, account: mapping.accountLabel)
                discoveryMessage = discovered.isEmpty ? "Nothing found" : "\(discovered.count) found"
            } catch {
                discovered = []
                discoveryMessage = error.localizedDescription
            }
        }
    }
}
