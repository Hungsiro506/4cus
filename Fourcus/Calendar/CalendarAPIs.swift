import Foundation

/** Reads calendars and busy time from one provider. */
protocol CalendarProviderAPI: Sendable {
    func calendars(accessToken: String) async throws -> [RemoteCalendar]
    func busy(accessToken: String, calendarID: String, window: TimeBlock) async throws -> [TimeBlock]
}

private func check(_ response: (data: Data, status: Int)) throws -> Data {
    guard (200..<300).contains(response.status) else {
        if response.status == 401 {
            throw CalendarError.reauthorizationNeeded("this account")
        }
        let body = String(data: response.data.prefix(300), encoding: .utf8) ?? ""
        throw CalendarError.http(response.status, body)
    }
    return response.data
}

/** Google Calendar, read-only. */
struct GoogleCalendarAPI: CalendarProviderAPI {
    var transport: HTTPTransport

    func calendars(accessToken: String) async throws -> [RemoteCalendar] {
        var all: [RemoteCalendar] = []
        var pageToken: String?
        repeat {
            var query = "minAccessRole=freeBusyReader&maxResults=250"
            if let pageToken {
                query += "&pageToken=\(FormEncoding.encode(pageToken))"
            }
            var request = URLRequest(url: URL(string: "https://www.googleapis.com/calendar/v3/users/me/calendarList?\(query)")!)
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            let page = try CalendarParsing.googleCalendars(try check(try await transport.send(request)))
            all += page.calendars
            pageToken = page.next
        } while pageToken != nil
        return all
    }

    func busy(accessToken: String, calendarID: String, window: TimeBlock) async throws -> [TimeBlock] {
        var request = URLRequest(url: URL(string: "https://www.googleapis.com/calendar/v3/freeBusy")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "timeMin": CalendarParsing.format(window.start),
            "timeMax": CalendarParsing.format(window.end),
            "items": [["id": calendarID]]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try CalendarParsing.googleBusy(try check(try await transport.send(request)), calendarID: calendarID)
    }
}

/** Microsoft 365 and Outlook calendars through Graph, read-only. */
struct MicrosoftCalendarAPI: CalendarProviderAPI {
    var transport: HTTPTransport

    func calendars(accessToken: String) async throws -> [RemoteCalendar] {
        var all: [RemoteCalendar] = []
        var next: String? = "https://graph.microsoft.com/v1.0/me/calendars?$top=100"
        while let link = next, let url = URL(string: link) {
            var request = URLRequest(url: url)
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            let page = try CalendarParsing.microsoftCalendars(try check(try await transport.send(request)))
            all += page.calendars
            next = page.next
        }
        return all
    }

    func busy(accessToken: String, calendarID: String, window: TimeBlock) async throws -> [TimeBlock] {
        let id = FormEncoding.encode(calendarID)
        let start = FormEncoding.encode(CalendarParsing.format(window.start))
        let end = FormEncoding.encode(CalendarParsing.format(window.end))
        var next: String? = "https://graph.microsoft.com/v1.0/me/calendars/\(id)/calendarView?startDateTime=\(start)&endDateTime=\(end)&$select=start,end,showAs,isCancelled&$top=200"
        var blocks: [TimeBlock] = []
        while let link = next, let url = URL(string: link) {
            var request = URLRequest(url: url)
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            request.setValue("outlook.timezone=\"UTC\"", forHTTPHeaderField: "Prefer")
            let page = try CalendarParsing.microsoftBusy(try check(try await transport.send(request)))
            blocks += page.blocks
            next = page.next
        }
        return blocks
    }
}
