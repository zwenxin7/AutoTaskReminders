import Foundation

enum Weekday: Int, Codable, CaseIterable, Hashable, Sendable {
    case sunday = 1
    case monday = 2
    case tuesday = 3
    case wednesday = 4
    case thursday = 5
    case friday = 6
    case saturday = 7

    static let mondayFirst: [Weekday] = [
        .monday, .tuesday, .wednesday, .thursday, .friday, .saturday, .sunday
    ]
}

enum ScheduleRecurrence: String, Codable, CaseIterable, Sendable {
    case none
    case weekly
}

enum AvailabilityRecurrence: String, Codable, CaseIterable, Sendable {
    case oneDate
    case daily
    case weekly
}

struct AvailabilityBlock: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var startDate: Date
    var endDate: Date
    var taskTypeListIDs: Set<String>
    var recurrence: AvailabilityRecurrence
    var weekdays: Set<Weekday>
    var recurrenceEndDate: Date?
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        startDate: Date,
        endDate: Date,
        taskTypeListIDs: Set<String>,
        recurrence: AvailabilityRecurrence = .oneDate,
        weekdays: Set<Weekday> = [],
        recurrenceEndDate: Date? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.startDate = startDate
        self.endDate = max(endDate, startDate.addingTimeInterval(15 * 60))
        self.taskTypeListIDs = taskTypeListIDs
        self.recurrence = recurrence
        self.weekdays = weekdays
        self.recurrenceEndDate = recurrenceEndDate
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

enum AvailabilityRules {
    static func occurrence(
        for block: AvailabilityBlock,
        on date: Date,
        calendar: Calendar = .current
    ) -> DateInterval? {
        let day = calendar.startOfDay(for: date)
        let firstDay = calendar.startOfDay(for: block.startDate)
        guard day >= firstDay else { return nil }
        if let recurrenceEndDate = block.recurrenceEndDate,
           day > calendar.startOfDay(for: recurrenceEndDate) {
            return nil
        }

        switch block.recurrence {
        case .oneDate:
            guard calendar.isDate(day, inSameDayAs: firstDay) else { return nil }
        case .daily:
            break
        case .weekly:
            let weekday = Weekday(rawValue: calendar.component(.weekday, from: day))
            let selected = block.weekdays.isEmpty
                ? Set([Weekday(rawValue: calendar.component(.weekday, from: firstDay))].compactMap { $0 })
                : block.weekdays
            guard weekday.map(selected.contains) == true else { return nil }
        }

        let startParts = calendar.dateComponents([.hour, .minute, .second], from: block.startDate)
        let endParts = calendar.dateComponents([.hour, .minute, .second], from: block.endDate)
        guard let start = calendar.date(
            bySettingHour: startParts.hour ?? 0,
            minute: startParts.minute ?? 0,
            second: startParts.second ?? 0,
            of: day
        ),
        let end = calendar.date(
            bySettingHour: endParts.hour ?? 0,
            minute: endParts.minute ?? 0,
            second: endParts.second ?? 0,
            of: day
        ),
        end > start else { return nil }
        return DateInterval(start: start, end: end)
    }

    static func eligibleTaskTypeIDs(
        at date: Date,
        blocks: [AvailabilityBlock],
        calendar: Calendar = .current
    ) -> Set<String> {
        blocks.reduce(into: Set<String>()) { result, block in
            guard let interval = occurrence(for: block, on: date, calendar: calendar),
                  date >= interval.start,
                  date < interval.end else {
                return
            }
            result.formUnion(block.taskTypeListIDs)
        }
    }

    static func isEligible(
        taskTypeListID: String?,
        at date: Date,
        blocks: [AvailabilityBlock],
        calendar: Calendar = .current
    ) -> Bool {
        guard let taskTypeListID else { return false }
        return eligibleTaskTypeIDs(at: date, blocks: blocks, calendar: calendar)
            .contains(taskTypeListID)
    }

    static func matchingIntervals(
        for taskTypeListID: String,
        on date: Date,
        blocks: [AvailabilityBlock],
        calendar: Calendar = .current
    ) -> [DateInterval] {
        let intervals = blocks.compactMap { block -> DateInterval? in
            guard block.taskTypeListIDs.contains(taskTypeListID) else { return nil }
            return occurrence(for: block, on: date, calendar: calendar)
        }
        return merge(intervals)
    }

    static func availableIntervals(
        for taskTypeListID: String,
        on date: Date,
        blocks: [AvailabilityBlock],
        busy: [CalendarBusyInterval],
        minimumMinutes: Int,
        calendar: Calendar = .current
    ) -> [DateInterval] {
        matchingIntervals(
            for: taskTypeListID,
            on: date,
            blocks: blocks,
            calendar: calendar
        ).flatMap { interval in
            CalendarAvailabilityCalculator.candidateGaps(
                activeRange: interval,
                busy: busy,
                minimumMinutes: minimumMinutes,
                maximumCount: .max
            )
        }
    }

    static func covers(
        _ interval: DateInterval,
        taskTypeListID: String,
        blocks: [AvailabilityBlock],
        calendar: Calendar = .current
    ) -> Bool {
        matchingIntervals(
            for: taskTypeListID,
            on: interval.start,
            blocks: blocks,
            calendar: calendar
        ).contains { $0.start <= interval.start && $0.end >= interval.end }
    }

    static func canPlaceAnchor(
        _ interval: DateInterval,
        taskTypeListID: String,
        blocks: [AvailabilityBlock],
        activeRange: DateInterval,
        busy: [CalendarBusyInterval],
        calendar: Calendar = .current
    ) -> Bool {
        guard activeRange.start <= interval.start,
              activeRange.end >= interval.end,
              covers(
                interval,
                taskTypeListID: taskTypeListID,
                blocks: blocks,
                calendar: calendar
              ) else {
            return false
        }
        return !busy.contains {
            $0.startDate < interval.end && $0.endDate > interval.start
        }
    }

    private static func merge(_ intervals: [DateInterval]) -> [DateInterval] {
        let sorted = intervals.sorted { $0.start < $1.start }
        var result: [DateInterval] = []
        for interval in sorted {
            guard let last = result.last, interval.start <= last.end else {
                result.append(interval)
                continue
            }
            result[result.count - 1] = DateInterval(
                start: last.start,
                end: max(last.end, interval.end)
            )
        }
        return result
    }
}

enum RecurringEditScope: String, Codable, CaseIterable, Sendable {
    case thisEvent
    case thisAndFutureEvents
    case allEvents
}

struct ScheduleEvent: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var title: String
    var location: String
    var notes: String
    var colorHex: String
    var startDate: Date
    var endDate: Date
    var isAllDay: Bool
    var recurrence: ScheduleRecurrence
    var weekdays: Set<Weekday>
    var recurrenceEndDate: Date?
    var alertOffsetMinutes: Int?
    var calendarEventID: String?
    var stableIdentity: String
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        title: String,
        location: String = "",
        notes: String = "",
        colorHex: String = "#5B8DEF",
        startDate: Date,
        endDate: Date,
        isAllDay: Bool = false,
        recurrence: ScheduleRecurrence = .none,
        weekdays: Set<Weekday> = [],
        recurrenceEndDate: Date? = nil,
        alertOffsetMinutes: Int? = nil,
        calendarEventID: String? = nil,
        stableIdentity: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.location = location
        self.notes = notes
        self.colorHex = colorHex
        self.startDate = startDate
        self.endDate = max(endDate, startDate.addingTimeInterval(Double(DailyPlanRules.minimumMinutes) * 60))
        self.isAllDay = isAllDay
        self.recurrence = recurrence
        self.weekdays = weekdays
        self.recurrenceEndDate = recurrenceEndDate
        self.alertOffsetMinutes = [5, 10, 15, 30].contains(alertOffsetMinutes) ? alertOffsetMinutes : nil
        self.calendarEventID = calendarEventID
        self.stableIdentity = stableIdentity ?? "taskreminder://schedule/\(id.uuidString)"
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

enum ScheduleExceptionKind: String, Codable, Sendable {
    case cancelled
    case cancelledFuture
    case override
    case futureSeriesSplit
}

struct ScheduleEventException: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var scheduleEventID: UUID
    var originalStartDate: Date
    var kind: ScheduleExceptionKind
    var replacementStartDate: Date?
    var replacementEndDate: Date?
    var replacementTitle: String?
    var createdAt: Date

    var appliesToOccurrenceAndFuture: Bool {
        kind == .futureSeriesSplit || kind == .cancelledFuture
    }

    var cancelsOccurrence: Bool {
        kind == .cancelled || kind == .cancelledFuture ||
            (kind == .futureSeriesSplit &&
                replacementStartDate == nil &&
                replacementEndDate == nil &&
                replacementTitle == nil)
    }
}

struct CalendarEventSnapshot: Identifiable, Equatable, Sendable {
    var id: String { eventID }
    var eventID: String
    var calendarID: String
    var calendarTitle: String
    var calendarColorHex: String
    var title: String
    var location: String?
    var notes: String?
    var startDate: Date
    var endDate: Date
    var isAllDay: Bool
    var isFree: Bool
    var isOwnedSchedule: Bool
    var isOwnedAnchor: Bool
    var stableIdentity: String?
}

struct CalendarBusyInterval: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var startDate: Date
    var endDate: Date
    var sourceID: String

    init(startDate: Date, endDate: Date, sourceID: String) {
        self.startDate = startDate
        self.endDate = endDate
        self.sourceID = sourceID
    }
}

enum LongTermHorizonKind: String, Codable, CaseIterable, Sendable {
    case targetDate
    case reviewDate
}

enum LongTermOutcomeMode: String, Codable, CaseIterable, Sendable {
    case percentage
    case milestone
}

enum LongTermPlanState: String, Codable, Sendable {
    case backlog
    case active
    case completed
    case paused
}

struct LongTermPlan: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var reminderID: String
    var title: String
    var taskTypeListIdentifier: String?
    var taskTypeListName: String?
    var state: LongTermPlanState
    var horizonKind: LongTermHorizonKind
    var horizonDate: Date
    var desiredAnchorsPerWeek: Int
    var minimumFocusMinutes: Int
    var outcomeMode: LongTermOutcomeMode
    var lastActiveWeekStart: Date?
    var lastValidProgressAt: Date?
    var waitingSince: Date
    var createdAt: Date
    var updatedAt: Date
    /// The user's own estimate of the work left in this commitment. Nil uses the Reminder's
    /// estimate (the sum of its steps), so older plans keep working unchanged.
    var effortMinutes: Int?

    /// Effective effort: the commitment's own estimate, else the task's estimate.
    func effectiveEffortMinutes(taskMinutes: Int?) -> Int? {
        effortMinutes ?? taskMinutes
    }

    init(
        id: UUID = UUID(),
        reminderID: String,
        title: String,
        taskTypeListIdentifier: String? = nil,
        taskTypeListName: String? = nil,
        state: LongTermPlanState = .backlog,
        horizonKind: LongTermHorizonKind = .reviewDate,
        horizonDate: Date,
        desiredAnchorsPerWeek: Int = 2,
        minimumFocusMinutes: Int = 25,
        outcomeMode: LongTermOutcomeMode = .milestone,
        lastActiveWeekStart: Date? = nil,
        lastValidProgressAt: Date? = nil,
        waitingSince: Date = Date(),
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        effortMinutes: Int? = nil
    ) {
        self.id = id
        self.reminderID = reminderID
        self.title = title
        self.taskTypeListIdentifier = taskTypeListIdentifier
        self.taskTypeListName = taskTypeListName
        self.state = state
        self.horizonKind = horizonKind
        self.horizonDate = horizonDate
        self.desiredAnchorsPerWeek = min(max(desiredAnchorsPerWeek, 1), 7)
        self.minimumFocusMinutes = max(minimumFocusMinutes, 1)
        self.outcomeMode = outcomeMode
        self.lastActiveWeekStart = lastActiveWeekStart
        self.lastValidProgressAt = lastValidProgressAt
        self.waitingSince = waitingSince
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.effortMinutes = effortMinutes.map { max($0, 0) }
    }
}

struct LongTermWeekCommitment: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var planID: UUID
    var weekStart: Date
    var isActive: Bool
    var allocatedAnchorCount: Int
    var progressBaseline: Double
    var outcomeMode: LongTermOutcomeMode
    var isConfirmed: Bool
    var obstacleNote: String?
    var createdAt: Date
    var updatedAt: Date
}

enum LongTermAnchorState: String, Codable, CaseIterable, Sendable {
    case planned
    case started
    case valid
    case missed
    case needsReplan
    case completed
    /// A missed session whose time was spread onto later sessions. It stays as a record only.
    case moved
}

struct LongTermAnchor: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var planID: UUID
    var weekCommitmentID: UUID
    var reminderID: String
    var title: String
    var startDate: Date
    var endDate: Date
    var state: LongTermAnchorState
    var recoveryOfAnchorID: UUID?
    var calendarEventID: String?
    var stableIdentity: String
    var reminderCount: Int
    var lastReminderAt: Date?
    var activeSeconds: TimeInterval
    var progressBaseline: Double
    var progressAfter: Double?
    var milestoneEvidence: String?
    var isManuallyScheduled: Bool?
    var sessionDedupeKeys: Set<String>
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        planID: UUID,
        weekCommitmentID: UUID,
        reminderID: String,
        title: String,
        startDate: Date,
        endDate: Date,
        state: LongTermAnchorState = .planned,
        recoveryOfAnchorID: UUID? = nil,
        calendarEventID: String? = nil,
        stableIdentity: String? = nil,
        reminderCount: Int = 0,
        lastReminderAt: Date? = nil,
        activeSeconds: TimeInterval = 0,
        progressBaseline: Double = 0,
        progressAfter: Double? = nil,
        milestoneEvidence: String? = nil,
        isManuallyScheduled: Bool? = nil,
        sessionDedupeKeys: Set<String> = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.planID = planID
        self.weekCommitmentID = weekCommitmentID
        self.reminderID = reminderID
        self.title = title
        self.startDate = startDate
        self.endDate = max(endDate, startDate.addingTimeInterval(25 * 60))
        self.state = state
        self.recoveryOfAnchorID = recoveryOfAnchorID
        self.calendarEventID = calendarEventID
        self.stableIdentity = stableIdentity ?? "taskreminder://long-term-anchor/\(id.uuidString)"
        self.reminderCount = min(max(reminderCount, 0), 2)
        self.lastReminderAt = lastReminderAt
        self.activeSeconds = max(activeSeconds, 0)
        self.progressBaseline = progressBaseline
        self.progressAfter = progressAfter
        self.milestoneEvidence = milestoneEvidence
        self.isManuallyScheduled = isManuallyScheduled
        self.sessionDedupeKeys = sessionDedupeKeys
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

struct LongTermAnchorSummary: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var planID: UUID
    var title: String
    var startDate: Date
    var endDate: Date
    var state: LongTermAnchorState
    var reminderCount: Int
}

struct LongTermWeekProposal: Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var weekStart: Date
    var plans: [LongTermPlan]
    var allocations: [UUID: Int]
    var commitments: [LongTermWeekCommitment]
    var anchors: [LongTermAnchor]
}

enum LongTermPlanningError: LocalizedError, Equatable {
    case noActivePlans
    case tooManyActivePlans
    case weeklyAnchorLimitExceeded(Int)
    case insufficientDays
    case weekAlreadyPlanned

    var errorDescription: String? {
        switch self {
        case .noActivePlans: return "Choose at least one long-term task."
        case .tooManyActivePlans: return "A week can contain at most three active long-term tasks."
        case .weeklyAnchorLimitExceeded(let count):
            return "The selected tasks require \(count) Anchors. Reduce the total to seven or less."
        case .insufficientDays: return "Not enough available time remains in the selected week for these focus blocks."
        case .weekAlreadyPlanned:
            return "This week is already planned. You can still drag its upcoming focus blocks to change them."
        }
    }
}

enum LongTermPlanningRules {
    static func mondayStart(
        for date: Date,
        calendar input: Calendar = .current
    ) -> Date {
        var calendar = input
        calendar.firstWeekday = 2
        let components = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        return calendar.date(from: components).map(calendar.startOfDay(for:))
            ?? calendar.startOfDay(for: date)
    }

    /// A Monday saved in another time zone can differ by about a day, but never by half a week.
    static func isWeekPlanned(starting weekStart: Date, in weeks: [LongTermWeekCommitment]) -> Bool {
        weeks.contains {
            $0.isConfirmed && abs($0.weekStart.timeIntervalSince(weekStart)) < 3.5 * 86_400
        }
    }

    static func recommendedActivePlans(
        from plans: [LongTermPlan],
        unfulfilledPlanIDs: Set<UUID>,
        now: Date = Date()
    ) -> [LongTermPlan] {
        plans
            .filter { $0.state != .completed && $0.state != .paused }
            .sorted { lhs, rhs in
                let lhsDue = lhs.horizonDate <= now
                let rhsDue = rhs.horizonDate <= now
                if lhsDue != rhsDue { return lhsDue }
                let lhsMissed = unfulfilledPlanIDs.contains(lhs.id)
                let rhsMissed = unfulfilledPlanIDs.contains(rhs.id)
                if lhsMissed != rhsMissed { return lhsMissed }
                if lhs.waitingSince != rhs.waitingSince { return lhs.waitingSince < rhs.waitingSince }
                if lhs.horizonDate != rhs.horizonDate { return lhs.horizonDate < rhs.horizonDate }
                return (lhs.lastValidProgressAt ?? .distantPast) < (rhs.lastValidProgressAt ?? .distantPast)
            }
            .prefix(3)
            .map { $0 }
    }

    static func weeklyAllocations(for plans: [LongTermPlan]) throws -> [UUID: Int] {
        guard !plans.isEmpty else { throw LongTermPlanningError.noActivePlans }
        guard plans.count <= 3 else { throw LongTermPlanningError.tooManyActivePlans }
        var result = Dictionary(uniqueKeysWithValues: plans.map { ($0.id, $0.desiredAnchorsPerWeek) })
        let requested = result.values.reduce(0, +)
        guard requested <= 7 else { throw LongTermPlanningError.weeklyAnchorLimitExceeded(requested) }

        let riskOrder = plans.sorted {
            if $0.horizonDate != $1.horizonDate { return $0.horizonDate < $1.horizonDate }
            if $0.waitingSince != $1.waitingSince { return $0.waitingSince < $1.waitingSince }
            return ($0.lastValidProgressAt ?? .distantPast) < ($1.lastValidProgressAt ?? .distantPast)
        }
        var total = requested
        var index = 0
        while total < 5 {
            let plan = riskOrder[index % riskOrder.count]
            result[plan.id, default: 0] += 1
            total += 1
            index += 1
        }
        return result
    }
}

enum CalendarAvailabilityCalculator {
    static func mergedBusyIntervals(
        _ intervals: [CalendarBusyInterval],
        within range: DateInterval
    ) -> [CalendarBusyInterval] {
        let clipped = intervals.compactMap { interval -> CalendarBusyInterval? in
            let start = max(interval.startDate, range.start)
            let end = min(interval.endDate, range.end)
            guard end > start else { return nil }
            return CalendarBusyInterval(startDate: start, endDate: end, sourceID: interval.sourceID)
        }.sorted { $0.startDate < $1.startDate }

        var merged: [CalendarBusyInterval] = []
        for interval in clipped {
            guard let last = merged.last, interval.startDate <= last.endDate else {
                merged.append(interval)
                continue
            }
            merged[merged.count - 1].endDate = max(last.endDate, interval.endDate)
            merged[merged.count - 1].sourceID += ",\(interval.sourceID)"
        }
        return merged
    }

    static func candidateGaps(
        activeRange: DateInterval,
        busy: [CalendarBusyInterval],
        minimumMinutes: Int = 35,
        maximumCount: Int = 3
    ) -> [DateInterval] {
        var cursor = activeRange.start
        var gaps: [DateInterval] = []
        for interval in mergedBusyIntervals(busy, within: activeRange) {
            if interval.startDate.timeIntervalSince(cursor) >= Double(minimumMinutes * 60) {
                gaps.append(DateInterval(start: cursor, end: interval.startDate))
            }
            cursor = max(cursor, interval.endDate)
        }
        if activeRange.end.timeIntervalSince(cursor) >= Double(minimumMinutes * 60) {
            gaps.append(DateInterval(start: cursor, end: activeRange.end))
        }
        return Array(gaps.prefix(maximumCount))
    }
}
