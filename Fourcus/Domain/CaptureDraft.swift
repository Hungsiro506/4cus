import Foundation

/** The values typed into the capture form. Fields left blank fall back to what the title line says. */
struct CaptureDraft: Equatable {
    var title = ""
    var project = ""
    var priority = ""
    var estimate = ""
    var deadline = ""

    /** Merges the title grammar with the explicit fields. Explicit fields win when they parse. */
    func resolved(now: Date, calendar: Calendar) -> ParsedCapture {
        var parsed = CaptureParser.parse(title, now: now, calendar: calendar)
        let projectText = project.trimmed.hasPrefix("#") ? String(project.trimmed.dropFirst()) : project.trimmed
        if !projectText.isEmpty { parsed.projectTag = projectText }
        if let value = Priority.parse(priority.trimmed), !priority.isBlank { parsed.priority = value }
        if let minutes = CaptureParser.parseDuration(estimate.trimmed) { parsed.estimateMinutes = minutes }
        if let date = CaptureParser.parseDate(deadline.trimmed, now: now, calendar: calendar) { parsed.deadline = date }
        return parsed
    }

    /** Builds the task, or nil when there is no title yet. */
    func build(organizations: [Organization], projects: [Project], now: Date, calendar: Calendar) -> WorkTask? {
        let parsed = resolved(now: now, calendar: calendar)
        guard !parsed.title.isBlank else { return nil }
        return CaptureResolver.buildTask(from: parsed, organizations: organizations, projects: projects, now: now)
    }

    /** A one-line description of what will be created. */
    func preview(organizations: [Organization], projects: [Project], now: Date, calendar: Calendar) -> String {
        guard let task = build(organizations: organizations, projects: projects, now: now, calendar: calendar) else {
            return "Type a title"
        }
        var parts: [String] = [task.priority.label]
        if let project = projects.first(where: { $0.id == task.projectID }) {
            let organization = organizations.first { $0.id == project.organizationID }?.name ?? ""
            parts.append(organization.isEmpty ? project.name : "\(organization) / \(project.name)")
        } else {
            parts.append("Inbox")
        }
        if let minutes = task.estimateMinutes { parts.append(Formatters.estimate(minutes)) }
        if let deadline = task.deadline { parts.append("due " + Formatters.day(deadline, calendar: calendar)) }
        if task.attention == .deep { parts.append("deep") }
        return parts.joined(separator: "  ")
    }
}

enum Formatters {
    /** "45m", "2h", or "1h30m". */
    static func estimate(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        let remainder = minutes % 60
        return remainder == 0 ? "\(hours)h" : "\(hours)h\(remainder)m"
    }

    /** "Fri 4 Dec" style day label. */
    static func day(_ date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE d MMM"
        return formatter.string(from: date)
    }

    /** "09:30" clock label. */
    static func clock(_ date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    /** "Fri 4 Dec 09:30" label. */
    static func dayAndClock(_ date: Date, calendar: Calendar) -> String {
        "\(day(date, calendar: calendar)) \(clock(date, calendar: calendar))"
    }

    /** "09:30-11:00" label for a block. */
    static func range(_ block: TimeBlock, calendar: Calendar) -> String {
        "\(clock(block.start, calendar: calendar))-\(clock(block.end, calendar: calendar))"
    }

    /** Minutes since midnight as "09:00". */
    static func minuteOfDay(_ minute: Int) -> String {
        String(format: "%02d:%02d", minute / 60, minute % 60)
    }

    /** Parses "09:00" or "9" into minutes since midnight. */
    static func parseMinuteOfDay(_ text: String) -> Int? {
        let parts = text.trimmed.split(separator: ":").map(String.init)
        guard let first = parts.first, let hour = Int(first), hour >= 0, hour <= 24 else { return nil }
        let minute = parts.count > 1 ? Int(parts[1]) ?? -1 : 0
        guard minute >= 0, minute < 60 else { return nil }
        return hour * 60 + minute
    }
}
