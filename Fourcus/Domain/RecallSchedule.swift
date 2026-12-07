import Foundation

enum RecallSchedule {
    /**
     Resolves what the user typed in the park prompt into a recall time.
     Blank means the next morning. A duration such as "2h" means that long from now.
     A date such as "fri" or "+3d" means that day at the default recall hour.
     */
    static func resolve(_ input: String, now: Date, hour: Int, calendar: Calendar) -> Date {
        let text = input.trimmed
        if text.isEmpty {
            return calendar.nextOccurrence(ofHour: hour, after: now)
        }
        if let minutes = CaptureParser.parseDuration(text), text.lowercased().rangeOfCharacter(from: CharacterSet(charactersIn: "hm")) != nil {
            return now.addingTimeInterval(TimeInterval(minutes * 60))
        }
        if let day = CaptureParser.parseDate(text, now: now, calendar: calendar) {
            let morning = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
            return morning > now ? morning : now.addingTimeInterval(3600)
        }
        return calendar.nextOccurrence(ofHour: hour, after: now)
    }
}
