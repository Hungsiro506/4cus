import Foundation

/** Failure reading or writing a snapshot. */
enum SnapshotError: LocalizedError, Equatable {
    case missingFile(String)
    case unsupportedVersion(Int)
    case invalid(String)
    case git(String)

    var errorDescription: String? {
        switch self {
        case .missingFile(let name): return "The snapshot is missing \(name)"
        case .unsupportedVersion(let version): return "Snapshot format \(version) is not supported by this version"
        case .invalid(let message): return "The snapshot could not be read: \(message)"
        case .git(let message): return "git failed: \(message)"
        }
    }
}

/** The index file of a snapshot. */
struct SnapshotManifest: Codable, Equatable {
    var version: Int
    var counts: [String: Int]
}

/** Reads and writes a snapshot as one pretty-printed JSON file per kind of record, so git diffs stay readable. */
enum SnapshotFiles {
    static let manifest = "manifest.json"
    static let organizations = "organizations.json"
    static let projects = "projects.json"
    static let tasks = "tasks.json"
    static let reviews = "reviews.json"
    static let sessions = "sessions.json"
    static let mappings = "watch-mappings.json"
    static let focusIntervals = "focus-intervals.json"
    static let ignored = "ignored-messages.json"
    static let settings = "settings.json"

    static var all: [String] {
        [manifest, organizations, projects, tasks, reviews, sessions, mappings, focusIntervals, ignored, settings]
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(CalendarParsing.formatPrecise(date))
        }
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            guard let date = CalendarParsing.parseDate(text) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "bad date \(text)")
            }
            return date
        }
        return decoder
    }

    /** Writes every file of the snapshot into the directory, replacing the previous ones. */
    static func write(_ data: PortableData, to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = encoder()

        let counts = [
            "organizations": data.organizations.count,
            "projects": data.projects.count,
            "tasks": data.tasks.count,
            "reviews": data.reviews.count,
            "sessions": data.sessions.count,
            "mappings": data.mappings.count,
            "focusIntervals": data.focusIntervals.count,
            "ignored": data.ignored.count
        ]
        try put(SnapshotManifest(version: PortableData.formatVersion, counts: counts), as: manifest, in: directory, using: encoder)
        try put(data.organizations, as: organizations, in: directory, using: encoder)
        try put(data.projects, as: projects, in: directory, using: encoder)
        try put(data.tasks, as: tasks, in: directory, using: encoder)
        try put(data.reviews, as: reviews, in: directory, using: encoder)
        try put(data.sessions, as: sessions, in: directory, using: encoder)
        try put(data.mappings, as: mappings, in: directory, using: encoder)
        try put(data.focusIntervals, as: focusIntervals, in: directory, using: encoder)
        try put(data.ignored, as: ignored, in: directory, using: encoder)
        try put(data.settings, as: settings, in: directory, using: encoder)
    }

    private static func put<Value: Encodable>(_ value: Value, as name: String, in directory: URL, using encoder: JSONEncoder) throws {
        var bytes = try encoder.encode(value)
        bytes.append(0x0A)
        try bytes.write(to: directory.appendingPathComponent(name), options: .atomic)
    }

    /** Reads a snapshot back. Fails on a missing file or a newer format. */
    static func read(from directory: URL) throws -> PortableData {
        let decoder = decoder()
        let header: SnapshotManifest = try get(manifest, in: directory, using: decoder)
        guard header.version == PortableData.formatVersion else {
            throw SnapshotError.unsupportedVersion(header.version)
        }
        return PortableData(
            organizations: try get(organizations, in: directory, using: decoder),
            projects: try get(projects, in: directory, using: decoder),
            tasks: try get(tasks, in: directory, using: decoder),
            reviews: try get(reviews, in: directory, using: decoder),
            sessions: try get(sessions, in: directory, using: decoder),
            mappings: try get(mappings, in: directory, using: decoder),
            focusIntervals: try get(focusIntervals, in: directory, using: decoder),
            ignored: try get(ignored, in: directory, using: decoder),
            settings: try get(settings, in: directory, using: decoder)
        )
    }

    private static func get<Value: Decodable>(_ name: String, in directory: URL, using decoder: JSONDecoder) throws -> Value {
        let url = directory.appendingPathComponent(name)
        guard let bytes = try? Data(contentsOf: url) else {
            throw SnapshotError.missingFile(name)
        }
        do {
            return try decoder.decode(Value.self, from: bytes)
        } catch {
            throw SnapshotError.invalid("\(name): \(error.localizedDescription)")
        }
    }
}
