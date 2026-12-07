import Foundation

/** What the helper needs to start. */
struct HelperLaunch: Equatable {
    var node: URL
    var script: URL
    var tokenFile: URL
    var claude: URL?

    var arguments: [String] {
        var values = [script.path, "--token-file", tokenFile.path]
        if let claude { values += ["--claude", claude.path] }
        return values
    }
}

/** Runs the TypeScript helper as a child process and speaks to it over its standard streams. */
final class HelperProcess: @unchecked Sendable {
    private let service: BridgeService
    private let onNotification: @Sendable (String, Data) -> Void
    private let onExit: @Sendable (String) -> Void
    private let lock = NSLock()
    private var process: Process?
    private var channel: NdjsonChannel?
    private var errorTail = ""
    private var starting: Task<Void, Error>?
    private var launches = 0

    /** How many helper processes this object has launched. */
    var launchCount: Int { lock.withLock { launches } }

    init(
        service: BridgeService,
        onNotification: @escaping @Sendable (String, Data) -> Void,
        onExit: @escaping @Sendable (String) -> Void
    ) {
        self.service = service
        self.onNotification = onNotification
        self.onExit = onExit
    }

    var isRunning: Bool {
        lock.withLock { process?.isRunning ?? false }
    }

    /** Resolves the launch plan from settings, or says what is missing. */
    static func plan(settings: AppSettings, bundle: Bundle = .main) throws -> HelperLaunch {
        guard let directory = HelperLocator.agentDirectory(settings: settings, bundle: bundle) else {
            throw HelperError.agentDirectoryMissing
        }
        let script = HelperLocator.script(in: directory)
        guard FileManager.default.fileExists(atPath: script.path) else { throw HelperError.notBuilt(directory.path) }
        guard let node = HelperLocator.node(settings: settings) else { throw HelperError.nodeMissing }
        return HelperLaunch(node: node, script: script, tokenFile: HelperLocator.tokenFile(), claude: HelperLocator.claude(settings: settings))
    }

    /**
     Starts the helper and waits until it answers.
     Does nothing when it is already running, and callers that arrive while it is starting wait for the same launch.
     */
    func start(_ launch: HelperLaunch) async throws {
        let task: Task<Void, Error>? = lock.withLock {
            if process?.isRunning ?? false { return nil }
            if let starting { return starting }
            let created = Task { try await self.launchProcess(launch) }
            starting = created
            return created
        }
        guard let task else { return }
        defer { lock.withLock { starting = nil } }
        try await task.value
    }

    private func launchProcess(_ launch: HelperLaunch) async throws {
        try FileManager.default.createDirectory(at: launch.tokenFile.deletingLastPathComponent(), withIntermediateDirectories: true)

        let process = Process()
        process.executableURL = launch.node
        process.arguments = launch.arguments
        var environment = ProcessInfo.processInfo.environment
        let nodeDirectory = launch.node.deletingLastPathComponent().path
        environment["PATH"] = nodeDirectory + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
        process.environment = environment

        let input = Pipe()
        let output = Pipe()
        let errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors

        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            self?.appendError(String(decoding: data, as: UTF8.self))
        }

        let channel = NdjsonChannel(reader: output.fileHandleForReading, writer: input.fileHandleForWriting)
        let service = service
        let notificationHandler = onNotification
        channel.configure(
            onRequest: { method, params in try await service.handleAsync(method: method, params: params) },
            onNotification: { method, params in notificationHandler(method, params) }
        )

        process.terminationHandler = { [weak self] finished in
            guard let self else { return }
            channel.close()
            let tail: String? = self.lock.withLock {
                guard self.process === finished else { return nil }
                self.process = nil
                self.channel = nil
                return self.errorTail
            }
            guard let tail else { return }
            let detail = tail.trimmed.isEmpty ? "exit status \(finished.terminationStatus)" : tail.trimmed
            self.onExit(detail)
        }

        lock.withLock { launches += 1 }
        install(process: process, channel: channel)
        do {
            try process.run()
        } catch {
            clear(process: process)
            throw HelperError.launchFailed(error.localizedDescription)
        }
        channel.start()

        do {
            _ = try await channel.request("helper.hello")
        } catch {
            stop()
            let detail = tailText().trimmed
            throw HelperError.launchFailed(detail.isEmpty ? error.localizedDescription : detail)
        }
    }

    /** Sends a request to the helper and returns its JSON result. */
    func request<P: Encodable>(_ method: String, _ params: P, timeout: TimeInterval? = nil) async throws -> Data {
        guard let channel = currentChannel() else { throw HelperError.notRunning }
        return try await channel.request(method, params: try JSONEncoder.bridge.encode(params), timeout: timeout)
    }

    /** Stops the helper. Closing its input lets it shut down cleanly, and it is terminated if it is still alive after a short grace period. */
    func stop() {
        let (process, channel) = lock.withLock { (self.process, self.channel) }
        channel?.close()
        guard let process, process.isRunning else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if process.isRunning { process.terminate() }
        }
    }

    private func install(process: Process, channel: NdjsonChannel) {
        lock.withLock {
            self.process = process
            self.channel = channel
            errorTail = ""
        }
    }

    private func clear(process: Process) {
        lock.withLock {
            if self.process === process {
                self.process = nil
                self.channel = nil
            }
        }
    }

    private func currentChannel() -> NdjsonChannel? {
        lock.withLock { channel }
    }

    private func appendError(_ text: String) {
        lock.withLock { errorTail = String((errorTail + text).suffix(2000)) }
    }

    private func tailText() -> String {
        lock.withLock { errorTail }
    }
}
