import Foundation

struct DailyPlanBlock: Identifiable, Codable, Equatable {
    enum State: String, Codable { case pending, started, completed, needsReplan }
    var id: String { taskID }
    var taskID: String
    var title: String
    var taskTypeListID: String?
    var startDate: Date
    var durationMinutes: Int
    var state: State = .pending
    var lastNotifiedAt: Date?
    var snoozedUntil: Date?
    var endDate: Date { startDate.addingTimeInterval(Double(durationMinutes) * 60) }
    var interval: DateInterval { DateInterval(start: startDate, end: endDate) }

    init(task: TaskItem, startDate: Date, durationMinutes: Int) {
        taskID = task.id
        title = task.focusTitle
        taskTypeListID = task.reminderListIdentifier
        self.startDate = startDate
        self.durationMinutes = durationMinutes
    }

    func isDue(at now: Date) -> Bool {
        state == .pending && now >= startDate && now < endDate &&
            (snoozedUntil.map { now >= $0 } ?? (lastNotifiedAt == nil))
    }
}

struct DailyCalendarPlan: Codable, Equatable {
    var day: Date
    var timeZoneIdentifier: String
    var blocks: [DailyPlanBlock]
}

struct ScheduleOccurrence: Identifiable {
    var id: String
    var event: ScheduleEvent
    var startDate: Date
    var endDate: Date
}

/// Shared occurrence expansion for Weekly Calendar, Plan Today and conflict validation.
enum CalendarScheduleRules {
    static func occurrences(
        events: [ScheduleEvent], exceptions: [ScheduleEventException], on date: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) -> [ScheduleOccurrence] {
        let day = calendar.startOfDay(for: date)
        let nextDay = calendar.date(byAdding: .day, value: 1, to: day)!
        let weekday = Weekday(rawValue: calendar.component(.weekday, from: day))
        return events.compactMap { event in
            if event.recurrence == .none {
                guard event.endDate > day, event.startDate < nextDay else { return nil }
            } else {
                guard day >= calendar.startOfDay(for: event.startDate),
                      event.recurrenceEndDate.map({ day <= $0 }) ?? true,
                      event.weekdays.isEmpty
                        ? calendar.component(.weekday, from: event.startDate) == calendar.component(.weekday, from: day)
                        : weekday.map(event.weekdays.contains) ?? false else { return nil }
            }
            let exception = exceptions.last {
                $0.scheduleEventID == event.id &&
                    (calendar.isDate($0.originalStartDate, inSameDayAs: day) ||
                        ($0.appliesToOccurrenceAndFuture && day >= $0.originalStartDate))
            }
            guard exception?.cancelsOccurrence != true else { return nil }
            var value = event
            value.title = exception?.replacementTitle ?? event.title
            let start: Date
            let end: Date
            if event.isAllDay {
                start = day; end = nextDay
            } else if event.recurrence == .none {
                start = exception?.replacementStartDate ?? event.startDate
                end = exception?.replacementEndDate ?? event.endDate
            } else {
                let s = calendar.dateComponents([.hour, .minute], from: event.startDate)
                let e = calendar.dateComponents([.hour, .minute], from: event.endDate)
                start = exception?.replacementStartDate ?? calendar.date(bySettingHour: s.hour ?? 0, minute: s.minute ?? 0, second: 0, of: day)!
                let endDay = calendar.isDate(event.startDate, inSameDayAs: event.endDate) ? day : nextDay
                end = exception?.replacementEndDate ?? calendar.date(bySettingHour: e.hour ?? 0, minute: e.minute ?? 0, second: 0, of: endDay)!
            }
            return ScheduleOccurrence(id: event.id.uuidString + "-" + String(start.timeIntervalSinceReferenceDate), event: value, startDate: start, endDate: max(end, start.addingTimeInterval(15 * 60)))
        }
    }
}

struct DailyPlanCalendarContext {
    var availability: [AvailabilityBlock]
    var events: [ScheduleOccurrence]
    var externalEvents: [CalendarEventSnapshot]
    var anchors: [LongTermAnchor]

    @MainActor
    init(on day: Date, store: LongTermStore? = nil, calendar: Calendar = .autoupdatingCurrent) {
        let store = store ?? .shared
        availability = store.availabilityBlocks
        events = CalendarScheduleRules.occurrences(events: store.scheduleEvents, exceptions: store.scheduleExceptions, on: day, calendar: calendar)
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: day))!
        externalEvents = store.externalCalendarEvents.filter {
            !$0.isOwnedSchedule && !$0.isOwnedAnchor && $0.startDate < end && $0.endDate > calendar.startOfDay(for: day)
        }
        anchors = store.anchors.filter { $0.startDate < end && $0.endDate > calendar.startOfDay(for: day) }
    }

    init(availability: [AvailabilityBlock], events: [ScheduleOccurrence] = [], externalEvents: [CalendarEventSnapshot] = [], anchors: [LongTermAnchor] = []) {
        self.availability = availability; self.events = events
        self.externalEvents = externalEvents; self.anchors = anchors
    }
}

enum DailyPlanRules {
    static func snappedMinutes(_ minutes: Double) -> Int { Int((minutes / 15).rounded()) * 15 }

    static func validation(
        _ block: DailyPlanBlock, task: TaskItem, on day: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) -> String? {
        guard !task.isCompleted else { return "This task is already completed." }
        let parts = calendar.dateComponents([.minute, .second], from: block.startDate)
        guard (15...240).contains(block.durationMinutes), block.durationMinutes % 15 == 0,
              (parts.minute ?? 0) % 15 == 0, (parts.second ?? 0) == 0 else {
            return "Use a 15-minute start and a duration of 15–240 minutes."
        }
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start)!
        guard block.startDate >= start, block.endDate <= end else { return "Keep this task within the selected day." }
        return nil
    }

    /// Show overlapping manual choices side by side, as a calendar does.
    static func columns(for blocks: [DailyPlanBlock]) -> [String: (index: Int, count: Int)] {
        var result: [String: (index: Int, count: Int)] = [:]
        var group: [(id: String, column: Int)] = []
        var ends: [Date] = []
        func finishGroup() {
            for item in group { result[item.id] = (item.column, ends.count) }
        }
        for block in blocks.sorted(by: { $0.startDate == $1.startDate ? $0.id < $1.id : $0.startDate < $1.startDate }) {
            if let end = ends.max(), block.startDate >= end {
                finishGroup(); group.removeAll(); ends.removeAll()
            }
            let column = ends.firstIndex(where: { $0 <= block.startDate }) ?? ends.count
            if column == ends.count { ends.append(block.endDate) }
            else { ends[column] = block.endDate }
            group.append((block.id, column))
        }
        finishGroup()
        return result
    }
}
