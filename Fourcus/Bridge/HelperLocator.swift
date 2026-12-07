import Foundation

/** Failure starting the helper. */
enum HelperError: Error, Equatable, LocalizedError {
    case agentDirectoryMissing
    case notBuilt(String)
    case nodeMissing
    case launchFailed(String)
    case notRunning

    var errorDescription: String? {
        switch self {
        case .agentDirectoryMissing:
            return "The helper folder was not found. Set it in Settings under Watch."
        case .notBuilt(let path):
            return "The helper is not built. Run npm install and npm run build in \(path)"
        case .nodeMissing:
            return "Node 22 or newer was not found. Set its path in Settings under Watch."
        case .launchFailed(let detail):
            return "The helper could not start: \(detail)"
        case .notRunning:
            return "The helper is not running"
        }
    }
}

/** Where the helper's script, Node, and the Claude binary live on this machine. */
enum HelperLocator {
    static let infoKey = "FourcusAgentDirectory"

    /** The helper folder: the setting, then the folder recorded at build time, then a search upward from the app. */
    static func agentDirectory(settings: AppSettings, bundle: Bundle = .main, fileManager: FileManager = .default) -> URL? {
        var candidates: [URL] = []
        let configured = settings.agentDirectory.trimmed
        if !configured.isEmpty { candidates.append(URL(fileURLWithPath: (configured as NSString).expandingTildeInPath)) }
        if let recorded = bundle.object(forInfoDictionaryKey: infoKey) as? String, !recorded.isEmpty {
            candidates.append(URL(fileURLWithPath: recorded))
        }
        var cursor = bundle.bundleURL.deletingLastPathComponent()
        for _ in 0..<8 {
            candidates.append(cursor.appendingPathComponent("agent"))
            cursor = cursor.deletingLastPathComponent()
        }
        return candidates.first { fileManager.fileExists(atPath: $0.appendingPathComponent("package.json").path) }
    }

    /** The compiled entry script inside the helper folder. */
    static func script(in directory: URL) -> URL {
        directory.appendingPathComponent("dist").appendingPathComponent("server.js")
    }

    /** The Node binary: the setting, common install locations, then the user's login shell. */
    static func node(settings: AppSettings, fileManager: FileManager = .default) -> URL? {
        let configured = settings.nodePath.trimmed
        if !configured.isEmpty, fileManager.isExecutableFile(atPath: configured) { return URL(fileURLWithPath: configured) }
        for path in ["/opt/homebrew/bin/node", "/usr/local/bin/node"] where fileManager.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        if let nvm = newestNvmNode(fileManager: fileManager) { return nvm }
        return shellLookup("node", fileManager: fileManager)
    }

    /** The newest Node installed under nvm, which login shells often do not put on the path. */
    static func newestNvmNode(fileManager: FileManager = .default) -> URL? {
        let root = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".nvm/versions/node")
        guard let versions = try? fileManager.contentsOfDirectory(atPath: root.path) else { return nil }
        let sorted = versions.sorted { $0.compare($1, options: .numeric) == .orderedAscending }
        for version in sorted.reversed() {
            let candidate = root.appendingPathComponent(version).appendingPathComponent("bin/node")
            if fileManager.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    /** The Claude binary when the user set one or it is on their login path. The SDK bundles its own otherwise. */
    static func claude(settings: AppSettings, fileManager: FileManager = .default) -> URL? {
        let configured = settings.claudePath.trimmed
        if !configured.isEmpty, fileManager.isExecutableFile(atPath: configured) { return URL(fileURLWithPath: configured) }
        return nil
    }

    /** Asks the login shell where a command lives. */
    static func shellLookup(_ name: String, fileManager: FileManager = .default) -> URL? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", "command -v \(name)"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        process.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(decoding: data, as: UTF8.self).trimmed
        guard let line = output.split(separator: "\n").last.map(String.init), fileManager.isExecutableFile(atPath: line) else {
            return nil
        }
        return URL(fileURLWithPath: line)
    }

    /** Where the helper writes its MCP address and bearer token, readable only by the user. */
    static func tokenFile(fileManager: FileManager = .default) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("4cus").appendingPathComponent("helper.json")
    }
}
