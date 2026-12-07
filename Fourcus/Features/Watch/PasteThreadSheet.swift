import SwiftUI

/** Takes a thread pasted from any chat and sends it to the watch model for a review card. */
struct PasteThreadSheet: View {
    @Bindable var model: AppModel

    @State private var text = ""
    @State private var organizationID = Organization.personalID
    @State private var projectID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review a pasted thread")
                .font(.headline)
            Picker("Organization", selection: $organizationID) {
                ForEach(model.workspace.organizations) { Text($0.name).tag($0.id) }
            }
            .onChange(of: organizationID) { projectID = nil }
            Picker("Project", selection: $projectID) {
                Text("None").tag(UUID?.none)
                ForEach(model.workspace.projects.filter { $0.organizationID == organizationID }) {
                    Text($0.name).tag(Optional($0.id))
                }
            }
            TextEditor(text: $text)
                .font(.body)
                .frame(minHeight: 220)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
            Text("The model reads this text with the organization and project briefs and files a review card. Nothing becomes a task until you accept it.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { model.pasteOpen = false }
                    .keyboardShortcut(.cancelAction)
                Button("Review") { submit() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(text.isBlank)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear(perform: preselect)
    }

    private func preselect() {
        if let task = model.selectedTask, let project = model.workspace.project(task.projectID) {
            organizationID = project.organizationID
            projectID = project.id
        }
    }

    private func submit() {
        model.pasteThread(text: text, organizationID: organizationID, projectID: projectID)
        model.pasteOpen = false
    }
}
