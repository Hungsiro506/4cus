import XCTest
@testable import Fourcus

final class SessionStoreTests: XCTestCase {
    func testAppendCreatesASessionThenReusesIt() throws {
        let store = try Fixtures.seededStore()
        let task = WorkTask(title: "Plan launch", projectID: Fixtures.projectAID)
        try store.save(task)
        try store.appendSessionMessage(taskID: task.id, role: .user, text: "Start", now: TestClock.monday)
        let second = try store.appendSessionMessage(taskID: task.id, role: .assistant, text: "Reading", claudeSessionID: "c1", now: TestClock.monday.addingTimeInterval(60))
        XCTAssertEqual(second.messages.map(\.text), ["Start", "Reading"])
        XCTAssertEqual(second.claudeSessionID, "c1")
        XCTAssertEqual(try store.loadWorkspace().sessions(for: task.id).count, 1)
    }

    func testAcceptedReviewSessionIsReusedByTheConversation() throws {
        let store = try Fixtures.seededStore()
        try store.insertReview(Fixtures.card())
        let reviewID = try XCTUnwrap(try store.loadWorkspace().reviews.first?.id)
        let task = try store.acceptReview(id: reviewID, now: TestClock.monday, calendar: TestClock.calendar)
        try store.appendSessionMessage(taskID: task.id, role: .user, text: "Go")
        try store.setClaudeSessionID(taskID: task.id, claudeSessionID: "c9")
        let sessions = try store.loadWorkspace().sessions(for: task.id)
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions.first?.claudeSessionID, "c9")
        XCTAssertEqual(sessions.first?.messages.count, 2)
        XCTAssertEqual(sessions.first?.origin, .slack)
    }

    func testMissingTaskIsRefused() throws {
        let store = try Fixtures.seededStore()
        XCTAssertThrowsError(try store.appendSessionMessage(taskID: UUID(), role: .user, text: "x")) { error in
            XCTAssertEqual(error as? StoreError, .notFound)
        }
    }

    func testBlankClaudeSessionIDIsIgnored() throws {
        let store = try Fixtures.seededStore()
        let task = WorkTask(title: "T", projectID: Fixtures.projectAID)
        try store.save(task)
        try store.setClaudeSessionID(taskID: task.id, claudeSessionID: "")
        XCTAssertTrue(try store.loadWorkspace().sessions(for: task.id).isEmpty)
    }
}

final class SessionPromptTests: XCTestCase {
    func testPromptCarriesTheWholeContext() throws {
        let store = try Fixtures.seededStore()
        var task = WorkTask(title: "Send proposal", projectID: Fixtures.projectAID, priority: .p1, estimateMinutes: 90, deadline: TestClock.date(2026, 12, 2), context: Fixtures.completeContext())
        task.context.openQuestions = ["Which tier?"]
        try store.save(task)
        let workspace = try store.loadWorkspace()
        let prompt = SessionPrompt.initial(for: task, in: workspace, calendar: TestClock.calendar)
        XCTAssertTrue(prompt.contains("Task: Send proposal"))
        XCTAssertTrue(prompt.contains("Where: Acme / Portal"))
        XCTAssertTrue(prompt.contains("Priority: P1"))
        XCTAssertTrue(prompt.contains("Deadline: 2026-12-02"))
        XCTAssertTrue(prompt.contains("Situation: The client asked for a proposal."))
        XCTAssertTrue(prompt.contains("Done when: The client confirms receipt."))
        XCTAssertTrue(prompt.contains("Next action: Send the draft"))
        XCTAssertTrue(prompt.contains("- Which tier?"))
        XCTAssertTrue(prompt.contains("slack #sales: \"Can you send the proposal?\""))
    }

    func testPromptSkipsEmptySections() {
        let task = WorkTask(title: "Quick thing")
        let prompt = SessionPrompt.initial(for: task, in: Workspace(), calendar: TestClock.calendar)
        XCTAssertTrue(prompt.contains("Where: Inbox"))
        XCTAssertFalse(prompt.contains("Situation:"))
        XCTAssertFalse(prompt.contains("Sources:"))
        XCTAssertFalse(prompt.contains("Open questions:"))
    }
}

@MainActor
final class SessionModelTests: XCTestCase {
    private func makeModel() async throws -> (AppModel, WorkTask) {
        let store = try Fixtures.seededStore()
        let task = WorkTask(title: "Plan launch", projectID: Fixtures.projectAID, context: Fixtures.completeContext())
        try store.save(task)
        let model = AppModel(store: store, secrets: InMemorySecretStore())
        for _ in 0..<200 {
            if model.workspace.tasks.count == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        return (model, task)
    }

    private func settle(_ model: AppModel, until condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("condition not met in time")
    }

    func testEventsBuildTheTranscriptAndFinishTheTurn() async throws {
        let (model, task) = try await makeModel()
        model.runningSessions.insert(task.id)
        model.apply(SessionEventMessage(taskId: task.id.uuidString, kind: .started, claudeSessionId: "c1"), taskID: task.id)
        model.apply(SessionEventMessage(taskId: task.id.uuidString, kind: .text, text: "Here is the plan"), taskID: task.id)
        model.apply(SessionEventMessage(taskId: task.id.uuidString, kind: .tool, name: "mcp__fourcus__get_task"), taskID: task.id)
        XCTAssertEqual(model.sessionActivity[task.id], "Using get_task")
        model.apply(SessionEventMessage(taskId: task.id.uuidString, kind: .done, claudeSessionId: "c1", costUsd: 0.01), taskID: task.id)
        XCTAssertFalse(model.runningSessions.contains(task.id))
        XCTAssertNil(model.sessionActivity[task.id])
        try await settle(model) { model.workspace.sessions(for: task.id).first?.messages.count == 1 }
        let session = try XCTUnwrap(model.workspace.sessions(for: task.id).first)
        XCTAssertEqual(session.claudeSessionID, "c1")
        XCTAssertEqual(session.messages.first?.text, "Here is the plan")
    }

    func testAnErrorEventIsRecordedAndFreesTheTask() async throws {
        let (model, task) = try await makeModel()
        model.runningSessions.insert(task.id)
        model.apply(SessionEventMessage(taskId: task.id.uuidString, kind: .error, message: "rate limited"), taskID: task.id)
        XCTAssertFalse(model.runningSessions.contains(task.id))
        try await settle(model) { model.workspace.sessions(for: task.id).first?.messages.last?.text == "Session stopped: rate limited" }
    }

    func testHelperExitStopsRunningTurns() async throws {
        let (model, task) = try await makeModel()
        model.runningSessions.insert(task.id)
        model.helperDidExit("exit status 1")
        XCTAssertTrue(model.runningSessions.isEmpty)
        try await settle(model) { model.workspace.sessions(for: task.id).first?.messages.last?.text.contains("helper exited") == true }
    }

    func testNotificationDecodingIgnoresOtherMethodsAndBadPayloads() async throws {
        let (model, task) = try await makeModel()
        model.runningSessions.insert(task.id)
        model.handleHelperNotification("other", Data("{}".utf8))
        model.handleHelperNotification("session.event", Data(#"{"taskId":"x","kind":"weird"}"#.utf8))
        XCTAssertTrue(model.runningSessions.contains(task.id))
        let payload = #"{"taskId":"\#(task.id.uuidString)","kind":"done","claudeSessionId":"c2","costUsd":0}"#
        model.handleHelperNotification("session.event", Data(payload.utf8))
        XCTAssertFalse(model.runningSessions.contains(task.id))
    }

    func testSessionDirectoryIsStablePerTask() async throws {
        let (model, task) = try await makeModel()
        XCTAssertEqual(model.sessionDirectory(for: task.id), model.sessionDirectory(for: task.id))
        XCTAssertTrue(model.sessionDirectory(for: task.id).path.hasSuffix("4cus-sessions/\(task.id.uuidString)"))
    }

    func testPressingIOnAReviewCardExplainsWhy() async throws {
        let (model, _) = try await makeModel()
        try model.store.insertReview(Fixtures.card())
        try await settle(model) { model.workspace.reviews.count == 1 }
        model.selectedRowID = model.rows.first { $0.id.contains("review") }?.id
        model.startSessionForSelection()
        XCTAssertNil(model.sessionTaskID)
    }
}

final class HelperLaunchTests: XCTestCase {
    func testArgumentsIncludeTheTokenFileAndOptionalClaude() {
        let launch = HelperLaunch(
            node: URL(fileURLWithPath: "/usr/bin/node"),
            script: URL(fileURLWithPath: "/a/dist/server.js"),
            tokenFile: URL(fileURLWithPath: "/t/helper.json"),
            claude: nil
        )
        XCTAssertEqual(launch.arguments, ["/a/dist/server.js", "--token-file", "/t/helper.json"])
        var withClaude = launch
        withClaude.claude = URL(fileURLWithPath: "/bin/claude")
        XCTAssertEqual(withClaude.arguments.suffix(2), ["--claude", "/bin/claude"])
    }

    func testAgentDirectoryPrefersTheSettingWhenItHoldsAPackage() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("agent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: directory.appendingPathComponent("package.json"))
        defer { try? FileManager.default.removeItem(at: directory) }
        var settings = AppSettings()
        settings.agentDirectory = directory.path
        XCTAssertEqual(HelperLocator.agentDirectory(settings: settings)?.path, directory.path)
    }

    func testPlanReportsAMissingBuild() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("agent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: directory.appendingPathComponent("package.json"))
        defer { try? FileManager.default.removeItem(at: directory) }
        var settings = AppSettings()
        settings.agentDirectory = directory.path
        XCTAssertThrowsError(try HelperProcess.plan(settings: settings)) { error in
            XCTAssertEqual(error as? HelperError, .notBuilt(directory.path))
        }
    }

    func testPathSettingsStayLocalInSnapshots() {
        var settings = AppSettings()
        settings.agentDirectory = "/x"
        settings.nodePath = "/y"
        settings.claudePath = "/z"
        let portable = PortableData.portable(settings)
        XCTAssertEqual(portable.agentDirectory, "")
        XCTAssertEqual(portable.nodePath, "")
        XCTAssertEqual(portable.claudePath, "")
        let merged = PortableData.merged(restored: portable, local: settings)
        XCTAssertEqual(merged.agentDirectory, "/x")
        XCTAssertEqual(merged.nodePath, "/y")
        XCTAssertEqual(merged.claudePath, "/z")
    }
}
