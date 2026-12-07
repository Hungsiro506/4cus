import XCTest
@testable import Fourcus

final class WorkScopeTests: XCTestCase {
    private func workspace() -> Workspace {
        var workspace = Workspace()
        workspace.organizations = [Organization(id: Fixtures.companyID, name: "Acme")]
        workspace.projects = [
            Project(id: Fixtures.projectAID, organizationID: Fixtures.companyID, name: "Portal"),
            Project(id: Fixtures.projectBID, organizationID: Fixtures.companyID, name: "Billing"),
        ]
        workspace.tasks = [
            WorkTask(title: "portal work", projectID: Fixtures.projectAID),
            WorkTask(title: "billing work", projectID: Fixtures.projectBID),
            WorkTask(title: "loose"),
        ]
        workspace.reviews = [
            Fixtures.card(projectID: Fixtures.projectAID),
            Fixtures.card(source: "slack:acme:C2:2.0", projectID: nil),
        ]
        return workspace
    }

    func testProjectScopeKeepsOnlyThatProjectsTasksAndCards() {
        let scoped = workspace().filtered(by: .project(Fixtures.projectAID))
        XCTAssertEqual(scoped.tasks.map(\.title), ["portal work"])
        XCTAssertEqual(scoped.reviews.count, 1)
        XCTAssertEqual(scoped.projects.count, 2, "organizations and projects stay complete so the sidebar can still list them")
    }

    func testOrganizationScopeKeepsEveryProjectOfThatOrganization() {
        let scoped = workspace().filtered(by: .organization(Fixtures.companyID))
        XCTAssertEqual(Set(scoped.tasks.map(\.title)), ["portal work", "billing work"])
    }

    func testInboxScopeKeepsOnlyTasksWithoutAProject() {
        let scoped = workspace().filtered(by: .inbox)
        XCTAssertEqual(scoped.tasks.map(\.title), ["loose"])
        XCTAssertEqual(scoped.reviews.count, 1)
    }

    func testAllScopeLeavesTheWorkspaceUnchanged() {
        let base = workspace()
        XCTAssertEqual(base.filtered(by: .all), base)
    }

    func testQueueSectionsApplyTheScopeOnlyOnQueueScreens() throws {
        let now = TestClock.monday
        let remaining = QueueRows.sections(for: .remaining, workspace: workspace(), now: now, calendar: TestClock.calendar, scope: .project(Fixtures.projectBID))
        XCTAssertEqual(remaining.first?.rows.count, 1)

        let week = QueueRows.sections(for: .week, workspace: workspace(), now: now, calendar: TestClock.calendar, anchor: now, scope: .project(Fixtures.projectBID))
        XCTAssertEqual(week.last?.rows.count, 2, "the timeline keeps every project in its remaining list")
    }
}

final class ProjectKeysTests: XCTestCase {
    func testNewBindingsForMarkMoveAndHelp() {
        var resolver = KeyResolver()
        let now = TestClock.monday
        XCTAssertEqual(resolver.resolve(" ", at: now), .toggleMark)
        XCTAssertEqual(resolver.resolve("o", at: now), .moveToProject)
        XCTAssertEqual(resolver.resolve("?", at: now), .showShortcuts)
    }
}

@MainActor
final class ProjectManagementTests: XCTestCase {
    private func makeModel(tasks: [WorkTask]) async throws -> (model: AppModel, store: WorkStore) {
        let store = try Fixtures.seededStore()
        for task in tasks { try store.save(task) }
        let model = AppModel(store: store, secrets: InMemorySecretStore())
        model.calendar = TestClock.calendar
        try await waitFor { model.workspace.tasks.count == tasks.count && model.workspace.project(Fixtures.projectBID) != nil }
        return (model, store)
    }

    private func waitFor(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("condition not met in time")
    }

    private func select(_ taskID: UUID, in model: AppModel) {
        model.selectedRowID = model.rows.first { $0.taskID == taskID }?.id
    }

    func testProjectScopeFiltersTheRemainingList() async throws {
        let portal = WorkTask(title: "portal work", projectID: Fixtures.projectAID)
        let billing = WorkTask(title: "billing work", projectID: Fixtures.projectBID)
        let (model, _) = try await makeModel(tasks: [portal, billing])
        model.screen = .remaining
        model.scope = .project(Fixtures.projectAID)
        XCTAssertEqual(model.rows.compactMap(\.taskID), [portal.id])
    }

    func testMarkingMovesTheSelectionAndMoveAppliesToMarkedTasks() async throws {
        let portal = WorkTask(title: "portal work", projectID: Fixtures.projectAID)
        let billing = WorkTask(title: "billing work", projectID: Fixtures.projectBID)
        let (model, _) = try await makeModel(tasks: [portal, billing])
        model.screen = .remaining
        let order = model.rows.compactMap(\.taskID)
        XCTAssertEqual(Set(order), [portal.id, billing.id])
        model.selectedRowID = model.rows.first?.id
        let first = order[0]
        let second = order[1]

        model.perform(.toggleMark)
        XCTAssertEqual(model.markedTaskIDs, [first])
        XCTAssertEqual(model.selectedRow?.taskID, second, "marking moves the selection down one row")
        XCTAssertEqual(model.targetTaskIDs, [first], "marked tasks win over the selection")

        model.toggleMark(second)
        XCTAssertEqual(model.targetTaskIDs, [first, second])

        model.moveTasks(model.targetTaskIDs, to: nil)
        XCTAssertTrue(model.markedTaskIDs.isEmpty)
        try await waitFor { model.workspace.tasksByID[portal.id]?.projectID == nil && model.workspace.tasksByID[billing.id]?.projectID == nil }
    }

    func testMoveFallsBackToTheSelectedTaskWhenNothingIsMarked() async throws {
        let portal = WorkTask(title: "portal work", projectID: Fixtures.projectAID)
        let billing = WorkTask(title: "billing work", projectID: Fixtures.projectBID)
        let (model, _) = try await makeModel(tasks: [portal, billing])
        model.screen = .remaining
        select(billing.id, in: model)
        XCTAssertEqual(model.targetTaskIDs, [billing.id])
        model.moveTasks(model.targetTaskIDs, to: Fixtures.projectAID)
        try await waitFor { model.workspace.tasksByID[billing.id]?.projectID == Fixtures.projectAID }
    }

    func testChangingScopeClearsMarks() async throws {
        let portal = WorkTask(title: "portal work", projectID: Fixtures.projectAID)
        let (model, _) = try await makeModel(tasks: [portal])
        model.screen = .remaining
        model.toggleMark(portal.id)
        model.scope = .inbox
        XCTAssertTrue(model.markedTaskIDs.isEmpty)
    }

    func testMoveCommandNeedsATarget() async throws {
        let (model, _) = try await makeModel(tasks: [])
        XCTAssertFalse(AppCommand.moveToProject.isAvailable(in: model))
        XCTAssertFalse(model.anySheetOpen)
        model.perform(.showShortcuts)
        XCTAssertTrue(model.shortcutsOpen)
        XCTAssertTrue(model.anySheetOpen)
    }

    func testCreatesAnOrganizationAndProjectAndMovesAProjectWithItsTasks() async throws {
        let portal = WorkTask(title: "portal work", projectID: Fixtures.projectAID)
        let (model, _) = try await makeModel(tasks: [portal])

        let globex = try model.createOrganization(named: "Globex")
        try await waitFor { model.workspace.organization(globex)?.name == "Globex" }

        let launch = try model.createProject(named: "Launch", in: globex)
        try await waitFor { model.workspace.project(launch)?.organizationID == globex }

        try model.moveProject(Fixtures.projectAID, to: globex)
        try await waitFor { model.workspace.project(Fixtures.projectAID)?.organizationID == globex }
        XCTAssertEqual(model.workspace.tasksByID[portal.id]?.projectID, Fixtures.projectAID)
        XCTAssertEqual(model.workspace.locationLabel(of: portal), "Globex / Portal")
    }

    func testNewProjectDefaultsToTheOrganizationOfTheScope() async throws {
        let portal = WorkTask(title: "portal work", projectID: Fixtures.projectAID)
        let (model, _) = try await makeModel(tasks: [portal])
        model.scope = .organization(Fixtures.companyID)
        XCTAssertEqual(model.contextOrganizationID, Fixtures.companyID)
        model.scope = .all
        model.selectedRowID = nil
        XCTAssertNil(model.contextOrganizationID)
    }
}
