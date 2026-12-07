import Foundation

/** What a save did. */
struct SnapshotResult: Equatable, Sendable {
    var directory: URL
    var committed: Bool
    var gitError: String?
}

enum SnapshotService {
    /** The folder used when the user has not chosen one. */
    static func defaultDirectory() -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("4cus-snapshot", isDirectory: true)
    }

    /** The folder named in settings, or the default. A leading ~ is expanded. */
    static func directory(for settings: AppSettings) -> URL {
        let path = settings.snapshotDirectory.trimmed
        guard !path.isEmpty else { return defaultDirectory() }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
    }

    /** Writes the snapshot and, when asked, commits it to a local git repository. A git failure does not undo the write. */
    static func save(_ data: PortableData, to directory: URL, commit: Bool, now: Date, git: GitRunner = GitRunner()) throws -> SnapshotResult {
        try SnapshotFiles.write(data, to: directory)
        guard commit else {
            return SnapshotResult(directory: directory, committed: false, gitError: nil)
        }
        do {
            try git.ensureRepository(in: directory)
            let stamp = DateFormatter()
            stamp.locale = Locale(identifier: "en_US_POSIX")
            stamp.dateFormat = "yyyy-MM-dd HH:mm"
            let committed = try git.commitAll(message: "4cus snapshot \(stamp.string(from: now))", in: directory)
            return SnapshotResult(directory: directory, committed: committed, gitError: nil)
        } catch {
            return SnapshotResult(directory: directory, committed: false, gitError: error.localizedDescription)
        }
    }

    /** Reads a snapshot from a folder. */
    static func load(from directory: URL) throws -> PortableData {
        try SnapshotFiles.read(from: directory)
    }
}
