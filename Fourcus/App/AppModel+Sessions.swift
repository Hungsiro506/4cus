import Foundation

/** One progress report from the helper about a running Claude turn. */
struct SessionEventMessage: Decodable, Equatable {
    enum Kind: String, Decodable {
        case started
        case text
        case tool
        case done
        case error
    }

    var taskId: String
    var kind: Kind
    var text: String?
    var name: String?
    var claudeSessionId: String?
    var costUsd: Double?
    var message: String?
}

private struct SessionSendParams: Encodable {
    var taskId: String
    var prompt: String
    var cwd: String
    var resume: String?
    var organizationId: String
}

private struct SessionStopParams: Encodable {
    var taskId: String
}

extension AppModel {
    /** Opens the Claude session for the selected task. */
    func startSessionForSelection() {
        guard let task = selectedTask else {
            show(selectedReview != nil ? "Accept the review card first, then ask Claude" : "Select a task first, then ask Claude")
            return
        }
        openSession(for: task.id)
    }

    /** Opens the session view for a task and starts the first turn when the task has no Claude session yet. */
    func openSession(for taskID: UUID) {
        guard let task = workspace.tasksByID[taskID] else { return }
        sessionTaskID = taskID
        let latest = workspace.sessions(for: taskID).first
        let hasConversation = latest?.claudeSessionID != nil
        if !hasConversation && !runningSessions.contains(taskID) {
            let prompt = SessionPrompt.initial(for: task, in: workspace, calendar: calendar)
            sendSessionMessage(prompt, taskID: taskID)
        }
    }

    /** Sends the next user message of a task's session. */
    func sendSessionMessage(_ text: String, taskID: UUID) {
        let prompt = text.trimmed
        guard !prompt.isEmpty else { return }
        guard let task = workspace.tasksByID[taskID] else { return }
        guard !runningSessions.contains(taskID) else {
            show("Claude is still working on this task")
            return
        }
        let resume = workspace.sessions(for: taskID).first?.claudeSessionID
        let organizationID = workspace.sessionOrganizationID(for: task).uuidString
        let directory = sessionDirectory(for: taskID)

        runningSessions.insert(taskID)
        sessionActivity[taskID] = "Starting"
        attempt { try store.appendSessionMessage(taskID: taskID, role: .user, text: prompt) }

        Task { @MainActor in
            do {
                try await ensureHelper()
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let params = SessionSendParams(taskId: taskID.uuidString, prompt: prompt, cwd: directory.path, resume: resume, organizationId: organizationID)
                _ = try await helper.request("session.send", params)
            } catch {
                finishSession(taskID)
                report(error)
            }
        }
    }

    /** Stops the running turn of a task. */
    func stopSession(taskID: UUID) {
        guard runningSessions.contains(taskID) else { return }
        Task { @MainActor in
            _ = try? await helper.request("session.stop", SessionStopParams(taskId: taskID.uuidString))
        }
    }

    /** The folder Claude works in for a task. Resuming needs the same folder every time. */
    func sessionDirectory(for taskID: UUID) -> URL {
        let configured = workspace.settings.sessionDirectory.trimmed
        let base = configured.isEmpty
            ? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("4cus-sessions")
            : URL(fileURLWithPath: (configured as NSString).expandingTildeInPath)
        return base.appendingPathComponent(taskID.uuidString)
    }

    /** Starts the helper if it is not running. */
    func ensureHelper() async throws {
        if helper.isRunning { return }
        let launch = try HelperProcess.plan(settings: workspace.settings)
        try await helper.start(launch)
        if watchersActive && shouldRunWatchers { watchConfigChanged() }
    }

    func finishSession(_ taskID: UUID) {
        runningSessions.remove(taskID)
        sessionActivity[taskID] = nil
    }

    /** Handles a notification from the helper. */
    func handleHelperNotification(_ method: String, _ params: Data) {
        if method == "watch.status" {
            handleWatchStatus(params)
            return
        }
        guard method == "session.event" else { return }
        guard let event = try? JSONDecoder().decode(SessionEventMessage.self, from: params), let taskID = UUID(uuidString: event.taskId) else {
            return
        }
        apply(event, taskID: taskID)
    }

    func apply(_ event: SessionEventMessage, taskID: UUID) {
        switch event.kind {
        case .started:
            sessionActivity[taskID] = "Working"
            if let id = event.claudeSessionId {
                attempt { try store.setClaudeSessionID(taskID: taskID, claudeSessionID: id) }
            }
        case .text:
            sessionActivity[taskID] = "Writing"
            if let text = event.text {
                attempt { try store.appendSessionMessage(taskID: taskID, role: .assistant, text: text) }
            }
        case .tool:
            sessionActivity[taskID] = event.name.map { "Using \($0.replacingOccurrences(of: "mcp__fourcus__", with: ""))" } ?? "Working"
        case .done:
            if let id = event.claudeSessionId {
                attempt { try store.setClaudeSessionID(taskID: taskID, claudeSessionID: id) }
            }
            finishSession(taskID)
        case .error:
            let reason = event.message ?? "The session ended with an error"
            attempt { try store.appendSessionMessage(taskID: taskID, role: .assistant, text: "Session stopped: \(reason)") }
            finishSession(taskID)
            show(reason)
        }
    }

    func helperDidExit(_ detail: String) {
        connectorStatuses = []
        let affected = runningSessions
        for taskID in affected {
            attempt { try store.appendSessionMessage(taskID: taskID, role: .assistant, text: "Session stopped: the helper exited (\(detail))") }
            finishSession(taskID)
        }
        if !affected.isEmpty { show("The helper stopped: \(detail)") }
    }
}
