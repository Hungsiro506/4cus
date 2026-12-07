import SwiftUI

/** Asks what is missing and when to look again, then parks the task. */
struct ParkSheet: View {
    @Bindable var model: AppModel
    let taskID: UUID

    @State private var reason = ""
    @State private var recall = ""
    @FocusState private var focus: Field?

    private enum Field {
        case reason
        case recall
    }

    private var taskTitle: String {
        model.workspace.tasksByID[taskID]?.title ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Park for later").font(.headline)
            Text(taskTitle).foregroundStyle(.secondary).lineLimit(2)

            VStack(alignment: .leading, spacing: 4) {
                Text("What is missing").font(.caption).foregroundStyle(.secondary)
                TextField("Need the contract numbers from finance", text: $reason)
                    .textFieldStyle(.roundedBorder)
                    .focused($focus, equals: .reason)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Recall (blank is tomorrow morning; try 2h, fri, +3d)").font(.caption).foregroundStyle(.secondary)
                TextField("", text: $recall)
                    .textFieldStyle(.roundedBorder)
                    .focused($focus, equals: .recall)
            }

            HStack {
                Text("Return park    Tab next    Esc cancel")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { model.parkTaskID = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Park") { submit() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 460)
        .onAppear { focus = .reason }
        .onSubmit { submit() }
    }

    private func submit() {
        model.attempt { try model.park(taskID, reason: reason, recallInput: recall) }
        model.parkTaskID = nil
    }
}

/** A single-field prompt for a task's estimate or deadline. */
struct FieldPromptSheet: View {
    @Bindable var model: AppModel
    let prompt: FieldPrompt

    @State private var text = ""
    @FocusState private var focused: Bool

    private var title: String {
        prompt.kind == .estimate ? "Estimate" : "Deadline"
    }

    private var hint: String {
        prompt.kind == .estimate ? "45m, 2h, 1h30m. Blank clears it" : "today, fri, +3d, 2026-12-05. Blank clears it"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            Text(model.workspace.tasksByID[prompt.taskID]?.title ?? "")
                .foregroundStyle(.secondary)
                .lineLimit(2)
            TextField(hint, text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
            Text(hint).font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { model.fieldPrompt = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Set") { submit() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 400)
        .onAppear {
            focused = true
            text = initialText()
        }
        .onSubmit { submit() }
    }

    private func initialText() -> String {
        guard let task = model.workspace.tasksByID[prompt.taskID] else { return "" }
        switch prompt.kind {
        case .estimate: return task.estimateMinutes.map(Formatters.estimate) ?? ""
        case .deadline: return ""
        }
    }

    private func submit() {
        let value = text.trimmed
        switch prompt.kind {
        case .estimate:
            if value.isEmpty {
                model.attempt { try model.setEstimate(nil, for: prompt.taskID) }
            } else if let minutes = CaptureParser.parseDuration(value) {
                model.attempt { try model.setEstimate(minutes, for: prompt.taskID) }
            } else {
                model.show("Could not read that estimate")
                return
            }
        case .deadline:
            if value.isEmpty {
                model.attempt { try model.setDeadline(nil, for: prompt.taskID) }
            } else if let date = CaptureParser.parseDate(value, now: Date(), calendar: model.calendar) {
                model.attempt { try model.setDeadline(date, for: prompt.taskID) }
            } else {
                model.show("Could not read that date")
                return
            }
        }
        model.fieldPrompt = nil
    }
}
