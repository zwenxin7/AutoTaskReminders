import Foundation

struct EdgeCalendarEntry: Identifiable, Equatable {
    enum Source: Equatable {
        case event, planned(taskID: String, blockID: String), anchor(taskID: String, anchorID: UUID), deadline(taskID: String)
    }
    var id: String
    var title: String
    var start: Date
    var end: Date
    var allDay: Bool
    var colorHex: String
    var source: Source
    var detail: String = ""
    var canStart = false

    var isDeadline: Bool { if case .deadline = source { return true }; return false }
    var kind: String {
        switch source {
        case .event: return "Event"
        case .planned, .anchor: return "Scheduled task"
        case .deadline: return "Deadline"
        }
    }
}

enum EdgeCalendarRules {
    static func entries(on date: Date, tasks: [TaskItem], blocks: [DailyPlanBlock],
                        events: [ScheduleEvent], exceptions: [ScheduleEventException],
                        external: [CalendarEventSnapshot], anchors: [LongTermAnchor] = [],
                        colors: [String: String] = [:], calendar: Calendar = .autoupdatingCurrent) -> [EdgeCalendarEntry] {
        let day = calendar.startOfDay(for: date)
        let next = calendar.date(byAdding: .day, value: 1, to: day)!
        let taskMap = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func overlaps(_ start: Date, _ end: Date) -> Bool { start < next && end > day }
        func color(_ task: TaskItem?) -> String { colors[task?.reminderListIdentifier ?? ""] ?? "#5B8DEF" }
        var result: [EdgeCalendarEntry] = []
        var seen = Set<String>()
        for event in external where !event.isOwnedSchedule && !event.isOwnedAnchor && overlaps(event.startDate, event.endDate) {
            // EventKit recurring occurrences may share an event identifier.
            let id = "external:\(event.calendarID):\(event.eventID):\(event.startDate.timeIntervalSinceReferenceDate)"
            guard seen.insert(id).inserted else { continue }
            result.append(.init(id: id, title: event.title, start: event.startDate, end: event.endDate,
                                allDay: event.isAllDay, colorHex: event.calendarColorHex, source: .event,
                                detail: [event.calendarTitle, event.location, event.notes].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")))
        }
        for occurrence in CalendarScheduleRules.occurrences(events: events, exceptions: exceptions, on: day, calendar: calendar) {
            let event = occurrence.event
            result.append(.init(id: "schedule:\(occurrence.id)", title: event.title,
                                start: occurrence.startDate, end: occurrence.endDate, allDay: event.isAllDay,
                                colorHex: event.colorHex, source: .event,
                                detail: [event.location, event.notes].filter { !$0.isEmpty }.joined(separator: "\n")))
        }
        for block in blocks where overlaps(block.startDate, block.endDate) {
            let task = taskMap[block.taskID]
            result.append(.init(id: "block:\(block.id)", title: task?.focusTitle ?? block.title,
                                start: block.startDate, end: block.endDate, allDay: false, colorHex: color(task),
                                source: .planned(taskID: block.taskID, blockID: block.id),
                                canStart: task.map { !$0.isCompleted } == true && [.pending, .started].contains(block.state)))
        }
        for anchor in anchors where overlaps(anchor.startDate, anchor.endDate) {
            let task = taskMap[anchor.reminderID]
            result.append(.init(id: "anchor:\(anchor.id)", title: task?.focusTitle ?? anchor.title,
                                start: anchor.startDate, end: anchor.endDate, allDay: false, colorHex: color(task),
                                source: .anchor(taskID: anchor.reminderID, anchorID: anchor.id),
                                canStart: task.map { !$0.isCompleted } == true && [.planned, .started].contains(anchor.state)))
        }
        for task in taskMap.values where !task.isCompleted {
            guard let due = task.dueDate, due >= day, due < next else { continue }
            result.append(.init(id: "deadline:\(task.id)", title: task.focusTitle, start: due, end: due,
                                allDay: !task.dueDateHasTime, colorHex: color(task), source: .deadline(taskID: task.id), canStart: true))
        }
        return result.sorted { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start }
    }

    /// Use elapsed time so both instances of a repeated DST hour stay distinct.
    static func hours(on day: Date, calendar: Calendar = .autoupdatingCurrent) -> Int {
        let start = calendar.startOfDay(for: day)
        return Int(calendar.date(byAdding: .day, value: 1, to: start)!.timeIntervalSince(start) / 3600)
    }

    static func layout(_ entries: [EdgeCalendarEntry], on day: Date, calendar: Calendar = .autoupdatingCurrent) -> [String: (Int, Int)] {
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start)!
        return CalendarGridRules.columns(entries.filter { !$0.allDay }.map {
            let clipped = max(start, min($0.start, end.addingTimeInterval(-60)))
            // A milestone needs a readable hit target, not a fabricated task duration.
            return ($0.id, DateInterval(start: clipped, end: max(clipped.addingTimeInterval(28 * 60), min(end, $0.end))))
        })
    }

    static func clusters(_ entries: [EdgeCalendarEntry]) -> [[EdgeCalendarEntry]] {
        var groups: [[EdgeCalendarEntry]] = []
        var current: [EdgeCalendarEntry] = []
        var end = Date.distantPast
        for entry in entries.filter({ !$0.allDay }).sorted(by: { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start }) {
            if entry.start >= end, !current.isEmpty { groups.append(current); current = [] }
            current.append(entry)
            end = current.count == 1 ? max(entry.end, entry.start.addingTimeInterval(28 * 60))
                : max(end, max(entry.end, entry.start.addingTimeInterval(28 * 60)))
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }
}
