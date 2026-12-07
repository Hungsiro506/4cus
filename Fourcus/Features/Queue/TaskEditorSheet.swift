import SwiftUI

/** The full editor for a task and its written context. */
struct TaskEditorSheet: View {
    @Bindable var model: AppModel
    let taskID: UUID

    @State private var title = ""
    @State private var projectID: UUID?
    @State private var priority: Priority = .p3
    @State private var estimate = ""
    @State private var deadline = ""
    @State private var attention: Attention = .shallow
    @State private var context = TaskContext.empty
    @State private var questions = ""
    @State private var loaded = false

    private var projectOptions: [(id: UUID, label: String)] {
        model.workspace.projects.map { project in
            let organization = model.workspace.organization(project.organizationID)?.name ?? ""
            return (project.id, organization.isEmpty ? project.name : "\(organization) / \(project.name)")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit task").font(.headline)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    labeled("Title") {
                        TextField("", text: $title).textFieldStyle(.roundedBorder)
                    }
                    HStack(alignment: .top, spacing: 10) {
                        labeled("Project") {
                            Picker("", selection: $projectID) {
                                Text("Inbox").tag(UUID?.none)
                                ForEach(projectOptions, id: \.id) { option in
                                    Text(option.label).tag(Optional(option.id))
                                }
                            }
                            .labelsHidden()
                        }
                        labeled("Priority") {
                            Picker("", selection: $priority) {
                                ForEach(Priority.allCases, id: \.self) { Text($0.label).tag($0) }
                            }
                            .labelsHidden()
                            .frame(width: 80)
                        }
                        labeled("Attention") {
                            Picker("", selection: $attention) {
                                Text("Deep").tag(Attention.deep)
                                Text("Shallow").tag(Attention.shallow)
                            }
                            .labelsHidden()
                            .frame(width: 110)
                        }
                    }
                    HStack(alignment: .top, spacing: 10) {
                        labeled("Estimate") {
                            TextField("45m", text: $estimate).textFieldStyle(.roundedBorder)
                        }
                        labeled("Deadline") {
                            TextField("2026-12-05 or fri", text: $deadline).textFieldStyle(.roundedBorder)
                        }
                    }
                    editor("Situation", text: $context.situation)
                    editor("Why it matters", text: $context.whyItMatters)
                    editor("Done when", text: $context.doneWhen)
                    editor("Next action", text: $context.nextAction)
                    editor("Open questions, one per line", text: $questions)
                    SourceList(sources: context.sources, calendar: model.calendar)
                }
                .padding(.trailing, 8)
            }

            HStack {
                Text("Cmd-Return save    Esc cancel")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { model.editingTaskID = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(18)
        .frame(width: 620, height: 640)
        .onAppear(perform: load)
    }

    private func labeled<Content: View>(_ name: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            content()
        }
    }

    private func editor(_ name: String, text: Binding<String>) -> some View {
        labeled(name) {
            TextEditor(text: text)
                .font(.body)
                .frame(height: 64)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
        }
    }

    private func load() {
        guard !loaded, let task = model.workspace.tasksByID[taskID] else { return }
        loaded = true
        title = task.title
        projectID = task.projectID
        priority = task.priority
        estimate = task.estimateMinutes.map(Formatters.estimate) ?? ""
        deadline = task.deadline.map { Formatters.isoDay($0, calendar: model.calendar) } ?? ""
        attention = task.attention
        context = task.context
        questions = task.context.openQuestions.joined(separator: "\n")
    }

    private func save() {
        guard var task = model.workspace.tasksByID[taskID] else { return }
        guard !title.isBlank else {
            model.show("A title is required")
            return
        }

        var minutes: Int?
        if !estimate.isBlank {
            guard let parsed = CaptureParser.parseDuration(estimate.trimmed) else {
                model.show("Could not read that estimate")
                return
            }
            minutes = parsed
        }
        var due: Date?
        if !deadline.isBlank {
            guard let parsed = CaptureParser.parseDate(deadline.trimmed, now: Date(), calendar: model.calendar) else {
                model.show("Could not read that date")
                return
            }
            due = parsed
        }

        let now = Date()
        task.title = title.trimmed
        task.priority = priority
        task.attention = attention
        task.estimateMinutes = minutes
        task.deadline = due
        task.context = context
        task.context.openQuestions = questions.split(separator: "\n").map { String($0).trimmed }.filter { !$0.isEmpty }
        task.updatedAt = now
        if task.projectID != projectID {
            task.assign(projectID: projectID, now: now)
        }
        model.attempt { try model.store.save(task) }
        model.editingTaskID = nil
    }
}

extension Formatters {
    /** "2026-12-05" style day label. */
    static func isoDay(_ date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}
