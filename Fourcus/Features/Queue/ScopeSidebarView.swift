import SwiftUI

/** The left column of the queue screens: pick all work, the inbox, one organization, or one project. */
struct ScopeSidebarView: View {
    @Bindable var model: AppModel

    private var organizations: [Organization] {
        model.workspace.organizations.sorted { $0.sortOrder < $1.sortOrder }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    sectionTitle("Work")
                    scopeRow("All work", scope: .all, indent: false)
                    scopeRow("Inbox, no project", scope: .inbox, indent: false)
                    ForEach(organizations) { organization in
                        sectionTitle(organization.name)
                        scopeRow(organization.name, scope: .organization(organization.id), indent: false)
                        ForEach(projects(in: organization)) { project in
                            scopeRow(project.name, scope: .project(project.id), indent: true)
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Button("New project") {
                    model.creationPrompt = .project(organizationID: model.contextOrganizationID)
                }
                Button("New organization") {
                    model.creationPrompt = .organization
                }
            }
            .buttonStyle(.link)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func projects(in organization: Organization) -> [Project] {
        model.workspace.projects
            .filter { $0.organizationID == organization.id }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.top, 10)
            .padding(.bottom, 2)
    }

    private func scopeRow(_ title: String, scope: WorkScope, indent: Bool) -> some View {
        Button {
            model.scope = scope
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .lineLimit(1)
                    .fontWeight(indent ? .regular : .medium)
                Spacer(minLength: 4)
                Text("\(openCount(scope))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, indent ? 14 : 6)
            .padding(.trailing, 6)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(model.scope == scope ? Color.accentColor.opacity(0.22) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func openCount(_ scope: WorkScope) -> Int {
        model.workspace.tasks.filter { $0.status.isOpen && scope.includes($0, in: model.workspace) }.count
    }
}
