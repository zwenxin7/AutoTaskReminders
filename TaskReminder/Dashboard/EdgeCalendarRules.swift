import Foundation

struct EdgeCalendarEntry: Identifiable, Equatable {
    enum Source: Equatable {
        case event, planned(taskID: String, blockID: String), anchor(taskID: String, anchorID: UUID), deadline(taskID: String)
        /// Recorded work or a finish. Never a plan, so it can't be dragged.
        case work(taskID: String)
    }
    enum Status: Equatable {
        case none, missed, worked, done
        /// A session that is open now. Paused sessions aren't running.
        case live(running: Bool)
        /// Finished without the timer: a moment, not a length of time.
        case finished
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
    var status: Status = .none
    /// Work: the runs in this block. Breaks of up to 15 minutes stay in one block.
    var runs: [DateInterval] = []
    /// Timed work, without breaks. Nil when nothing was timed.
    var focus: TimeInterval?
    var completedAt: Date?
    /// An open session's planned end, shown as an outline past the work so far.
    var plannedEnd: Date?
    /// Planned sessions and TaskReminder's own one-time events, which can be moved, resized or removed here.
    var editable = false
    var minimumMinutes = DailyPlanRules.minimumMinutes
    var maximumMinutes = 1_440
    /// Set for an event saved in TaskReminder that doesn't repeat.
    var eventID: UUID?
    var deadline: Date?

    var isDeadline: Bool { if case .deadline = source { return true }; return false }
    var isWork: Bool { if case .work = source { return true }; return false }
    var isDone: Bool { status == .done || status == .finished }
    var taskID: String? {
        switch source {
        case .event: return nil
        case .planned(let id, _), .anchor(let id, _), .deadline(let id), .work(let id): return id
        }
    }
    var kind: String {
        switch source {
        case .event: return "Event"
        case .planned, .anchor: return status == .missed ? "Needs replan" : "Scheduled task"
        case .deadline: return status == .done ? "Deadline, done" : "Deadline"
        case .work:
            switch status {
            case .done, .finished: return "Done"
            case .live(let running): return running ? "In progress" : "Paused"
            default: return "Worked"
            }
        }
    }
}

/// What happened, as opposed to what was planned.
struct EdgeCalendarWork {
    var runs: [WorkRun] = []
    /// Recently completed tasks, with when they were completed.
    var completed: [TaskItem] = []
    var addedStarts: [String: Date] = [:]
    /// Tasks with an open session, and whether its timer is running.
    var sessions: [String: Bool] = [:]
    var now = Date()

    static let breakLimit: TimeInterval = 15 * 60
}

enum EdgeCalendarRules {
    static func entries(on date: Date, tasks: [TaskItem], blocks: [DailyPlanBlock],
                        events: [ScheduleEvent], exceptions: [ScheduleEventException],
                        external: [CalendarEventSnapshot], anchors: [LongTermAnchor] = [],
                        colors: [String: String] = [:], work: EdgeCalendarWork? = nil,
                        calendar: Calendar = .autoupdatingCurrent) -> [EdgeCalendarEntry] {
        let day = calendar.startOfDay(for: date)
        let next = calendar.date(byAdding: .day, value: 1, to: day)!
        let taskMap = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func overlaps(_ start: Date, _ end: Date) -> Bool { start < next && end > day }
        func color(_ task: TaskItem?) -> String { colors[task?.reminderListIdentifier ?? ""] ?? "#5B8DEF" }
        let work = work ?? EdgeCalendarWork()
        // A reopened task can still be in the last completed list that was read.
        let finished = Dictionary(work.completed.filter { $0.completedAt != nil && taskMap[$0.id].map(\.isCompleted) != false }
            .map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let worked = Dictionary(grouping: work.runs, by: \.taskID)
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
            let ownsOneTime = event.recurrence == .none && !event.isAllDay
            result.append(.init(id: "schedule:\(occurrence.id)", title: event.title,
                                start: occurrence.startDate, end: occurrence.endDate, allDay: event.isAllDay,
                                colorHex: event.colorHex, source: .event,
                                detail: [event.location, event.notes].filter { !$0.isEmpty }.joined(separator: "\n"),
                                editable: ownsOneTime, eventID: ownsOneTime ? event.id : nil))
        }
        // Work replaces its plan: a session that was started, or worked on during its time.
        func wasWorked(_ taskID: String, _ start: Date, _ end: Date) -> Bool {
            worked[taskID]?.contains { $0.start < end && ($0.end ?? work.now) > start } == true
        }
        for block in blocks where overlaps(block.startDate, block.endDate) {
            let task = taskMap[block.taskID]
            guard block.state != .completed, finished[block.taskID] == nil || task?.isCompleted == false else { continue }
            if block.state == .started, worked[block.taskID] != nil { continue }
            if block.state == .needsReplan, wasWorked(block.taskID, block.startDate, block.endDate) { continue }
            let open = task.map { !$0.isCompleted } == true
            result.append(.init(id: "block:\(block.id)", title: task?.focusTitle ?? block.title,
                                start: block.startDate, end: block.endDate, allDay: false, colorHex: color(task),
                                source: .planned(taskID: block.taskID, blockID: block.id),
                                canStart: open && [.pending, .started].contains(block.state),
                                status: block.state == .needsReplan ? .missed : .none,
                                editable: open && [.pending, .needsReplan].contains(block.state),
                                deadline: task.flatMap { DeadlineColumnRules.deadline(for: $0, calendar: calendar) }))
        }
        for anchor in anchors where overlaps(anchor.startDate, anchor.endDate) {
            let task = taskMap[anchor.reminderID]
            if anchor.state == .started, worked[anchor.reminderID] != nil { continue }
            let open = task.map { !$0.isCompleted } == true
            result.append(.init(id: "anchor:\(anchor.id)", title: task?.focusTitle ?? anchor.title,
                                start: anchor.startDate, end: anchor.endDate, allDay: false, colorHex: color(task),
                                source: .anchor(taskID: anchor.reminderID, anchorID: anchor.id),
                                canStart: open && [.planned, .started].contains(anchor.state),
                                status: anchor.state == .needsReplan ? .missed : .none,
                                editable: open && [.planned, .needsReplan].contains(anchor.state),
                                minimumMinutes: 25, maximumMinutes: 1_440))
        }
        for task in taskMap.values where !task.isCompleted {
            guard let due = task.dueDate, due >= day, due < next else { continue }
            result.append(.init(id: "deadline:\(task.id)", title: task.focusTitle, start: due, end: due,
                                allDay: !task.dueDateHasTime, colorHex: color(task), source: .deadline(taskID: task.id), canStart: true))
        }
        for task in finished.values {
            guard let due = task.dueDate, due >= day, due < next else { continue }
            result.append(.init(id: "deadline:\(task.id)", title: task.focusTitle, start: due, end: due,
                                allDay: !task.dueDateHasTime, colorHex: color(task), source: .deadline(taskID: task.id), status: .done))
        }
        result += workEntries(day: day, next: next, worked: worked, finished: finished, tasks: taskMap,
                              blocks: blocks, work: work, color: { colors[$0 ?? ""] ?? "#5B8DEF" })
        return result.sorted { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start }
    }

    /// Runs separated by a short break make one block. A longer break starts another, so it doesn't look like work.
    static func stretches(_ runs: [WorkRun], now: Date) -> [(interval: DateInterval, runs: [DateInterval])] {
        var result: [(interval: DateInterval, runs: [DateInterval])] = []
        for run in runs.sorted(by: { $0.start < $1.start }) {
            let run = DateInterval(start: run.start, end: max(run.start, run.end ?? now))
            if let last = result.last, run.start.timeIntervalSince(last.interval.end) <= EdgeCalendarWork.breakLimit {
                result[result.count - 1] = (DateInterval(start: last.interval.start, end: max(last.interval.end, run.end)), last.runs + [run])
            } else { result.append((run, [run])) }
        }
        return result
    }

    private static func workEntries(day: Date, next: Date, worked: [String: [WorkRun]], finished: [String: TaskItem],
                                    tasks: [String: TaskItem], blocks: [DailyPlanBlock], work: EdgeCalendarWork,
                                    color: (String?) -> String) -> [EdgeCalendarEntry] {
        var result: [EdgeCalendarEntry] = []
        for taskID in Set(worked.keys).union(finished.keys).sorted() {
            let runs = worked[taskID] ?? []
            let done = finished[taskID]
            let task = done ?? tasks[taskID]
            let title = task?.focusTitle ?? runs.last?.title ?? "Task"
            let hex = color(task?.reminderListIdentifier ?? runs.last?.listID)
            let parts = stretches(runs, now: work.now)
            let doneAt = done?.completedAt
            var showsFinish = false
            for (index, part) in parts.enumerated() {
                let isLast = index == parts.count - 1
                var entry = EdgeCalendarEntry(id: "work:\(taskID):\(Int(part.interval.start.timeIntervalSinceReferenceDate))", title: title,
                    start: part.interval.start, end: part.interval.end, allDay: false, colorHex: hex, source: .work(taskID: taskID),
                    status: .worked, runs: part.runs, focus: part.runs.reduce(0) { $0 + $1.duration })
                // Each task has one check, where it was finished.
                if isLast, let doneAt, doneAt >= part.interval.start, doneAt.timeIntervalSince(part.interval.end) <= EdgeCalendarWork.breakLimit {
                    entry.status = .done; entry.end = max(part.interval.end, doneAt); entry.completedAt = doneAt; showsFinish = true
                } else if isLast, done == nil, let running = work.sessions[taskID] {
                    entry.status = .live(running: running)
                    if let block = blocks.first(where: { $0.taskID == taskID && $0.state == .started }) {
                        // Starting early keeps the planned length. Starting late keeps the planned end.
                        entry.plannedEnd = max(entry.end, min(block.endDate, entry.start.addingTimeInterval(block.endDate.timeIntervalSince(block.startDate))))
                    }
                }
                if entry.start < next && max(entry.end, entry.plannedEnd ?? entry.end) >= day { result.append(entry) }
            }
            guard let doneAt, !showsFinish, doneAt >= day, doneAt < next else { continue }
            if let added = work.addedStarts[taskID], added < doneAt {
                result.append(.init(id: "work:\(taskID):added", title: title, start: added, end: doneAt, allDay: false, colorHex: hex,
                                    source: .work(taskID: taskID), status: .done, completedAt: doneAt))
            } else {
                result.append(.init(id: "work:\(taskID):finished", title: title, start: doneAt, end: doneAt, allDay: false, colorHex: hex,
                                    source: .work(taskID: taskID), status: .finished, completedAt: doneAt))
            }
        }
        return result
    }

    /// How many tasks were finished on the day, and how long was timed.
    static func summary(on date: Date, work: EdgeCalendarWork, calendar: Calendar = .autoupdatingCurrent) -> (done: Int, focus: TimeInterval) {
        let day = calendar.startOfDay(for: date)
        let next = calendar.date(byAdding: .day, value: 1, to: day)!
        let done = Set(work.completed.filter { $0.completedAt.map { $0 >= day && $0 < next } == true }.map(\.id)).count
        let focus = work.runs.reduce(0.0) { total, run in
            total + max(0, min(next, run.end ?? work.now).timeIntervalSince(max(day, run.start)))
        }
        return (done, focus)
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
