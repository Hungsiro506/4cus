import XCTest
@testable import Fourcus

final class WatchBridgeTests: XCTestCase {
    private struct Fixture {
        var store: WorkStore
        var secrets: InMemorySecretStore
        var service: BridgeService
        var mapping: WatchMapping
        var task: WorkTask
    }

    private func makeFixture(tokenProvider: BridgeService.TokenProvider? = nil) throws -> Fixture {
        let store = try Fixtures.seededStore()
        let secrets = InMemorySecretStore()
        let mapping = WatchMapping(provider: .slack, accountLabel: "acme", conversationID: "C1", conversationName: "#sales", organizationID: Fixtures.companyID, projectID: Fixtures.projectAID)
        try store.save(mapping)
        let task = WorkTask(title: "Acme portal task", projectID: Fixtures.projectAID, priority: .p1, context: Fixtures.completeContext())
        try store.save(task)
        let service = BridgeService(store: store, secrets: secrets, now: { TestClock.monday }, calendar: TestClock.calendar, tokenProvider: tokenProvider)
        return Fixture(store: store, secrets: secrets, service: service, mapping: mapping, task: task)
    }

    private func call(_ service: BridgeService, _ method: String, _ params: [String: Any] = [:]) throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: params)
        let result = try service.handle(method: method, params: data)
        return (try JSONSerialization.jsonObject(with: result)) as? [String: Any] ?? [:]
    }

    private func filing(_ fixture: Fixture, id: String = "slack:acme:C1:1", extra: [String: Any] = [:]) -> [String: Any] {
        var params: [String: Any] = [
            "kind": "tagged",
            "provider": "slack",
            "account": "acme",
            "thread": "#sales",
            "mappingId": fixture.mapping.id.uuidString,
            "sourceMessageId": id,
            "quote": "@brian can you send pricing",
            "link": "https://slack.example/p1",
            "time": "2026-11-30T08:15:30.123Z",
            "summary": "Dana wants pricing.",
            "situation": "Launch is Monday.",
            "whyItMatters": "Sales is blocked.",
            "doneWhen": "Brief shared.",
            "nextAction": "Open the draft.",
            "openQuestions": ["Which tier?"],
            "blockingQuestion": "",
            "existingTaskId": "",
            "suggestedTitle": "Send pricing brief",
            "suggestedPriority": 2,
            "suggestedEstimateMinutes": 0
        ]
        for (key, value) in extra { params[key] = value }
        return params
    }

    func testWatchConfigCarriesKeyMappingsAndSlackTokens() throws {
        let fixture = try makeFixture()
        try fixture.secrets.set("gem-key", for: SecretName.gemini)
        try SlackWorkspaces.save(token: "xoxp-1", workspace: "acme", in: fixture.secrets)
        let config = try call(fixture.service, "watch.config")
        XCTAssertEqual(config["paused"] as? Bool, false)
        XCTAssertEqual((config["model"] as? [String: Any])?["apiKey"] as? String, "gem-key")
        XCTAssertEqual((config["model"] as? [String: Any])?["provider"] as? String, "gemini")
        let mappings = config["mappings"] as? [[String: Any]] ?? []
        XCTAssertEqual(mappings.count, 1)
        XCTAssertEqual(mappings.first?["kind"] as? String, "channel")
        XCTAssertEqual(mappings.first?["projectId"] as? String, Fixtures.projectAID.uuidString)
        let slack = config["slackWorkspaces"] as? [[String: Any]] ?? []
        XCTAssertEqual(slack.first?["token"] as? String, "xoxp-1")
    }

    func testWatchConfigWithoutKeyHasEmptyKey() throws {
        let fixture = try makeFixture()
        let config = try call(fixture.service, "watch.config")
        XCTAssertEqual((config["model"] as? [String: Any])?["apiKey"] as? String, "")
    }

    func testFilingTaggedMessageCreatesOpenCardWithSource() throws {
        let fixture = try makeFixture()
        let result = try call(fixture.service, "review.file", filing(fixture))
        XCTAssertEqual(result["duplicate"] as? Bool, false)
        let card = try XCTUnwrap(try fixture.store.loadWorkspace().reviews.first)
        XCTAssertEqual(card.status, .open)
        XCTAssertEqual(card.organizationID, Fixtures.companyID)
        XCTAssertEqual(card.projectID, Fixtures.projectAID)
        XCTAssertEqual(card.suggestedPriority, .p2)
        XCTAssertNil(card.suggestedEstimateMinutes)
        XCTAssertNil(card.blockingQuestion)
        XCTAssertNil(card.existingTaskID)
        XCTAssertEqual(card.context.sources.first?.quote, "@brian can you send pricing")
        XCTAssertEqual(card.context.sources.first?.link, "https://slack.example/p1")
    }

    func testFilingTheSameMessageTwiceIsADuplicate() throws {
        let fixture = try makeFixture()
        _ = try call(fixture.service, "review.file", filing(fixture))
        let again = try call(fixture.service, "review.file", filing(fixture))
        XCTAssertEqual(again["duplicate"] as? Bool, true)
        XCTAssertEqual(try fixture.store.loadWorkspace().reviews.count, 1)
        let seen = try call(fixture.service, "review.seen", ["sourceMessageId": "slack:acme:C1:1"])
        XCTAssertEqual(seen["seen"] as? Bool, true)
    }

    func testIgnoredMessagesAreSeenAndCannotBeFiled() throws {
        let fixture = try makeFixture()
        let before = try call(fixture.service, "review.seen", ["sourceMessageId": "slack:acme:C1:9"])
        XCTAssertEqual(before["seen"] as? Bool, false)
        _ = try call(fixture.service, "ignored.record", ["provider": "slack", "sourceMessageId": "slack:acme:C1:9", "reason": "small talk"])
        let after = try call(fixture.service, "review.seen", ["sourceMessageId": "slack:acme:C1:9"])
        XCTAssertEqual(after["seen"] as? Bool, true)
        let filed = try call(fixture.service, "review.file", filing(fixture, id: "slack:acme:C1:9"))
        XCTAssertEqual(filed["duplicate"] as? Bool, true)
    }

    func testFilingWithMissingContextIsRefused() throws {
        let fixture = try makeFixture()
        XCTAssertThrowsError(try call(fixture.service, "review.file", filing(fixture, extra: ["doneWhen": "  "])))
        XCTAssertTrue(try fixture.store.loadWorkspace().reviews.isEmpty)
    }

    func testBlockingQuestionAndEstimateAreKept() throws {
        let fixture = try makeFixture()
        _ = try call(fixture.service, "review.file", filing(fixture, extra: ["blockingQuestion": "Waiting on legal?", "suggestedEstimateMinutes": 45]))
        let card = try XCTUnwrap(try fixture.store.loadWorkspace().reviews.first)
        XCTAssertEqual(card.blockingQuestion, "Waiting on legal?")
        XCTAssertEqual(card.suggestedEstimateMinutes, 45)
    }

    func testExistingTaskFromAnotherOrganizationIsDropped() throws {
        let fixture = try makeFixture()
        let otherOrg = UUID()
        let otherProject = UUID()
        try fixture.store.save(Organization(id: otherOrg, name: "Globex", sortOrder: 3))
        try fixture.store.save(Project(id: otherProject, organizationID: otherOrg, name: "Secret", sortOrder: 0))
        let foreign = WorkTask(title: "Globex task", projectID: otherProject)
        try fixture.store.save(foreign)
        _ = try call(fixture.service, "review.file", filing(fixture, extra: ["existingTaskId": foreign.id.uuidString]))
        let card = try XCTUnwrap(try fixture.store.loadWorkspace().reviews.first)
        XCTAssertNil(card.existingTaskID)
    }

    func testTaggedCardMayContinueATaskInTheSameOrganization() throws {
        let fixture = try makeFixture()
        _ = try call(fixture.service, "review.file", filing(fixture, extra: ["existingTaskId": fixture.task.id.uuidString]))
        let card = try XCTUnwrap(try fixture.store.loadWorkspace().reviews.first)
        XCTAssertEqual(card.existingTaskID, fixture.task.id)
    }

    func testNextStepCardNeedsATaskAndCarriesNoSource() throws {
        let fixture = try makeFixture()
        let base = filing(fixture, id: "nextstep:\(fixture.task.id.uuidString):2026-11-30", extra: [
            "kind": "nextStep",
            "provider": "planner",
            "organizationId": Fixtures.companyID.uuidString,
            "projectId": Fixtures.projectAID.uuidString,
            "mappingId": ""
        ])
        XCTAssertThrowsError(try call(fixture.service, "review.file", base))
        var valid = base
        valid["existingTaskId"] = fixture.task.id.uuidString
        _ = try call(fixture.service, "review.file", valid)
        let card = try XCTUnwrap(try fixture.store.loadWorkspace().reviews.first)
        XCTAssertEqual(card.kind, .nextStep)
        XCTAssertEqual(card.existingTaskID, fixture.task.id)
        XCTAssertTrue(card.context.sources.isEmpty)
    }

    func testReviewContextByMappingReturnsBriefsAndOnlyThatOrganizationsTasks() throws {
        let fixture = try makeFixture()
        var organization = try XCTUnwrap(try fixture.store.loadWorkspace().organization(Fixtures.companyID))
        organization.brief = "Acme sells portals."
        try fixture.store.save(organization)
        let otherOrg = UUID()
        let otherProject = UUID()
        try fixture.store.save(Organization(id: otherOrg, name: "Globex", sortOrder: 3))
        try fixture.store.save(Project(id: otherProject, organizationID: otherOrg, name: "Secret", sortOrder: 0))
        try fixture.store.save(WorkTask(title: "Globex task", projectID: otherProject))

        let context = try call(fixture.service, "review.context", ["mappingId": fixture.mapping.id.uuidString])
        XCTAssertEqual((context["organization"] as? [String: Any])?["brief"] as? String, "Acme sells portals.")
        XCTAssertNotNil(context["project"])
        let titles = (context["openTasks"] as? [[String: Any]] ?? []).compactMap { $0["title"] as? String }
        XCTAssertEqual(titles, ["Acme portal task"])
    }

    func testReviewContextForUnknownMappingFails() throws {
        let fixture = try makeFixture()
        XCTAssertThrowsError(try call(fixture.service, "review.context", ["mappingId": UUID().uuidString]))
    }

    func testWhatsappAuthRoundTripAndClear() throws {
        let fixture = try makeFixture()
        let empty = try call(fixture.service, "whatsapp.auth.get")
        XCTAssertNil(empty["value"] as? String)
        _ = try call(fixture.service, "whatsapp.auth.set", ["value": "{\"creds\":1}"])
        XCTAssertEqual(try call(fixture.service, "whatsapp.auth.get")["value"] as? String, "{\"creds\":1}")
        _ = try call(fixture.service, "whatsapp.auth.set", ["value": ""])
        XCTAssertNil(fixture.secrets.get(SecretName.whatsappAuth))
    }

    func testNextStepCandidatesPickUrgentUnscheduledWorkAndSkipTasksWithCards() throws {
        let fixture = try makeFixture()
        let calm = WorkTask(title: "Low priority", projectID: Fixtures.projectAID, priority: .p4, context: Fixtures.completeContext())
        try fixture.store.save(calm)

        let first = try call(fixture.service, "nextsteps.candidates", ["limit": 3])
        let candidates = first["candidates"] as? [[String: Any]] ?? []
        XCTAssertEqual(candidates.compactMap { $0["title"] as? String }, ["Acme portal task"])
        XCTAssertTrue((candidates.first?["description"] as? String ?? "").contains("Acme portal task"))
        XCTAssertEqual(candidates.first?["organizationId"] as? String, Fixtures.companyID.uuidString)

        let card = ReviewCard(
            kind: .nextStep, provider: .planner, sourceMessageID: "nextstep:x", organizationID: Fixtures.companyID, projectID: Fixtures.projectAID,
            summary: "s", context: Fixtures.completeContext(), existingTaskID: fixture.task.id, suggestedTitle: "t", createdAt: TestClock.monday
        )
        try fixture.store.insertReview(card)
        let second = try call(fixture.service, "nextsteps.candidates", ["limit": 3])
        XCTAssertTrue((second["candidates"] as? [[String: Any]] ?? []).isEmpty)
    }

    func testNextStepCandidatesAreCappedAtThree() throws {
        let fixture = try makeFixture()
        for index in 0..<6 {
            try fixture.store.save(WorkTask(title: "Urgent \(index)", projectID: Fixtures.projectAID, priority: .p1, context: Fixtures.completeContext()))
        }
        let result = try call(fixture.service, "nextsteps.candidates", ["limit": 10])
        XCTAssertEqual((result["candidates"] as? [[String: Any]] ?? []).count, 3)
    }

    func testTeamsTokenUsesTheProvider() async throws {
        let fixture = try makeFixture(tokenProvider: { account in "token-for-\(account)" })
        let data = try JSONSerialization.data(withJSONObject: ["account": "work"])
        let result = try await fixture.service.handleAsync(method: "teams.token", params: data)
        let object = try JSONSerialization.jsonObject(with: result) as? [String: Any]
        XCTAssertEqual(object?["token"] as? String, "token-for-work")
    }

    func testTeamsTokenWithoutProviderFails() async throws {
        let fixture = try makeFixture()
        let data = try JSONSerialization.data(withJSONObject: ["account": "work"])
        do {
            _ = try await fixture.service.handleAsync(method: "teams.token", params: data)
            XCTFail("Expected a failure")
        } catch {
            XCTAssertTrue(error is BridgeFailure)
        }
    }

    func testTeamsAccountMatchPrefersLabelThenEmailThenTheOnlyAccount() {
        let one = CalendarAccount(vendor: .microsoft, label: "Work", email: "me@corp.com", capabilities: [.calendar, .teams])
        let two = CalendarAccount(vendor: .microsoft, label: "Other", email: "me@other.com", capabilities: [.calendar, .teams])
        let google = CalendarAccount(vendor: .google, label: "Home", email: "me@gmail.com")
        XCTAssertEqual(TeamsAccounts.match("work", in: [one, two, google])?.id, one.id)
        XCTAssertEqual(TeamsAccounts.match("me@other.com", in: [one, two])?.id, two.id)
        XCTAssertEqual(TeamsAccounts.match("anything", in: [one, google])?.id, one.id)
        XCTAssertNil(TeamsAccounts.match("anything", in: [one, two]))
    }

    func testSelectorRanksRecallBeforeUrgentAndSkipsParkedUntilRecall() throws {
        let fixture = try makeFixture()
        var parked = WorkTask(title: "Waiting on legal", projectID: Fixtures.projectAID, priority: .p3, context: Fixtures.completeContext())
        try parked.park(reason: "Waiting on legal", recallAt: TestClock.monday.addingTimeInterval(-3600), now: TestClock.monday.addingTimeInterval(-86_400))
        try fixture.store.save(parked)
        let picked = NextStepSelector.candidates(workspace: try fixture.store.loadWorkspace(), now: TestClock.monday, calendar: TestClock.calendar)
        XCTAssertEqual(picked.map(\.title), ["Waiting on legal", "Acme portal task"])
    }
}
