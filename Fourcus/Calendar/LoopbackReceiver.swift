import Foundation
import Network

/** Listens on the loopback interface for the single redirect that ends browser sign-in. */
final class LoopbackReceiver: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "dev.fourcus.loopback")
    private let callbacks: AsyncThrowingStream<[String: String], Error>
    private let callbackContinuation: AsyncThrowingStream<[String: String], Error>.Continuation
    private let ports: AsyncStream<UInt16>
    private let portContinuation: AsyncStream<UInt16>.Continuation

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters, on: .any)

        var callbackContinuation: AsyncThrowingStream<[String: String], Error>.Continuation!
        callbacks = AsyncThrowingStream { callbackContinuation = $0 }
        self.callbackContinuation = callbackContinuation

        var portContinuation: AsyncStream<UInt16>.Continuation!
        ports = AsyncStream { portContinuation = $0 }
        self.portContinuation = portContinuation
    }

    /** Starts listening and returns the port the browser will be sent back to. */
    func start() async throws -> UInt16 {
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                if let port = self.listener.port?.rawValue {
                    self.portContinuation.yield(port)
                }
            case .failed(let error):
                self.callbackContinuation.finish(throwing: error)
                self.portContinuation.finish()
            case .setup, .waiting, .cancelled:
                break
            @unknown default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection)
        }
        listener.start(queue: queue)
        for await port in ports {
            return port
        }
        throw CalendarError.authorizationDenied("could not open a local port")
    }

    /** Waits for the redirect and returns its query parameters. */
    func waitForCallback(timeout: Duration) async throws -> [String: String] {
        try await withThrowingTaskGroup(of: [String: String].self) { group in
            group.addTask { [callbacks] in
                for try await parameters in callbacks {
                    return parameters
                }
                throw CalendarError.authorizationDenied("sign-in was cancelled")
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw CalendarError.timeout
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CalendarError.timeout }
            return first
        }
    }

    /** Stops listening. */
    func stop() {
        listener.cancel()
        callbackContinuation.finish()
        portContinuation.finish()
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, _, _ in
            guard let self, let data, let request = String(data: data, encoding: .utf8) else {
                connection.cancel()
                return
            }
            let parameters = Self.parameters(fromRequest: request)
            let accepted = parameters["code"] != nil || parameters["error"] != nil
            let body = accepted
                ? "<html><body style=\"font-family:-apple-system\"><h3>4cus is connected</h3><p>You can close this tab.</p></body></html>"
                : "<html><body>Not found</body></html>"
            let head = "HTTP/1.1 \(accepted ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\nConnection: close\r\nContent-Length: \(body.utf8.count)\r\n\r\n"
            connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in
                connection.cancel()
            })
            if accepted {
                self.callbackContinuation.yield(parameters)
                self.callbackContinuation.finish()
            }
        }
    }

    /** Pulls the query parameters out of the request line of a raw HTTP request. */
    static func parameters(fromRequest request: String) -> [String: String] {
        guard let line = request.split(separator: "\r\n").first ?? request.split(separator: "\n").first else { return [:] }
        let parts = line.split(separator: " ")
        guard parts.count >= 2, let components = URLComponents(string: "http://localhost" + parts[1]) else { return [:] }
        var result: [String: String] = [:]
        for item in components.queryItems ?? [] {
            result[item.name] = item.value ?? ""
        }
        return result
    }
}
