import Foundation

/** Why a focus interval could not be built from the form. */
enum FocusIntervalError: LocalizedError, Equatable {
    case invalidDays
    case invalidStart
    case invalidEnd
    case endBeforeStart

    var errorDescription: String? {
        switch self {
        case .invalidDays: return "Days: use mon-fri, mon,wed, daily, weekdays, or a date like 2026-12-05"
        case .invalidStart: return "Start must look like 10:00"
        case .invalidEnd: return "End must look like 12:00"
        case .endBeforeStart: return "End must be after start"
        }
    }
}

/** Reads the focus interval form. */
enum FocusIntervalParser {
    private static let names = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]

    /** Parses recurring weekday text into Calendar weekday numbers (1 is Sunday). Returns nil for anything else. */
    static func parseDays(_ text: String) -> [Int]? {
        let value = text.lowercased().trimmed
        switch value {
        case "": return nil
        case "daily", "everyday": return Array(1...7)
        case "weekdays": return Array(2...6)
        case "weekend", "weekends": return [1, 7]
        default: break
        }

        var result = Set<Int>()
        for token in value.split(separator: ",").map({ String($0).trimmed }) {
            let ends = token.split(separator: "-").map { String($0).trimmed }
            if ends.count == 1, let day = weekday(ends[0]) {
                result.insert(day)
            } else if ends.count == 2, let from = weekday(ends[0]), let to = weekday(ends[1]) {
                var day = from
                result.insert(day)
                while day != to {
                    day = day % 7 + 1
                    result.insert(day)
                }
            } else {
                return nil
            }
        }
        return result.isEmpty ? nil : result.sorted()
    }

    private static func weekday(_ text: String) -> Int? {
        guard text.count >= 3 else { return nil }
        let prefix = String(text.prefix(3))
        guard let index = names.firstIndex(of: prefix) else { return nil }
        return index + 1
    }

    /** Builds an interval from the form fields. Weekday text makes it recurring; a date makes it one-off. */
    static func make(label: String, days: String, start: String, end: String, now: Date, calendar: Calendar) -> Result<FocusInterval, FocusIntervalError> {
        guard let startMinute = Formatters.parseMinuteOfDay(start) else { return .failure(.invalidStart) }
        guard let endMinute = Formatters.parseMinuteOfDay(end) else { return .failure(.invalidEnd) }
        guard endMinute > startMinute else { return .failure(.endBeforeStart) }

        let title = label.isBlank ? "Focus" : label.trimmed
        if let weekdays = parseDays(days) {
            return .success(FocusInterval(label: title, weekdays: weekdays, startMinute: startMinute, endMinute: endMinute))
        }
        if let date = CaptureParser.parseDate(days.trimmed, now: now, calendar: calendar) {
            return .success(FocusInterval(label: title, date: calendar.startOfDay(for: date), startMinute: startMinute, endMinute: endMinute))
        }
        return .failure(.invalidDays)
    }

    /** "mon-fri" style summary of a recurring interval, or the date for a one-off. */
    static func describe(_ interval: FocusInterval, calendar: Calendar) -> String {
        let time = "\(Formatters.minuteOfDay(interval.startMinute))-\(Formatters.minuteOfDay(interval.endMinute))"
        if let date = interval.date {
            return "\(Formatters.isoDay(date, calendar: calendar)) \(time)"
        }
        let days = interval.weekdays.sorted()
        let label: String
        if days == Array(1...7) {
            label = "daily"
        } else if days == Array(2...6) {
            label = "weekdays"
        } else {
            label = days.map { names[$0 - 1] }.joined(separator: ",")
        }
        return "\(label) \(time)"
    }
}
