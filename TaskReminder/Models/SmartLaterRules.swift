import Foundation

struct LaterBusyTime: Equatable {
    var interval: DateInterval
    var title: String
}

struct LaterSuggestions: Equatable {
    var slots: [DateInterval] = []
    /// No free time fits the whole session, so the slots are shorter.
    var isPartial = false
}

/// Finds the next free time without reading or changing any stored data.
enum SmartLaterRules {
    static let minimumDelay: TimeInterval = 30 * 60
    static let buffer: TimeInterval = 5 * 60
    static let searchDays = 7
    static let sessionRange = 15...240
    private static let step: TimeInterval = 15 * 60

    static func sessionMinutes(for taskMinutes: Int) -> Int {
        let bounded = min(max(taskMinutes, sessionRange.lowerBound), sessionRange.upperBound)
        return min((bounded + 14) / 15 * 15, sessionRange.upperBound)
    }

    /// An overdue deadline no longer limits the search.
    static func searchLimit(deadline: Date?, now: Date, calendar: Calendar) -> Date {
        let horizon = calendar.date(byAdding: .day, value: searchDays, to: now)!
        guard let deadline, deadline > now else { return horizon }
        return min(deadline, horizon)
    }

    static func suggestions(minutes: Int, now: Date, limit: Date, busy: [LaterBusyTime],
                            hours: [DateInterval]) -> LaterSuggestions {
        let gaps = freeGaps(from: now.addingTimeInterval(minimumDelay), to: limit, busy: busy, hours: hours)
        let length = TimeInterval(minutes * 60)
        let full = gaps.filter { $0.duration >= length }.prefix(3)
            .map { DateInterval(start: $0.start, duration: length) }
        guard full.isEmpty else { return LaterSuggestions(slots: full) }
        let partial = gaps.compactMap { gap -> DateInterval? in
            let available = (gap.duration / step).rounded(.down) * step
            return available >= step ? DateInterval(start: gap.start, duration: available) : nil
        }.prefix(3)
        return LaterSuggestions(slots: Array(partial), isPartial: !partial.isEmpty)
    }

    /// Checks a displayed time against fresh calendar data. Waiting in the popup does not make an
    /// otherwise free time invalid until it starts.
    static func isStillFree(_ slot: DateInterval, now: Date, limit: Date, busy: [LaterBusyTime],
                            hours: [DateInterval]) -> Bool {
        slot.start > now && slot.end <= limit &&
            hours.contains { $0.start <= slot.start && slot.end <= $0.end } &&
            !busy.contains { slot.start < $0.interval.end.addingTimeInterval(buffer) &&
                $0.interval.start.addingTimeInterval(-buffer) < slot.end }
    }

    private static func freeGaps(from start: Date, to limit: Date, busy: [LaterBusyTime],
                                 hours: [DateInterval]) -> [DateInterval] {
        let blocked = busy.map {
            DateInterval(start: $0.interval.start.addingTimeInterval(-buffer),
                         end: $0.interval.end.addingTimeInterval(buffer))
        }
        return subtract(blocked, from: hours).compactMap { gap in
            let end = min(gap.end, limit)
            // Every current time zone offset is a multiple of 15 minutes.
            let mark = (max(gap.start, start).timeIntervalSinceReferenceDate / step).rounded(.up) * step
            let begin = Date(timeIntervalSinceReferenceDate: mark)
            return end > begin ? DateInterval(start: begin, end: end) : nil
        }
    }

    /// Times when reminders can appear, split at midnight because a session stays within one day.
    /// When Active Hours covers the whole day, suggestions stay between 8 AM and 10 PM.
    static func reminderHours(settings: SettingsModel, from now: Date, calendar: Calendar,
                              days dayCount: Int = searchDays) -> [DateInterval] {
        let today = calendar.startOfDay(for: now)
        let days = (-1...max(dayCount, 0)).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
        func time(_ minutes: Int, on day: Date) -> Date {
            guard minutes < 1_440 else {
                return time(minutes - 1_440, on: calendar.date(byAdding: .day, value: 1, to: day)!)
            }
            return calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day) ?? day
        }
        // Settings include their final minute, matching CalendarDetector.
        func window(_ start: Int, _ end: Int, on day: Date) -> DateInterval? {
            let first = time(start, on: day)
            let last = time(start <= end ? end + 1 : end + 1 + 1_440, on: day)
            return last > first ? DateInterval(start: first, end: last) : nil
        }
        var start = settings.activeTimeStartMinutes ?? 0
        var end = settings.activeTimeEndMinutes ?? 1_439
        if start == 0 && end >= 1_439 { start = 8 * 60; end = 22 * 60 - 1 }

        let active = days.compactMap { window(start, end, on: $0) }
        let quiet = days.flatMap { day -> [DateInterval] in
            let weekday = calendar.component(.weekday, from: day)
            return settings.dndSlots.filter { $0.dayOfWeek == nil || $0.dayOfWeek == weekday }
                .compactMap { window($0.startMinutes, $0.endMinutes, on: day) }
        }
        return subtract(quiet, from: active).flatMap { interval -> [DateInterval] in
            let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: interval.start))!
            guard interval.end > midnight else { return [interval] }
            return [DateInterval(start: interval.start, end: midnight), DateInterval(start: midnight, end: interval.end)]
        }.filter { $0.end > now && $0.duration > 0 }
    }

    private static func subtract(_ removed: [DateInterval], from intervals: [DateInterval]) -> [DateInterval] {
        let removed = removed.sorted { $0.start < $1.start }
        return intervals.sorted { $0.start < $1.start }.flatMap { interval -> [DateInterval] in
            var result: [DateInterval] = []
            var cursor = interval.start
            for item in removed where item.end > cursor && item.start < interval.end {
                if item.start > cursor { result.append(DateInterval(start: cursor, end: item.start)) }
                cursor = max(cursor, item.end)
            }
            if cursor < interval.end { result.append(DateInterval(start: cursor, end: interval.end)) }
            return result
        }
    }
}
