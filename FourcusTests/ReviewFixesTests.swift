import XCTest
@testable import Fourcus

@MainActor
final class ReviewFixesTests: XCTestCase {
    private func waitFor(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("condition not met in time")
    }

    private func card(organization: UUID = Fixtures.companyID, project: UUID? = nil, source: String = "slack:a:b:1") -> ReviewCard {
        ReviewCard(
            provider: .slack, sourceMessageID: source, organizationID: organization, projectID: project,
            summary: "Summary", context: Fixtures.completeContext(), suggestedTitle: "Title", createdAt: TestClock.monday
        )
    }

    func testSessionScopeOfAProjectTaskIsItsOrganization() throws {
        let store = try Fixtures.seededStore()
        let task = WorkTask(title: "Task", projectID: Fixtures.projectAID)
        try store.save(task)
        let workspace = try store.loadWorkspace()
        XCTAssertEqual(workspace.sessionOrganizationID(for: task), Fixtures.companyID)
    }

    func testSessionScopeOfAnInboxTaskFromACardIsTheCardsOrganization() throws {
        let store = try Fixtures.seededStore()
        let incoming = card()
        try store.insertReview(incoming)
        let accepted = try store.acceptReview(id: incoming.id, now: TestClock.monday, calendar: TestClock.calendar)
        XCTAssertNil(accepted.projectID)
        let workspace = try store.loadWorkspace()
        XCTAssertEqual(workspace.sessionOrganizationID(for: accepted), Fixtures.companyID)
    }

    func testSessionScopeOfAnUnknownInboxTaskFailsClosedToPersonal() throws {
        let store = try Fixtures.seededStore()
        let task = WorkTask(title: "Loose idea")
        try store.save(task)
        let workspace = try store.loadWorkspace()
        XCTAssertEqual(workspace.sessionOrganizationID(for: task), Organization.personalID)
    }

    func testSessionScopeNeverNamesAnOrganizationThatWasDeleted() throws {
        let store = try Fixtures.seededStore()
        let otherOrg = UUID()
        try store.save(Organization(id: otherOrg, name: "Gone", sortOrder: 5))
        let incoming = card(organization: otherOrg)
        try store.insertReview(incoming)
        let accepted = try store.acceptReview(id: incoming.id, now: TestClock.monday, calendar: TestClock.calendar)
        try store.deleteOrganization(id: otherOrg)
        let workspace = try store.loadWorkspace()
        let task = try XCTUnwrap(workspace.tasksByID[accepted.id])
        XCTAssertEqual(workspace.sessionOrganizationID(for: task), Organization.personalID)
    }

    private func bridge(_ store: WorkStore) -> BridgeService {
        BridgeService(store: store, secrets: InMemorySecretStore(), now: { TestClock.monday }, calendar: TestClock.calendar)
    }

    private func filing(task: WorkTask, organization: String, project: String?) -> [String: Any] {
        var params: [String: Any] = [
            "kind": "nextStep", "provider": "planner", "account": "", "thread": task.title,
            "organizationId": organization, "sourceMessageId": "nextstep:\(task.id.uuidString):2026-11-30",
            "quote": "", "time": "2026-11-30T08:00:00.000Z", "existingTaskId": task.id.uuidString,
            "summary": "s", "situation": "x", "whyItMatters": "y", "doneWhen": "z", "nextAction": "n",
            "openQuestions": [], "blockingQuestion": "", "suggestedTitle": task.title, "suggestedPriority": 2, "suggestedEstimateMinutes": 0
        ]
        if let project { params["projectId"] = project }
        return params
    }

    func testNextStepForAnInboxTaskIsFiledUnderPersonal() throws {
        let store = try Fixtures.seededStore()
        var task = WorkTask(title: "Loose idea", deadline: TestClock.monday.addingTimeInterval(3600))
        task.context = Fixtures.completeContext()
        try store.save(task)
        let service = bridge(store)

        let candidates = try service.nextStepCandidates(NextStepParams(limit: 3)).candidates
        XCTAssertEqual(candidates.first?.organizationId, Organization.personalID.uuidString)

        let data = try JSONSerialization.data(withJSONObject: filing(task: task, organization: Organization.personalID.uuidString, project: nil))
        let result = try service.handle(method: "review.file", params: data)
        XCTAssertEqual((try JSONSerialization.jsonObject(with: result) as? [String: Any])?["duplicate"] as? Bool, false)
        XCTAssertEqual(try store.loadWorkspace().reviews.first?.existingTaskID, task.id)
    }

    func testAnOrganizationThatDoesNotOwnTheProjectIsRefused() throws {
        let store = try Fixtures.seededStore()
        let task = WorkTask(title: "T", projectID: Fixtures.projectAID, context: Fixtures.completeContext())
        try store.save(task)
        let data = try JSONSerialization.data(withJSONObject: filing(task: task, organization: Organization.personalID.uuidString, project: Fixtures.projectAID.uuidString))
        XCTAssertThrowsError(try bridge(store).handle(method: "review.file", params: data)) { error in
            XCTAssertEqual(error as? BridgeFailure, .outsideScope)
        }
        XCTAssertTrue(try store.loadWorkspace().reviews.isEmpty)
    }

    func testMutateTaskChangesOnlyWhatItIsAskedAndFailsForMissingTasks() throws {
        let store = try Fixtures.seededStore()
        var task = WorkTask(title: "T", projectID: Fixtures.projectAID, priority: .p3)
        task.context = Fixtures.completeContext()
        try store.save(task)
        try store.mutateTask(id: task.id) { $0.estimateMinutes = 30 }
        let updated = try store.mutateTask(id: task.id) { $0.priority = .p1 }
        XCTAssertEqual(updated.estimateMinutes, 30)
        XCTAssertEqual(updated.priority, .p1)
        XCTAssertThrowsError(try store.mutateTask(id: UUID()) { _ in })
    }

    func testAttachSourceKeepsAConcurrentCompletion() throws {
        let store = try Fixtures.seededStore()
        var task = WorkTask(title: "T", projectID: Fixtures.projectAID, context: Fixtures.completeContext())
        task.status = .doing
        try store.save(task)
        let service = bridge(store)
        try store.mutateTask(id: task.id) { try $0.complete(now: TestClock.monday) }
        let params: [String: Any] = ["taskId": task.id.uuidString, "provider": "slack", "account": "a", "thread": "t", "quote": "q"]
        let result = try service.handle(method: "source.attach", params: try JSONSerialization.data(withJSONObject: params))
        XCTAssertEqual((try JSONSerialization.jsonObject(with: result) as? [String: Any])?["attached"] as? Bool, true)
        let stored = try XCTUnwrap(try store.loadWorkspace().tasksByID[task.id])
        XCTAssertEqual(stored.status, .done)
        XCTAssertEqual(stored.context.sources.count, task.context.sources.count + 1)
    }

    func testRestoreKeepsPersonalProtectedEvenWhenTheSnapshotClearsTheFlag() throws {
        let store = try Fixtures.seededStore()
        var data = try store.portableData()
        let index = try XCTUnwrap(data.organizations.firstIndex { $0.id == Organization.personalID })
        data.organizations[index].isPersonal = false
        try store.restore(data)
        let personal = try XCTUnwrap(try store.loadWorkspace().organization(Organization.personalID))
        XCTAssertTrue(personal.isPersonal)
    }

    func testRestoreRejectsAPersonalFlagOnAnotherOrganization() throws {
        let store = try Fixtures.seededStore()
        var data = try store.portableData()
        data.organizations.append(Organization(id: UUID(), name: "Fake", isPersonal: true, sortOrder: 9))
        XCTAssertThrowsError(try store.restore(data))
    }

    func testWorkingHoursStayOnTheWallClockOnADaylightSavingDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        var components = DateComponents()
        components.year = 2027
        components.month = 3
        components.day = 15
        components.hour = 12
        let monday = try XCTUnwrap(calendar.date(from: components))
        components.day = 14
        let springForwardSunday = try XCTUnwrap(calendar.date(from: components))

        var hours = WorkingHours.standard
        if let index = hours.days.firstIndex(where: { $0.weekday == 1 }) { hours.days[index].enabled = true }
        let sunday = try XCTUnwrap(hours.block(on: springForwardSunday, calendar: calendar))
        XCTAssertEqual(calendar.component(.hour, from: sunday.start), 9)
        XCTAssertEqual(calendar.component(.hour, from: sunday.end), 18)

        let normal = try XCTUnwrap(hours.block(on: monday, calendar: calendar))
        XCTAssertEqual(calendar.component(.hour, from: normal.start), 9)
        XCTAssertEqual(calendar.component(.hour, from: normal.end), 18)
    }

    func testEndOfDayMinuteIsTheNextMidnight() throws {
        let calendar = TestClock.calendar
        let day = TestClock.date(2026, 11, 30, 12)
        let end = try XCTUnwrap(calendar.date(atMinuteOfDay: 1440, on: day))
        XCTAssertEqual(end, TestClock.date(2026, 12, 1, 0))
    }

    func testRestoreAndOrganizationDeleteTriggerAWatcherReload() async throws {
        let store = try Fixtures.seededStore()
        let model = AppModel(store: store, secrets: InMemorySecretStore())
        model.watchersActive = true
        try await Task.sleep(for: .milliseconds(100))
        let before = model.watchChangeCount

        let mapping = WatchMapping(provider: .slack, accountLabel: "a", conversationID: "C", conversationName: "#c", organizationID: Fixtures.companyID)
        try store.save(mapping)
        try await waitFor { model.watchChangeCount > before }
        let afterSave = model.watchChangeCount

        try store.deleteOrganization(id: Fixtures.companyID)
        try await waitFor { model.watchChangeCount > afterSave }
    }

    func testNextStepsAreNotRetriedWithinTheBackoffWindow() async throws {
        let store = try Fixtures.seededStore()
        try store.save(WorkTask(title: "Urgent", projectID: Fixtures.projectAID, priority: .p1, context: Fixtures.completeContext()))
        let secrets = InMemorySecretStore()
        try secrets.set("key", for: SecretName.gemini)
        let model = AppModel(store: store, secrets: secrets)
        try await waitFor { model.workspace.tasks.count == 1 }
        UserDefaults.standard.removeObject(forKey: AppModel.nextStepsDayKey)
        model.watchersActive = true
        let attempt = Date()
        model.nextStepsAttempt = attempt
        await model.runNextStepsIfDue()
        XCTAssertEqual(model.nextStepsAttempt, attempt)
        XCTAssertFalse(model.helper.isRunning)
        XCTAssertFalse(model.nextStepsInFlight)
    }

    func testWritingToAClosedHelperPipeDoesNotKillTheApp() async throws {
        let input = Pipe()
        let output = Pipe()
        let channel = NdjsonChannel(reader: output.fileHandleForReading, writer: input.fileHandleForWriting)
        channel.start()
        try input.fileHandleForReading.close()
        channel.notify("ping")
        channel.notify("ping")
        do {
            _ = try await channel.request("anything")
            XCTFail("Expected the channel to be closed")
        } catch {
            XCTAssertTrue(error is ChannelError)
        }
    }
}
