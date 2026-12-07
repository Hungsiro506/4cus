import SwiftUI

/** Picks the project for the marked tasks, or for the selected task when nothing is marked. */
struct MoveToProjectSheet: View {
    enum Choice: Hashable {
        case inbox
        case project(UUID)
    }

    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var choice: Choice?

    private var targets: [UUID] { model.targetTaskIDs }

    private var organizations: [Organization] {
        model.workspace.organizations.sorted { $0.sortOrder < $1.sortOrder }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(targets.count == 1 ? "Move task to project" : "Move \(targets.count) tasks to project")
                .font(.headline)

            List(selection: $choice) {
                Text("Inbox, no project")
                    .tag(Choice.inbox)
                ForEach(organizations) { organization in
                    Section(organization.name) {
                        ForEach(projects(in: organization)) { project in
                            Text(project.name)
                                .tag(Choice.project(project.id))
                        }
                    }
                }
            }
            .frame(minHeight: 280)

            HStack {
                Text("Up and down choose    Return move    Esc cancel")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Move") { apply() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(choice == nil)
            }
        }
        .padding(18)
        .frame(width: 420)
        .onAppear { choice = currentChoice() }
    }

    private func projects(in organization: Organization) -> [Project] {
        model.workspace.projects
            .filter { $0.organizationID == organization.id }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    private func currentChoice() -> Choice {
        guard let first = targets.first, let projectID = model.workspace.tasksByID[first]?.projectID else { return .inbox }
        return .project(projectID)
    }

    private func projectID(for choice: Choice) -> UUID? {
        switch choice {
        case .inbox:
            return nil
        case .project(let id):
            return id
        }
    }

    private func apply() {
        guard let choice else { return }
        model.moveTasks(targets, to: projectID(for: choice))
        dismiss()
    }
}
