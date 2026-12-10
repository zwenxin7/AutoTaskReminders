import Foundation

struct DailyPlanBlock: Identifiable, Codable, Equatable {
    enum State: String, Codable {
        case pending, started, completed, needsReplan
        /// A missed session whose time was spread onto later sessions. It stays as a record only.
        case moved
    }
    var id: String
    var taskID: String
    var title: String
    var taskTypeListID: String?
    var startDate: Date
    var durationMinutes: Int
    var state: State = .pending
    var lastNotifiedAt: Date?
    var snoozedUntil: Date?
    /// A name chosen by the planner, such as "Catch up: Draft". Nil shows the task's title.
    var label: String?
    var displayTitle: String { label ?? title }
    var endDate: Date { startDate.addingTimeInterval(Double(durationMinutes) * 60) }
    var interval: DateInterval { DateInterval(start: startDate, end: endDate) }

    init(task: TaskItem, startDate: Date, durationMinutes: Int) {
        id = UUID().uuidString
        taskID = task.id
        title = task.focusTitle
        taskTypeListID = task.reminderListIdentifier
        self.startDate = startDate
        self.durationMinutes = durationMinutes
    }

    private enum CodingKeys: String, CodingKey {
        case id, taskID, title, taskTypeListID, startDate, durationMinutes, state, lastNotifiedAt, snoozedUntil, label
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        taskID = try values.decode(String.self, forKey: .taskID)
        title = try values.decode(String.self, forKey: .title)
        taskTypeListID = try values.decodeIfPresent(String.self, forKey: .taskTypeListID)
        startDate = try values.decode(Date.self, forKey: .startDate)
        durationMinutes = try values.decode(Int.self, forKey: .durationMinutes)
        // A state this version doesn't know (from a newer app) reads as needing a new time
        // rather than making every saved plan unreadable.
        let rawState = try values.decodeIfPresent(String.self, forKey: .state)
        state = rawState.map { State(rawValue: $0) ?? .needsReplan } ?? .pending
        label = try values.decodeIfPresent(String.self, forKey: .label)
        lastNotifiedAt = try values.decodeIfPresent(Date.self, forKey: .lastNotifiedAt)
        snoozedUntil = try values.decodeIfPresent(Date.self, forKey: .snoozedUntil)
        // Legacy plans had one block per task/day. Keep their identity stable across reads
        // until the next save writes the new explicit ID.
        id = try values.decodeIfPresent(String.self, forKey: .id)
            ?? "legacy-\(taskID)-\(startDate.timeIntervalSinceReferenceDate)"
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
    var originalStartDate: Date? = nil
    var recurrenceIdentity: Date { originalStartDate ?? startDate }
}

/// Shared occurrence expansion for Weekly Calendar, Plan Today and conflict validation.
enum CalendarScheduleRules {
    static func occurrences(
        events: [ScheduleEvent], exceptions: [ScheduleEventException], on date: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) -> [ScheduleOccurrence] {
        let day = calendar.startOfDay(for: date)
        let nextDay = calendar.date(byAdding: .day, value: 1, to: day)!
        var result: [ScheduleOccurrence] = []
        for event in events {
            let edits = exceptions.filter { $0.scheduleEventID == event.id }
            if event.recurrence == .none {
                guard event.startDate < nextDay, event.endDate > day else { continue }
                result.append(ScheduleOccurrence(id: event.id.uuidString, event: event, startDate: event.startDate, endDate: event.endDate))
                continue
            }
            // Include occurrences moved in from another date, and overnight tails.
            var candidateDays: Set<Date> = [day, calendar.date(byAdding: .day, value: -1, to: day)!]
            for edit in edits {
                if let replacement = edit.replacementStartDate {
                    let shift = calendar.dateComponents([.day], from: calendar.startOfDay(for: edit.originalStartDate), to: calendar.startOfDay(for: replacement)).day ?? 0
                    candidateDays.insert(calendar.date(byAdding: .day, value: -shift, to: day)!)
                    candidateDays.insert(calendar.date(byAdding: .day, value: -shift - 1, to: day)!)
                }
            }
            for candidate in candidateDays.sorted() {
                guard candidate >= calendar.startOfDay(for: event.startDate),
                      event.recurrenceEndDate.map({ candidate <= calendar.startOfDay(for: $0) }) ?? true else { continue }
                let weekday = Weekday(rawValue: calendar.component(.weekday, from: candidate))
                let matches = event.weekdays.isEmpty
                    ? calendar.component(.weekday, from: event.startDate) == calendar.component(.weekday, from: candidate)
                    : weekday.map(event.weekdays.contains) ?? false
                guard matches else { continue }
                let startParts = calendar.dateComponents([.hour, .minute], from: event.startDate)
                let baseStart = calendar.date(bySettingHour: startParts.hour ?? 0, minute: startParts.minute ?? 0, second: 0, of: candidate)!
                let edit = edits.last {
                    calendar.isDate($0.originalStartDate, inSameDayAs: candidate) ||
                    ($0.appliesToOccurrenceAndFuture && candidate >= calendar.startOfDay(for: $0.originalStartDate))
                }
                guard edit?.cancelsOccurrence != true else { continue }
                var value = event
                value.title = edit?.replacementTitle ?? event.title
                let start: Date
                let end: Date
                if let replacement = edit?.replacementStartDate, let replacementEnd = edit?.replacementEndDate {
                    if edit?.appliesToOccurrenceAndFuture == true {
                        let shift = calendar.dateComponents([.day], from: calendar.startOfDay(for: edit!.originalStartDate), to: calendar.startOfDay(for: replacement)).day ?? 0
                        let target = calendar.date(byAdding: .day, value: shift, to: candidate)!
                        let clock = calendar.dateComponents([.hour, .minute], from: replacement)
                        start = calendar.date(bySettingHour: clock.hour ?? 0, minute: clock.minute ?? 0, second: 0, of: target)!
                        end = start.addingTimeInterval(replacementEnd.timeIntervalSince(replacement))
                    } else { start = replacement; end = replacementEnd }
                } else if event.isAllDay {
                    start = candidate; end = calendar.date(byAdding: .day, value: 1, to: candidate)!
                } else {
                    start = baseStart
                    let endParts = calendar.dateComponents([.hour, .minute], from: event.endDate)
                    let endDay = calendar.isDate(event.startDate, inSameDayAs: event.endDate) ? candidate : calendar.date(byAdding: .day, value: 1, to: candidate)!
                    end = calendar.date(bySettingHour: endParts.hour ?? 0, minute: endParts.minute ?? 0, second: 0, of: endDay)!
                }
                guard start < nextDay, end > day else { continue }
                result.append(ScheduleOccurrence(id: event.id.uuidString + "-" + String(baseStart.timeIntervalSinceReferenceDate), event: value, startDate: start, endDate: max(end, start.addingTimeInterval(900)), originalStartDate: baseStart))
            }
        }
        return result.sorted { $0.startDate < $1.startDate }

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
    /// A session can be as short as this and last until the end of its day.
    static let minimumMinutes = 10

    static func snappedMinutes(_ minutes: Double) -> Int { Int((minutes / 15).rounded()) * 15 }

    static func validation(
        _ block: DailyPlanBlock, task: TaskItem, on day: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) -> String? {
        guard !task.isCompleted else { return "This task is already completed." }
        guard block.durationMinutes >= minimumMinutes, calendar.component(.second, from: block.startDate) == 0 else {
            return "Use a minute-precision start and a length of at least \(minimumMinutes) minutes."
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
