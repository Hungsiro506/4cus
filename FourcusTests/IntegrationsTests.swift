import XCTest
@testable import Fourcus

final class IntegrationChecklistTests: XCTestCase {
    private func mapping(_ provider: SourceProvider = .slack, enabled: Bool = true) -> WatchMapping {
        WatchMapping(provider: provider, accountLabel: "acme", conversationID: "C1", conversationName: "#sales", organizationID: Fixtures.companyID, enabled: enabled)
    }

    private func ready() -> IntegrationInputs {
        var inputs = IntegrationInputs()
        inputs.hasModelKey = true
        inputs.helperProblem = nil
        inputs.slackWorkspaces = ["acme"]
        inputs.mappings = [mapping()]
        return inputs
    }

    func testAFreshInstallShowsEveryStepAsTodoAndSaysNotSetUp() {
        var inputs = IntegrationInputs()
        inputs.helperProblem = "The helper is not built."
        let steps = IntegrationChecklist.steps(inputs)
        XCTAssertEqual(steps.map(\.id), ["key", "helper", "service", "conversations", "listening"])
        XCTAssertTrue(steps.allSatisfy { $0.state == .todo })
        XCTAssertEqual(IntegrationChecklist.summary(inputs), "Integrations not set up")
        XCTAssertEqual(steps[1].detail, "The helper is not built.")
        XCTAssertEqual(steps[0].action, .openSettings(.watch))
        XCTAssertEqual(steps[3].action, .openSettings(.conversations))
    }

    func testAReadyWorkspaceListensOnceAConnectorRuns() {
        var inputs = ready()
        XCTAssertEqual(IntegrationChecklist.summary(inputs), "Starting listeners")
        inputs.statuses = [ConnectorStatus(name: "slack", state: "running")]
        XCTAssertEqual(IntegrationChecklist.summary(inputs), "Listening to 1 conversation")
        let steps = IntegrationChecklist.steps(inputs)
        XCTAssertTrue(steps.allSatisfy { $0.state == .done })
    }

    func testDisabledConversationsDoNotCount() {
        var inputs = ready()
        inputs.mappings = [mapping(enabled: false)]
        XCTAssertEqual(IntegrationChecklist.enabledConversations(inputs), 0)
        XCTAssertFalse(IntegrationChecklist.isReady(inputs))
        XCTAssertEqual(IntegrationChecklist.summary(inputs), "Integrations need setup")
    }

    func testPausedListenersOfferAResumeButton() {
        var inputs = ready()
        inputs.paused = true
        let listening = IntegrationChecklist.steps(inputs).last
        XCTAssertEqual(listening?.state, .attention)
        XCTAssertEqual(listening?.action, .resumeListeners)
        XCTAssertEqual(IntegrationChecklist.summary(inputs), "Listeners paused")
    }

    func testAConnectorProblemSurfacesItsDetail() {
        var inputs = ready()
        inputs.statuses = [ConnectorStatus(name: "slack", state: "error", detail: "invalid_auth")]
        XCTAssertEqual(IntegrationChecklist.summary(inputs), "Slack needs attention")
        let listening = IntegrationChecklist.steps(inputs).last
        XCTAssertEqual(listening?.state, .attention)
        XCTAssertEqual(listening?.detail, "Slack: invalid_auth")
    }

    func testConnectedServicesCoverSlackTeamsAndALinkedWhatsApp() {
        var inputs = IntegrationInputs()
        inputs.slackWorkspaces = ["acme"]
        inputs.teamsAccounts = ["work"]
        inputs.statuses = [ConnectorStatus(name: "whatsapp", state: "running")]
        XCTAssertEqual(IntegrationChecklist.connectedServices(inputs), [.slack, .teams, .whatsapp])
        inputs.statuses = [ConnectorStatus(name: "whatsapp", state: "needs-login")]
        XCTAssertEqual(IntegrationChecklist.connectedServices(inputs), [.slack, .teams])
    }

    func testTheEmptyReviewListExplainsWhatToDoNext() {
        var inputs = IntegrationInputs()
        XCTAssertTrue(IntegrationChecklist.reviewHint(inputs).contains("g n"))
        XCTAssertTrue(IntegrationChecklist.reviewHint(inputs).contains("pasted thread"))
        inputs = ready()
        XCTAssertTrue(IntegrationChecklist.reviewHint(inputs).contains("tags you"))
        inputs.helperProblem = "not built"
        XCTAssertTrue(IntegrationChecklist.reviewHint(inputs).contains("Setup is not finished"))
        inputs.paused = true
        XCTAssertTrue(IntegrationChecklist.reviewHint(inputs).contains("paused"))
    }
}

final class SlackSetupTests: XCTestCase {
    func testTheManifestRequestsExactlyTheDocumentedUserScopes() throws {
        let data = Data(SlackSetup.manifestJSON().utf8)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let oauth = try XCTUnwrap(object["oauth_config"] as? [String: Any])
        let scopes = try XCTUnwrap(oauth["scopes"] as? [String: Any])
        XCTAssertEqual(scopes["user"] as? [String], SlackSetup.scopes)
        XCTAssertNil(scopes["bot"])
        let display = try XCTUnwrap(object["display_information"] as? [String: Any])
        XCTAssertEqual(display["name"] as? String, "4cus")
        XCTAssertTrue(SlackSetup.scopes.allSatisfy { !$0.contains("write") && !$0.hasPrefix("chat:") })
    }

    func testTokenProblemsAreSpecific() {
        XCTAssertNotNil(SlackSetup.tokenProblem(""))
        XCTAssertTrue(SlackSetup.tokenProblem("xoxb-123")?.contains("bot token") == true)
        XCTAssertNotNil(SlackSetup.tokenProblem("hello"))
        XCTAssertNil(SlackSetup.tokenProblem("  xoxp-123-abc  "))
    }

    func testScopeListIsCommaSeparated() {
        XCTAssertEqual(SlackSetup.scopeList.split(separator: ",").count, SlackSetup.scopes.count)
    }
}

final class AiVisibilityTests: XCTestCase {
    func testAnAcceptedCardMarksItsTaskWithTheProvider() {
        var task = WorkTask(title: "Send proposal", projectID: Fixtures.projectAID)
        var card = Fixtures.card()
        card.status = .accepted
        card.resultTaskID = task.id
        var workspace = Workspace()
        workspace.tasks = [task]
        workspace.reviews = [card]
        XCTAssertEqual(workspace.origin(of: task), .slack)
        XCTAssertEqual(SourceProvider.slack.displayName, "Slack")

        workspace.reviews = []
        XCTAssertNil(workspace.origin(of: task))
        task.context.sources = [SourceRef(provider: .teams)]
        XCTAssertEqual(workspace.origin(of: task), .teams)
    }

    func testReviewScreenListsCardsThenIgnoredMessages() {
        var workspace = Workspace()
        workspace.reviews = [Fixtures.card()]
        workspace.ignored = [IgnoredMessage(sourceMessageID: "slack:acme:C1:9.0", provider: .slack, reason: "greeting", createdAt: TestClock.monday)]
        let sections = QueueRows.sections(for: .review, workspace: workspace, now: TestClock.monday, calendar: TestClock.calendar)
        XCTAssertEqual(sections.map(\.id), ["review", "ignored"])
        XCTAssertEqual(sections[0].rows.count, 1)
        XCTAssertEqual(sections[1].rows.first?.ignoredID, "slack:acme:C1:9.0")
        XCTAssertNil(sections[1].rows.first?.taskID)
        XCTAssertNil(sections[1].rows.first?.reviewID)
    }

    func testIgnoredMessagesAreHiddenUnderAProjectScope() {
        var workspace = Workspace()
        workspace.projects = [Project(id: Fixtures.projectAID, organizationID: Fixtures.companyID, name: "Portal")]
        workspace.ignored = [IgnoredMessage(sourceMessageID: "x", provider: .slack, reason: "", createdAt: TestClock.monday)]
        let scoped = QueueRows.sections(for: .review, workspace: workspace, now: TestClock.monday, calendar: TestClock.calendar, scope: .project(Fixtures.projectAID))
        XCTAssertTrue(scoped[1].rows.isEmpty)
    }

    func testIntegrationsIsNotAQueueScreenAndHasNoRows() {
        XCTAssertFalse(Screen.integrations.isQueueList)
        XCTAssertTrue(Screen.review.isQueueList)
        XCTAssertTrue(QueueRows.sections(for: .integrations, workspace: Workspace(), now: TestClock.monday, calendar: TestClock.calendar).isEmpty)
    }

    func testKeysReachReviewAndIntegrations() {
        var resolver = KeyResolver()
        let now = TestClock.monday
        XCTAssertNil(resolver.resolve("g", at: now))
        XCTAssertEqual(resolver.resolve("r", at: now), .go(.review))
        XCTAssertNil(resolver.resolve("g", at: now))
        XCTAssertEqual(resolver.resolve("n", at: now), .go(.integrations))
    }

    func testTheStoreLoadsRecentIgnoredMessagesNewestFirst() throws {
        let store = try Fixtures.seededStore()
        try store.recordIgnored(provider: .slack, sourceMessageID: "old", reason: "chatter", now: TestClock.monday)
        try store.recordIgnored(provider: .teams, sourceMessageID: "new", reason: "thanks", now: TestClock.monday.addingTimeInterval(60))
        let workspace = try store.loadWorkspace()
        XCTAssertEqual(workspace.ignored.map(\.sourceMessageID), ["new", "old"])
    }
}

@MainActor
final class IntegrationsModelTests: XCTestCase {
    private func makeModel() async throws -> (model: AppModel, store: WorkStore, secrets: InMemorySecretStore) {
        let store = try Fixtures.seededStore()
        let secrets = InMemorySecretStore()
        let model = AppModel(store: store, secrets: secrets)
        model.calendar = TestClock.calendar
        try await waitFor { model.workspace.project(Fixtures.projectAID) != nil }
        return (model, store, secrets)
    }

    private func waitFor(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("condition not met in time")
    }

    private let conversation = DiscoveredConversation(id: "C1", name: "#sales", kind: .channel)

    func testListenAddsOneEnabledMappingAndNeverDuplicatesIt() async throws {
        let (model, _, _) = try await makeModel()
        try model.listen(to: conversation, provider: .slack, account: "acme", organizationID: Fixtures.companyID, projectID: Fixtures.projectAID)
        try await waitFor { model.workspace.mappings.count == 1 }
        let mapping = try XCTUnwrap(model.workspace.mappings.first)
        XCTAssertTrue(mapping.enabled)
        XCTAssertEqual(mapping.projectID, Fixtures.projectAID)
        XCTAssertEqual(mapping.conversationKind, .channel)
        XCTAssertTrue(model.isListening(provider: .slack, account: "acme", conversationID: "C1"))

        try model.listen(to: conversation, provider: .slack, account: "acme", organizationID: Fixtures.companyID, projectID: nil)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.workspace.mappings.count, 1)
        XCTAssertEqual(model.workspace.mappings.first?.projectID, Fixtures.projectAID, "listening again keeps the existing destination")
    }

    func testStopThenListenReEnablesTheSameEntry() async throws {
        let (model, _, _) = try await makeModel()
        try model.listen(to: conversation, provider: .slack, account: "acme", organizationID: Fixtures.companyID, projectID: nil)
        try await waitFor { model.workspace.mappings.count == 1 }
        try model.stopListening(provider: .slack, account: "acme", conversationID: "C1")
        try await waitFor { model.workspace.mappings.first?.enabled == false }
        XCTAssertFalse(model.isListening(provider: .slack, account: "acme", conversationID: "C1"))

        try model.listen(to: conversation, provider: .slack, account: "acme", organizationID: Fixtures.companyID, projectID: nil)
        try await waitFor { model.workspace.mappings.first?.enabled == true }
        XCTAssertEqual(model.workspace.mappings.count, 1)
    }

    func testRefreshReadsKeysAndSlackWorkspacesIntoTheChecklist() async throws {
        let (model, _, secrets) = try await makeModel()
        XCTAssertFalse(model.integrationEnvironment.hasModelKey)
        try secrets.set("key", for: SecretName.gemini)
        try SlackWorkspaces.save(token: "xoxp-1", workspace: "acme", in: secrets)
        model.refreshIntegrationEnvironment()
        XCTAssertTrue(model.integrationEnvironment.hasModelKey)
        XCTAssertEqual(model.integrationInputs.slackWorkspaces, ["acme"])
        XCTAssertTrue(model.integrationInputs.hasModelKey)
    }

    func testAskClaudeNeedsATaskAndExplainsWhenNoneIsSelected() async throws {
        let (model, _, _) = try await makeModel()
        model.selectedRowID = nil
        XCTAssertFalse(AppCommand.askClaude.isAvailable(in: model))
        model.run(.askClaude)
        XCTAssertEqual(model.notice, "Select a task first, then ask Claude")
        XCTAssertNil(model.sessionTaskID)
    }

    func testNewCommandsNavigateToTheirScreens() async throws {
        let (model, _, _) = try await makeModel()
        model.run(.goIntegrations)
        XCTAssertEqual(model.screen, .integrations)
        model.run(.goReview)
        XCTAssertEqual(model.screen, .review)
        model.run(.setUpSlack)
        XCTAssertEqual(model.screen, .integrations)
        XCTAssertTrue(AppCommand.matches("slack", in: model).contains(.setUpSlack))
        XCTAssertTrue(AppCommand.matches("claude", in: model).contains(.goIntegrations))
    }

    func testIntegrationActionsResumeListeners() async throws {
        let (model, _, _) = try await makeModel()
        model.setListenersPaused(true)
        try await waitFor { model.workspace.settings.listenersPaused }
        model.runIntegration(.resumeListeners)
        try await waitFor { !model.workspace.settings.listenersPaused }
    }
}
