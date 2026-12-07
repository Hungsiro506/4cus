import XCTest
@testable import Fourcus

final class BridgeServiceTests: XCTestCase {
    private let otherCompanyID = UUID(uuidString: "10000000-0000-0000-0000-000000000002")!
    private let otherProjectID = UUID(uuidString: "20000000-0000-0000-0000-000000000009")!

    private struct Fixture {
        var store: WorkStore
        var service: BridgeService
        var taskA: WorkTask
        var taskB: WorkTask
        var taskPersonal: WorkTask
        var inbox: WorkTask
        var mapping: WatchMapping
    }

    private func makeFixture() throws -> Fixture {
        let store = try Fixtures.seededStore()
        try store.save(Organization(id: otherCompanyID, name: "Globex", sortOrder: 2))
        try store.save(Project(id: otherProjectID, organizationID: otherCompanyID, name: "Secret", sortOrder: 0))
        let taskA = WorkTask(title: "Acme portal task", projectID: Fixtures.projectAID, context: Fixtures.completeContext())
        let taskB = WorkTask(title: "Globex secret task", projectID: otherProjectID)
        let taskPersonal = WorkTask(title: "Read a book", projectID: Project.lifeID)
        let inbox = WorkTask(title: "Loose idea")
        for task in [taskA, taskB, taskPersonal, inbox] { try store.save(task) }
        let mapping = WatchMapping(provider: .slack, accountLabel: "acme", conversationID: "C1", conversationName: "#sales", organizationID: Fixtures.companyID, projectID: Fixtures.projectAID)
        try store.save(mapping)
        let service = BridgeService(store: store, now: { TestClock.monday })
        return Fixture(store: store, service: service, taskA: taskA, taskB: taskB, taskPersonal: taskPersonal, inbox: inbox, mapping: mapping)
    }

    private func call(_ service: BridgeService, _ method: String, _ params: [String: Any]) throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: params)
        let result = try service.handle(method: method, params: data)
        return (try JSONSerialization.jsonObject(with: result)) as? [String: Any] ?? [:]
    }

    private var completeProposal: [String: Any] {
        [
            "title": "Send pricing brief",
            "summary": "Dana needs pricing by Friday.",
            "situation": "Launch is Monday.",
            "whyItMatters": "Sales needs it.",
            "doneWhen": "Brief shared.",
            "nextAction": "Open the draft."
        ]
    }

    private func titles(_ result: [String: Any]) -> Set<String> {
        let tasks = result["tasks"] as? [[String: Any]] ?? []
        return Set(tasks.compactMap { $0["title"] as? String })
    }

    func testListWorkForCompanyAOmitsCompanyB() throws {
        let fixture = try makeFixture()
        let result = try call(fixture.service, "work.list", ["scope": ["organizationId": Fixtures.companyID.uuidString]])
        let names = titles(result)
        XCTAssertTrue(names.contains("Acme portal task"))
        XCTAssertTrue(names.contains("Read a book"))
        XCTAssertFalse(names.contains("Globex secret task"))
        XCTAssertFalse(names.contains("Loose idea"))
        let organizations = (result["organizations"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertFalse(organizations.contains("Globex"))
        XCTAssertTrue(organizations.contains("Acme"))
        let projects = (result["projects"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertFalse(projects.contains("Secret"))
    }

    func testListWorkForAMappingUsesItsOrganizationPlusPersonal() throws {
        let fixture = try makeFixture()
        let result = try call(fixture.service, "work.list", ["scope": ["mappingId": fixture.mapping.id.uuidString]])
        let names = titles(result)
        XCTAssertEqual(names, ["Acme portal task", "Read a book"])
    }

    func testUnscopedListWorkSeesEverythingOpen() throws {
        let fixture = try makeFixture()
        var done = WorkTask(title: "Finished", projectID: Fixtures.projectAID)
        done.status = .done
        try fixture.store.save(done)
        let result = try call(fixture.service, "work.list", [:])
        XCTAssertEqual(titles(result), ["Acme portal task", "Globex secret task", "Read a book", "Loose idea"])
        let withDone = try call(fixture.service, "work.list", ["includeDone": true])
        XCTAssertTrue(titles(withDone).contains("Finished"))
    }

    func testScopeNamingAnUnknownOrganizationIsRefused() throws {
        let fixture = try makeFixture()
        XCTAssertThrowsError(try call(fixture.service, "work.list", ["scope": ["organizationId": UUID().uuidString]])) { error in
            XCTAssertEqual(error as? BridgeFailure, .invalidScope)
        }
    }

    func testGetTaskRefusesATaskOutsideTheScope() throws {
        let fixture = try makeFixture()
        let scope: [String: Any] = ["organizationId": Fixtures.companyID.uuidString]
        XCTAssertThrowsError(try call(fixture.service, "task.get", ["taskId": fixture.taskB.id.uuidString, "scope": scope])) { error in
            XCTAssertEqual(error as? BridgeFailure, .outsideScope)
        }
        XCTAssertThrowsError(try call(fixture.service, "task.get", ["taskId": fixture.inbox.id.uuidString, "scope": scope])) { error in
            XCTAssertEqual(error as? BridgeFailure, .outsideScope)
        }
        let allowed = try call(fixture.service, "task.get", ["taskId": fixture.taskA.id.uuidString, "scope": scope])
        let context = try XCTUnwrap(allowed["context"] as? [String: Any])
        XCTAssertEqual(context["nextAction"] as? String, "Send the draft")
        XCTAssertEqual((context["sources"] as? [[String: Any]])?.count, 1)
    }

    func testListSessionsIsScopedToo() throws {
        let fixture = try makeFixture()
        try fixture.store.appendSessionMessage(taskID: fixture.taskA.id, role: .user, text: "hello")
        try fixture.store.appendSessionMessage(taskID: fixture.taskB.id, role: .user, text: "secret")
        let scoped = try call(fixture.service, "sessions.list", ["scope": ["organizationId": Fixtures.companyID.uuidString]])
        XCTAssertEqual((scoped["sessions"] as? [[String: Any]])?.count, 1)
        let all = try call(fixture.service, "sessions.list", [:])
        XCTAssertEqual((all["sessions"] as? [[String: Any]])?.count, 2)
        XCTAssertThrowsError(try call(fixture.service, "sessions.list", ["taskId": fixture.taskB.id.uuidString, "scope": ["organizationId": Fixtures.companyID.uuidString]]))
    }

    func testProposalFilesAnOpenCardAndCreatesNoTask() throws {
        let fixture = try makeFixture()
        var params = completeProposal
        params["projectId"] = Fixtures.projectAID.uuidString
        params["priority"] = 2
        params["sources"] = [["provider": "slack", "thread": "#sales", "quote": "pricing?"]]
        let before = try fixture.store.loadWorkspace().tasks.count
        let result = try call(fixture.service, "task.propose", params)
        XCTAssertNotNil(result["reviewId"] as? String)

        let workspace = try fixture.store.loadWorkspace()
        XCTAssertEqual(workspace.tasks.count, before)
        let card = try XCTUnwrap(workspace.reviews.first)
        XCTAssertEqual(card.status, .open)
        XCTAssertEqual(card.provider, .planner)
        XCTAssertEqual(card.organizationID, Fixtures.companyID)
        XCTAssertEqual(card.projectID, Fixtures.projectAID)
        XCTAssertEqual(card.suggestedPriority, .p2)
        XCTAssertEqual(card.context.sources.count, 1)
        XCTAssertTrue(workspace.reviews.allSatisfy { $0.status == .open })
    }

    func testProposalMissingContextFieldsIsRejected() throws {
        let fixture = try makeFixture()
        for field in ["situation", "whyItMatters", "doneWhen", "nextAction"] {
            var params = completeProposal
            params[field] = "  "
            XCTAssertThrowsError(try call(fixture.service, "task.propose", params), field) { error in
                guard case .missingFields(let missing)? = error as? ReviewError else {
                    return XCTFail("expected missingFields for \(field), got \(error)")
                }
                XCTAssertEqual(missing, [field])
            }
        }
        XCTAssertTrue(try fixture.store.loadWorkspace().reviews.isEmpty)
    }

    func testProposalFollowsTheMappingScope() throws {
        let fixture = try makeFixture()
        _ = try call(fixture.service, "task.propose", completeProposal.merging(["scope": ["mappingId": fixture.mapping.id.uuidString]]) { $1 })
        let card = try XCTUnwrap(try fixture.store.loadWorkspace().reviews.first)
        XCTAssertEqual(card.organizationID, Fixtures.companyID)
        XCTAssertEqual(card.projectID, Fixtures.projectAID)
    }

    func testProposalOutsideTheScopeIsRefused() throws {
        let fixture = try makeFixture()
        var params = completeProposal
        params["projectId"] = otherProjectID.uuidString
        params["scope"] = ["organizationId": Fixtures.companyID.uuidString]
        XCTAssertThrowsError(try call(fixture.service, "task.propose", params)) { error in
            XCTAssertEqual(error as? BridgeFailure, .outsideScope)
        }
        XCTAssertTrue(try fixture.store.loadWorkspace().reviews.isEmpty)
    }

    func testUnscopedProposalWithoutAnOrganizationGoesToPersonal() throws {
        let fixture = try makeFixture()
        _ = try call(fixture.service, "task.propose", completeProposal)
        let card = try XCTUnwrap(try fixture.store.loadWorkspace().reviews.first)
        XCTAssertEqual(card.organizationID, Organization.personalID)
    }

    func testAcceptingAPlannerProposalLeavesANormalTaskWithASession() throws {
        let fixture = try makeFixture()
        var params = completeProposal
        params["projectId"] = Fixtures.projectAID.uuidString
        params["blockingQuestion"] = "Which tiers?"
        let result = try call(fixture.service, "task.propose", params)
        let reviewID = try XCTUnwrap(UUID(uuidString: try XCTUnwrap(result["reviewId"] as? String)))

        let task = try fixture.store.acceptReview(id: reviewID, now: TestClock.monday, calendar: TestClock.calendar)
        XCTAssertEqual(task.title, "Send pricing brief")
        XCTAssertEqual(task.projectID, Fixtures.projectAID)
        XCTAssertTrue(task.context.isComplete)
        XCTAssertTrue(task.isParked)
        XCTAssertNotNil(task.recallAt)
        let workspace = try fixture.store.loadWorkspace()
        XCTAssertEqual(workspace.sessions(for: task.id).count, 1)
    }

    func testProposeNextFilesANextStepCardForTheTask() throws {
        let fixture = try makeFixture()
        let result = try call(fixture.service, "task.proposeNext", [
            "taskId": fixture.taskA.id.uuidString,
            "summary": "Ask finance first.",
            "nextAction": "Message finance for the numbers",
            "openQuestions": ["Which quarter?"]
        ])
        let reviewID = try XCTUnwrap(UUID(uuidString: try XCTUnwrap(result["reviewId"] as? String)))
        let card = try XCTUnwrap(try fixture.store.loadWorkspace().reviews.first { $0.id == reviewID })
        XCTAssertEqual(card.kind, .nextStep)
        XCTAssertEqual(card.existingTaskID, fixture.taskA.id)

        let updated = try fixture.store.acceptReview(id: reviewID, now: TestClock.monday, calendar: TestClock.calendar)
        XCTAssertEqual(updated.id, fixture.taskA.id)
        XCTAssertEqual(updated.context.nextAction, "Message finance for the numbers")
        XCTAssertEqual(updated.context.openQuestions, ["Which quarter?"])
        XCTAssertEqual(updated.context.situation, "The client asked for a proposal.")
    }

    func testProposeNextNeedsContextForATaskWithNone() throws {
        let fixture = try makeFixture()
        XCTAssertThrowsError(try call(fixture.service, "task.proposeNext", [
            "taskId": fixture.taskPersonal.id.uuidString,
            "summary": "Read it",
            "nextAction": "Open the book"
        ])) { error in
            guard case .missingFields? = error as? ReviewError else { return XCTFail("unexpected \(error)") }
        }
    }

    func testProposeNextIsScoped() throws {
        let fixture = try makeFixture()
        XCTAssertThrowsError(try call(fixture.service, "task.proposeNext", [
            "taskId": fixture.taskB.id.uuidString,
            "summary": "x",
            "nextAction": "y",
            "scope": ["organizationId": Fixtures.companyID.uuidString]
        ])) { error in
            XCTAssertEqual(error as? BridgeFailure, .outsideScope)
        }
    }

    func testAttachSourceAddsOnceAndNeverDuplicates() throws {
        let fixture = try makeFixture()
        let params: [String: Any] = ["taskId": fixture.taskA.id.uuidString, "provider": "teams", "thread": "Budget chat", "quote": "Please check"]
        XCTAssertEqual(try call(fixture.service, "source.attach", params)["attached"] as? Bool, true)
        XCTAssertEqual(try call(fixture.service, "source.attach", params)["attached"] as? Bool, false)
        let task = try XCTUnwrap(try fixture.store.loadWorkspace().tasksByID[fixture.taskA.id])
        XCTAssertEqual(task.context.sources.count, 2)
    }

    func testAttachSourceIsScoped() throws {
        let fixture = try makeFixture()
        XCTAssertThrowsError(try call(fixture.service, "source.attach", [
            "taskId": fixture.taskB.id.uuidString,
            "provider": "paste",
            "scope": ["organizationId": Fixtures.companyID.uuidString]
        ])) { error in
            XCTAssertEqual(error as? BridgeFailure, .outsideScope)
        }
    }

    func testUnknownMethodAndBadParametersAreRefused() throws {
        let fixture = try makeFixture()
        XCTAssertThrowsError(try call(fixture.service, "nope", [:])) { error in
            XCTAssertEqual(error as? BridgeFailure, .unknownMethod("nope"))
        }
        XCTAssertThrowsError(try call(fixture.service, "task.get", [:])) { error in
            guard case .badParameters? = error as? BridgeFailure else { return XCTFail("unexpected \(error)") }
        }
    }

    func testUnacceptedProposalsAreInvisibleToTheScheduler() throws {
        let fixture = try makeFixture()
        var params = completeProposal
        params["projectId"] = Fixtures.projectAID.uuidString
        _ = try call(fixture.service, "task.propose", params)
        let workspace = try fixture.store.loadWorkspace()
        XCTAssertEqual(workspace.tasks.count, 4)
        XCTAssertFalse(workspace.tasks.contains { $0.title == "Send pricing brief" })
    }
}
