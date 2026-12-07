import SwiftUI

/** The Claude conversation on one task. */
struct SessionView: View {
    @Bindable var model: AppModel
    let taskID: UUID

    @State private var draft = ""
    @FocusState private var focused: Bool

    private var task: WorkTask? { model.workspace.tasksByID[taskID] }
    private var session: WorkSession? { model.workspace.sessions(for: taskID).first }
    private var running: Bool { model.runningSessions.contains(taskID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            Divider()
            transcript
            Divider()
            composer
        }
        .padding(16)
        .frame(width: 640, height: 560)
        .onAppear { focused = true }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(task?.title ?? "Task removed").font(.headline).lineLimit(2)
                if let task {
                    Text(model.workspace.locationLabel(of: task)).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if running {
                Text(model.sessionActivity[taskID] ?? "Working")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Stop") { model.stopSession(taskID: taskID) }
                    .keyboardShortcut(".", modifiers: .command)
            }
            Button("Close") { model.sessionTaskID = nil }
                .keyboardShortcut(.cancelAction)
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    let messages = session?.messages ?? []
                    if messages.isEmpty {
                        Text("No messages yet").foregroundStyle(.secondary)
                    }
                    ForEach(Array(messages.enumerated()), id: \.offset) { index, message in
                        messageRow(message).id(index)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: session?.messages.count) {
                proxy.scrollTo("end", anchor: .bottom)
            }
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    private func messageRow(_ message: SessionMessage) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(message.role == .user ? "You" : "Claude")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(message.text)
                .textSelection(.enabled)
                .lineLimit(message.role == .user ? 8 : nil)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(running ? "Claude is working" : "Message Claude about this task", text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .disabled(running)
                .onSubmit(send)
            Text("Return send    Cmd-. stop    Esc close")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func send() {
        let text = draft
        guard !text.isBlank else { return }
        draft = ""
        model.sendSessionMessage(text, taskID: taskID)
    }
}
