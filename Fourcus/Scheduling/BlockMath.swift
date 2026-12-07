import Foundation

/** Set arithmetic over lists of time blocks. */
enum BlockMath {
    /** Sorts blocks and joins any that overlap or touch. */
    static func merged(_ blocks: [TimeBlock]) -> [TimeBlock] {
        var result: [TimeBlock] = []
        for block in blocks.sorted(by: { $0.start < $1.start }) where block.end > block.start {
            if let last = result.last, block.start <= last.end {
                result[result.count - 1].end = max(last.end, block.end)
            } else {
                result.append(block)
            }
        }
        return result
    }

    /** Removes every cut from every block, splitting blocks as needed. */
    static func subtract(_ blocks: [TimeBlock], minus cuts: [TimeBlock]) -> [TimeBlock] {
        var remaining = blocks
        for cut in merged(cuts) {
            var next: [TimeBlock] = []
            for block in remaining {
                guard block.overlaps(cut) else {
                    next.append(block)
                    continue
                }
                if block.start < cut.start {
                    next.append(TimeBlock(start: block.start, end: cut.start))
                }
                if cut.end < block.end {
                    next.append(TimeBlock(start: cut.end, end: block.end))
                }
            }
            remaining = next
        }
        return remaining
    }

    /** The parts of the blocks that lie inside any of the other blocks. */
    static func intersect(_ blocks: [TimeBlock], with others: [TimeBlock]) -> [TimeBlock] {
        let normalized = merged(others)
        return blocks.flatMap { block in
            normalized.compactMap { block.intersection($0) }
        }
        .sorted { $0.start < $1.start }
    }
}
