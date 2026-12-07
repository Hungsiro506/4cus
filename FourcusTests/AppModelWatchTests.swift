import XCTest
@testable import Fourcus

@MainActor
final class AppModelWatchTests: XCTestCase {
    private func makeModel(tasks: [WorkTask] = []) async throws -> (model: AppModel, store: WorkStore, secrets: InMemorySecretStore) {
        let store = try Fixtures.seededStore()
        for task in tasks { try store.save(task) }
        let secrets = InMemorySecretStore()
        let model = AppModel(store: store, secrets: secrets)
        model.calendar = TestClock.calendar
        try await waitFor { model.workspace.tasks.count == tasks.count }
        return (model, store, secrets)
    }

    private func waitFor(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("condition not met in time")
    }

    private func mapping(provider: SourceProvider = .slack, enabled: Bool = true) -> WatchMapping {
        WatchMapping(provider: provider, accountLabel: "acme", conversationID: "C1", conversationName: "#sales", organizationID: Fixtures.companyID, enabled: enabled)
    }

    func testListenersStayOffWithoutAKeyOrAMapping() async throws {
        let fixture = try await makeModel()
        XCTAssertFalse(fixture.model.shouldRunWatchers)
        try fixture.secrets.set("key", for: SecretName.gemini)
        XCTAssertTrue(fixture.model.hasWatchKey)
        XCTAssertFalse(fixture.model.shouldRunWatchers)
    }

    func testListenersRunWithKeyAndAnEnabledChatMapping() async throws {
        let fixture = try await makeModel()
        try fixture.secrets.set("key", for: SecretName.gemini)
        try fixture.store.save(mapping())
        try await waitFor { !fixture.model.workspace.mappings.isEmpty }
        XCTAssertTrue(fixture.model.shouldRunWatchers)
    }

    func testDisabledOrNonChatMappingsDoNotStartListeners() async throws {
        let fixture = try await makeModel()
        try fixture.secrets.set("key", for: SecretName.gemini)
        try fixture.store.save(mapping(enabled: false))
        try fixture.store.save(mapping(provider: .planner))
        try await waitFor { fixture.model.workspace.mappings.count == 2 }
        XCTAssertFalse(fixture.model.shouldRunWatchers)
    }

    func testThePausedFlagStopsListenersAndPauseCommandsFlipIt() async throws {
        let fixture = try await makeModel()
        try fixture.secrets.set("key", for: SecretName.gemini)
        try fixture.store.save(mapping())
        try await waitFor { !fixture.model.workspace.mappings.isEmpty }

        fixture.model.run(.pauseListeners)
        try await waitFor { fixture.model.workspace.settings.listenersPaused }
        XCTAssertFalse(fixture.model.shouldRunWatchers)
        XCTAssertFalse(AppCommand.pauseListeners.isAvailable(in: fixture.model))
        XCTAssertTrue(AppCommand.resumeListeners.isAvailable(in: fixture.model))

        fixture.model.run(.resumeListeners)
        try await waitFor { !fixture.model.workspace.settings.listenersPaused }
        XCTAssertTrue(fixture.model.shouldRunWatchers)
    }

    func testKeyIsReadFromTheSelectedVendor() async throws {
        let fixture = try await makeModel()
        try fixture.secrets.set("openai-key", for: SecretName.openai)
        XCTAssertFalse(fixture.model.hasWatchKey)
        fixture.model.updateSettings { $0.watchProvider = .openai }
        try await waitFor { fixture.model.workspace.settings.watchProvider == .openai }
        XCTAssertTrue(fixture.model.hasWatchKey)
    }

    func testSettingsChangesDoNotStartTheHelperBeforeWatchersAreActivated() async throws {
        let fixture = try await makeModel()
        try fixture.secrets.set("key", for: SecretName.gemini)
        try fixture.store.save(mapping())
        fixture.model.updateSettings { $0.pollSeconds = 300 }
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertFalse(fixture.model.helper.isRunning)
        XCTAssertFalse(fixture.model.watchersActive)
    }

    func testPastingWithoutAKeyExplainsAndStartsNothing() async throws {
        let fixture = try await makeModel()
        fixture.model.pasteThread(text: "Dana: can you send pricing?", organizationID: Fixtures.companyID, projectID: nil)
        XCTAssertEqual(fixture.model.notice, "Add an API key in Settings under Watch first")
        XCTAssertFalse(fixture.model.helper.isRunning)
    }

    func testPastingBlankTextDoesNothing() async throws {
        let fixture = try await makeModel()
        fixture.model.pasteThread(text: "   \n", organizationID: Fixtures.companyID, projectID: nil)
        XCTAssertNil(fixture.model.notice)
    }

    func testEveryOutcomeHasAMessage() {
        for outcome in ["filed", "ignored", "duplicate", "dropped", "gave-up", "failed", "anything"] {
            XCTAssertFalse(AppModel.pasteMessage(outcome).isEmpty)
        }
        XCTAssertEqual(AppModel.pasteMessage("filed"), "A review card was added")
    }

    func testStatusNotificationsUpdateTheConnectorList() async throws {
        let fixture = try await makeModel()
        let payload = #"{"statuses":[{"name":"whatsapp","state":"needs-login","detail":"Scan the code","qr":"2@abc"},{"name":"slack","state":"running"}]}"#
        fixture.model.handleHelperNotification("watch.status", Data(payload.utf8))
        XCTAssertEqual(fixture.model.connectorStatuses.map(\.label), ["WhatsApp", "Slack"])
        XCTAssertEqual(fixture.model.connectorStatuses.first?.qr, "2@abc")
        fixture.model.handleHelperNotification("watch.status", Data("not json".utf8))
        XCTAssertEqual(fixture.model.connectorStatuses.count, 2)
    }

    func testHelperExitClearsConnectorStatuses() async throws {
        let fixture = try await makeModel()
        fixture.model.handleHelperNotification("watch.status", Data(#"{"statuses":[{"name":"slack","state":"running"}]}"#.utf8))
        fixture.model.helperDidExit("exit status 1")
        XCTAssertTrue(fixture.model.connectorStatuses.isEmpty)
    }

    func testNextStepsDoNotRunWithoutActivationOrKey() async throws {
        let task = WorkTask(title: "Urgent", projectID: Fixtures.projectAID, priority: .p1, context: Fixtures.completeContext())
        let fixture = try await makeModel(tasks: [task])
        UserDefaults.standard.removeObject(forKey: AppModel.nextStepsDayKey)
        await fixture.model.runNextStepsIfDue()
        XCTAssertFalse(fixture.model.helper.isRunning)
        XCTAssertNil(UserDefaults.standard.string(forKey: AppModel.nextStepsDayKey))
    }

    func testPaletteFindsListenerAndPasteCommands() async throws {
        let fixture = try await makeModel()
        XCTAssertTrue(AppCommand.matches("paste", in: fixture.model).contains(.pasteThread))
        XCTAssertTrue(AppCommand.matches("pause", in: fixture.model).contains(.pauseListeners))
        XCTAssertFalse(AppCommand.matches("pause", in: fixture.model).contains(.resumeListeners))
    }

    func testPasteCommandOpensTheSheet() async throws {
        let fixture = try await makeModel()
        fixture.model.run(.pasteThread)
        XCTAssertTrue(fixture.model.pasteOpen)
        XCTAssertTrue(fixture.model.anySheetOpen)
    }

    func testSnapshotSaveAndRestoreThroughTheModel() async throws {
        let task = WorkTask(title: "Keep me", projectID: Fixtures.projectAID, context: Fixtures.completeContext())
        let fixture = try await makeModel(tasks: [task])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("snap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        fixture.model.updateSettings {
            $0.snapshotDirectory = directory.path
            $0.snapshotCommitsToGit = false
        }
        try await waitFor { fixture.model.workspace.settings.snapshotDirectory == directory.path }

        fixture.model.saveSnapshot()
        try await waitFor { fixture.model.notice?.hasPrefix("Snapshot saved") == true }
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))

        try fixture.store.deleteTask(id: task.id)
        try await waitFor { fixture.model.workspace.tasks.isEmpty }
        fixture.model.restoreSnapshot()
        try await waitFor { fixture.model.workspace.tasks.count == 1 }
        XCTAssertEqual(fixture.model.workspace.tasks.first?.title, "Keep me")
    }

    func testSnapshotNeverContainsKeysOrTokens() async throws {
        let fixture = try await makeModel()
        try fixture.secrets.set("SECRET-GEMINI-KEY", for: SecretName.gemini)
        try SlackWorkspaces.save(token: "xoxp-SECRET-TOKEN", workspace: "acme", in: fixture.secrets)
        try fixture.secrets.set("SECRET-WA-AUTH", for: SecretName.whatsappAuth)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("snap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        fixture.model.updateSettings {
            $0.snapshotDirectory = directory.path
            $0.snapshotCommitsToGit = false
        }
        try await waitFor { fixture.model.workspace.settings.snapshotDirectory == directory.path }
        fixture.model.saveSnapshot()
        try await waitFor { fixture.model.notice?.hasPrefix("Snapshot saved") == true }

        let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        XCTAssertFalse(files.isEmpty)
        for file in files where !file.hasDirectoryPath {
            let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            XCTAssertFalse(text.contains("SECRET-"), "\(file.lastPathComponent) holds a secret")
        }
    }
}
