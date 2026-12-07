import XCTest
@testable import Fourcus

final class QueueRowsTests: XCTestCase {
    private let calendar = TestClock.calendar
    private let now = TestClock.monday

    private func workspace() throws -> Workspace {
        var workspace = Workspace()
        workspace.organizations = [Organization(id: Fixtures.companyID, name: "Acme")]
        workspace.projects = [Project(id: Fixtures.projectAID, organizationID: Fixtures.companyID, name: "Portal")]
        var scheduled = WorkTask(title: "scheduled", projectID: Fixtures.projectAID)
        try scheduled.place(blocks: [TimeBlock(start: TestClock.date(2026, 11, 30, 9), end: TestClock.date(2026, 11, 30, 10))], pinned: false, now: now)
        let remaining = WorkTask(title: "remaining", projectID: Fixtures.projectAID)
        let inbox = WorkTask(title: "inbox")
        let urgent = WorkTask(title: "urgent", projectID: Fixtures.projectAID, deadline: now.addingTimeInterval(3600))
        workspace.tasks = [scheduled, remaining, inbox, urgent]
        workspace.reviews = [Fixtures.card()]
        return workspace
    }

    func testTodayCarriesReviewRecallTodayAndRemainingInOrder() throws {
        let sections = QueueRows.sections(for: .today, workspace: try workspace(), now: now, calendar: calendar)
        XCTAssertEqual(sections.map(\.id), ["review", "recall", "today", "remaining"])
        XCTAssertEqual(sections[0].rows.count, 1)
        XCTAssertEqual(sections[1].rows.count, 1)
        XCTAssertEqual(sections[2].rows.count, 1)
        XCTAssertEqual(sections[3].rows.count, 2)
    }

    func testSameTaskInRecallAndRemainingHasDistinctRowIDs() throws {
        let sections = QueueRows.sections(for: .today, workspace: try workspace(), now: now, calendar: calendar)
        let ids = QueueRows.flatten(sections).map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
    }

    func testRemainingAndInboxScreensShowOnlyTheirSection() throws {
        let remaining = QueueRows.sections(for: .remaining, workspace: try workspace(), now: now, calendar: calendar)
        XCTAssertEqual(remaining.map(\.id), ["remaining"])
        let inbox = QueueRows.sections(for: .inbox, workspace: try workspace(), now: now, calendar: calendar)
        XCTAssertEqual(inbox.first?.rows.count, 1)
    }

    func testTimelineScreensListPlacedTasksInTheShownPeriodThenRemaining() throws {
        let sections = QueueRows.sections(for: .week, workspace: try workspace(), now: now, calendar: calendar, anchor: now)
        XCTAssertEqual(sections.map(\.id), ["timeline", "remaining"])
        XCTAssertEqual(sections[0].rows.count, 1)
        let nextWeek = calendar.date(byAdding: .day, value: 7, to: now) ?? now
        let later = QueueRows.sections(for: .week, workspace: try workspace(), now: now, calendar: calendar, anchor: nextWeek)
        XCTAssertTrue(later[0].rows.isEmpty)
    }
}

final class KeyResolverTests: XCTestCase {
    private let start = TestClock.monday

    func testSingleKeys() {
        var resolver = KeyResolver()
        XCTAssertEqual(resolver.resolve("j", at: start), .moveDown)
        XCTAssertEqual(resolver.resolve("k", at: start), .moveUp)
        XCTAssertEqual(resolver.resolve("2", at: start), .setPriority(.p2))
        XCTAssertEqual(resolver.resolve("e", at: start), .editEstimate)
        XCTAssertEqual(resolver.resolve("d", at: start), .editDeadline)
        XCTAssertEqual(resolver.resolve("s", at: start), .schedule)
        XCTAssertEqual(resolver.resolve("r", at: start), .park)
        XCTAssertEqual(resolver.resolve("x", at: start), .done)
        XCTAssertEqual(resolver.resolve("f", at: start), .addFocusInterval)
        XCTAssertEqual(resolver.resolve("a", at: start), .accept)
        XCTAssertEqual(resolver.resolve("u", at: start), .dismiss)
        XCTAssertEqual(resolver.resolve("c", at: start), .openContext)
        XCTAssertEqual(resolver.resolve("i", at: start), .startSession)
        XCTAssertEqual(resolver.resolve("p", at: start), .pin)
        XCTAssertEqual(resolver.resolve("h", at: start), .previousPeriod)
        XCTAssertEqual(resolver.resolve("l", at: start), .nextPeriod)
        XCTAssertEqual(resolver.resolve("t", at: start), .jumpToNow)
        XCTAssertNil(resolver.resolve("z", at: start))
    }

    func testGPrefixNavigation() {
        let expected: [(String, Screen)] = [("t", .today), ("q", .remaining), ("i", .inbox), ("w", .week), ("d", .day)]
        for (key, screen) in expected {
            var resolver = KeyResolver()
            XCTAssertNil(resolver.resolve("g", at: start))
            XCTAssertEqual(resolver.resolve(key, at: start.addingTimeInterval(0.3)), .go(screen))
        }
    }

    func testPrefixExpires() {
        var resolver = KeyResolver()
        XCTAssertNil(resolver.resolve("g", at: start))
        XCTAssertEqual(resolver.resolve("d", at: start.addingTimeInterval(5)), .editDeadline)
    }

    func testUnknownKeyAfterPrefixCancelsIt() {
        var resolver = KeyResolver()
        XCTAssertNil(resolver.resolve("g", at: start))
        XCTAssertNil(resolver.resolve("z", at: start))
        XCTAssertEqual(resolver.resolve("d", at: start), .editDeadline)
    }
}

final class RecallScheduleTests: XCTestCase {
    private let calendar = TestClock.calendar
    private let now = TestClock.monday

    func testBlankMeansNextMorning() {
        XCTAssertEqual(RecallSchedule.resolve("", now: now, hour: 9, calendar: calendar), TestClock.date(2026, 11, 30, 9))
        let evening = TestClock.date(2026, 11, 30, 19)
        XCTAssertEqual(RecallSchedule.resolve("  ", now: evening, hour: 9, calendar: calendar), TestClock.date(2026, 12, 1, 9))
    }

    func testDurationMeansFromNow() {
        XCTAssertEqual(RecallSchedule.resolve("2h", now: now, hour: 9, calendar: calendar), now.addingTimeInterval(7200))
        XCTAssertEqual(RecallSchedule.resolve("30m", now: now, hour: 9, calendar: calendar), now.addingTimeInterval(1800))
    }

    func testDateMeansThatDayAtRecallHour() {
        XCTAssertEqual(RecallSchedule.resolve("fri", now: now, hour: 9, calendar: calendar), TestClock.date(2026, 12, 4, 9))
        XCTAssertEqual(RecallSchedule.resolve("+3d", now: now, hour: 10, calendar: calendar), TestClock.date(2026, 12, 3, 10))
    }

    func testTodayAfterRecallHourFallsBackToOneHourFromNow() {
        let afternoon = TestClock.date(2026, 11, 30, 15)
        XCTAssertEqual(RecallSchedule.resolve("today", now: afternoon, hour: 9, calendar: calendar), afternoon.addingTimeInterval(3600))
    }

    func testUnreadableInputFallsBackToNextMorning() {
        XCTAssertEqual(RecallSchedule.resolve("whenever", now: now, hour: 9, calendar: calendar), TestClock.date(2026, 11, 30, 9))
    }
}

final class CaptureDraftTests: XCTestCase {
    private let calendar = TestClock.calendar
    private let now = TestClock.monday
    private let organizations = [Organization(id: Fixtures.companyID, name: "Acme")]
    private let projects = [Project(id: Fixtures.projectAID, organizationID: Fixtures.companyID, name: "Portal")]

    func testEmptyTitleBuildsNothing() {
        let draft = CaptureDraft(title: "  !1 ~30m")
        XCTAssertNil(draft.build(organizations: organizations, projects: projects, now: now, calendar: calendar))
    }

    func testTitleGrammarFillsTheTask() {
        let draft = CaptureDraft(title: "Write brief #portal !1 ~45m due:fri @deep")
        let task = draft.build(organizations: organizations, projects: projects, now: now, calendar: calendar)
        XCTAssertEqual(task?.title, "Write brief")
        XCTAssertEqual(task?.projectID, Fixtures.projectAID)
        XCTAssertEqual(task?.priority, .p1)
        XCTAssertEqual(task?.estimateMinutes, 45)
        XCTAssertEqual(task?.attention, .deep)
        XCTAssertEqual(task?.status, .ready)
    }

    func testExplicitFieldsOverrideTheTitleGrammar() {
        let draft = CaptureDraft(title: "Write brief !1 ~45m", project: "acme/portal", priority: "3", estimate: "2h", deadline: "+2d")
        let task = draft.build(organizations: organizations, projects: projects, now: now, calendar: calendar)
        XCTAssertEqual(task?.priority, .p3)
        XCTAssertEqual(task?.estimateMinutes, 120)
        XCTAssertEqual(task?.projectID, Fixtures.projectAID)
        XCTAssertEqual(task?.deadline, calendar.endOfDay(for: TestClock.date(2026, 12, 2)))
    }

    func testPreviewDescribesDestination() {
        let inbox = CaptureDraft(title: "Think about it").preview(organizations: organizations, projects: projects, now: now, calendar: calendar)
        XCTAssertTrue(inbox.contains("Inbox"))
        let routed = CaptureDraft(title: "Ship #portal ~1h30m").preview(organizations: organizations, projects: projects, now: now, calendar: calendar)
        XCTAssertTrue(routed.contains("Acme / Portal"))
        XCTAssertTrue(routed.contains("1h30m"))
        XCTAssertEqual(CaptureDraft().preview(organizations: organizations, projects: projects, now: now, calendar: calendar), "Type a title")
    }
}
