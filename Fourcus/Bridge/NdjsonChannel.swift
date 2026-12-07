import Foundation

/** Failure on the helper channel. */
enum ChannelError: Error, Equatable, LocalizedError {
    case closed
    case timedOut(String)
    case remote(String)

    var errorDescription: String? {
        switch self {
        case .closed: return "The helper connection is closed"
        case .timedOut(let method): return "The helper did not answer \(method) in time"
        case .remote(let message): return message
        }
    }
}

/**
 One end of a newline-delimited JSON channel to the helper.
 Both ends may send requests, responses, and notifications, one JSON object per line.
 */
final class NdjsonChannel: @unchecked Sendable {
    typealias RequestHandler = @Sendable (String, Data) async throws -> Data
    typealias NotificationHandler = @Sendable (String, Data) -> Void

    private let reader: FileHandle
    private let writer: FileHandle
    private let timeout: TimeInterval
    private let lock = NSLock()
    private var pending: [Int: CheckedContinuation<Data, Error>] = [:]
    private var nextID = 1
    private var buffer = Data()
    private var closed = false
    private var requestHandler: RequestHandler?
    private var notificationHandler: NotificationHandler?
    private var closeHandler: (@Sendable () -> Void)?

    init(reader: FileHandle, writer: FileHandle, timeout: TimeInterval = 30) {
        self.reader = reader
        self.writer = writer
        self.timeout = timeout
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
    }

    /** Sets what answers requests and receives notifications. Call before `start`. */
    func configure(onRequest: RequestHandler?, onNotification: NotificationHandler?, onClose: (@Sendable () -> Void)? = nil) {
        lock.lock()
        requestHandler = onRequest
        notificationHandler = onNotification
        closeHandler = onClose
        lock.unlock()
    }

    /** Begins reading lines. */
    func start() {
        reader.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self else { return }
            if data.isEmpty {
                handle.readabilityHandler = nil
                self.close()
            } else {
                self.consume(data)
            }
        }
    }

    /** Sends a request and waits for the response, for `timeout` seconds or the channel default. */
    func request(_ method: String, params: Data = Data("{}".utf8), timeout limit: TimeInterval? = nil) async throws -> Data {
        let id: Int = try lockedNextID()
        return try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if closed {
                lock.unlock()
                continuation.resume(throwing: ChannelError.closed)
                return
            }
            pending[id] = continuation
            lock.unlock()
            send(["id": id, "method": method, "params": Self.object(params)])
            let seconds = limit ?? timeout
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                self?.fail(id: id, with: ChannelError.timedOut(method))
            }
        }
    }

    /** Sends a message that expects no response. */
    func notify(_ method: String, params: Data = Data("{}".utf8)) {
        send(["method": method, "params": Self.object(params)])
    }

    /** Fails every waiting request and stops reading. */
    func close() {
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        closed = true
        let waiting = pending
        pending = [:]
        let handler = closeHandler
        lock.unlock()
        reader.readabilityHandler = nil
        try? writer.close()
        for continuation in waiting.values { continuation.resume(throwing: ChannelError.closed) }
        handler?()
    }

    private func lockedNextID() throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        if closed { throw ChannelError.closed }
        let id = nextID
        nextID += 1
        return id
    }

    private func fail(id: Int, with error: Error) {
        lock.lock()
        let continuation = pending.removeValue(forKey: id)
        lock.unlock()
        continuation?.resume(throwing: error)
    }

    private static func object(_ data: Data) -> Any {
        (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) ?? [String: Any]()
    }

    private static func data(_ object: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed])) ?? Data("null".utf8)
    }

    private func send(_ message: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(message) else { return }
        guard var line = try? JSONSerialization.data(withJSONObject: message, options: [.sortedKeys]) else { return }
        line.append(0x0A)
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        do {
            try writer.write(contentsOf: line)
            lock.unlock()
        } catch {
            lock.unlock()
            close()
        }
    }

    private func consume(_ data: Data) {
        var lines: [Data] = []
        lock.lock()
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            lines.append(buffer.subdata(in: buffer.startIndex..<newline))
            buffer.removeSubrange(buffer.startIndex...newline)
        }
        lock.unlock()
        for line in lines where !line.isEmpty { receive(line) }
    }

    private func receive(_ line: Data) {
        guard let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return }
        let id = message["id"] as? Int
        let method = message["method"] as? String

        if method == nil, let id {
            lock.lock()
            let continuation = pending.removeValue(forKey: id)
            lock.unlock()
            if let error = message["error"] as? [String: Any] {
                continuation?.resume(throwing: ChannelError.remote(error["message"] as? String ?? "Request failed"))
            } else {
                continuation?.resume(returning: Self.data(message["result"] ?? NSNull()))
            }
            return
        }

        guard let method else { return }
        let params = Self.data(message["params"] ?? [String: Any]())
        lock.lock()
        let requestHandler = requestHandler
        let notificationHandler = notificationHandler
        lock.unlock()

        if let id {
            Task { [weak self] in
                guard let self else { return }
                guard let requestHandler else {
                    self.send(["id": id, "error": ["message": "Unknown method \(method)"]])
                    return
                }
                do {
                    let result = try await requestHandler(method, params)
                    self.send(["id": id, "result": Self.object(result)])
                } catch {
                    self.send(["id": id, "error": ["message": error.localizedDescription]])
                }
            }
        } else {
            notificationHandler?(method, params)
        }
    }
}
