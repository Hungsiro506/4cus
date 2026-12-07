import XCTest
@testable import Fourcus

final class TimelineLayoutTests: XCTestCase {
    private let calendar = TestClock.calendar

    func testWeekStartsOnTheCalendarFirstWeekday() {
        let days = TimelineLayout.days(for: .week, anchor: TestClock.date(2026, 12, 3, 15), calendar: calendar)
        XCTAssertEqual(days.count, 7)
        XCTAssertEqual(days.first, TestClock.date(2026, 11, 30))
        XCTAssertEqual(days.last, TestClock.date(2026, 12, 6))
    }

    func testDayScreenShowsOneDay() {
        let days = TimelineLayout.days(for: .day, anchor: TestClock.date(2026, 12, 3, 15), calendar: calendar)
        XCTAssertEqual(days, [TestClock.date(2026, 12, 3)])
    }

    func testRangeCoversWholeShownDays() {
        let range = TimelineLayout.range(for: .week, anchor: TestClock.monday, calendar: calendar)
        XCTAssertEqual(range.start, TestClock.date(2026, 11, 30))
        XCTAssertEqual(range.end, TestClock.date(2026, 12, 7))
    }

    func testShiftMovesByDayOrWeek() {
        let anchor = TestClock.monday
        XCTAssertEqual(TimelineLayout.shifted(anchor, screen: .day, steps: 1, calendar: calendar), TestClock.date(2026, 12, 1, 8))
        XCTAssertEqual(TimelineLayout.shifted(anchor, screen: .week, steps: -1, calendar: calendar), TestClock.date(2026, 11, 23, 8))
    }

    func testSegmentClipsToTheDay() {
        let block = TimeBlock(start: TestClock.date(2026, 11, 30, 23), end: TestClock.date(2026, 12, 1, 2))
        XCTAssertEqual(TimelineLayout.segment(of: block, on: TestClock.date(2026, 11, 30), calendar: calendar), MinuteRange(start: 23 * 60, end: 1440))
        XCTAssertEqual(TimelineLayout.segment(of: block, on: TestClock.date(2026, 12, 1), calendar: calendar), MinuteRange(start: 0, end: 120))
        XCTAssertNil(TimelineLayout.segment(of: block, on: TestClock.date(2026, 12, 2), calendar: calendar))
    }

    func testVisibleMinutesDefaultToWorkingHours() {
        let range = TimelineLayout.visibleMinutes(days: [TestClock.monday], workingHours: .standard, blocks: [], calendar: calendar)
        XCTAssertEqual(range, MinuteRange(start: 9 * 60, end: 18 * 60))
    }

    func testVisibleMinutesGrowToFitEarlyAndLateBlocks() {
        let blocks = [TimeBlock(start: TestClock.date(2026, 11, 30, 7, 30), end: TestClock.date(2026, 11, 30, 8)), TimeBlock(start: TestClock.date(2026, 11, 30, 19), end: TestClock.date(2026, 11, 30, 20, 15))]
        let range = TimelineLayout.visibleMinutes(days: [TestClock.monday], workingHours: .standard, blocks: blocks, calendar: calendar)
        XCTAssertEqual(range, MinuteRange(start: 7 * 60, end: 21 * 60))
    }
}

final class PlacementDraftTests: XCTestCase {
    private let calendar = TestClock.calendar
    private let now = TestClock.monday

    private func workspace(task: WorkTask, others: [WorkTask] = []) -> Workspace {
        var workspace = Workspace()
        workspace.tasks = [task] + others
        return workspace
    }

    func testMovesInStepsAndDays() {
        let draft = PlacementDraft(taskID: UUID(), start: TestClock.date(2026, 11, 30, 9), minutes: 60)
        XCTAssertEqual(draft.moved(byMinutes: 15).start, TestClock.date(2026, 11, 30, 9, 15))
        XCTAssertEqual(draft.moved(byMinutes: -60).start, TestClock.date(2026, 11, 30, 8))
        XCTAssertEqual(draft.moved(byDays: 1, calendar: calendar).start, TestClock.date(2026, 12, 1, 9))
        XCTAssertEqual(draft.block.end, TestClock.date(2026, 11, 30, 10))
    }

    func testCleanSpotHasNoConflicts() {
        let task = WorkTask(title: "t", projectID: Fixtures.projectAID)
        let draft = PlacementDraft(taskID: task.id, start: TestClock.date(2026, 11, 30, 10), minutes: 60)
        XCTAssertEqual(draft.conflicts(in: workspace(task: task), now: now, calendar: calendar), [])
    }

    func testReportsPastOutsideHoursBusyAndTaskOverlap() throws {
        var other = WorkTask(title: "other", projectID: Fixtures.projectAID)
        try other.place(blocks: [TimeBlock(start: TestClock.date(2026, 11, 30, 17), end: TestClock.date(2026, 11, 30, 18))], pinned: false, now: now)
        let task = WorkTask(title: "t", projectID: Fixtures.projectAID)
        var space = workspace(task: task, others: [other])
        let account = CalendarAccount(vendor: .google, label: "w")
        let source = CalendarSource(accountID: account.id, remoteID: "1", name: "w", enabled: true)
        space.calendarAccounts = [account]
        space.calendarSources = [source]
        space.busyIntervals = [BusyInterval(sourceID: source.id, start: TestClock.date(2026, 11, 30, 17, 30), end: TestClock.date(2026, 11, 30, 19))]

        let draft = PlacementDraft(taskID: task.id, start: TestClock.date(2026, 11, 30, 17, 30), minutes: 90)
        let found = draft.conflicts(in: space, now: now, calendar: calendar)
        XCTAssertTrue(found.contains(.busy))
        XCTAssertTrue(found.contains(.task(other.id)))
        XCTAssertTrue(found.contains(.outsideWorkingHours))
        XCTAssertFalse(found.contains(.inThePast))

        let early = PlacementDraft(taskID: task.id, start: TestClock.date(2026, 11, 30, 7), minutes: 30)
        XCTAssertTrue(early.conflicts(in: space, now: now, calendar: calendar).contains(.inThePast))
        let weekend = PlacementDraft(taskID: task.id, start: TestClock.date(2026, 12, 5, 10), minutes: 30)
        XCTAssertTrue(weekend.conflicts(in: space, now: now, calendar: calendar).contains(.outsideWorkingHours))
    }

    func testDescribeIsNilWhenClear() {
        XCTAssertNil(PlacementDraft.describe([], workspace: Workspace()))
        XCTAssertEqual(PlacementDraft.describe([.busy, .inThePast], workspace: Workspace()), "overlaps calendar busy time, in the past")
    }
}

final class FocusIntervalParserTests: XCTestCase {
    private let calendar = TestClock.calendar
    private let now = TestClock.monday

    func testParsesWeekdayExpressions() {
        XCTAssertEqual(FocusIntervalParser.parseDays("mon-fri"), [2, 3, 4, 5, 6])
        XCTAssertEqual(FocusIntervalParser.parseDays("Mon, wed ,Fri"), [2, 4, 6])
        XCTAssertEqual(FocusIntervalParser.parseDays("daily"), Array(1...7))
        XCTAssertEqual(FocusIntervalParser.parseDays("weekdays"), [2, 3, 4, 5, 6])
        XCTAssertEqual(FocusIntervalParser.parseDays("sat-mon"), [1, 2, 7])
        XCTAssertNil(FocusIntervalParser.parseDays("someday"))
        XCTAssertNil(FocusIntervalParser.parseDays(""))
    }

    func testBuildsRecurringInterval() throws {
        let interval = try FocusIntervalParser.make(label: "", days: "mon-fri", start: "10:00", end: "12:30", now: now, calendar: calendar).get()
        XCTAssertEqual(interval.label, "Focus")
        XCTAssertEqual(interval.weekdays, [2, 3, 4, 5, 6])
        XCTAssertEqual(interval.startMinute, 600)
        XCTAssertEqual(interval.endMinute, 750)
        XCTAssertTrue(interval.isRecurring)
    }

    func testBuildsOneOffInterval() throws {
        let interval = try FocusIntervalParser.make(label: "Review", days: "2026-12-05", start: "9", end: "11", now: now, calendar: calendar).get()
        XCTAssertEqual(interval.date, TestClock.date(2026, 12, 5))
        XCTAssertNotNil(interval.block(on: TestClock.date(2026, 12, 5, 15), calendar: calendar))
        XCTAssertNil(interval.block(on: TestClock.date(2026, 12, 6), calendar: calendar))
    }

    func testRejectsBadInput() {
        func failure(_ days: String, _ start: String, _ end: String) -> FocusIntervalError? {
            if case .failure(let error) = FocusIntervalParser.make(label: "", days: days, start: start, end: end, now: now, calendar: calendar) { return error }
            return nil
        }
        XCTAssertEqual(failure("mon", "x", "12:00"), .invalidStart)
        XCTAssertEqual(failure("mon", "10:00", "x"), .invalidEnd)
        XCTAssertEqual(failure("mon", "12:00", "10:00"), .endBeforeStart)
        XCTAssertEqual(failure("never", "10:00", "12:00"), .invalidDays)
    }

    func testDescribe() throws {
        let weekdays = FocusInterval(weekdays: [2, 3, 4, 5, 6], startMinute: 600, endMinute: 720)
        XCTAssertEqual(FocusIntervalParser.describe(weekdays, calendar: calendar), "weekdays 10:00-12:00")
        let some = FocusInterval(weekdays: [2, 4], startMinute: 600, endMinute: 720)
        XCTAssertEqual(FocusIntervalParser.describe(some, calendar: calendar), "mon,wed 10:00-12:00")
    }
}

final class GanttBuilderTests: XCTestCase {
    private let calendar = TestClock.calendar
    private let monday = TestClock.date(2026, 11, 30)

    private func workspace() throws -> (Workspace, WorkTask) {
        var space = Workspace()
        space.organizations = [Organization(id: Fixtures.companyID, name: "Acme")]
        space.projects = [Project(id: Fixtures.projectAID, organizationID: Fixtures.companyID, name: "Portal")]
        var task = WorkTask(title: "build", projectID: Fixtures.projectAID, deadline: TestClock.date(2026, 11, 30, 10))
        try task.place(blocks: [TimeBlock(start: TestClock.date(2026, 11, 30, 9), end: TestClock.date(2026, 11, 30, 11))], pinned: true, now: TestClock.monday)
        space.tasks = [task]
        space.focusIntervals = [FocusInterval(label: "Deep", weekdays: [2], startMinute: 600, endMinute: 720)]
        return (space, task)
    }

    func testDayHasWorkingFocusAndBlocks() throws {
        let (space, task) = try workspace()
        let day = GanttBuilder.day(monday, workspace: space, proposal: nil, placement: nil, calendar: calendar)
        XCTAssertEqual(day.working, MinuteRange(start: 540, end: 1080))
        XCTAssertEqual(day.focus.map(\.minutes), [MinuteRange(start: 600, end: 720)])
        XCTAssertEqual(day.blocks.count, 1)
        XCTAssertEqual(day.blocks[0].taskID, task.id)
        XCTAssertEqual(day.blocks[0].organizationID, Fixtures.companyID)
        XCTAssertTrue(day.blocks[0].pinned)
        XCTAssertTrue(day.blocks[0].late)
    }

    func testWeekendHasNoWorkingBand() throws {
        let (space, _) = try workspace()
        let day = GanttBuilder.day(TestClock.date(2026, 12, 5), workspace: space, proposal: nil, placement: nil, calendar: calendar)
        XCTAssertNil(day.working)
        XCTAssertTrue(day.blocks.isEmpty)
    }

    func testDraftHidesTheTasksCurrentBlocksAndShowsTheDraft() throws {
        let (space, task) = try workspace()
        let draft = PlacementDraft(taskID: task.id, start: TestClock.date(2026, 11, 30, 14), minutes: 60)
        let day = GanttBuilder.day(monday, workspace: space, proposal: nil, placement: draft, calendar: calendar)
        XCTAssertEqual(day.blocks.map(\.style), [.draft])
        XCTAssertEqual(day.blocks[0].minutes, MinuteRange(start: 840, end: 900))
    }

    func testProposalShowsGhostBlocks() throws {
        let (space, task) = try workspace()
        let plan = SchedulePlan(placements: [Placement(taskID: task.id, blocks: [TimeBlock(start: TestClock.date(2026, 11, 30, 13), end: TestClock.date(2026, 11, 30, 14))], missesDeadline: true)], unplaced: [])
        let day = GanttBuilder.day(monday, workspace: space, proposal: ScheduleProposal(mode: .deepWork, plan: plan), placement: nil, calendar: calendar)
        XCTAssertEqual(day.blocks.map(\.style), [.solid, .ghost])
        XCTAssertTrue(day.blocks[1].late)
    }

    func testPaletteHuesDifferByOrganization() {
        let first = Organization(name: "A")
        let second = Organization(name: "B")
        let hues = [first, second].map { OrgPalette.hue(for: $0.id, organizations: [first, second]) }
        XCTAssertNotEqual(hues[0], hues[1])
    }
}

final class FirstFitTests: XCTestCase {
    private let calendar = TestClock.calendar

    func testFindsEarliestFreeStartAroundOtherWork() throws {
        var space = Workspace()
        var other = WorkTask(title: "other", projectID: Fixtures.projectAID)
        try other.place(blocks: [TimeBlock(start: TestClock.date(2026, 11, 30, 9), end: TestClock.date(2026, 11, 30, 10))], pinned: true, now: TestClock.monday)
        let task = WorkTask(title: "t", projectID: Fixtures.projectAID, estimateMinutes: 60)
        space.tasks = [other, task]
        XCTAssertEqual(FirstFit.start(for: task, in: space, now: TestClock.monday, calendar: calendar), TestClock.date(2026, 11, 30, 10))
    }

    func testIgnoresTheTasksOwnBlocks() throws {
        var space = Workspace()
        var task = WorkTask(title: "t", projectID: Fixtures.projectAID, estimateMinutes: 60)
        try task.place(blocks: [TimeBlock(start: TestClock.date(2026, 11, 30, 9), end: TestClock.date(2026, 11, 30, 10))], pinned: false, now: TestClock.monday)
        space.tasks = [task]
        XCTAssertEqual(FirstFit.start(for: task, in: space, now: TestClock.monday, calendar: calendar), TestClock.date(2026, 11, 30, 9))
    }

    func testDeepTaskPrefersFocusTime() {
        var space = Workspace()
        space.focusIntervals = [FocusInterval(weekdays: [2, 3, 4, 5, 6], startMinute: 14 * 60, endMinute: 16 * 60)]
        let task = WorkTask(title: "t", projectID: Fixtures.projectAID, estimateMinutes: 60, attention: .deep)
        space.tasks = [task]
        XCTAssertEqual(FirstFit.start(for: task, in: space, now: TestClock.monday, calendar: calendar), TestClock.date(2026, 11, 30, 14))
    }
}

@MainActor
final class TimelineActionTests: XCTestCase {
    private func makeModel(tasks: [WorkTask]) async throws -> AppModel {
        let store = try Fixtures.seededStore()
        for task in tasks {
            try store.save(task)
        }
        let model = AppModel(store: store, secrets: InMemorySecretStore())
        model.calendar = TestClock.calendar
        try await waitFor { model.workspace.tasks.count == tasks.count }
        return model
    }

    private func waitFor(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("condition not met in time")
    }

    func testProposalIsNotAppliedUntilAccepted() async throws {
        let task = WorkTask(title: "a", projectID: Fixtures.projectAID, estimateMinutes: 30)
        let model = try await makeModel(tasks: [task])
        model.proposePlan(mode: .deepWork)
        XCTAssertNotNil(model.proposal)
        XCTAssertEqual(model.proposal?.plan.placements.count, 1)
        XCTAssertEqual(model.workspace.tasksByID[task.id]?.status, .ready)

        model.applyProposal()
        try await waitFor { model.workspace.tasksByID[task.id]?.status == .scheduled }
        XCTAssertNil(model.proposal)
        XCTAssertEqual(model.workspace.tasksByID[task.id]?.pinned, false)
    }

    func testDiscardLeavesTasksAlone() async throws {
        let task = WorkTask(title: "a", projectID: Fixtures.projectAID, estimateMinutes: 30)
        let model = try await makeModel(tasks: [task])
        model.proposePlan(mode: .parallel)
        model.discardProposal()
        XCTAssertNil(model.proposal)
        XCTAssertEqual(model.workspace.tasksByID[task.id]?.status, .ready)
    }

    func testHandPlacementPinsTheTask() async throws {
        let task = WorkTask(title: "a", projectID: Fixtures.projectAID, estimateMinutes: 45)
        let model = try await makeModel(tasks: [task])
        model.screen = .remaining
        model.selectedRowID = "remaining:\(task.id.uuidString)"
        model.scheduleSelection()
        XCTAssertEqual(model.screen, .day)
        XCTAssertEqual(model.placement?.minutes, 45)
        model.movePlacement(steps: 1, large: true)
        model.commitPlacement()
        try await waitFor { model.workspace.tasksByID[task.id]?.status == .scheduled }
        XCTAssertEqual(model.workspace.tasksByID[task.id]?.pinned, true)
        XCTAssertNil(model.placement)
    }

    func testCancelledPlacementChangesNothing() async throws {
        let task = WorkTask(title: "a", projectID: Fixtures.projectAID, estimateMinutes: 45)
        let model = try await makeModel(tasks: [task])
        model.screen = .remaining
        model.selectedRowID = "remaining:\(task.id.uuidString)"
        model.scheduleSelection()
        model.cancelPlacement()
        XCTAssertNil(model.placement)
        XCTAssertEqual(model.workspace.tasksByID[task.id]?.status, .ready)
    }

    func testPinAndUnscheduleOnSelection() async throws {
        var task = WorkTask(title: "a", projectID: Fixtures.projectAID, estimateMinutes: 45)
        let start = TestClock.date(2026, 11, 30, 9)
        try task.place(blocks: [TimeBlock(start: start, end: start.addingTimeInterval(2700))], pinned: false, now: start)
        let model = try await makeModel(tasks: [task])
        model.screen = .week
        model.timelineAnchor = start
        model.selectedRowID = "scheduled:\(task.id.uuidString)"
        model.togglePinOnSelection()
        try await waitFor { model.workspace.tasksByID[task.id]?.pinned == true }
        model.unscheduleSelection()
        try await waitFor { model.workspace.tasksByID[task.id]?.status == .ready }
        XCTAssertTrue(model.workspace.tasksByID[task.id]?.blocks.isEmpty ?? false)
    }

    func testApplyingAPlanReturnsUnplacedUnpinnedWorkToTheQueue() async throws {
        var parkedLater = WorkTask(title: "scheduled but now parked", projectID: Fixtures.projectAID, estimateMinutes: 30)
        let start = TestClock.date(2026, 11, 30, 9)
        try parkedLater.place(blocks: [TimeBlock(start: start, end: start.addingTimeInterval(1800))], pinned: false, now: start)
        let model = try await makeModel(tasks: [parkedLater])
        var parked = parkedLater
        parked.parkedReason = "waiting"
        parked.recallAt = start.addingTimeInterval(86_400)
        try model.store.save(parked)
        try await waitFor { model.workspace.tasksByID[parkedLater.id]?.isParked == true }

        model.proposePlan(mode: .deepWork)
        model.applyProposal()
        try await waitFor { model.workspace.tasksByID[parkedLater.id]?.status == .ready }
    }
}
