import Foundation

/** Runs git in a directory. */
struct GitRunner {
    var executable = URL(fileURLWithPath: "/usr/bin/git")

    /** Runs git with the arguments and returns trimmed standard output. Throws with the error text on a non-zero exit. */
    @discardableResult
    func run(_ arguments: [String], in directory: URL) throws -> String {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = ProcessInfo.processInfo.environment.merging(["GIT_TERMINAL_PROMPT": "0"]) { _, new in new }

        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        do {
            try process.run()
        } catch {
            throw SnapshotError.git(error.localizedDescription)
        }
        let outData = output.fileHandleForReading.readDataToEndOfFile()
        let errData = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let text = String(decoding: outData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else {
            let message = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw SnapshotError.git(message.isEmpty ? text : message)
        }
        return text
    }

    /** Creates a repository in the directory when it has none. */
    func ensureRepository(in directory: URL) throws {
        if FileManager.default.fileExists(atPath: directory.appendingPathComponent(".git").path) { return }
        try run(["init", "--quiet"], in: directory)
    }

    /** Stages everything and commits when something changed. Returns true when a commit was made. */
    func commitAll(message: String, in directory: URL) throws -> Bool {
        try run(["add", "-A"], in: directory)
        let status = try run(["status", "--porcelain"], in: directory)
        guard !status.isEmpty else { return false }

        var identity: [String] = []
        let name = (try? run(["config", "user.name"], in: directory)) ?? ""
        let email = (try? run(["config", "user.email"], in: directory)) ?? ""
        if name.isEmpty { identity += ["-c", "user.name=4cus"] }
        if email.isEmpty { identity += ["-c", "user.email=4cus@localhost"] }
        try run(identity + ["commit", "--quiet", "--no-gpg-sign", "-m", message], in: directory)
        return true
    }
}
