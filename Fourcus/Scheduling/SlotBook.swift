import Foundation

/** A stretch of free working time, flagged when it lies inside a focus interval. */
struct Slot: Equatable, Sendable {
    var block: TimeBlock
    var focus: Bool
}

/** Which free time a task may use. */
enum FocusRule: Sendable {
    case focusOnly
    case preferOutside
    case any
}

/** The free working time left over once busy time and fixed work are removed. */
struct SlotBook: Sendable {
    private(set) var slots: [Slot]
    let hasFocusTime: Bool
    let minimumSlotMinutes: Int

    /** Builds the free time for each working day of the horizon, starting no earlier than the given instant. */
    init(
        workingHours: WorkingHours,
        focusIntervals: [FocusInterval],
        occupied: [TimeBlock],
        earliest: Date,
        horizonDays: Int,
        calendar: Calendar,
        minimumSlotMinutes: Int = 5
    ) {
        var built: [Slot] = []
        let firstDay = calendar.startOfDay(for: earliest)
        let reachable = TimeBlock(start: earliest, end: .distantFuture)

        for offset in 0..<max(horizonDays, 0) {
            guard
                let day = calendar.date(byAdding: .day, value: offset, to: firstDay),
                let work = workingHours.block(on: day, calendar: calendar)
            else { continue }

            let usable = BlockMath.subtract(BlockMath.intersect([work], with: [reachable]), minus: occupied)
            let focusBlocks = BlockMath.merged(focusIntervals.compactMap { $0.block(on: day, calendar: calendar) })
            built += BlockMath.intersect(usable, with: focusBlocks).map { Slot(block: $0, focus: true) }
            built += BlockMath.subtract(usable, minus: focusBlocks).map { Slot(block: $0, focus: false) }
        }

        slots = built
            .filter { $0.block.minutes >= minimumSlotMinutes }
            .sorted { $0.block.start < $1.block.start }
        hasFocusTime = slots.contains { $0.focus }
        self.minimumSlotMinutes = minimumSlotMinutes
    }

    /** Removes a block from the free time, keeping any remainder that is still long enough to use. */
    mutating func reserve(_ block: TimeBlock) {
        var result: [Slot] = []
        for slot in slots {
            guard slot.block.overlaps(block) else {
                result.append(slot)
                continue
            }
            for remainder in BlockMath.subtract([slot.block], minus: [block]) where remainder.minutes >= minimumSlotMinutes {
                result.append(Slot(block: remainder, focus: slot.focus))
            }
        }
        slots = result
    }

    /** The slots a rule allows, in the order they should be tried. */
    func ordered(_ rule: FocusRule) -> [Slot] {
        switch rule {
        case .focusOnly:
            return slots.filter(\.focus)
        case .preferOutside:
            return slots.filter { !$0.focus } + slots.filter(\.focus)
        case .any:
            return slots
        }
    }

    /** The first stretch of the given length that starts no earlier than the bound and stays inside the window. */
    func fit(minutes: Int, notBefore: Date, rule: FocusRule, window: TimeBlock?) -> TimeBlock? {
        for slot in ordered(rule) {
            guard let usable = usablePart(of: slot, notBefore: notBefore, window: window), usable.minutes >= minutes else { continue }
            return TimeBlock(start: usable.start, end: usable.start.addingTimeInterval(TimeInterval(minutes) * 60))
        }
        return nil
    }

    /** The first stretch at least the minimum long, taking up to the wanted length. */
    func partialFit(wanted: Int, minimum: Int, notBefore: Date, rule: FocusRule, window: TimeBlock?) -> TimeBlock? {
        for slot in ordered(rule) {
            guard let usable = usablePart(of: slot, notBefore: notBefore, window: window), usable.minutes >= minimum else { continue }
            let take = min(wanted, usable.minutes)
            return TimeBlock(start: usable.start, end: usable.start.addingTimeInterval(TimeInterval(take) * 60))
        }
        return nil
    }

    private func usablePart(of slot: Slot, notBefore: Date, window: TimeBlock?) -> TimeBlock? {
        var lower = max(slot.block.start, notBefore)
        var upper = slot.block.end
        if let window {
            lower = max(lower, window.start)
            upper = min(upper, window.end)
        }
        return lower < upper ? TimeBlock(start: lower, end: upper) : nil
    }
}
