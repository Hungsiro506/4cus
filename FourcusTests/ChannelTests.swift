import XCTest
@testable import Fourcus

final class ChannelTests: XCTestCase {
    private func makePair(timeout: TimeInterval = 5) -> (NdjsonChannel, NdjsonChannel) {
        let aToB = Pipe()
        let bToA = Pipe()
        let a = NdjsonChannel(reader: bToA.fileHandleForReading, writer: aToB.fileHandleForWriting, timeout: timeout)
        let b = NdjsonChannel(reader: aToB.fileHandleForReading, writer: bToA.fileHandleForWriting, timeout: timeout)
        return (a, b)
    }

    private func json(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    func testRequestAndResponseRoundTrip() async throws {
        let (a, b) = makePair()
        a.configure(onRequest: { method, params in
            XCTAssertEqual(method, "echo")
            return params
        }, onNotification: nil)
        a.start()
        b.start()
        let result = try await b.request("echo", params: Data(#"{"x":1}"#.utf8))
        XCTAssertEqual(json(result)["x"] as? Int, 1)
    }

    func testRemoteFailureSurfacesTheMessage() async throws {
        let (a, b) = makePair()
        a.configure(onRequest: { _, _ in throw BridgeFailure.outsideScope }, onNotification: nil)
        a.start()
        b.start()
        do {
            _ = try await b.request("anything")
            XCTFail("expected a failure")
        } catch let error as ChannelError {
            XCTAssertEqual(error, .remote(BridgeFailure.outsideScope.localizedDescription))
        }
    }

    func testNotificationsArriveWithoutAResponse() async throws {
        let (a, b) = makePair()
        let received = expectation(description: "notification")
        a.configure(onRequest: nil, onNotification: { method, params in
            XCTAssertEqual(method, "event")
            XCTAssertEqual((try? JSONSerialization.jsonObject(with: params) as? [String: Any])?["k"] as? String, "v")
            received.fulfill()
        })
        a.start()
        b.start()
        b.notify("event", params: Data(#"{"k":"v"}"#.utf8))
        await fulfillment(of: [received], timeout: 5)
    }

    func testRequestWithoutAHandlerIsAnswered() async throws {
        let (a, b) = makePair()
        a.start()
        b.start()
        do {
            _ = try await b.request("missing")
            XCTFail("expected a failure")
        } catch let error as ChannelError {
            guard case .remote(let message) = error else { return XCTFail("unexpected \(error)") }
            XCTAssertTrue(message.contains("missing"))
        }
    }

    func testUnansweredRequestTimesOut() async throws {
        let (a, b) = makePair(timeout: 0.1)
        a.configure(onRequest: { _, _ in
            try await Task.sleep(for: .seconds(2))
            return Data("null".utf8)
        }, onNotification: nil)
        a.start()
        b.start()
        do {
            _ = try await b.request("slow")
            XCTFail("expected a timeout")
        } catch let error as ChannelError {
            XCTAssertEqual(error, .timedOut("slow"))
        }
    }

    func testClosingFailsWaitingAndLaterRequests() async throws {
        let (a, b) = makePair()
        a.configure(onRequest: { _, _ in
            try await Task.sleep(for: .seconds(2))
            return Data("null".utf8)
        }, onNotification: nil)
        a.start()
        b.start()
        let waiting = Task { try await b.request("slow") }
        try await Task.sleep(for: .milliseconds(100))
        b.close()
        do {
            _ = try await waiting.value
            XCTFail("expected a failure")
        } catch let error as ChannelError {
            XCTAssertEqual(error, .closed)
        }
        do {
            _ = try await b.request("again")
            XCTFail("expected a failure")
        } catch let error as ChannelError {
            XCTAssertEqual(error, .closed)
        }
    }

    func testBridgeServiceAnswersOverTheChannel() async throws {
        let store = try Fixtures.seededStore()
        try store.save(WorkTask(title: "Over the wire", projectID: Fixtures.projectAID))
        let service = BridgeService(store: store)
        let (a, b) = makePair()
        a.configure(onRequest: { method, params in try service.handle(method: method, params: params) }, onNotification: nil)
        a.start()
        b.start()
        let data = try await b.request("work.list", params: Data("{}".utf8))
        let tasks = json(data)["tasks"] as? [[String: Any]] ?? []
        XCTAssertEqual(tasks.first?["title"] as? String, "Over the wire")
    }
}
