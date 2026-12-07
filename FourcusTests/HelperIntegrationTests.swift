import XCTest
@testable import Fourcus

final class HelperIntegrationTests: XCTestCase {
    private func launchPlan(tokenFile: URL, file: StaticString = #filePath) throws -> HelperLaunch {
        var settings = AppSettings()
        settings.agentDirectory = URL(fileURLWithPath: "\(file)").deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("agent").path
        guard let directory = HelperLocator.agentDirectory(settings: settings, bundle: Bundle(for: Self.self)) else {
            throw XCTSkip("The helper folder was not found")
        }
        let script = HelperLocator.script(in: directory)
        guard FileManager.default.fileExists(atPath: script.path) else { throw XCTSkip("The helper is not built") }
        guard let node = HelperLocator.node(settings: settings) else { throw XCTSkip("Node was not found") }
        return HelperLaunch(node: node, script: script, tokenFile: tokenFile, claude: nil)
    }

    private struct Endpoint {
        var url: URL
        var token: String
    }

    private func readEndpoint(_ file: URL) throws -> Endpoint {
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: String])
        return Endpoint(url: try XCTUnwrap(URL(string: try XCTUnwrap(object["url"]))), token: try XCTUnwrap(object["token"]))
    }

    private func callTool(_ endpoint: Endpoint, name: String, arguments: [String: Any], organization: UUID?) async throws -> (isError: Bool, text: String) {
        var request = URLRequest(url: endpoint.url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "accept")
        request.setValue("Bearer \(endpoint.token)", forHTTPHeaderField: "authorization")
        if let organization { request.setValue(organization.uuidString, forHTTPHeaderField: "x-fourcus-organization") }
        let body: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": arguments]]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, _) = try await URLSession.shared.data(for: request)
        let envelope = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let result = try XCTUnwrap(envelope["result"] as? [String: Any])
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        return (result["isError"] as? Bool ?? false, content.first?["text"] as? String ?? "")
    }

    func testRealHelperServesMcpToolsFromTheStore() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("helper-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let tokenFile = directory.appendingPathComponent("helper.json")
        let launch = try launchPlan(tokenFile: tokenFile)

        let store = try Fixtures.seededStore()
        let otherCompany = UUID()
        let otherProject = UUID()
        try store.save(Organization(id: otherCompany, name: "Globex", sortOrder: 2))
        try store.save(Project(id: otherProject, organizationID: otherCompany, name: "Secret", sortOrder: 0))
        try store.save(WorkTask(title: "Acme portal task", projectID: Fixtures.projectAID))
        try store.save(WorkTask(title: "Globex secret task", projectID: otherProject))

        let helper = HelperProcess(service: BridgeService(store: store), onNotification: { _, _ in }, onExit: { _ in })
        try await helper.start(launch)
        defer { helper.stop() }

        let attributes = try FileManager.default.attributesOfItem(atPath: tokenFile.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let endpoint = try readEndpoint(tokenFile)
        XCTAssertEqual(endpoint.url.host, "127.0.0.1")

        let scoped = try await callTool(endpoint, name: "list_work", arguments: [:], organization: Fixtures.companyID)
        XCTAssertFalse(scoped.isError)
        XCTAssertTrue(scoped.text.contains("Acme portal task"))
        XCTAssertFalse(scoped.text.contains("Globex"))

        let unscoped = try await callTool(endpoint, name: "list_work", arguments: [:], organization: nil)
        XCTAssertTrue(unscoped.text.contains("Globex secret task"))

        let incomplete = try await callTool(endpoint, name: "propose_task", arguments: ["title": "T", "summary": "S"], organization: nil)
        XCTAssertTrue(incomplete.isError)
        XCTAssertTrue(try store.loadWorkspace().reviews.isEmpty)

        let proposal: [String: Any] = [
            "title": "Send pricing brief",
            "summary": "Dana needs pricing by Friday.",
            "situation": "Launch is Monday.",
            "whyItMatters": "Sales needs it.",
            "doneWhen": "Brief shared.",
            "nextAction": "Open the draft."
        ]
        let filed = try await callTool(endpoint, name: "propose_task", arguments: proposal, organization: Fixtures.companyID)
        XCTAssertFalse(filed.isError, filed.text)
        let workspace = try store.loadWorkspace()
        XCTAssertEqual(workspace.reviews.count, 1)
        XCTAssertEqual(workspace.reviews.first?.status, .open)
        XCTAssertEqual(workspace.reviews.first?.organizationID, Fixtures.companyID)
        XCTAssertFalse(workspace.tasks.contains { $0.title == "Send pricing brief" })

        let outside = try await callTool(endpoint, name: "get_task", arguments: ["taskId": try XCTUnwrap(workspace.tasks.first { $0.title == "Globex secret task" }).id.uuidString], organization: Fixtures.companyID)
        XCTAssertTrue(outside.isError)

        let stopped = try await helper.request("session.stop", ["taskId": UUID().uuidString])
        XCTAssertTrue(String(decoding: stopped, as: UTF8.self).contains("false"))
    }

    func testHelperRefusesMcpCallsWithoutTheToken() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("helper-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let tokenFile = directory.appendingPathComponent("helper.json")
        let launch = try launchPlan(tokenFile: tokenFile)

        let helper = HelperProcess(service: BridgeService(store: try Fixtures.seededStore()), onNotification: { _, _ in }, onExit: { _ in })
        try await helper.start(launch)
        defer { helper.stop() }

        let endpoint = try readEndpoint(tokenFile)
        var request = URLRequest(url: endpoint.url)
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 401)
    }

    func testHelperStartIsIdempotentAndStops() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("helper-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let launch = try launchPlan(tokenFile: directory.appendingPathComponent("helper.json"))
        let helper = HelperProcess(service: BridgeService(store: try Fixtures.seededStore()), onNotification: { _, _ in }, onExit: { _ in })
        try await helper.start(launch)
        try await helper.start(launch)
        XCTAssertTrue(helper.isRunning)
        helper.stop()
        for _ in 0..<100 where helper.isRunning { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(helper.isRunning)
    }
    func testHelperPullsWatchConfigAndDropsReviewsWithoutAKey() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("helper-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let launch = try launchPlan(tokenFile: directory.appendingPathComponent("helper.json"))

        let store = try Fixtures.seededStore()
        try store.save(WatchMapping(provider: .slack, accountLabel: "acme", conversationID: "C1", conversationName: "#sales", organizationID: Fixtures.companyID, enabled: false))
        let helper = HelperProcess(service: BridgeService(store: store, secrets: InMemorySecretStore()), onNotification: { _, _ in }, onExit: { _ in })
        try await helper.start(launch)
        defer { helper.stop() }

        let refreshed = try await helper.request("watch.refresh", [String: String]())
        let statuses = try XCTUnwrap((try JSONSerialization.jsonObject(with: refreshed) as? [String: Any])?["statuses"] as? [[String: Any]])
        XCTAssertEqual(Set(statuses.compactMap { $0["name"] as? String }), ["slack", "teams", "whatsapp"])

        let pasted = try await helper.request("review.paste", ["organizationId": Fixtures.companyID.uuidString, "text": "Dana: can you send pricing?"])
        XCTAssertEqual((try JSONSerialization.jsonObject(with: pasted) as? [String: Any])?["outcome"] as? String, "dropped")
        XCTAssertTrue(try store.loadWorkspace().reviews.isEmpty)
    }
    func testConcurrentStartsLaunchOneProcess() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("helper-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let launch = try launchPlan(tokenFile: directory.appendingPathComponent("helper.json"))
        let helper = HelperProcess(service: BridgeService(store: try Fixtures.seededStore()), onNotification: { _, _ in }, onExit: { _ in })

        async let first: Void = helper.start(launch)
        async let second: Void = helper.start(launch)
        async let third: Void = helper.start(launch)
        _ = try await (first, second, third)
        XCTAssertEqual(helper.launchCount, 1)
        XCTAssertTrue(helper.isRunning)

        helper.stop()
        for _ in 0..<150 where helper.isRunning { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(helper.isRunning)
    }

    func testStoppingClosesTheHelperGracefullyAndItCanStartAgain() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("helper-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let launch = try launchPlan(tokenFile: directory.appendingPathComponent("helper.json"))
        let helper = HelperProcess(service: BridgeService(store: try Fixtures.seededStore()), onNotification: { _, _ in }, onExit: { _ in })
        try await helper.start(launch)
        helper.stop()
        for _ in 0..<150 where helper.isRunning { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(helper.isRunning)
        try await helper.start(launch)
        XCTAssertTrue(helper.isRunning)
        XCTAssertEqual(helper.launchCount, 2)
        helper.stop()
    }
}
