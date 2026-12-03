import Foundation

/// When focus happened during the day over the last 7, 14 or 30 finished days, folded onto one day.
///
/// Timed work (`WorkRun`) gives exact stretches. Older focus records only keep when progress was saved and
/// the active seconds since the save before, so those stretches are estimated: they end at the save and
/// start that many seconds earlier. A pause inside one makes its estimated start too late.
struct FocusDayFold: Equatable {
    enum Span: Int, CaseIterable, Identifiable {
        case week = 7, twoWeeks = 14, month = 30

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .week: return "7 days"
            case .twoWeeks: return "2 weeks"
            case .month: return "Month"
            }
        }

        /// As in "earlier than the 2 weeks before".
        var periodName: String {
            switch self {
            case .week: return "7 days"
            case .twoWeeks: return "2 weeks"
            case .month: return "month"
            }
        }
    }

    struct Stretch: Identifiable, Equatable {
        let id: String
        let taskID: String
        let title: String
        let listIdentifier: String?
        let start: Date
        let end: Date
        /// Minutes after the day's midnight.
        let startMinute: Double
        let endMinute: Double
        let isEstimated: Bool
    }

    struct Day: Identifiable, Equatable {
        let date: Date
        /// Sorted by start.
        let stretches: [Stretch]

        var id: Date { date }
        /// Clock time: stretches on several tasks at once count once.
        var seconds: TimeInterval { FocusOverlap.coveredSeconds(stretches.map { $0.start..<$0.end }) }
        /// Same rule as the focus averages: the day's focus must round to at least a minute.
        var counts: Bool { ListFocusReport.countsTowardAverage(seconds) }
        var firstStart: Double? { stretches.first?.startMinute }
        var lastEnd: Double? { stretches.map(\.endMinute).max() }

        func isFocusing(atMinute minute: Int) -> Bool {
            let value = Double(minute)
            return stretches.contains { $0.startMinute <= value && value < $0.endMinute }
        }
    }

    static let minutesPerDay = 1_440
    /// A stretch within this many seconds of the same task's timed work is that work, not an estimate.
    static let runMatchTolerance: TimeInterval = 120
    static let primeLength = 60
    /// Days with at least this much focus in the prime hour count as using it.
    static let primeDayMinutes: Double = 20

    let span: Span
    /// Every day in the period, oldest first, including days without focus.
    let days: [Day]
    /// For each minute of the day, how many counted days were focusing then.
    let density: [Int]
    /// The hour with the most folded focus. It starts on a 5-minute mark.
    let primeTime: Range<Int>?
    /// Counted days with at least 20 minutes of focus in the prime hour.
    let primeDays: Int

    var countedDays: [Day] { days.filter(\.counts) }
    var peak: Int { density.max() ?? 0 }
    var hasEstimates: Bool { countedDays.contains { $0.stretches.contains(where: \.isEstimated) } }
    var usualStart: Double? { Self.median(countedDays.compactMap(\.firstStart)) }
    var usualWrapUp: Double? { Self.median(countedDays.compactMap(\.lastEnd)) }
    var earliestStart: Double? { countedDays.compactMap(\.firstStart).min() }
    var latestFinish: Double? { countedDays.compactMap(\.lastEnd).max() }

    /// Whole hours that hold every counted stretch, at least 8 hours long.
    var visibleMinutes: ClosedRange<Int> {
        guard let earliest = earliestStart, let latest = latestFinish else { return 480...1_320 }
        var lower = Int(earliest / 60) * 60
        var upper = min(Self.minutesPerDay, Int((latest / 60).rounded(.up)) * 60)
        while upper - lower < 480 {
            if lower > 360 { lower -= 60 }
            if upper - lower < 480, upper < Self.minutesPerDay { upper += 60 }
            if lower <= 360, upper >= Self.minutesPerDay { lower = max(0, lower - 60) }
        }
        return lower...upper
    }

    static let empty = FocusDayFold(span: .twoWeeks, days: [], density: Array(repeating: 0, count: minutesPerDay),
                                    primeTime: nil, primeDays: 0)

    /// `offset` 1 is the period just before, for comparisons.
    static func make(
        events: [BehaviorEvent],
        runs: [WorkRun],
        span: Span,
        offset: Int = 0,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> FocusDayFold {
        let today = calendar.startOfDay(for: now)
        let dates = (0..<span.rawValue).compactMap { index in
            calendar.date(byAdding: .day, value: index - span.rawValue * (offset + 1), to: today)
                .map { calendar.startOfDay(for: $0) }
        }
        guard let first = dates.first,
              let end = calendar.date(byAdding: .day, value: -span.rawValue * offset, to: today)
                .map({ calendar.startOfDay(for: $0) }) else { return .empty }

        struct Piece { var id, taskID, title: String; var list: String?; var start, end: Date; var estimated: Bool }
        var pieces: [Piece] = []
        for (index, run) in runs.enumerated() {
            let runEnd = run.end ?? run.lastSeen
            guard runEnd > run.start, runEnd > first, run.start < end else { continue }
            pieces.append(Piece(id: "run-\(index)-\(run.start.timeIntervalSince1970)", taskID: run.taskID,
                                title: run.title, list: run.listID, start: run.start, end: runEnd, estimated: false))
        }
        let runsByTask = Dictionary(grouping: runs, by: \.taskID)
        for event in events {
            guard let seconds = event.recordedFocusSeconds else { continue }
            let stop = event.occurredAt, begin = stop.addingTimeInterval(-seconds)
            guard stop > first, begin < end else { continue }
            let timed = runsByTask[event.itemID]?.contains { run in
                run.start < stop.addingTimeInterval(runMatchTolerance)
                    && (run.end ?? run.lastSeen) > begin.addingTimeInterval(-runMatchTolerance)
            } ?? false
            guard !timed else { continue }
            pieces.append(Piece(id: event.id.uuidString, taskID: event.itemID, title: event.title,
                                list: event.reminderListIdentifier, start: begin, end: stop, estimated: true))
        }

        // Split at midnight so each day holds only its own part.
        var byDay: [Date: [Stretch]] = [:]
        for piece in pieces {
            var cursor = max(piece.start, first)
            let pieceEnd = min(piece.end, end)
            while cursor < pieceEnd {
                let day = calendar.startOfDay(for: cursor)
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                let partEnd = min(pieceEnd, next)
                // Clock time, so daylight saving days line up with the rest.
                func clockMinute(_ date: Date) -> Double {
                    guard date < next else { return Double(minutesPerDay) }
                    let parts = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: date)
                    return Double((parts.hour ?? 0) * 60 + (parts.minute ?? 0))
                        + (Double(parts.second ?? 0) + Double(parts.nanosecond ?? 0) / 1e9) / 60
                }
                byDay[day, default: []].append(Stretch(
                    id: "\(piece.id)@\(day.timeIntervalSince1970)", taskID: piece.taskID, title: piece.title,
                    listIdentifier: piece.list, start: cursor, end: partEnd,
                    startMinute: clockMinute(cursor), endMinute: max(clockMinute(cursor), clockMinute(partEnd)),
                    isEstimated: piece.estimated
                ))
                cursor = partEnd
            }
        }

        let days = dates.map { date in
            Day(date: date, stretches: (byDay[date] ?? []).sorted { ($0.start, $0.id) < ($1.start, $1.id) })
        }
        var density = Array(repeating: 0, count: minutesPerDay)
        for day in days where day.counts {
            var seen = Array(repeating: false, count: minutesPerDay)
            for stretch in day.stretches {
                let lower = max(0, Int(stretch.startMinute)), upper = min(minutesPerDay, Int(stretch.endMinute.rounded(.up)))
                if lower < upper { for minute in lower..<upper { seen[minute] = true } }
            }
            for minute in 0..<minutesPerDay where seen[minute] { density[minute] += 1 }
        }

        var primeTime: Range<Int>?
        var best = 0
        for start in stride(from: 0, through: minutesPerDay - primeLength, by: 5) {
            let total = density[start..<(start + primeLength)].reduce(0, +)
            if total > best { best = total; primeTime = start..<(start + primeLength) }
        }
        let primeDays = primeTime.map { window in
            days.filter { day in
                day.counts && FocusOverlap.union(day.stretches.map { stretch in
                    max(stretch.startMinute, Double(window.lowerBound))..<max(stretch.startMinute, Double(window.lowerBound),
                                                                              min(stretch.endMinute, Double(window.upperBound)))
                }).reduce(0) { $0 + $1.upperBound - $1.lowerBound } >= primeDayMinutes
            }.count
        } ?? 0

        return FocusDayFold(span: span, days: days, density: density, primeTime: primeTime, primeDays: primeDays)
    }

    /// Each stretch is one translucent layer of the same color. Layers are set so the most-shared minute
    /// is 95% solid, so the whole range from one faint layer to solid is always used.
    static func layerOpacity(peak: Int) -> Double {
        max(0.1, 1 - pow(0.05, 1 / Double(max(1, peak))))
    }

    /// How solid `layers` overlapping layers look.
    static func solidity(layers: Int, peak: Int) -> Double {
        1 - pow(1 - layerOpacity(peak: peak), Double(layers))
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted(), middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    /// Rounded to 5 minutes, like the times shown.
    static func roundedMinute(_ minute: Double) -> Int { Int((minute / 5).rounded()) * 5 }

    /// A clock time on a day without a daylight saving change, for formatting minutes of the day.
    static func clockDate(_ minute: Int, calendar: Calendar = .current) -> Date {
        calendar.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: minute / 60, minute: minute % 60)) ?? Date()
    }

    static func time(_ minute: Int, calendar: Calendar = .current) -> String {
        clockDate(minute, calendar: calendar).formatted(date: .omitted, time: .shortened)
    }
}
