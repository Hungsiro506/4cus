import Foundation

/** A calendar listed by a provider. */
struct RemoteCalendar: Equatable, Sendable {
    var id: String
    var name: String
    var primary: Bool
}

/** One page of calendars. */
struct CalendarPage: Equatable, Sendable {
    var calendars: [RemoteCalendar]
    var next: String?
}

/** One page of busy time. */
struct BusyPage: Equatable, Sendable {
    var blocks: [TimeBlock]
    var next: String?
}

/** Reads provider payloads into plain values. Event titles are never read. */
enum CalendarParsing {
    /** Parses ISO 8601 with or without fractional seconds. A value with no zone is taken as UTC. */
    static func parseDate(_ text: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: text) { return date }

        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: text) { return date }

        let zoneless = DateFormatter()
        zoneless.locale = Locale(identifier: "en_US_POSIX")
        zoneless.timeZone = TimeZone(identifier: "UTC")
        zoneless.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let trimmed = text.split(separator: ".", maxSplits: 1).first.map(String.init) ?? text
        return zoneless.date(from: trimmed)
    }

    /** Formats an instant for a provider request. */
    static func format(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    /** Formats an instant with milliseconds, for files that must round-trip exactly. */
    static func formatPrecise(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CalendarError.malformed("not a JSON object")
        }
        if let error = root["error"] as? [String: Any], let message = error["message"] as? String {
            throw CalendarError.remote(message)
        }
        return root
    }

    /** Google calendarList response. */
    static func googleCalendars(_ data: Data) throws -> CalendarPage {
        let root = try object(data)
        let items = root["items"] as? [[String: Any]] ?? []
        let calendars = items.compactMap { item -> RemoteCalendar? in
            guard let id = item["id"] as? String else { return nil }
            let name = (item["summaryOverride"] as? String) ?? (item["summary"] as? String) ?? id
            return RemoteCalendar(id: id, name: name, primary: item["primary"] as? Bool ?? false)
        }
        return CalendarPage(calendars: calendars, next: root["nextPageToken"] as? String)
    }

    /** Google freeBusy response for one calendar. */
    static func googleBusy(_ data: Data, calendarID: String) throws -> [TimeBlock] {
        let root = try object(data)
        guard let calendars = root["calendars"] as? [String: Any], let entry = calendars[calendarID] as? [String: Any] else {
            throw CalendarError.malformed("calendar missing from freeBusy")
        }
        if let errors = entry["errors"] as? [[String: Any]], let reason = errors.first?["reason"] as? String {
            throw CalendarError.remote("Calendar could not be read: \(reason)")
        }
        let busy = entry["busy"] as? [[String: Any]] ?? []
        return busy.compactMap { item in
            guard let start = (item["start"] as? String).flatMap(parseDate), let end = (item["end"] as? String).flatMap(parseDate), end > start else { return nil }
            return TimeBlock(start: start, end: end)
        }
    }

    /** Microsoft Graph calendars response. */
    static func microsoftCalendars(_ data: Data) throws -> CalendarPage {
        let root = try object(data)
        let items = root["value"] as? [[String: Any]] ?? []
        let calendars = items.compactMap { item -> RemoteCalendar? in
            guard let id = item["id"] as? String else { return nil }
            return RemoteCalendar(id: id, name: item["name"] as? String ?? id, primary: item["isDefaultCalendar"] as? Bool ?? false)
        }
        return CalendarPage(calendars: calendars, next: root["@odata.nextLink"] as? String)
    }

    /** Microsoft Graph calendarView response. Free and working-elsewhere events and cancelled events are skipped. */
    static func microsoftBusy(_ data: Data) throws -> BusyPage {
        let root = try object(data)
        let items = root["value"] as? [[String: Any]] ?? []
        let busyStates: Set<String> = ["busy", "oof", "tentative"]
        let blocks = items.compactMap { item -> TimeBlock? in
            if item["isCancelled"] as? Bool == true { return nil }
            guard let show = (item["showAs"] as? String)?.lowercased(), busyStates.contains(show) else { return nil }
            guard
                let start = ((item["start"] as? [String: Any])?["dateTime"] as? String).flatMap(parseDate),
                let end = ((item["end"] as? [String: Any])?["dateTime"] as? String).flatMap(parseDate),
                end > start
            else { return nil }
            return TimeBlock(start: start, end: end)
        }
        return BusyPage(blocks: blocks, next: root["@odata.nextLink"] as? String)
    }
}
