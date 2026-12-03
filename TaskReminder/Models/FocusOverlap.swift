import Foundation

/// Timers on several tasks at once are one stretch of the clock, not several. Time when more than one task
/// was running is split evenly among them, so an hour with three timers is 20 minutes each and one hour in all.
///
/// Focus records only keep when progress was saved and the active seconds since the save before. Where timed
/// work (`WorkRun`) covers a record, its real stretches are used. Otherwise the record is assumed to end at
/// the save and start that many seconds earlier, as in `FocusDayFold`.
enum FocusOverlap {
    /// The same events, with each record's focus seconds reduced by its share of time with other tasks.
    static func shared(_ events: [BehaviorEvent], runs: [WorkRun] = []) -> [BehaviorEvent] {
        let runsByTask = Dictionary(grouping: runs, by: \.taskID)
        var spans: [Int: [Range<Date>]] = [:]
        for (index, event) in events.enumerated() {
            guard let seconds = event.recordedFocusSeconds else { continue }
            let stop = event.occurredAt, begin = stop.addingTimeInterval(-seconds)
            let window = begin.addingTimeInterval(-FocusDayFold.runMatchTolerance)
                ..< stop.addingTimeInterval(FocusDayFold.runMatchTolerance)
            let timed = (runsByTask[event.itemID] ?? []).compactMap { run -> Range<Date>? in
                let start = max(run.start, window.lowerBound), end = min(run.end ?? run.lastSeen, window.upperBound)
                return start < end ? start..<end : nil
            }
            spans[index] = union(timed.isEmpty ? [begin..<stop] : timed)
        }
        guard spans.count > 1 else { return events }

        // How many different tasks are running in each piece of time between boundaries.
        let boundaries = Array(Set(spans.values.flatMap { $0.flatMap { [$0.lowerBound, $0.upperBound] } })).sorted()
        guard boundaries.count > 1 else { return events }
        var tasks = Array(repeating: Set<String>(), count: boundaries.count - 1)
        func position(_ date: Date) -> Int {
            var low = 0, high = boundaries.count - 1
            while low < high {
                let middle = (low + high) / 2
                if boundaries[middle] < date { low = middle + 1 } else { high = middle }
            }
            return low
        }
        for (index, ranges) in spans {
            for range in ranges {
                for piece in position(range.lowerBound)..<position(range.upperBound) {
                    tasks[piece].insert(events[index].itemID)
                }
            }
        }
        // Running total of each piece's length divided by the tasks sharing it.
        var sharedBefore = [0.0]
        for piece in tasks.indices {
            let length = boundaries[piece + 1].timeIntervalSince(boundaries[piece])
            sharedBefore.append(sharedBefore[piece] + length / Double(max(1, tasks[piece].count)))
        }

        var result = events
        for (index, ranges) in spans {
            let length = ranges.reduce(0) { $0 + $1.upperBound.timeIntervalSince($1.lowerBound) }
            guard length > 0, let seconds = events[index].activeSeconds else { continue }
            let alone = ranges.reduce(0) {
                $0 + sharedBefore[position($1.upperBound)] - sharedBefore[position($1.lowerBound)]
            }
            result[index].activeSeconds = seconds * min(1, alone / length)
        }
        return result
    }

    /// Overlapping ranges merged, sorted by start.
    static func union<T: Comparable>(_ ranges: [Range<T>]) -> [Range<T>] {
        var merged: [Range<T>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) where !range.isEmpty {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    /// Clock time covered by at least one range, counting shared time once.
    static func coveredSeconds(_ ranges: [Range<Date>]) -> TimeInterval {
        union(ranges).reduce(0) { $0 + $1.upperBound.timeIntervalSince($1.lowerBound) }
    }
}
