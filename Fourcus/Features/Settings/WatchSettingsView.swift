import SwiftUI

/** The watch model, its API keys, and listener behavior. */
struct WatchSettingsView: View {
    @Bindable var model: AppModel

    @State private var keys: [WatchModelProvider: String] = [:]
    @State private var saved: Set<WatchModelProvider> = []

    var body: some View {
        Form {
            Section("Watch model") {
                Picker("Vendor", selection: providerBinding) {
                    ForEach(WatchModelProvider.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                TextField("Model", text: settingBinding(\.watchModelID))
                Text("The watch model reads only messages that tag you in conversations you listed. It writes a review card. It never creates a scheduled task.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("API keys") {
                ForEach(WatchModelProvider.allCases, id: \.self) { provider in
                    keyRow(provider)
                }
                Text("Keys are stored in the macOS Keychain and are never written to snapshots.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Helper") {
                TextField("Helper folder (auto-detected when blank)", text: settingBinding(\.agentDirectory))
                TextField("Node path (auto-detected when blank)", text: settingBinding(\.nodePath))
                TextField("Claude binary (the bundled one when blank)", text: settingBinding(\.claudePath))
                TextField("Session folder (4cus-sessions in your home when blank)", text: settingBinding(\.sessionDirectory))
                Text("The helper runs Claude sessions, the MCP server, and the chat listeners. Build it with npm install and npm run build in the helper folder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ConnectorStatusSection(model: model)
            Section("Listening") {
                Toggle("Pause all listeners", isOn: settingBinding(\.listenersPaused))
                Stepper("Check every \(model.workspace.settings.pollSeconds) seconds", value: settingBinding(\.pollSeconds), in: 30...900, step: 30)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: loadKeys)
    }

    private func keyRow(_ provider: WatchModelProvider) -> some View {
        HStack {
            SecureField("\(provider.label) API key", text: keyBinding(provider))
            Button("Save") { saveKey(provider) }
                .disabled((keys[provider] ?? "").isBlank)
            Button("Remove", role: .destructive) { removeKey(provider) }
                .disabled(!saved.contains(provider))
            Text(saved.contains(provider) ? "Saved" : "Not set")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .trailing)
        }
    }

    private var providerBinding: Binding<WatchModelProvider> {
        Binding(
            get: { model.workspace.settings.watchProvider },
            set: { provider in
                model.updateSettings { settings in
                    settings.watchProvider = provider
                    settings.watchModelID = provider.defaultModelID
                }
            }
        )
    }

    private func keyBinding(_ provider: WatchModelProvider) -> Binding<String> {
        Binding(
            get: { keys[provider] ?? "" },
            set: { keys[provider] = $0 }
        )
    }

    private func loadKeys() {
        saved = Set(WatchModelProvider.allCases.filter { model.secrets.get($0.secretName) != nil })
    }

    private func saveKey(_ provider: WatchModelProvider) {
        let value = (keys[provider] ?? "").trimmed
        guard !value.isEmpty else { return }
        model.attempt {
            try model.secrets.set(value, for: provider.secretName)
            keys[provider] = ""
            saved.insert(provider)
            model.watchConfigChanged()
        }
    }

    private func removeKey(_ provider: WatchModelProvider) {
        model.secrets.remove(provider.secretName)
        keys[provider] = ""
        saved.remove(provider)
        model.watchConfigChanged()
    }

    private func settingBinding<Value>(_ keyPath: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
        Binding(
            get: { model.workspace.settings[keyPath: keyPath] },
            set: { value in model.updateSettings { $0[keyPath: keyPath] = value } }
        )
    }
}
