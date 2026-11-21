import Foundation

enum RecurringTaskCadence: Int, CaseIterable, Codable {
    case weekly = 7
    case everyOtherWeek = 14

    var title: String { self == .weekly ? "Every week" : "Every two weeks" }
}

struct RecurringTaskRule: Identifiable, Codable, Equatable {
    static let defaultLeadDays = 7
    static let maximumLeadDays = 365

    var id = UUID()
    var title = ""
    var listID = ""
    var listName = ""
    var cadence: RecurringTaskCadence = .weekly
    var timeZoneID = TimeZone.current.identifier
    var nextDueDay: Date
    var dueMinutes: Int?
    var endDay: Date?
    var leadDays = Self.defaultLeadDays
    var category: TaskCategory = .mustDo
    var priority: TaskPriority = .medium
    var durationMinutes = 30
    private(set) var lastQueuedDueDay: Date?
    private(set) var pending: [RecurringTaskOccurrence] = []

    init(now: Date = Date(), timeZone: TimeZone = .current) {
        timeZoneID = timeZone.identifier
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = calendar.startOfDay(for: now)
        nextDueDay = calendar.date(byAdding: .day, value: Self.defaultLeadDays, to: today).map {
            calendar.startOfDay(for: $0)
        } ?? today
    }

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZoneID) ?? .current
        return calendar
    }

    var nextOccurrence: RecurringTaskOccurrence? {
        guard endDay.map({ nextDueDay <= $0 }) ?? true else { return nil }
        return RecurringTaskOccurrence(dueDay: nextDueDay, dueMinutes: dueMinutes)
    }

    var nextReleaseDay: Date? {
        guard let occurrence = nextOccurrence else { return nil }
        return calendar.date(byAdding: .day, value: -leadDays, to: occurrence.dueDay).map {
            calendar.startOfDay(for: $0)
        }
    }

    mutating func enqueueReleased(asOf now: Date) {
        let calendar = calendar
        while let release = nextReleaseDay, release <= now, let occurrence = nextOccurrence,
              let following = calendar.date(byAdding: .day, value: cadence.rawValue, to: nextDueDay),
              following > nextDueDay {
            pending.append(occurrence)
            lastQueuedDueDay = occurrence.dueDay
            nextDueDay = calendar.startOfDay(for: following)
        }
    }

    mutating func saveSettings(_ draft: Self, replacing original: Self?, asOf now: Date) throws {
        let calendar = calendar
        let dateChanged = original?.nextDueDay != draft.nextDueDay
        let chosenDay = calendar.startOfDay(for: draft.nextDueDay)
        // An open editor may have outlived a sync or midnight. Only an explicit date edit
        // can re-anchor the cadence, and a date already queued cannot be scheduled twice.
        if dateChanged {
            guard lastQueuedDueDay.map({ chosenDay > $0 }) ?? true else {
                throw RecurringTaskError.dateAlreadyQueued
            }
            nextDueDay = chosenDay
        }
        title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        listID = draft.listID
        listName = draft.listName
        cadence = draft.cadence
        dueMinutes = draft.dueMinutes
        endDay = draft.endDay.map { calendar.startOfDay(for: $0) }
        leadDays = draft.leadDays
        category = draft.category
        priority = category.allowedPriorities.contains(draft.priority) ? draft.priority : .medium
        durationMinutes = draft.durationMinutes
        guard hasValidSettings else { throw RecurringTaskError.invalidRule }
        if dateChanged, let endDay, endDay < nextDueDay {
            throw RecurringTaskError.endBeforeFirstDue
        }
        enqueueReleased(asOf: now)
    }

    var hasValidSettings: Bool {
        !title.isEmpty && !listID.isEmpty && TimeZone(identifier: timeZoneID) != nil &&
            (0...Self.maximumLeadDays).contains(leadDays) &&
            (dueMinutes.map { (0..<1440).contains($0) } ?? true) &&
            (1...10_080).contains(durationMinutes)
    }

    var classification: RecurringTaskClassification {
        RecurringTaskClassification(category: category, priority: priority, durationMinutes: durationMinutes)
    }

    mutating func record(_ reference: RecurringTaskNativeReference, committed: Bool) {
        if !committed { pending[0].initialClassification = classification }
        pending[0].nativeReference = reference
        pending[0].isCommitted = committed
    }

    mutating func finishOldestOccurrence() {
        pending.removeFirst()
    }
}

struct RecurringTaskOccurrence: Codable, Equatable {
    let dueDay: Date
    let dueMinutes: Int?
    var initialClassification: RecurringTaskClassification?
    var nativeReference: RecurringTaskNativeReference?
    var isCommitted = false

    func dueDate(in calendar: Calendar) -> Date {
        guard let dueMinutes else { return dueDay }
        return calendar.date(bySettingHour: dueMinutes / 60, minute: dueMinutes % 60, second: 0,
                             of: dueDay, matchingPolicy: .nextTimePreservingSmallerComponents,
                             repeatedTimePolicy: .first) ?? dueDay
    }

    func dueDateComponents(in calendar: Calendar) -> DateComponents {
        var value = calendar.dateComponents(dueMinutes == nil ? [.year, .month, .day]
                                            : [.year, .month, .day, .hour, .minute], from: dueDate(in: calendar))
        value.calendar = calendar
        // Date-only reminders express a calendar day. Timed coursework deadlines retain
        // the rule's local wall time even when the device later travels.
        value.timeZone = dueMinutes == nil ? nil : calendar.timeZone
        return value
    }
}

struct RecurringTaskClassification: Codable, Equatable {
    let category: TaskCategory
    let priority: TaskPriority
    let durationMinutes: Int
}

struct RecurringTaskNativeReference: Codable, Equatable, Sendable {
    let id: String
    let externalID: String?
    let sourceID: String?
}

enum RecurringTaskError: LocalizedError {
    case invalidRule
    case endBeforeFirstDue
    case dateAlreadyQueued
    case ruleBusy
    case ruleMissing
    case listUnavailable
    case nativeIdentityUnavailable
    case ambiguousNativeIdentity

    var errorDescription: String? {
        switch self {
        case .invalidRule: "Enter a task name, a Reminders list and valid scheduling values."
        case .endBeforeFirstDue: "Choose a last date on or after the first deadline."
        case .dateAlreadyQueued: "Choose a deadline after the last occurrence queued by this rule."
        case .ruleBusy: "This rule is adding a task. Try again in a moment."
        case .ruleMissing: "This rule was removed."
        case .listUnavailable: "Choose an available Apple Reminders list to resume adding tasks."
        case .nativeIdentityUnavailable: "Apple Reminders did not return an identity for the new task."
        case .ambiguousNativeIdentity: "Apple Reminders returned multiple matches for a pending task."
        }
    }
}
