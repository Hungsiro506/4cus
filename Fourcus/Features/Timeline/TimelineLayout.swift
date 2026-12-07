import Foundation

/** The minutes of the day a timeline column shows. */
struct MinuteRange: Equatable {
    var start: Int
    var end: Int

    var length: Int { end - start }
}

/** Pure date and geometry helpers for the day and week views. */
enum TimelineLayout {
    /** The days a screen shows around the anchor. Week starts on the calendar's first weekday. */
    static func days(for screen: Screen, anchor: Date, calendar: Calendar) -> [Date] {
        let start = calendar.startOfDay(for: anchor)
        switch screen {
        case .week:
            let weekday = calendar.component(.weekday, from: start)
            let offset = (weekday - calendar.firstWeekday + 7) % 7
            let first = calendar.date(byAdding: .day, value: -offset, to: start) ?? start
            return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: first) }
        case .day, .today, .remaining, .inbox, .review, .integrations:
            return [start]
        }
    }

    /** The span from the first shown day to the end of the last. */
    static func range(for screen: Screen, anchor: Date, calendar: Calendar) -> TimeBlock {
        let shown = days(for: screen, anchor: anchor, calendar: calendar)
        let first = shown.first ?? calendar.startOfDay(for: anchor)
        let last = shown.last ?? first
        let end = calendar.date(byAdding: .day, value: 1, to: last) ?? last
        return TimeBlock(start: first, end: end)
    }

    /** Moves the anchor by whole periods: one day in the day view, one week in the week view. */
    static func shifted(_ anchor: Date, screen: Screen, steps: Int, calendar: Calendar) -> Date {
        let days = screen == .week ? 7 : 1
        return calendar.date(byAdding: .day, value: days * steps, to: anchor) ?? anchor
    }

    /** Minutes since midnight of the given day, with the end of the day counting as 1440. */
    static func minuteOfDay(_ date: Date, on day: Date, calendar: Calendar) -> Int {
        let dayStart = calendar.startOfDay(for: day)
        let nextStart = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart
        if date >= nextStart { return 1440 }
        if date <= dayStart { return 0 }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    /** The part of a block that falls on the day, as minutes since midnight. */
    static func segment(of block: TimeBlock, on day: Date, calendar: Calendar) -> MinuteRange? {
        let dayStart = calendar.startOfDay(for: day)
        let nextStart = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart
        guard let part = block.intersection(TimeBlock(start: dayStart, end: nextStart)) else { return nil }
        let start = minuteOfDay(part.start, on: day, calendar: calendar)
        let end = minuteOfDay(part.end, on: day, calendar: calendar)
        return end > start ? MinuteRange(start: start, end: end) : nil
    }

    /** The hours worth showing: working hours widened to include any block, rounded to whole hours. */
    static func visibleMinutes(days: [Date], workingHours: WorkingHours, blocks: [TimeBlock], calendar: Calendar) -> MinuteRange {
        var lower = 9 * 60
        var upper = 18 * 60
        let enabled = workingHours.days.filter { $0.enabled && $0.endMinute > $0.startMinute }
        if let first = enabled.map(\.startMinute).min(), let last = enabled.map(\.endMinute).max() {
            lower = first
            upper = last
        }
        for day in days {
            for block in blocks {
                if let part = segment(of: block, on: day, calendar: calendar) {
                    lower = min(lower, part.start)
                    upper = max(upper, part.end)
                }
            }
        }
        lower = max((lower / 60) * 60, 0)
        upper = min(((upper + 59) / 60) * 60, 1440)
        if upper - lower < 240 {
            upper = min(lower + 240, 1440)
            lower = max(upper - 240, 0)
        }
        return MinuteRange(start: lower, end: upper)
    }
}
