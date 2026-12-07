import XCTest
@testable import Fourcus

final class SnapshotTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("fourcus-snap-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func populatedStore() throws -> WorkStore {
        let store = try Fixtures.seededStore()
        var task = WorkTask(title: "Write proposal", projectID: Fixtures.projectAID, priority: .p1, estimateMinutes: 90, deadline: TestClock.date(2026, 12, 4, 17), attention: .deep, context: Fixtures.completeContext(), createdAt: TestClock.monday)
        try task.place(blocks: [TimeBlock(start: TestClock.date(2026, 11, 30, 9), end: TestClock.date(2026, 11, 30, 10, 30))], pinned: true, now: TestClock.monday)
        let parked = { () -> WorkTask in
            var value = WorkTask(title: "Parked", projectID: Fixtures.projectBID, createdAt: TestClock.monday.addingTimeInterval(1))
            value.parkedReason = "waiting for finance"
            value.recallAt = TestClock.date(2026, 12, 1, 9)
            return value
        }()
        try store.save(tasks: [task, parked, WorkTask(title: "Unfiled", createdAt: TestClock.monday.addingTimeInterval(2))])
        try store.save(WorkSession(taskID: task.id, origin: .slack, claudeSessionID: "abc", title: "Proposal", messages: [SessionMessage(role: .user, text: "hello", at: TestClock.monday)], createdAt: TestClock.monday))
        try store.save(WatchMapping(provider: .slack, accountLabel: "acme", conversationID: "C1", conversationName: "#sales", organizationID: Fixtures.companyID, projectID: Fixtures.projectAID))
        try store.save(FocusInterval(label: "Deep", weekdays: [2, 3], startMinute: 600, endMinute: 720))
        try store.insertReview(Fixtures.card(source: "slack:acme:C9:9.0"))
        try store.recordIgnored(provider: .slack, sourceMessageID: "slack:acme:C1:ignored", reason: "noise", now: TestClock.monday)

        let account = CalendarAccount(vendor: .google, label: "work", email: "me@acme.test")
        let source = CalendarSource(accountID: account.id, remoteID: "primary", name: "Secret calendar", enabled: true)
        try store.save(account: account, sources: [source])
        try store.replaceBusy(sourceID: source.id, intervals: [BusyInterval(sourceID: source.id, start: TestClock.monday, end: TestClock.monday.addingTimeInterval(3600))], refreshedAt: TestClock.monday)

        var settings = AppSettings()
        settings.horizonDays = 10
        settings.scheduleMode = .parallel
        settings.snapshotDirectory = "/machine/specific"
        settings.googleClientID = "client-123"
        try store.saveSettings(settings)
        return store
    }

    func testRoundTripRestoresEverythingPortable() throws {
        let source = try populatedStore()
        let data = try source.portableData()
        _ = try SnapshotService.save(data, to: directory, commit: false, now: TestClock.monday)

        let target = try Fixtures.seededStore()
        try target.save(WorkTask(title: "Will be replaced"))
        try target.restore(try SnapshotService.load(from: directory))

        let restored = try target.portableData()
        XCTAssertEqual(restored.tasks, data.tasks)
        XCTAssertEqual(restored.projects, data.projects)
        XCTAssertEqual(restored.organizations, data.organizations)
        XCTAssertEqual(restored.reviews, data.reviews)
        XCTAssertEqual(restored.sessions, data.sessions)
        XCTAssertEqual(restored.mappings, data.mappings)
        XCTAssertEqual(restored.focusIntervals, data.focusIntervals)
        XCTAssertEqual(restored.ignored, data.ignored)
        XCTAssertFalse(restored.tasks.contains { $0.title == "Will be replaced" })
    }

    func testSnapshotLeavesOutCalendarDataAndMachineSettings() throws {
        let store = try populatedStore()
        _ = try SnapshotService.save(try store.portableData(), to: directory, commit: false, now: TestClock.monday)

        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        XCTAssertEqual(files, SnapshotFiles.all.sorted())

        var text = ""
        for name in files {
            text += try String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
        }
        XCTAssertFalse(text.contains("Secret calendar"))
        XCTAssertFalse(text.contains("me@acme.test"))
        XCTAssertFalse(text.contains("client-123"))
        XCTAssertFalse(text.contains("/machine/specific"))
        XCTAssertTrue(text.contains("Write proposal"))
    }

    func testRestoreKeepsLocalPathsClientIDsAndCalendars() throws {
        let source = try populatedStore()
        _ = try SnapshotService.save(try source.portableData(), to: directory, commit: false, now: TestClock.monday)

        let target = try Fixtures.seededStore()
        let account = CalendarAccount(vendor: .microsoft, label: "corp", email: "me@corp.test")
        let calendar = CalendarSource(accountID: account.id, remoteID: "c", name: "Corp", enabled: true)
        try target.save(account: account, sources: [calendar])
        var local = AppSettings()
        local.snapshotDirectory = "/local/place"
        local.microsoftClientID = "local-client"
        try target.saveSettings(local)

        try target.restore(try SnapshotService.load(from: directory))

        let settings = try target.settings()
        XCTAssertEqual(settings.snapshotDirectory, "/local/place")
        XCTAssertEqual(settings.microsoftClientID, "local-client")
        XCTAssertEqual(settings.horizonDays, 10)
        XCTAssertEqual(settings.scheduleMode, .parallel)
        XCTAssertEqual(try target.loadWorkspace().calendarAccounts.map(\.email), ["me@corp.test"])
    }

    func testRestoreKeepsPersonalAndItsProjects() throws {
        let target = try Fixtures.seededStore()
        let empty = PortableData(workspace: Workspace(), ignored: [])
        try target.restore(empty)
        let workspace = try target.loadWorkspace()
        XCTAssertTrue(workspace.organizations.contains { $0.id == Organization.personalID })
        XCTAssertTrue(workspace.projects.contains { $0.id == Project.developmentID })
        XCTAssertTrue(workspace.projects.contains { $0.id == Project.lifeID })
        XCTAssertFalse(workspace.organizations.contains { $0.id == Fixtures.companyID })
    }

    func testRestoreRepairsDanglingReferences() throws {
        let source = try populatedStore()
        var data = try source.portableData()
        data.projects.removeAll { $0.id == Fixtures.projectAID }
        let target = try Fixtures.seededStore()
        try target.restore(data)
        let task = try XCTUnwrap(try target.loadWorkspace().tasks.first { $0.title == "Write proposal" })
        XCTAssertNil(task.projectID)
        XCTAssertEqual(task.status, .inbox)
        XCTAssertTrue(task.blocks.isEmpty)
    }

    func testRestoreRejectsASecondPersonalOrganization() throws {
        var data = PortableData(workspace: Workspace(), ignored: [])
        data.organizations = [Organization(name: "Fake personal", isPersonal: true)]
        XCTAssertThrowsError(try Fixtures.seededStore().restore(data))
    }

    func testUnsupportedVersionAndMissingFilesAreRejected() throws {
        let store = try populatedStore()
        _ = try SnapshotService.save(try store.portableData(), to: directory, commit: false, now: TestClock.monday)

        try FileManager.default.removeItem(at: directory.appendingPathComponent(SnapshotFiles.tasks))
        XCTAssertThrowsError(try SnapshotService.load(from: directory)) { error in
            XCTAssertEqual(error as? SnapshotError, .missingFile("tasks.json"))
        }

        let manifest = SnapshotManifest(version: 99, counts: [:])
        try SnapshotFiles.encoder().encode(manifest).write(to: directory.appendingPathComponent(SnapshotFiles.manifest))
        XCTAssertThrowsError(try SnapshotService.load(from: directory)) { error in
            XCTAssertEqual(error as? SnapshotError, .unsupportedVersion(99))
        }
    }

    func testOutputIsDeterministic() throws {
        let store = try populatedStore()
        let data = try store.portableData()
        let other = directory.appendingPathExtension("second")
        defer { try? FileManager.default.removeItem(at: other) }
        _ = try SnapshotService.save(data, to: directory, commit: false, now: TestClock.monday)
        _ = try SnapshotService.save(data, to: other, commit: false, now: TestClock.monday)
        for name in SnapshotFiles.all {
            XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(name)), try Data(contentsOf: other.appendingPathComponent(name)), name)
        }
    }

    func testGitCommitsOnlyWhenSomethingChanged() throws {
        let store = try populatedStore()
        let first = try SnapshotService.save(try store.portableData(), to: directory, commit: true, now: TestClock.monday)
        XCTAssertNil(first.gitError)
        XCTAssertTrue(first.committed)

        let second = try SnapshotService.save(try store.portableData(), to: directory, commit: true, now: TestClock.monday.addingTimeInterval(60))
        XCTAssertNil(second.gitError)
        XCTAssertFalse(second.committed)

        try store.save(WorkTask(title: "New thing"))
        let third = try SnapshotService.save(try store.portableData(), to: directory, commit: true, now: TestClock.monday.addingTimeInterval(120))
        XCTAssertTrue(third.committed)

        let log = try GitRunner().run(["log", "--oneline"], in: directory)
        XCTAssertEqual(log.split(separator: "\n").count, 2)
    }

    func testDirectoryResolution() {
        var settings = AppSettings()
        XCTAssertEqual(SnapshotService.directory(for: settings), SnapshotService.defaultDirectory())
        settings.snapshotDirectory = "~/somewhere"
        XCTAssertEqual(SnapshotService.directory(for: settings).path, (NSHomeDirectory() as NSString).appendingPathComponent("somewhere"))
    }
}
