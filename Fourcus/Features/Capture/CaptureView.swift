import SwiftUI

/** The quick-add form. Tab walks through title, project, priority, estimate, and deadline. Return adds. */
struct CaptureView: View {
    enum Field: Hashable {
        case title
        case project
        case priority
        case estimate
        case deadline
    }

    @Bindable var model: AppModel
    var onFinish: () -> Void

    @State private var draft = CaptureDraft()
    @FocusState private var focus: Field?

    private var preview: String {
        draft.preview(organizations: model.workspace.organizations, projects: model.workspace.projects, now: Date(), calendar: model.calendar)
    }

    private var projectMatches: [String] {
        let text = draft.project.trimmed.lowercased().replacingOccurrences(of: "#", with: "")
        guard !text.isEmpty else { return [] }
        let organizations = Dictionary(uniqueKeysWithValues: model.workspace.organizations.map { ($0.id, $0.name) })
        return model.workspace.projects
            .filter { $0.name.lowercased().hasPrefix(text) || (organizations[$0.organizationID] ?? "").lowercased().hasPrefix(text) }
            .prefix(4)
            .map { "\(organizations[$0.organizationID] ?? "") / \($0.name)" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New task")
                .font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                Text("Title").font(.caption).foregroundStyle(.secondary)
                TextField("Write brief #acme !1 ~45m due:fri @deep", text: $draft.title)
                    .textFieldStyle(.roundedBorder)
                    .focused($focus, equals: .title)
            }

            HStack(alignment: .top, spacing: 10) {
                labeled("Project", width: 190) {
                    TextField("acme/portal", text: $draft.project)
                        .textFieldStyle(.roundedBorder)
                        .focused($focus, equals: .project)
                }
                labeled("Priority", width: 80) {
                    TextField("1-4", text: $draft.priority)
                        .textFieldStyle(.roundedBorder)
                        .focused($focus, equals: .priority)
                }
                labeled("Estimate", width: 100) {
                    TextField("45m", text: $draft.estimate)
                        .textFieldStyle(.roundedBorder)
                        .focused($focus, equals: .estimate)
                }
                labeled("Deadline", width: 120) {
                    TextField("fri, +3d", text: $draft.deadline)
                        .textFieldStyle(.roundedBorder)
                        .focused($focus, equals: .deadline)
                }
            }

            if !projectMatches.isEmpty {
                Text(projectMatches.joined(separator: "    "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text(preview)
                .font(.system(.callout, design: .monospaced))

            Text("Return add and close    Cmd-Return add and keep open    Tab next field    Esc close")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button("Add and keep open") { submit(keepOpen: true) }
                .keyboardShortcut(.return, modifiers: .command)
                .opacity(0)
                .frame(height: 0)
        }
        .padding(18)
        .frame(width: 580)
        .onSubmit { submit(keepOpen: false) }
        .onExitCommand { onFinish() }
        .onAppear { focus = .title }
    }

    private func labeled<Content: View>(_ title: String, width: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            content()
        }
        .frame(width: width)
    }

    private func submit(keepOpen: Bool) {
        guard model.capture(draft) != nil else { return }
        draft = CaptureDraft()
        if keepOpen {
            focus = .title
        } else {
            onFinish()
        }
    }
}
