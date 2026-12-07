import XCTest
@testable import Fourcus

final class SchedulerTests: XCTestCase {
    private let calendar = TestClock.calendar
    private let monday = TestClock.monday
    private var created = 0
    private let projectA = Fixtures.projectAID
    private let projectB = Fixtures.projectBID

    private func task(
        _ title: String,
        project: UUID? = Fixtures.projectAID,
        priority: Priority = .p3,
        minutes: Int? = 60,
        deadline: Date? = nil,
        attention: Attention = .shallow,
        dependsOn: [UUID] = [],
        status: TaskStatus? = nil
    ) -> WorkTask {
        created += 1
        return WorkTask(
            title: title,
            projectID: project,
            priority: priority,
            estimateMinutes: minutes,
            deadline: deadline,
            attention: attention,
            status: status,
            dependsOn: dependsOn,
            createdAt: monday.addingTimeInterval(TimeInterval(-1000 + created))
        )
    }

    private func plan(
        _ tasks: [WorkTask],
        mode: ScheduleMode = .deepWork,
        focus: [FocusInterval] = [],
        busy: [TimeBlock] = [],
        horizonDays: Int = 7,
        now: Date? = nil
    ) -> SchedulePlan {
        let input = SchedulerInput(
            tasks: tasks,
            workingHours: .standard,
            focusIntervals: focus,
            busy: busy,
            now: now ?? monday,
            calendar: calendar,
            config: SchedulerConfig(mode: mode, horizonDays: horizonDays)
        )
        return Scheduler.plan(input)
    }

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        TestClock.date(2026, 11, day, hour, minute)
    }

    private func weekdayFocus(_ startHour: Int, _ endHour: Int) -> FocusInterval {
        FocusInterval(weekdays: [2, 3, 4, 5, 6], startMinute: startHour * 60, endMinute: endHour * 60)
    }

    func testEarlierDeadlineIsPlacedFirst() {
        let relaxed = task("relaxed", priority: .p1)
        let due = task("due", priority: .p4, deadline: at(30, 12))
        let result = plan([relaxed, due])
        XCTAssertEqual(result.placement(for: due.id)?.blocks.first?.start, at(30, 9))
        XCTAssertEqual(result.placement(for: relaxed.id)?.blocks.first?.start, at(30, 10))
        XCTAssertEqual(result.placement(for: due.id)?.missesDeadline, false)
    }

    func testImpossibleDeadlineIsFlagged() {
        let due = task("due", deadline: at(30, 8, 30))
        let result = plan([due])
        XCTAssertNotNil(result.placement(for: due.id))
        XCTAssertEqual(result.placement(for: due.id)?.missesDeadline, true)
    }

    func testBusyTimeIsAvoided() {
        let work = task("work", minutes: 120)
        let busy = [TimeBlock(start: at(30, 9), end: at(30, 11))]
        let result = plan([work], busy: busy)
        XCTAssertEqual(result.placement(for: work.id)?.blocks, [TimeBlock(start: at(30, 11), end: at(30, 13))])
    }

    func testPlanningStartsAtNextQuarterHour() {
        let work = task("work")
        let result = plan([work], now: at(30, 9, 7))
        XCTAssertEqual(result.placement(for: work.id)?.blocks.first?.start, at(30, 9, 15))
    }

    func testNothingIsPlacedOutsideWorkingHours() {
        let work = task("work", minutes: 120)
        let result = plan([work], now: at(30, 17))
        let blocks = result.placement(for: work.id)?.blocks ?? []
        XCTAssertEqual(blocks.map(\.minutes).reduce(0, +), 120)
        XCTAssertTrue(blocks.allSatisfy { calendar.component(.hour, from: $0.start) >= 9 && calendar.component(.hour, from: $0.end) <= 18 })
    }

    func testWeekendIsSkipped() {
        let work = task("work", minutes: 60)
        let result = plan([work], now: TestClock.date(2026, 12, 4, 17))
        let first = result.placement(for: work.id)?.blocks.first?.start
        XCTAssertEqual(first, TestClock.date(2026, 12, 4, 17))
        let late = plan([task("late", minutes: 120)], now: TestClock.date(2026, 12, 4, 17, 30))
        XCTAssertEqual(late.placements.first?.blocks, [TimeBlock(start: TestClock.date(2026, 12, 7, 9), end: TestClock.date(2026, 12, 7, 11))])
    }

    func testDeepTaskGoesIntoFocusAndShallowStaysOutside() {
        let deep = task("deep", minutes: 90, attention: .deep)
        let shallow = task("shallow", minutes: 30)
        let result = plan([deep, shallow], focus: [weekdayFocus(10, 12)])
        XCTAssertEqual(result.placement(for: deep.id)?.blocks, [TimeBlock(start: at(30, 10), end: at(30, 11, 30))])
        XCTAssertEqual(result.placement(for: shallow.id)?.blocks.first?.start, at(30, 9))
    }

    func testDeepTaskLargerThanFocusSplitsAcrossFocusIntervalsOnly() {
        let deep = task("deep", minutes: 180, attention: .deep)
        let result = plan([deep], focus: [weekdayFocus(10, 12)])
        let blocks = result.placement(for: deep.id)?.blocks ?? []
        XCTAssertEqual(blocks.map(\.minutes), [120, 60])
        XCTAssertEqual(blocks.map(\.start), [at(30, 10), TestClock.date(2026, 12, 1, 10)])
    }

    func testShallowTaskFallsIntoFocusWhenNothingElseIsFree() {
        let shallow = task("shallow", minutes: 60)
        let busy = [TimeBlock(start: at(30, 9), end: at(30, 18))]
        let result = plan([shallow], focus: [weekdayFocus(10, 12)], busy: busy, horizonDays: 1)
        XCTAssertNil(result.placement(for: shallow.id))
        let open = plan([shallow], focus: [weekdayFocus(9, 18)], horizonDays: 1)
        XCTAssertEqual(open.placement(for: shallow.id)?.blocks.first?.start, at(30, 9))
    }

    func testDeadlineOverridesFocusRule() {
        let deep = task("deep", minutes: 60, deadline: at(30, 10), attention: .deep)
        let result = plan([deep], focus: [weekdayFocus(14, 16)])
        XCTAssertEqual(result.placement(for: deep.id)?.blocks, [TimeBlock(start: at(30, 9), end: at(30, 10))])
        XCTAssertEqual(result.placement(for: deep.id)?.missesDeadline, false)
    }

    func testDeepTaskUsesAnyTimeWhenNoFocusIntervalExists() {
        let deep = task("deep", minutes: 60, attention: .deep)
        let result = plan([deep])
        XCTAssertEqual(result.placement(for: deep.id)?.blocks.first?.start, at(30, 9))
    }

    func testDependentWaitsForItsDependency() {
        let first = task("first", priority: .p4, minutes: 60)
        let second = task("second", priority: .p1, minutes: 60, dependsOn: [first.id])
        let result = plan([second, first])
        let firstEnd = result.placement(for: first.id)?.blocks.last?.end
        let secondStart = result.placement(for: second.id)?.blocks.first?.start
        XCTAssertNotNil(firstEnd)
        XCTAssertGreaterThanOrEqual(secondStart ?? .distantPast, firstEnd ?? .distantFuture)
    }

    func testDependencyOnParkedTaskBlocksTheDependent() {
        var parked = task("parked")
        parked.parkedReason = "waiting on legal"
        parked.recallAt = at(30, 12)
        let blocked = task("blocked", dependsOn: [parked.id])
        let result = plan([parked, blocked])
        XCTAssertNil(result.placement(for: parked.id))
        XCTAssertNil(result.placement(for: blocked.id))
        XCTAssertTrue(result.unplaced.contains(Unplaced(taskID: blocked.id, reason: .blockedByDependency)))
    }

    func testDependencyOnDoneTaskDoesNotBlock() {
        var finished = task("finished", status: .done)
        finished.completedAt = monday
        let next = task("next", dependsOn: [finished.id])
        let result = plan([finished, next])
        XCTAssertEqual(result.placement(for: next.id)?.blocks.first?.start, at(30, 9))
    }

    func testParkedInboxAndDoneTasksAreNotPlanned() {
        var parked = task("parked")
        parked.parkedReason = "later"
        let inbox = task("inbox", project: nil)
        let done = task("done", status: .done)
        let result = plan([parked, inbox, done])
        XCTAssertTrue(result.placements.isEmpty)
        XCTAssertTrue(result.unplaced.isEmpty)
    }

    func testPinnedTaskStaysAndOthersWorkAroundIt() throws {
        var pinned = task("pinned", minutes: 120)
        try pinned.place(blocks: [TimeBlock(start: at(30, 9), end: at(30, 11))], pinned: true, now: monday)
        let other = task("other")
        let result = plan([pinned, other])
        XCTAssertNil(result.placement(for: pinned.id))
        XCTAssertEqual(result.placement(for: other.id)?.blocks.first?.start, at(30, 11))
    }

    func testUnpinnedScheduledTaskIsReplanned() throws {
        var scheduled = task("scheduled")
        try scheduled.place(blocks: [TimeBlock(start: TestClock.date(2026, 12, 2, 15), end: TestClock.date(2026, 12, 2, 16))], pinned: false, now: monday)
        let result = plan([scheduled])
        XCTAssertEqual(result.placement(for: scheduled.id)?.blocks.first?.start, at(30, 9))
    }

    func testInProgressTaskHoldsItsTime() {
        var doing = task("doing", status: .doing)
        doing.blocks = [TimeBlock(start: at(30, 9), end: at(30, 10))]
        let other = task("other")
        let result = plan([doing, other])
        XCTAssertEqual(result.placement(for: other.id)?.blocks.first?.start, at(30, 10))
    }

    func testOverflowIsReportedAsNoCapacity() {
        let tasks = (0..<6).map { task("t\($0)", minutes: 120) }
        let result = plan(tasks, horizonDays: 1)
        XCTAssertEqual(result.placements.count, 4)
        XCTAssertEqual(result.unplaced.filter { $0.reason == .noCapacity }.count, 2)
    }

    func testMissingEstimateUsesDefault() {
        let work = task("work", minutes: nil)
        let result = plan([work])
        XCTAssertEqual(result.placement(for: work.id)?.blocks.first?.minutes, 30)
    }

    func testPlansAreDeterministic() {
        let tasks = [task("a"), task("b", project: projectB), task("c", priority: .p1)]
        XCTAssertEqual(plan(tasks), plan(tasks))
        XCTAssertEqual(plan(tasks, mode: .parallel), plan(tasks, mode: .parallel))
    }

    func testPlacementsNeverOverlap() {
        let tasks = (0..<8).map { task("t\($0)", project: $0.isMultiple(of: 2) ? projectA : projectB, minutes: 45 + $0 * 10, attention: $0 % 3 == 0 ? .deep : .shallow) }
        for mode in ScheduleMode.allCases {
            let blocks = plan(tasks, mode: mode, focus: [weekdayFocus(10, 12)]).placements.flatMap(\.blocks)
            for (index, block) in blocks.enumerated() {
                for other in blocks[(index + 1)...] {
                    XCTAssertFalse(block.overlaps(other), "overlap in \(mode)")
                }
            }
        }
    }

    func testDeepWorkModeKeepsAProjectTogether() {
        let a1 = task("a1", project: projectA)
        let b1 = task("b1", project: projectB)
        let a2 = task("a2", project: projectA)
        let b2 = task("b2", project: projectB)
        let result = plan([a1, b1, a2, b2], mode: .deepWork)
        let order = result.placements.sorted { $0.blocks[0].start < $1.blocks[0].start }.map(\.taskID)
        XCTAssertEqual(order, [a1.id, a2.id, b1.id, b2.id])
    }

    func testParallelModeAlternatesProjects() {
        let a1 = task("a1", project: projectA)
        let a2 = task("a2", project: projectA)
        let b1 = task("b1", project: projectB)
        let b2 = task("b2", project: projectB)
        let result = plan([a1, a2, b1, b2], mode: .parallel)
        let order = result.placements.sorted { $0.blocks[0].start < $1.blocks[0].start }.map(\.taskID)
        XCTAssertEqual(order, [a1.id, b1.id, a2.id, b2.id])
    }

    func testParallelModeSlicesLongTasksSoOtherProjectsAdvance() {
        let long = task("long", project: projectA, priority: .p1, minutes: 150)
        let short = task("short", project: projectB, minutes: 60)
        let result = plan([long, short], mode: .parallel)
        XCTAssertEqual(result.placement(for: long.id)?.blocks.map(\.minutes), [60, 60, 30])
        let shortStart = result.placement(for: short.id)?.blocks.first?.start
        let longFirstEnd = result.placement(for: long.id)?.blocks.first?.end
        XCTAssertEqual(shortStart, longFirstEnd)
    }

    func testParallelModePlacesDeadlineWorkFirst() {
        let a = task("a", project: projectA)
        let b = task("b", project: projectB, deadline: at(30, 10))
        let result = plan([a, b], mode: .parallel)
        XCTAssertEqual(result.placement(for: b.id)?.blocks.first?.start, at(30, 9))
        XCTAssertEqual(result.placement(for: b.id)?.missesDeadline, false)
    }

    func testParallelModePullsInDependenciesOfUrgentWork() {
        let base = task("base", project: projectA)
        let urgent = task("urgent", project: projectB, deadline: at(30, 12), dependsOn: [base.id])
        let result = plan([base, urgent], mode: .parallel)
        XCTAssertEqual(result.placement(for: base.id)?.blocks.first?.start, at(30, 9))
        XCTAssertEqual(result.placement(for: urgent.id)?.blocks.first?.start, at(30, 10))
    }

    func testParallelModeRespectsDependenciesAcrossProjects() {
        let base = task("base", project: projectA, minutes: 120)
        let follow = task("follow", project: projectB, dependsOn: [base.id])
        let result = plan([base, follow], mode: .parallel)
        let baseEnd = result.placement(for: base.id)?.blocks.last?.end ?? .distantFuture
        let followStart = result.placement(for: follow.id)?.blocks.first?.start ?? .distantPast
        XCTAssertGreaterThanOrEqual(followStart, baseEnd)
    }

    func testParallelModeDropsPartialPlacementWhenCapacityRunsOut() {
        let big = task("big", project: projectA, minutes: 600)
        let result = plan([big], mode: .parallel, horizonDays: 1)
        XCTAssertNil(result.placement(for: big.id))
        XCTAssertEqual(result.unplaced, [Unplaced(taskID: big.id, reason: .noCapacity)])
    }

    func testUnacceptedReviewCardsAreNeverPlanned() {
        var workspace = Workspace()
        workspace.reviews = [Fixtures.card()]
        let input = SchedulerInput(workspace: workspace, now: monday, calendar: calendar)
        let result = Scheduler.plan(input)
        XCTAssertTrue(result.placements.isEmpty)
        XCTAssertTrue(result.unplaced.isEmpty)
    }

    func testWorkspaceInputUsesEnabledCalendarsOnly() {
        var workspace = Workspace()
        let account = CalendarAccount(vendor: .google, label: "work", email: "me@acme.test", capabilities: [.calendar])
        let enabled = CalendarSource(accountID: account.id, remoteID: "a", name: "A", enabled: true)
        let disabled = CalendarSource(accountID: account.id, remoteID: "b", name: "B", enabled: false)
        workspace.calendarAccounts = [account]
        workspace.calendarSources = [enabled, disabled]
        workspace.busyIntervals = [
            BusyInterval(sourceID: enabled.id, start: at(30, 9), end: at(30, 10)),
            BusyInterval(sourceID: disabled.id, start: at(30, 10), end: at(30, 11)),
        ]
        let work = task("work")
        workspace.tasks = [work]
        let result = Scheduler.plan(SchedulerInput(workspace: workspace, now: monday, calendar: calendar))
        XCTAssertEqual(result.placement(for: work.id)?.blocks.first?.start, at(30, 10))
    }
}

final class BlockMathTests: XCTestCase {
    private func block(_ start: Int, _ end: Int) -> TimeBlock {
        TimeBlock(start: TestClock.date(2026, 11, 30, start), end: TestClock.date(2026, 11, 30, end))
    }

    func testMergeJoinsOverlappingAndTouchingBlocks() {
        XCTAssertEqual(BlockMath.merged([block(11, 12), block(9, 10), block(10, 11), block(13, 14)]), [block(9, 12), block(13, 14)])
    }

    func testSubtractSplitsBlocks() {
        XCTAssertEqual(BlockMath.subtract([block(9, 18)], minus: [block(11, 12), block(14, 15)]), [block(9, 11), block(12, 14), block(15, 18)])
    }

    func testIntersectKeepsSharedParts() {
        XCTAssertEqual(BlockMath.intersect([block(9, 18)], with: [block(8, 10), block(17, 20)]), [block(9, 10), block(17, 18)])
    }
}
