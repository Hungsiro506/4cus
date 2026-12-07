import Foundation

/** Task priority from most urgent (p1) to least urgent (p4). */
enum Priority: Int, Codable, CaseIterable, Comparable, Sendable {
    case p1 = 1
    case p2 = 2
    case p3 = 3
    case p4 = 4

    static func < (lhs: Priority, rhs: Priority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var label: String { "P\(rawValue)" }

    /** Parses "P2", "p2", or "2" into a priority. */
    static func parse(_ text: String) -> Priority? {
        let digits = text.uppercased().trimmingCharacters(in: CharacterSet(charactersIn: "P"))
        guard let value = Int(digits) else { return nil }
        return Priority(rawValue: value)
    }
}

/** Whether a task needs uninterrupted focus time or can fill gaps. */
enum Attention: String, Codable, CaseIterable, Sendable {
    case deep
    case shallow
}

/** Lifecycle state of a task. Parking is tracked separately on the task. */
enum TaskStatus: String, Codable, CaseIterable, Sendable {
    case inbox
    case ready
    case scheduled
    case doing
    case done

    var isOpen: Bool { self != .done }
}

/** Where a piece of work came from. */
enum SourceProvider: String, Codable, CaseIterable, Sendable {
    case slack
    case teams
    case whatsapp
    case planner
    case paste

    /** The name shown on badges and in integration screens. */
    var displayName: String {
        switch self {
        case .slack: return "Slack"
        case .teams: return "Teams"
        case .whatsapp: return "WhatsApp"
        case .planner: return "Claude"
        case .paste: return "Pasted"
        }
    }
}

/** A half-open time interval used for scheduled work, focus time, and busy time. */
struct TimeBlock: Codable, Hashable, Sendable {
    var start: Date
    var end: Date

    var duration: TimeInterval { end.timeIntervalSince(start) }
    var minutes: Int { Int((duration / 60).rounded()) }

    /** True when the two blocks share any time. */
    func overlaps(_ other: TimeBlock) -> Bool {
        start < other.end && other.start < end
    }

    /** The shared portion of two blocks, or nil when they do not overlap. */
    func intersection(_ other: TimeBlock) -> TimeBlock? {
        let lower = max(start, other.start)
        let upper = min(end, other.end)
        return lower < upper ? TimeBlock(start: lower, end: upper) : nil
    }

    /** True when the instant falls inside the block. */
    func contains(_ date: Date) -> Bool {
        date >= start && date < end
    }
}

extension Calendar {
    /** The start of the next occurrence of the given hour strictly after the reference date. */
    func nextOccurrence(ofHour hour: Int, after date: Date) -> Date {
        let candidate = self.date(bySettingHour: hour, minute: 0, second: 0, of: date) ?? date
        if candidate > date { return candidate }
        let tomorrow = self.date(byAdding: .day, value: 1, to: candidate) ?? candidate
        return tomorrow
    }

    /** The last moment of the day containing the date. */
    func endOfDay(for date: Date) -> Date {
        let start = startOfDay(for: date)
        let nextStart = self.date(byAdding: .day, value: 1, to: start) ?? start
        return nextStart.addingTimeInterval(-1)
    }
}

extension Calendar {
    /** The wall-clock moment a number of minutes after midnight on the day that contains `day`. Minute 1440 is the next midnight. */
    func date(atMinuteOfDay minute: Int, on day: Date) -> Date? {
        let dayStart = startOfDay(for: day)
        if minute >= 1440 {
            guard let nextDay = date(byAdding: .day, value: 1, to: dayStart) else { return nil }
            return date(byAdding: .minute, value: minute - 1440, to: nextDay)
        }
        return date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: dayStart)
    }
}
