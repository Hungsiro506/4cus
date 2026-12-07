import Foundation

/** The fields recognised in a one-line capture such as "Write brief #acme !1 ~45m due:fri". */
struct ParsedCapture: Equatable {
    var title: String
    var projectTag: String?
    var priority: Priority?
    var estimateMinutes: Int?
    var deadline: Date?
    var attention: Attention?
}

enum CaptureParser {
    /** Splits a capture line into a title and the structured fields hidden inside it. */
    static func parse(_ input: String, now: Date, calendar: Calendar) -> ParsedCapture {
        var result = ParsedCapture(title: "")
        var titleWords: [String] = []

        for token in input.split(whereSeparator: { $0.isWhitespace }).map(String.init) {
            let lowered = token.lowercased()
            if token.hasPrefix("#"), token.count > 1 {
                result.projectTag = String(token.dropFirst())
            } else if token.hasPrefix("!"), let priority = Priority.parse(String(token.dropFirst())) {
                result.priority = priority
            } else if token.hasPrefix("~"), let minutes = parseDuration(String(token.dropFirst())) {
                result.estimateMinutes = minutes
            } else if lowered.hasPrefix("due:"), let date = parseDate(String(token.dropFirst(4)), now: now, calendar: calendar) {
                result.deadline = date
            } else if lowered == "@deep" {
                result.attention = .deep
            } else if lowered == "@shallow" {
                result.attention = .shallow
            } else {
                titleWords.append(token)
            }
        }

        result.title = titleWords.joined(separator: " ")
        return result
    }

    /** Reads durations like "45m", "2h", "1h30m", "1h30", or a bare number of minutes. */
    static func parseDuration(_ text: String) -> Int? {
        let lowered = text.lowercased()
        guard !lowered.isEmpty else { return nil }
        var hours = 0
        var minutes = 0
        var digits = ""
        var sawUnit = false
        for character in lowered {
            if character.isNumber {
                digits.append(character)
            } else if character == "h" {
                guard let value = Int(digits) else { return nil }
                hours = value
                digits = ""
                sawUnit = true
            } else if character == "m" {
                guard let value = Int(digits) else { return nil }
                minutes = value
                digits = ""
                sawUnit = true
            } else {
                return nil
            }
        }
        if !digits.isEmpty {
            guard let value = Int(digits) else { return nil }
            minutes = value
            sawUnit = true
        }
        let total = hours * 60 + minutes
        return sawUnit && total > 0 ? total : nil
    }

    /** Reads due dates: today, tomorrow, weekday names, +3d, +2w, YYYY-MM-DD, and MM-DD. */
    static func parseDate(_ text: String, now: Date, calendar: Calendar) -> Date? {
        let lowered = text.lowercased()
        let today = calendar.startOfDay(for: now)

        switch lowered {
        case "today", "tod":
            return calendar.endOfDay(for: today)
        case "tomorrow", "tom":
            return calendar.date(byAdding: .day, value: 1, to: today).map { calendar.endOfDay(for: $0) }
        default:
            break
        }

        if let weekday = weekdayNumber(lowered) {
            let current = calendar.component(.weekday, from: today)
            var delta = weekday - current
            if delta <= 0 { delta += 7 }
            return calendar.date(byAdding: .day, value: delta, to: today).map { calendar.endOfDay(for: $0) }
        }

        if lowered.hasPrefix("+"), let unit = lowered.last, unit == "d" || unit == "w" {
            let amountText = lowered.dropFirst().dropLast()
            guard let amount = Int(amountText), amount >= 0 else { return nil }
            let days = unit == "w" ? amount * 7 : amount
            return calendar.date(byAdding: .day, value: days, to: today).map { calendar.endOfDay(for: $0) }
        }

        let parts = lowered.split(separator: "-").compactMap { Int($0) }
        if parts.count == 3, parts[1] >= 1, parts[1] <= 12, parts[2] >= 1, parts[2] <= 31 {
            var components = DateComponents()
            components.year = parts[0]
            components.month = parts[1]
            components.day = parts[2]
            return calendar.date(from: components).map { calendar.endOfDay(for: $0) }
        }
        if parts.count == 2, parts[0] >= 1, parts[0] <= 12, parts[1] >= 1, parts[1] <= 31 {
            var components = DateComponents()
            components.year = calendar.component(.year, from: today)
            components.month = parts[0]
            components.day = parts[1]
            guard var date = calendar.date(from: components) else { return nil }
            if date < today {
                components.year = (components.year ?? 0) + 1
                date = calendar.date(from: components) ?? date
            }
            return calendar.endOfDay(for: date)
        }

        return nil
    }

    private static func weekdayNumber(_ text: String) -> Int? {
        let names: [(Int, [String])] = [
            (1, ["sun", "sunday"]),
            (2, ["mon", "monday"]),
            (3, ["tue", "tues", "tuesday"]),
            (4, ["wed", "wednesday"]),
            (5, ["thu", "thur", "thurs", "thursday"]),
            (6, ["fri", "friday"]),
            (7, ["sat", "saturday"])
        ]
        return names.first { $0.1.contains(text) }?.0
    }
}

enum CaptureResolver {
    /** Finds the project a tag points at. A tag is "project" or "organization/project", matched by name or name prefix. */
    static func resolveProject(tag: String, organizations: [Organization], projects: [Project]) -> UUID? {
        let parts = tag.lowercased().split(separator: "/", maxSplits: 1).map(String.init)
        guard let projectPart = parts.last, !projectPart.isEmpty else { return nil }

        var candidates = projects
        if parts.count == 2 {
            let orgPart = parts[0]
            let matchingOrgs = organizations.filter { $0.name.lowercased().hasPrefix(orgPart) }.map(\.id)
            candidates = projects.filter { matchingOrgs.contains($0.organizationID) }
        }

        let ordered = candidates.sorted { $0.sortOrder < $1.sortOrder }
        if let exact = ordered.first(where: { $0.name.lowercased() == projectPart }) {
            return exact.id
        }
        return ordered.first(where: { $0.name.lowercased().hasPrefix(projectPart) })?.id
    }

    /** Builds a task from a parsed capture, falling back to the Inbox when no project resolves. */
    static func buildTask(from parsed: ParsedCapture, organizations: [Organization], projects: [Project], now: Date) -> WorkTask {
        let projectID = parsed.projectTag.flatMap { resolveProject(tag: $0, organizations: organizations, projects: projects) }
        return WorkTask(
            title: parsed.title,
            projectID: projectID,
            priority: parsed.priority ?? .p3,
            estimateMinutes: parsed.estimateMinutes,
            deadline: parsed.deadline,
            attention: parsed.attention ?? .shallow,
            createdAt: now
        )
    }
}
