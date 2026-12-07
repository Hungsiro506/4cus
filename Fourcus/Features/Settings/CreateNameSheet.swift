import SwiftUI

/** Asks for the name of a new organization, or a new project and the organization it belongs to. */
struct CreateNameSheet: View {
    @Bindable var model: AppModel
    let prompt: CreationPrompt
    var onCreated: (UUID, CreationPrompt) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var selectedOrganization: UUID?
    @FocusState private var nameFocused: Bool

    private var organizations: [Organization] {
        model.workspace.organizations.sorted { $0.sortOrder < $1.sortOrder }
    }

    private var title: String {
        switch prompt {
        case .organization: return "New organization"
        case .project: return "New project"
        }
    }

    private var canCreate: Bool {
        guard !name.trimmed.isEmpty else { return false }
        switch prompt {
        case .organization: return true
        case .project: return selectedOrganization != nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)

            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($nameFocused)
                .onSubmit(create)

            if case .project = prompt {
                Picker("Organization", selection: $selectedOrganization) {
                    ForEach(organizations) { organization in
                        Text(organization.name).tag(Optional(organization.id))
                    }
                }
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canCreate)
            }
        }
        .padding(18)
        .frame(width: 380)
        .onAppear {
            nameFocused = true
            selectedOrganization = defaultOrganization()
        }
    }

    private func defaultOrganization() -> UUID? {
        switch prompt {
        case .organization:
            return nil
        case .project(let preferred):
            return preferred ?? organizations.first?.id
        }
    }

    private func create() {
        let trimmed = name.trimmed
        guard canCreate else { return }
        do {
            let id: UUID
            switch prompt {
            case .organization:
                id = try model.createOrganization(named: trimmed)
            case .project:
                guard let selectedOrganization else { return }
                id = try model.createProject(named: trimmed, in: selectedOrganization)
            }
            onCreated(id, prompt)
            dismiss()
        } catch {
            model.report(error)
        }
    }
}
