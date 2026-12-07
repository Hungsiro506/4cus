import XCTest
@testable import Fourcus

final class TransitionTests: XCTestCase {
    private let now = TestClock.monday

    func testNewTaskWithoutProjectStartsInInbox() {
        let task = WorkTask(title: "Think")
        XCTAssertEqual(task.status, .inbox)
    }

    func testAssigningProjectMovesInboxToReady() {
        var task = WorkTask(title: "Think")
        task.assign(projectID: Fixtures.projectAID, now: now)
        XCTAssertEqual(task.status, .ready)
    }

    func testParkReturnsDoingTaskToQueueAndClearsSchedule() throws {
        var task = WorkTask(title: "Write", projectID: Fixtures.projectAID)
        try task.place(blocks: [TimeBlock(start: now, end: now.addingTimeInterval(3600))], pinned: true, now: now)
        try task.start(now: now)
        let recall = now.addingTimeInterval(86_400)
        try task.park(reason: "Need the numbers", recallAt: recall, now: now)
        XCTAssertEqual(task.status, .ready)
        XCTAssertTrue(task.blocks.isEmpty)
        XCTAssertFalse(task.pinned)
        XCTAssertEqual(task.parkedReason, "Need the numbers")
        XCTAssertEqual(task.recallAt, recall)
    }

    func testParkedTaskCannotBePlacedOrStarted() throws {
        var task = WorkTask(title: "Write", projectID: Fixtures.projectAID)
        try task.park(reason: "Blocked", recallAt: now, now: now)
        XCTAssertThrowsError(try task.place(blocks: [TimeBlock(start: now, end: now.addingTimeInterval(60))], pinned: false, now: now))
        XCTAssertThrowsError(try task.start(now: now))
    }

    func testParkKeepsInboxTaskInInbox() throws {
        var task = WorkTask(title: "Think")
        try task.park(reason: "Which project?", recallAt: now, now: now)
        XCTAssertEqual(task.status, .inbox)
    }

    func testAcknowledgeClearsParkedState() throws {
        var task = WorkTask(title: "Write", projectID: Fixtures.projectAID)
        try task.park(reason: "Blocked", recallAt: now, now: now)
        task.acknowledgeRecall(now: now)
        XCTAssertFalse(task.isParked)
        XCTAssertNil(task.recallAt)
    }

    func testCompleteAndReopen() throws {
        var task = WorkTask(title: "Write", projectID: Fixtures.projectAID)
        try task.complete(now: now)
        XCTAssertEqual(task.status, .done)
        XCTAssertThrowsError(try task.complete(now: now))
        try task.reopen(now: now)
        XCTAssertEqual(task.status, .ready)
    }

    func testUnscheduleOnlyFromScheduled() throws {
        var task = WorkTask(title: "Write", projectID: Fixtures.projectAID)
        XCTAssertThrowsError(try task.unschedule(now: now))
        try task.place(blocks: [TimeBlock(start: now, end: now.addingTimeInterval(60))], pinned: false, now: now)
        try task.unschedule(now: now)
        XCTAssertEqual(task.status, .ready)
    }

    func testPlaceRequiresBlocks() {
        var task = WorkTask(title: "Write", projectID: Fixtures.projectAID)
        XCTAssertThrowsError(try task.place(blocks: [], pinned: false, now: now))
    }
}

final class CaptureParserTests: XCTestCase {
    private let calendar = TestClock.calendar
    private let now = TestClock.monday

    func testParsesAllFields() {
        let parsed = CaptureParser.parse("Write brief #acme !1 ~45m due:fri @deep", now: now, calendar: calendar)
        XCTAssertEqual(parsed.title, "Write brief")
        XCTAssertEqual(parsed.projectTag, "acme")
        XCTAssertEqual(parsed.priority, .p1)
        XCTAssertEqual(parsed.estimateMinutes, 45)
        XCTAssertEqual(parsed.attention, .deep)
        XCTAssertEqual(parsed.deadline, calendar.endOfDay(for: TestClock.date(2026, 12, 4)))
    }

    func testPlainTitleHasNoFields() {
        let parsed = CaptureParser.parse("Call the bank", now: now, calendar: calendar)
        XCTAssertEqual(parsed.title, "Call the bank")
        XCTAssertNil(parsed.projectTag)
        XCTAssertNil(parsed.priority)
        XCTAssertNil(parsed.deadline)
    }

    func testDurationForms() {
        XCTAssertEqual(CaptureParser.parseDuration("90"), 90)
        XCTAssertEqual(CaptureParser.parseDuration("2h"), 120)
        XCTAssertEqual(CaptureParser.parseDuration("1h30m"), 90)
        XCTAssertEqual(CaptureParser.parseDuration("1h30"), 90)
        XCTAssertNil(CaptureParser.parseDuration("abc"))
        XCTAssertNil(CaptureParser.parseDuration("0m"))
    }

    func testDateForms() {
        let today = calendar.endOfDay(for: now)
        XCTAssertEqual(CaptureParser.parseDate("today", now: now, calendar: calendar), today)
        XCTAssertEqual(CaptureParser.parseDate("tomorrow", now: now, calendar: calendar), calendar.endOfDay(for: TestClock.date(2026, 12, 1)))
        XCTAssertEqual(CaptureParser.parseDate("+3d", now: now, calendar: calendar), calendar.endOfDay(for: TestClock.date(2026, 12, 3)))
        XCTAssertEqual(CaptureParser.parseDate("+2w", now: now, calendar: calendar), calendar.endOfDay(for: TestClock.date(2026, 12, 14)))
        XCTAssertEqual(CaptureParser.parseDate("2027-01-15", now: now, calendar: calendar), calendar.endOfDay(for: TestClock.date(2027, 1, 15)))
        XCTAssertEqual(CaptureParser.parseDate("12-05", now: now, calendar: calendar), calendar.endOfDay(for: TestClock.date(2026, 12, 5)))
        XCTAssertEqual(CaptureParser.parseDate("11-01", now: now, calendar: calendar), calendar.endOfDay(for: TestClock.date(2027, 11, 1)))
        XCTAssertNil(CaptureParser.parseDate("someday", now: now, calendar: calendar))
    }

    func testSameWeekdayMeansNextWeek() {
        let parsed = CaptureParser.parseDate("mon", now: now, calendar: calendar)
        XCTAssertEqual(parsed, calendar.endOfDay(for: TestClock.date(2026, 12, 7)))
    }

    func testResolvesProjectByNameAndPrefix() {
        let organizations = [Organization(id: Fixtures.companyID, name: "Acme"), Organization(id: Organization.personalID, name: "Personal", isPersonal: true)]
        let projects = [
            Project(id: Fixtures.projectAID, organizationID: Fixtures.companyID, name: "Portal"),
            Project(id: Project.developmentID, organizationID: Organization.personalID, name: "Development")
        ]
        XCTAssertEqual(CaptureResolver.resolveProject(tag: "portal", organizations: organizations, projects: projects), Fixtures.projectAID)
        XCTAssertEqual(CaptureResolver.resolveProject(tag: "dev", organizations: organizations, projects: projects), Project.developmentID)
        XCTAssertEqual(CaptureResolver.resolveProject(tag: "acme/por", organizations: organizations, projects: projects), Fixtures.projectAID)
        XCTAssertNil(CaptureResolver.resolveProject(tag: "personal/portal", organizations: organizations, projects: projects))
        XCTAssertNil(CaptureResolver.resolveProject(tag: "unknown", organizations: organizations, projects: projects))
    }

    func testUnresolvedTagLeavesTaskInInbox() {
        let parsed = CaptureParser.parse("Plan trip #nowhere", now: now, calendar: calendar)
        let task = CaptureResolver.buildTask(from: parsed, organizations: [], projects: [], now: now)
        XCTAssertEqual(task.status, .inbox)
        XCTAssertEqual(task.title, "Plan trip")
    }
}

final class QueueQueryTests: XCTestCase {
    private let calendar = TestClock.calendar
    private let now = TestClock.monday

    func testRemainingOrdersByDeadlineThenPriorityThenEstimate() {
        let dueSoon = WorkTask(title: "due soon", projectID: Fixtures.projectAID, priority: .p4, deadline: now.addingTimeInterval(86_400))
        let dueLater = WorkTask(title: "due later", projectID: Fixtures.projectAID, priority: .p1, deadline: now.addingTimeInterval(86_400 * 5))
        let urgent = WorkTask(title: "urgent", projectID: Fixtures.projectAID, priority: .p1)
        let calm = WorkTask(title: "calm", projectID: Fixtures.projectAID, priority: .p3, estimateMinutes: 30)
        let calmLonger = WorkTask(title: "calm longer", projectID: Fixtures.projectAID, priority: .p3, estimateMinutes: 90)
        let titles = QueueQueries.remaining([calmLonger, calm, urgent, dueLater, dueSoon]).map(\.title)
        XCTAssertEqual(titles, ["due soon", "due later", "urgent", "calm", "calm longer"])
    }

    func testParkedTasksSortLastInRemaining() throws {
        var parked = WorkTask(title: "parked", projectID: Fixtures.projectAID, priority: .p1)
        try parked.park(reason: "waiting", recallAt: now.addingTimeInterval(3600), now: now)
        let open = WorkTask(title: "open", projectID: Fixtures.projectAID, priority: .p4)
        XCTAssertEqual(QueueQueries.remaining([parked, open]).map(\.title), ["open", "parked"])
    }

    func testRemainingExcludesScheduledInboxAndDone() throws {
        var scheduled = WorkTask(title: "scheduled", projectID: Fixtures.projectAID)
        try scheduled.place(blocks: [TimeBlock(start: now, end: now.addingTimeInterval(60))], pinned: false, now: now)
        let inbox = WorkTask(title: "inbox")
        var done = WorkTask(title: "done", projectID: Fixtures.projectAID)
        try done.complete(now: now)
        XCTAssertTrue(QueueQueries.remaining([scheduled, inbox, done]).isEmpty)
        XCTAssertEqual(QueueQueries.inbox([scheduled, inbox, done]).map(\.title), ["inbox"])
    }

    func testRecallIncludesDueParkedAndDeadlineWindow() throws {
        var dueParked = WorkTask(title: "due parked", projectID: Fixtures.projectAID)
        try dueParked.park(reason: "need data", recallAt: now.addingTimeInterval(-60), now: now)
        var futureParked = WorkTask(title: "future parked", projectID: Fixtures.projectAID)
        try futureParked.park(reason: "later", recallAt: now.addingTimeInterval(86_400), now: now)
        let nearDeadline = WorkTask(title: "near", projectID: Fixtures.projectAID, deadline: now.addingTimeInterval(86_400))
        let farDeadline = WorkTask(title: "far", projectID: Fixtures.projectAID, deadline: now.addingTimeInterval(86_400 * 10))
        let overdue = WorkTask(title: "overdue", projectID: Fixtures.projectAID, deadline: now.addingTimeInterval(-3600))
        var finished = WorkTask(title: "finished", projectID: Fixtures.projectAID, deadline: now)
        try finished.complete(now: now)

        let items = QueueQueries.recall([dueParked, futureParked, nearDeadline, farDeadline, overdue, finished], now: now, windowDays: 2, calendar: calendar)
        let titles = Set(items.map(\.task.title))
        XCTAssertEqual(titles, ["due parked", "near", "overdue"])
        XCTAssertEqual(items.first?.task.title, "overdue")
    }

    func testTaskCanRecallForBothReasons() throws {
        var task = WorkTask(title: "both", projectID: Fixtures.projectAID, deadline: now.addingTimeInterval(3600))
        try task.park(reason: "need data", recallAt: now.addingTimeInterval(-60), now: now)
        let items = QueueQueries.recall([task], now: now, windowDays: 2, calendar: calendar)
        XCTAssertEqual(items.first?.reasons.count, 2)
    }

    func testTodayShowsScheduledBlocksTouchingTheDayAndDoingTasks() throws {
        var todayTask = WorkTask(title: "today", projectID: Fixtures.projectAID)
        try todayTask.place(blocks: [TimeBlock(start: TestClock.date(2026, 11, 30, 9), end: TestClock.date(2026, 11, 30, 10))], pinned: false, now: now)
        var tomorrow = WorkTask(title: "tomorrow", projectID: Fixtures.projectAID)
        try tomorrow.place(blocks: [TimeBlock(start: TestClock.date(2026, 12, 1, 9), end: TestClock.date(2026, 12, 1, 10))], pinned: false, now: now)
        var doing = WorkTask(title: "doing", projectID: Fixtures.projectAID)
        try doing.start(now: now)
        let titles = QueueQueries.today([tomorrow, todayTask, doing], now: now, calendar: calendar).map(\.title)
        XCTAssertEqual(titles, ["doing", "today"])
    }
}

final class ReviewCardTests: XCTestCase {
    private let calendar = TestClock.calendar
    private let now = TestClock.monday

    func testValidationRejectsMissingContextFields() {
        var card = Fixtures.card()
        card.context.doneWhen = ""
        card.context.nextAction = "  "
        XCTAssertThrowsError(try card.validate()) { error in
            XCTAssertEqual(error as? ReviewError, .missingFields(["doneWhen", "nextAction"]))
        }
    }

    func testValidationRejectsBlankTitleAndSummary() {
        var titleless = Fixtures.card()
        titleless.suggestedTitle = " "
        XCTAssertThrowsError(try titleless.validate())
        var summaryless = Fixtures.card()
        summaryless.summary = ""
        XCTAssertThrowsError(try summaryless.validate())
    }

    func testAcceptCreatesReadyTaskInProject() throws {
        let outcome = try Fixtures.card().accept(existingTasks: [:], now: now, recallHour: 9, calendar: calendar)
        guard case .created(let task) = outcome else { return XCTFail("expected a new task") }
        XCTAssertEqual(task.status, .ready)
        XCTAssertEqual(task.projectID, Fixtures.projectAID)
        XCTAssertEqual(task.priority, .p2)
        XCTAssertEqual(task.estimateMinutes, 60)
        XCTAssertTrue(task.context.isComplete)
    }

    func testAcceptWithoutProjectLandsInInbox() throws {
        let outcome = try Fixtures.card(projectID: nil).accept(existingTasks: [:], now: now, recallHour: 9, calendar: calendar)
        XCTAssertEqual(outcome.task.status, .inbox)
    }

    func testBlockingQuestionParksTaskAndSetsRecall() throws {
        let outcome = try Fixtures.card(blocker: "Which contract version?").accept(existingTasks: [:], now: now, recallHour: 9, calendar: calendar)
        let task = outcome.task
        XCTAssertTrue(task.isParked)
        XCTAssertEqual(task.parkedReason, "Which contract version?")
        XCTAssertEqual(task.recallAt, TestClock.date(2026, 11, 30, 9))
    }

    func testRecallAfterNineRollsToNextDay() throws {
        let afternoon = TestClock.date(2026, 11, 30, 15)
        let outcome = try Fixtures.card(blocker: "Which version?").accept(existingTasks: [:], now: afternoon, recallHour: 9, calendar: calendar)
        XCTAssertEqual(outcome.task.recallAt, TestClock.date(2026, 12, 1, 9))
    }

    func testAcceptContinuesExistingTaskInsteadOfDuplicating() throws {
        var existing = WorkTask(title: "Send proposal", projectID: Fixtures.projectAID)
        existing.context.situation = "Original situation"
        let outcome = try Fixtures.card(existing: existing.id).accept(existingTasks: [existing.id: existing], now: now, recallHour: 9, calendar: calendar)
        guard case .updated(let task) = outcome else { return XCTFail("expected an update") }
        XCTAssertEqual(task.id, existing.id)
        XCTAssertEqual(task.context.situation, "Original situation")
        XCTAssertEqual(task.context.nextAction, "Send the draft")
        XCTAssertEqual(task.context.sources.count, 1)
    }

    func testNextStepCardRequiresExistingTask() {
        let card = Fixtures.card(existing: UUID(), kind: .nextStep)
        XCTAssertThrowsError(try card.accept(existingTasks: [:], now: now, recallHour: 9, calendar: calendar)) { error in
            XCTAssertEqual(error as? ReviewError, .taskMissing)
        }
    }

    func testNextStepCardOnlyReplacesNextAction() throws {
        var existing = WorkTask(title: "Send proposal", projectID: Fixtures.projectAID)
        existing.context = Fixtures.completeContext(next: "Old step")
        var card = Fixtures.card(existing: existing.id, kind: .nextStep)
        card.context = TaskContext(situation: "different", whyItMatters: "different", doneWhen: "different", nextAction: "New step", openQuestions: ["Budget?"], sources: [])
        let task = try card.accept(existingTasks: [existing.id: existing], now: now, recallHour: 9, calendar: calendar).task
        XCTAssertEqual(task.context.nextAction, "New step")
        XCTAssertEqual(task.context.situation, "The client asked for a proposal.")
        XCTAssertEqual(task.context.openQuestions, ["Budget?"])
    }

    func testResolvedCardCannotBeAcceptedAgain() {
        var card = Fixtures.card()
        card.status = .accepted
        XCTAssertThrowsError(try card.accept(existingTasks: [:], now: now, recallHour: 9, calendar: calendar)) { error in
            XCTAssertEqual(error as? ReviewError, .notOpen)
        }
    }

    func testContextMergeDeduplicates() {
        var context = Fixtures.completeContext()
        context.merge(Fixtures.completeContext(next: "Follow up"))
        XCTAssertEqual(context.sources.count, 1)
        XCTAssertEqual(context.nextAction, "Follow up")
    }
}
