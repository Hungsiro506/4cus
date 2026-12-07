import XCTest
@testable import Fourcus

final class PersistenceTests: XCTestCase {
    private let now = TestClock.monday

    func testFreshDatabaseSeedsPersonalWithTwoProjects() throws {
        let store = WorkStore(database: try AppDatabase())
        let workspace = try store.loadWorkspace()
        let personal = try XCTUnwrap(workspace.organizations.first { $0.isPersonal })
        XCTAssertEqual(personal.id, Organization.personalID)
        let names = workspace.projects.filter { $0.organizationID == personal.id }.map(\.name)
        XCTAssertEqual(names, ["Development", "Life"])
    }

    func testPersonalOrganizationCannotBeDeleted() throws {
        let store = WorkStore(database: try AppDatabase())
        XCTAssertThrowsError(try store.deleteOrganization(id: Organization.personalID)) { error in
            XCTAssertEqual(error as? StoreError, .personalProtected)
        }
        XCTAssertTrue(try store.loadWorkspace().organizations.contains { $0.isPersonal })
    }

    func testPersonalAndItsProjectsCanBeRenamed() throws {
        let store = WorkStore(database: try AppDatabase())
        var workspace = try store.loadWorkspace()
        var personal = try XCTUnwrap(workspace.organization(Organization.personalID))
        personal.name = "Me"
        try store.save(personal)
        var life = try XCTUnwrap(workspace.project(Project.lifeID))
        life.name = "Home"
        try store.save(life)
        workspace = try store.loadWorkspace()
        XCTAssertEqual(workspace.organization(Organization.personalID)?.name, "Me")
        XCTAssertEqual(workspace.project(Project.lifeID)?.name, "Home")
    }

    func testTaskRoundTripKeepsContextBlocksAndParkState() throws {
        let store = try Fixtures.seededStore()
        var task = WorkTask(title: "Write", projectID: Fixtures.projectAID, priority: .p1, estimateMinutes: 90, deadline: TestClock.date(2026, 12, 4), attention: .deep, context: Fixtures.completeContext())
        let block = TimeBlock(start: TestClock.date(2026, 11, 30, 9), end: TestClock.date(2026, 11, 30, 10, 30))
        try task.place(blocks: [block], pinned: true, now: now)
        task.dependsOn = [UUID()]
        try store.save(task)
        let loaded = try XCTUnwrap(store.loadWorkspace().tasksByID[task.id])
        XCTAssertEqual(loaded.title, "Write")
        XCTAssertEqual(loaded.priority, .p1)
        XCTAssertEqual(loaded.attention, .deep)
        XCTAssertEqual(loaded.status, .scheduled)
        XCTAssertTrue(loaded.pinned)
        XCTAssertEqual(loaded.context, task.context)
        XCTAssertEqual(loaded.dependsOn, task.dependsOn)
        XCTAssertEqual(loaded.blocks.count, 1)
        XCTAssertEqual(loaded.blocks[0].start.timeIntervalSince1970, block.start.timeIntervalSince1970, accuracy: 0.01)
    }

    func testDeletingProjectReturnsTasksToInbox() throws {
        let store = try Fixtures.seededStore()
        var task = WorkTask(title: "Write", projectID: Fixtures.projectAID)
        try task.place(blocks: [TimeBlock(start: now, end: now.addingTimeInterval(3600))], pinned: false, now: now)
        try store.save(task)
        try store.deleteProject(id: Fixtures.projectAID)
        let loaded = try XCTUnwrap(store.loadWorkspace().tasksByID[task.id])
        XCTAssertEqual(loaded.status, .inbox)
        XCTAssertNil(loaded.projectID)
        XCTAssertTrue(loaded.blocks.isEmpty)
    }

    func testDeletingOrganizationRemovesProjectsAndMappingsButNotPersonal() throws {
        let store = try Fixtures.seededStore()
        try store.save(WatchMapping(provider: .slack, accountLabel: "acme", conversationID: "C1", conversationName: "sales", organizationID: Fixtures.companyID))
        try store.deleteOrganization(id: Fixtures.companyID)
        let workspace = try store.loadWorkspace()
        XCTAssertFalse(workspace.organizations.contains { $0.id == Fixtures.companyID })
        XCTAssertTrue(workspace.mappings.isEmpty)
        XCTAssertEqual(workspace.projects.count, 2)
    }

    func testSettingsPersist() throws {
        let store = WorkStore(database: try AppDatabase())
        var settings = try store.settings()
        XCTAssertEqual(settings.watchProvider, .gemini)
        settings.deadlineWindowDays = 5
        settings.watchProvider = .anthropic
        try store.saveSettings(settings)
        let loaded = try store.settings()
        XCTAssertEqual(loaded.deadlineWindowDays, 5)
        XCTAssertEqual(loaded.watchProvider, .anthropic)
    }

    func testInsertReviewRejectsIncompleteCard() throws {
        let store = try Fixtures.seededStore()
        var card = Fixtures.card()
        card.context.situation = ""
        XCTAssertThrowsError(try store.insertReview(card))
        XCTAssertTrue(try store.loadWorkspace().reviews.isEmpty)
    }

    func testSameSourceMessageDoesNotCreateSecondCard() throws {
        let store = try Fixtures.seededStore()
        try store.insertReview(Fixtures.card(source: "slack:acme:C1:1.0"))
        XCTAssertThrowsError(try store.insertReview(Fixtures.card(source: "slack:acme:C1:1.0"))) { error in
            XCTAssertEqual(error as? ReviewError, .duplicateSource("slack:acme:C1:1.0"))
        }
        XCTAssertEqual(try store.loadWorkspace().reviews.count, 1)
    }

    func testIgnoredMessageBlocksFutureCards() throws {
        let store = try Fixtures.seededStore()
        try store.recordIgnored(provider: .slack, sourceMessageID: "slack:acme:C1:2.0", reason: "chatter")
        XCTAssertTrue(try store.hasSeen(sourceMessageID: "slack:acme:C1:2.0"))
        XCTAssertThrowsError(try store.insertReview(Fixtures.card(source: "slack:acme:C1:2.0")))
        XCTAssertTrue(try store.loadWorkspace().reviews.isEmpty)
    }

    func testAcceptWritesContextLinksSessionAndLeavesNormalTask() throws {
        let store = try Fixtures.seededStore()
        let card = Fixtures.card()
        try store.insertReview(card)
        let task = try store.acceptReview(id: card.id, now: now, calendar: TestClock.calendar)
        let workspace = try store.loadWorkspace()
        let saved = try XCTUnwrap(workspace.tasksByID[task.id])
        XCTAssertEqual(saved.status, .ready)
        XCTAssertEqual(saved.context, card.context)
        let session = try XCTUnwrap(workspace.sessions(for: task.id).first)
        XCTAssertEqual(session.origin, .slack)
        XCTAssertTrue(session.messages[0].text.contains("The client wants a proposal."))
        XCTAssertTrue(session.messages[0].text.contains("Next step: Send the draft"))
        let resolved = try XCTUnwrap(workspace.reviews.first)
        XCTAssertEqual(resolved.status, .accepted)
        XCTAssertEqual(resolved.resultTaskID, task.id)
        XCTAssertTrue(QueueQueries.remaining(workspace.tasks).contains { $0.id == task.id })
    }

    func testAcceptingCardForExistingTaskReusesItsSession() throws {
        let store = try Fixtures.seededStore()
        let existing = WorkTask(title: "Send proposal", projectID: Fixtures.projectAID)
        try store.save(existing)
        try store.save(WorkSession(taskID: existing.id, origin: .planner, title: existing.title))
        let card = Fixtures.card(existing: existing.id)
        try store.insertReview(card)
        try store.acceptReview(id: card.id, now: now, calendar: TestClock.calendar)
        let workspace = try store.loadWorkspace()
        XCTAssertEqual(workspace.tasks.count, 1)
        XCTAssertEqual(workspace.sessions(for: existing.id).count, 1)
        XCTAssertEqual(workspace.sessions(for: existing.id)[0].messages.count, 1)
    }

    func testDismissedCardIsNotAcceptableAndKeepsSourceBlocked() throws {
        let store = try Fixtures.seededStore()
        let card = Fixtures.card()
        try store.insertReview(card)
        try store.dismissReview(id: card.id, now: now)
        XCTAssertThrowsError(try store.acceptReview(id: card.id, now: now, calendar: TestClock.calendar))
        XCTAssertTrue(try store.hasSeen(sourceMessageID: card.sourceMessageID))
        XCTAssertTrue(QueueQueries.openReviews(try store.loadWorkspace().reviews).isEmpty)
    }

    func testBlockingCardParksAcceptedTask() throws {
        let store = try Fixtures.seededStore()
        let card = Fixtures.card(blocker: "Which contract version?")
        try store.insertReview(card)
        let task = try store.acceptReview(id: card.id, now: now, calendar: TestClock.calendar)
        let saved = try XCTUnwrap(store.loadWorkspace().tasksByID[task.id])
        XCTAssertTrue(saved.isParked)
        XCTAssertNotNil(saved.recallAt)
    }

    func testObservationReportsChanges() throws {
        let store = WorkStore(database: try AppDatabase())
        let received = expectation(description: "workspace with new task")
        let cancellable = store.observe(onError: { XCTFail("\($0)") }, onChange: { workspace in
            if workspace.tasks.contains(where: { $0.title == "Observed" }) { received.fulfill() }
        })
        try store.save(WorkTask(title: "Observed"))
        wait(for: [received], timeout: 3)
        cancellable.cancel()
    }
}
