import AppKit
import SwiftUI

/** Where snapshots go and how to save or restore them. */
struct DataSettingsView: View {
    @Bindable var model: AppModel

    var body: some View {
        Form {
            Section("Snapshot folder") {
                HStack {
                    TextField(SnapshotService.defaultDirectory().path, text: settingBinding(\.snapshotDirectory))
                    Button("Choose") { chooseFolder() }
                }
                Toggle("Commit each snapshot to a local git repository", isOn: settingBinding(\.snapshotCommitsToGit))
                Text("Snapshots hold organizations, projects, tasks, context, sessions, review cards, watch mappings, and focus intervals. API keys, sign-in tokens, WhatsApp login, and calendar data are never written.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Actions") {
                HStack {
                    Button("Save snapshot now") { model.saveSnapshot() }
                    Button("Restore from snapshot", role: .destructive) { model.restoreConfirmOpen = true }
                    Spacer()
                }
                if let notice = model.notice {
                    Text(notice).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            model.updateSettings { $0.snapshotDirectory = url.path }
        }
    }

    private func settingBinding<Value>(_ keyPath: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
        Binding(
            get: { model.workspace.settings[keyPath: keyPath] },
            set: { value in model.updateSettings { $0[keyPath: keyPath] = value } }
        )
    }
}
