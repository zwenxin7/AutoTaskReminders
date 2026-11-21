import Foundation
import EventKit
import AppKit

enum QuickTodoCalendarSyncStatus: Equatable {
    case idle
    case syncing
    case synced
    case failed(String)
}

struct QuickTodoCalendarProjection: Equatable, Sendable {
    let title: String
    let startDate: Date
    let endDate: Date
    let notes: String

    static func make(
        from item: QuickTodoItem,
        now: Date,
        calendar: Calendar = .current
    ) -> QuickTodoCalendarProjection {
        let referenceDate = item.completedAt ?? now
        let startDate = calendar.startOfDay(for: referenceDate)
        let endDate = calendar.date(byAdding: .day, value: 1, to: startDate)
            ?? startDate.addingTimeInterval(24 * 60 * 60)
        let status = item.isCompleted ? "Completed" : "Pending"
        let title = item.isCompleted ? "[Done] \(item.title)" : item.title
        return QuickTodoCalendarProjection(
            title: title,
            startDate: startDate,
            endDate: endDate,
            notes: "TaskReminder Small To-Do\nStatus: \(status)\nID: \(item.id.uuidString)"
        )
    }
}

/// Read-only EventKit value used by shadow validation. No `EKEvent` crosses the actor boundary.
struct QuickTodoCalendarEventSnapshot: Equatable, Sendable {
    let eventID: String
    let title: String
    let startDate: Date
    let endDate: Date
    let isAllDay: Bool
    let notes: String?
    let stableIdentity: String?
}

enum QuickTodoCalendarSyncError: LocalizedError {
    case accessDenied
    case noWritableCalendar
    case ambiguousCalendarEvent
    case unverifiedCalendarEvent
    case missingScheduleOccurrence
    case missingEventIdentifier

    var errorDescription: String? {
        switch self {
        case .accessDenied:
            return "Apple Calendar access is not granted."
        case .noWritableCalendar:
            return "The dedicated TaskReminder calendar is unavailable. The change is still pending."
        case .ambiguousCalendarEvent:
            return "Multiple events match this TaskReminder entry. The change is still pending."
        case .unverifiedCalendarEvent:
            return "The linked event is outside its verified TaskReminder calendar or its identity changed."
        case .missingScheduleOccurrence:
            return "The selected occurrence could not be found in Apple Calendar. The change is still pending."
        case .missingEventIdentifier:
            return "Apple Calendar did not return an event identifier."
        }
    }
}

struct ManagedCalendarBinding {
    let calendarID: String
    let sourceID: String

    func contains(calendarID: String?, sourceID: String?) -> Bool {
        calendarID == self.calendarID && sourceID == self.sourceID
    }

    func matchesEvent(calendarID: String?, sourceID: String?, eventURL: URL?, stableIdentity: String) -> Bool {
        contains(calendarID: calendarID, sourceID: sourceID) && eventURL?.absoluteString == stableIdentity
    }
}

/// Sendable value-only seam used by the durable Calendar outbox. EventKit objects never leave
/// the service actor and delayed projections are rebuilt using the execution date.
protocol QuickTodoCalendarOperationApplying: Sendable {
    func applyCalendarProjection(
        _ payload: QuickTodoCalendarProjectionSyncPayload,
        now: Date
    ) async throws -> String

    func applyCalendarDelete(
        _ payload: QuickTodoCalendarDeleteSyncPayload,
        now: Date
    ) async throws
}

protocol QuickTodoCalendarOperationObserving: Sendable {
    func observeCalendarEvent(
        eventID: String?,
        stableIdentity: String,
        now: Date
    ) async throws -> QuickTodoCalendarEventSnapshot?
}

protocol QuickTodoCalendarOperationServicing:
    QuickTodoCalendarOperationApplying,
    QuickTodoCalendarOperationObserving {}

struct CalendarListSnapshot: Identifiable, Equatable, Sendable {
    var id: String { calendarID }
    var calendarID: String
    var title: String
    var colorHex: String
    var isWritable: Bool
    var isSelected: Bool
}

protocol CalendarAvailabilityServicing: Sendable {
    func listEventCalendars(selectedIDs: Set<String>) async throws -> [CalendarListSnapshot]
    func fetchCalendarEvents(
        in range: DateInterval,
        selectedCalendarIDs: Set<String>
    ) async throws -> [CalendarEventSnapshot]
}

protocol ScheduleCalendarServicing: Sendable {
    func applyScheduleProjection(
        _ payload: ScheduleEventProjectionSyncPayload,
        now: Date
    ) async throws -> String
    func applyScheduleDelete(
        _ payload: ScheduleEventDeleteSyncPayload,
        now: Date
    ) async throws
    func observeScheduleEvent(
        eventID: String?,
        stableIdentity: String,
        occurrence: Date?,
        projectedStart: Date?,
        now: Date
    ) async throws -> CalendarEventSnapshot?
}

extension ScheduleCalendarServicing {
    func observeScheduleEvent(eventID: String?, stableIdentity: String, now: Date) async throws -> CalendarEventSnapshot? {
        try await observeScheduleEvent(eventID: eventID, stableIdentity: stableIdentity,
                                       occurrence: nil, projectedStart: nil, now: now)
    }
}

protocol LongTermAnchorCalendarServicing: Sendable {
    func applyLongTermAnchorProjection(
        _ payload: LongTermAnchorProjectionSyncPayload,
        now: Date
    ) async throws -> String
    func applyLongTermAnchorDelete(
        _ payload: LongTermAnchorDeleteSyncPayload,
        now: Date
    ) async throws
    func observeLongTermAnchor(
        eventID: String?,
        stableIdentity: String,
        now: Date
    ) async throws -> CalendarEventSnapshot?
}

actor QuickTodoCalendarSyncService:
    QuickTodoCalendarOperationServicing,
    CalendarAvailabilityServicing,
    ScheduleCalendarServicing,
    LongTermAnchorCalendarServicing {
    static let shared = QuickTodoCalendarSyncService()

    private let eventStore: EKEventStore
    private let defaults: UserDefaults
    private let accessOverride: (@Sendable () async throws -> Bool)?

    init(
        eventStore: EKEventStore = EKEventStore(),
        defaults: UserDefaults = .standard,
        accessOverride: (@Sendable () async throws -> Bool)? = nil
    ) {
        self.eventStore = eventStore
        self.defaults = defaults
        self.accessOverride = accessOverride
    }

    private let calendarIdentifierKey = "quickTodoCalendarIdentifier"
    private let calendarTitle = "TaskReminder Small To-Dos"
    private let scheduleCalendarIdentifierKey = "scheduleCalendarIdentifier"
    private let scheduleCalendarTitle = "TaskReminder Schedule"
    private let anchorCalendarIdentifierKey = "longTermCalendarIdentifier"
    private let anchorCalendarTitle = "TaskReminder Long-Term"

    func upsertEvent(
        for item: QuickTodoItem,
        now: Date = Date(),
        calendar systemCalendar: Calendar = .current
    ) async throws -> String {
        guard try await requestAccess() else {
            throw QuickTodoCalendarSyncError.accessDenied
        }

        let targetCalendar = try writableCalendar(identifierKey: calendarIdentifierKey, title: calendarTitle)
        let identity = "taskreminder://small-todo/\(item.id.uuidString)"
        let event = try findEvent(
            eventID: item.calendarEventID, stableIdentity: identity,
            in: targetCalendar, now: now
        ) ?? EKEvent(eventStore: eventStore)
        event.calendar = targetCalendar

        let projection = QuickTodoCalendarProjection.make(
            from: item,
            now: now,
            calendar: systemCalendar
        )
        event.url = URL(string: identity)
        event.title = projection.title
        event.startDate = projection.startDate
        event.endDate = projection.endDate
        event.isAllDay = true
        event.notes = projection.notes
        try eventStore.save(event, span: .thisEvent, commit: true)

        let eventID = event.calendarItemIdentifier
        guard !eventID.isEmpty else {
            throw QuickTodoCalendarSyncError.missingEventIdentifier
        }
        return eventID
    }

    func deleteEvent(
        for item: QuickTodoItem,
        now: Date = Date(),
        calendar systemCalendar: Calendar = .current
    ) async throws {
        guard try await requestAccess() else {
            throw QuickTodoCalendarSyncError.accessDenied
        }
        try removeCalendarEvent(
            eventID: item.calendarEventID, stableIdentity: "taskreminder://small-todo/\(item.id.uuidString)",
            identifierKey: calendarIdentifierKey, now: now
        )
    }

    func applyCalendarProjection(
        _ payload: QuickTodoCalendarProjectionSyncPayload,
        now: Date
    ) async throws -> String {
        let item = QuickTodoItem(
            id: payload.quickTodoID,
            title: payload.title,
            createdAt: payload.createdAt,
            completedAt: payload.completedAt,
            calendarEventID: payload.calendarEventID
        )
        return try await upsertEvent(for: item, now: now)
    }

    func applyCalendarDelete(
        _ payload: QuickTodoCalendarDeleteSyncPayload,
        now: Date
    ) async throws {
        guard try await requestAccess() else {
            throw QuickTodoCalendarSyncError.accessDenied
        }
        try removeCalendarEvent(
            eventID: payload.calendarEventID, stableIdentity: payload.stableIdentity,
            identifierKey: calendarIdentifierKey, now: now
        )
    }

    func observeCalendarEvent(
        eventID: String?,
        stableIdentity: String,
        now: Date
    ) async throws -> QuickTodoCalendarEventSnapshot? {
        guard try await requestAccess() else {
            throw QuickTodoCalendarSyncError.accessDenied
        }

        guard let event = try managedEvent(eventID: eventID, stableIdentity: stableIdentity,
                                           identifierKey: calendarIdentifierKey, now: now)
        else { return nil }
        return QuickTodoCalendarEventSnapshot(
            eventID: event.calendarItemIdentifier,
            title: event.title ?? "",
            startDate: event.startDate,
            endDate: event.endDate,
            isAllDay: event.isAllDay,
            notes: event.notes,
            stableIdentity: event.url?.absoluteString
        )
    }

    func listEventCalendars(selectedIDs: Set<String>) async throws -> [CalendarListSnapshot] {
        guard try await requestAccess() else { throw QuickTodoCalendarSyncError.accessDenied }
        return eventStore.calendars(for: .event)
            .map {
                CalendarListSnapshot(
                    calendarID: $0.calendarIdentifier,
                    title: $0.title,
                    colorHex: Self.hexColor($0.cgColor),
                    isWritable: $0.allowsContentModifications,
                    isSelected: selectedIDs.contains($0.calendarIdentifier)
                )
            }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    func fetchCalendarEvents(
        in range: DateInterval,
        selectedCalendarIDs: Set<String>
    ) async throws -> [CalendarEventSnapshot] {
        guard try await requestAccess() else { throw QuickTodoCalendarSyncError.accessDenied }
        let scheduleID = verifiedCalendarID(for: scheduleCalendarIdentifierKey)
        let anchorID = verifiedCalendarID(for: anchorCalendarIdentifierKey)
        let ownedIDs = Set([scheduleID, anchorID].compactMap { $0 })
        let requestedIDs = selectedCalendarIDs.union(ownedIDs)
        let calendars = eventStore.calendars(for: .event).filter {
            requestedIDs.contains($0.calendarIdentifier)
        }
        guard !calendars.isEmpty else { return [] }
        let predicate = eventStore.predicateForEvents(
            withStart: range.start,
            end: range.end,
            calendars: calendars
        )
        return eventStore.events(matching: predicate).map { event in
            snapshot(
                event,
                scheduleCalendarID: scheduleID,
                anchorCalendarID: anchorID
            )
        }
    }

    func applyScheduleProjection(
        _ payload: ScheduleEventProjectionSyncPayload,
        now: Date
    ) async throws -> String {
        guard try await requestAccess() else { throw QuickTodoCalendarSyncError.accessDenied }
        let desired = payload.event
        let occurrence = payload.editScope == .allEvents ? nil : payload.occurrenceStartDate
        if payload.editScope != .allEvents && occurrence == nil { throw QuickTodoCalendarSyncError.missingScheduleOccurrence }
        let targetCalendar = try writableCalendar(
            identifierKey: scheduleCalendarIdentifierKey,
            title: scheduleCalendarTitle
        )
        let existing = try findEvent(
            eventID: desired.calendarEventID,
            stableIdentity: desired.stableIdentity,
            in: targetCalendar,
            now: now,
            occurrence: occurrence
        )
        if occurrence != nil && existing == nil {
            // EventKit can move the recurrence origin when it splits a series. An
            // already-applied split is acknowledged without creating a new series.
            if payload.editScope == .thisAndFutureEvents,
               let split = try findEvent(eventID: nil, stableIdentity: desired.stableIdentity,
                                         in: targetCalendar, now: now, projectedStart: desired.startDate),
               split.title == desired.title, split.startDate == desired.startDate, split.endDate == desired.endDate {
                return split.calendarItemIdentifier
            }
            throw QuickTodoCalendarSyncError.missingScheduleOccurrence
        }
        let event = existing ?? EKEvent(eventStore: eventStore)
        event.calendar = targetCalendar
        event.url = URL(string: desired.stableIdentity)
        event.title = desired.title
        event.location = desired.location.isEmpty ? nil : desired.location
        event.notes = scheduleNotes(for: desired)
        event.startDate = desired.startDate
        event.endDate = desired.endDate
        event.isAllDay = desired.isAllDay
        event.alarms = desired.alertOffsetMinutes.map {
            [EKAlarm(relativeOffset: -Double($0 * 60))]
        }
        if payload.editScope == .thisEvent {
            // EventKit keeps the original recurrence identity for this detached event.
        } else if desired.recurrence == .weekly {
            let weekdays = desired.weekdays.isEmpty
                ? [weekday(for: desired.startDate)]
                : desired.weekdays
            let days = weekdays.sorted { $0.rawValue < $1.rawValue }.map {
                EKRecurrenceDayOfWeek(dayOfTheWeek: eventKitWeekday($0), weekNumber: 0)
            }
            let end = desired.recurrenceEndDate.map(EKRecurrenceEnd.init(end:))
            event.recurrenceRules = [
                EKRecurrenceRule(
                    recurrenceWith: .weekly,
                    interval: 1,
                    daysOfTheWeek: days,
                    daysOfTheMonth: nil,
                    monthsOfTheYear: nil,
                    weeksOfTheYear: nil,
                    daysOfTheYear: nil,
                    setPositions: nil,
                    end: end
                )
            ]
        } else {
            event.recurrenceRules = nil
        }
        try eventStore.save(event, span: span(for: payload.editScope), commit: true)
        guard !event.calendarItemIdentifier.isEmpty else {
            throw QuickTodoCalendarSyncError.missingEventIdentifier
        }
        return event.calendarItemIdentifier
    }

    func applyScheduleDelete(
        _ payload: ScheduleEventDeleteSyncPayload,
        now: Date
    ) async throws {
        guard try await requestAccess() else { throw QuickTodoCalendarSyncError.accessDenied }
        let occurrence = payload.editScope == .allEvents ? nil : payload.occurrenceStartDate
        if payload.editScope != .allEvents && occurrence == nil { throw QuickTodoCalendarSyncError.missingScheduleOccurrence }
        try removeCalendarEvent(
            eventID: payload.calendarEventID, stableIdentity: payload.stableIdentity,
            identifierKey: scheduleCalendarIdentifierKey, now: now, span: span(for: payload.editScope),
            occurrence: occurrence
        )
    }

    func observeScheduleEvent(
        eventID: String?,
        stableIdentity: String,
        occurrence: Date?,
        projectedStart: Date?,
        now: Date
    ) async throws -> CalendarEventSnapshot? {
        guard try await requestAccess() else { throw QuickTodoCalendarSyncError.accessDenied }
        guard let event = try managedEvent(eventID: eventID, stableIdentity: stableIdentity,
                                           identifierKey: scheduleCalendarIdentifierKey, now: now,
                                           occurrence: occurrence, projectedStart: projectedStart)
        else { return nil }
        return snapshot(
            event,
            scheduleCalendarID: event.calendar.calendarIdentifier,
            anchorCalendarID: nil
        )
    }

    func applyLongTermAnchorProjection(
        _ payload: LongTermAnchorProjectionSyncPayload,
        now: Date
    ) async throws -> String {
        guard try await requestAccess() else { throw QuickTodoCalendarSyncError.accessDenied }
        let anchor = payload.anchor
        let targetCalendar = try writableCalendar(
            identifierKey: anchorCalendarIdentifierKey,
            title: anchorCalendarTitle
        )
        let event = try findEvent(
            eventID: anchor.calendarEventID,
            stableIdentity: anchor.stableIdentity,
            in: targetCalendar,
            now: now
        ) ?? EKEvent(eventStore: eventStore)
        event.calendar = targetCalendar
        event.url = URL(string: anchor.stableIdentity)
        event.title = "Long-Term: \(anchor.title)"
        event.startDate = anchor.startDate
        event.endDate = anchor.endDate
        event.isAllDay = false
        event.notes = "TaskReminder Long-Term Anchor\nID: \(anchor.id.uuidString)"
        event.recurrenceRules = nil
        try eventStore.save(event, span: .thisEvent, commit: true)
        guard !event.calendarItemIdentifier.isEmpty else {
            throw QuickTodoCalendarSyncError.missingEventIdentifier
        }
        return event.calendarItemIdentifier
    }

    func applyLongTermAnchorDelete(
        _ payload: LongTermAnchorDeleteSyncPayload,
        now: Date
    ) async throws {
        guard try await requestAccess() else { throw QuickTodoCalendarSyncError.accessDenied }
        try removeCalendarEvent(
            eventID: payload.calendarEventID, stableIdentity: payload.stableIdentity,
            identifierKey: anchorCalendarIdentifierKey, now: now
        )
    }

    func observeLongTermAnchor(
        eventID: String?,
        stableIdentity: String,
        now: Date
    ) async throws -> CalendarEventSnapshot? {
        guard try await requestAccess() else { throw QuickTodoCalendarSyncError.accessDenied }
        guard let event = try managedEvent(eventID: eventID, stableIdentity: stableIdentity,
                                           identifierKey: anchorCalendarIdentifierKey, now: now)
        else { return nil }
        return snapshot(
            event,
            scheduleCalendarID: nil,
            anchorCalendarID: event.calendar.calendarIdentifier
        )
    }

    private func requestAccess() async throws -> Bool {
        if let accessOverride { return try await accessOverride() }
        let status = EKEventStore.authorizationStatus(for: .event)
        switch status {
        case .notDetermined:
            if #available(macOS 14.0, *) {
                return try await eventStore.requestFullAccessToEvents()
            }
            return try await eventStore.requestAccess(to: .event)
        case .fullAccess, .authorized:
            return true
        case .writeOnly:
            if #available(macOS 14.0, *) {
                return try await eventStore.requestFullAccessToEvents()
            }
            return false
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    private func verifiedCalendarID(for identifierKey: String) -> String? {
        (try? managedCalendar(identifierKey: identifierKey))?.calendarIdentifier
    }

    private func managedCalendar(identifierKey: String, writing: Bool = false) throws -> EKCalendar? {
        guard let binding = defaults.dictionary(forKey: identifierKey + ".verified") else {
            return nil
        }
        guard let identifier = binding["calendar"] as? String,
              let sourceID = binding["source"] as? String,
              let calendar = eventStore.calendar(withIdentifier: identifier),
              ManagedCalendarBinding(calendarID: identifier, sourceID: sourceID).contains(
                calendarID: calendar.calendarIdentifier, sourceID: calendar.source?.sourceIdentifier
              ),
              !calendar.isSubscribed,
              !writing || calendar.allowsContentModifications else {
            throw QuickTodoCalendarSyncError.noWritableCalendar
        }
        return calendar
    }

    private func writableCalendar(identifierKey: String, title: String) throws -> EKCalendar {
        if let calendar = try managedCalendar(identifierKey: identifierKey, writing: true) { return calendar }
        guard let source = preferredCalendarSource() else { throw QuickTodoCalendarSyncError.noWritableCalendar }

        // Old preferences recorded calendars selected by name. Create a dedicated calendar
        // before making any new writes. Existing events outside that binding are left alone.
        let calendar = EKCalendar(for: .event, eventStore: eventStore)
        calendar.title = title
        calendar.source = source
        try eventStore.saveCalendar(calendar, commit: true)
        guard calendar.allowsContentModifications, !calendar.calendarIdentifier.isEmpty else {
            throw QuickTodoCalendarSyncError.noWritableCalendar
        }
        defaults.set(["calendar": calendar.calendarIdentifier, "source": source.sourceIdentifier],
                     forKey: identifierKey + ".verified")
        return calendar
    }

    private func removeCalendarEvent(
        eventID: String?, stableIdentity: String, identifierKey: String, now: Date,
        span: EKSpan = .thisEvent, occurrence: Date? = nil
    ) throws {
        guard let event = try managedEvent(eventID: eventID, stableIdentity: stableIdentity,
                                           identifierKey: identifierKey, now: now, writing: true, occurrence: occurrence)
        else { return }
        try eventStore.remove(event, span: span, commit: true)
    }

    private func managedEvent(
        eventID: String?, stableIdentity: String, identifierKey: String, now: Date, writing: Bool = false,
        occurrence: Date? = nil, projectedStart: Date? = nil
    ) throws -> EKEvent? {
        guard let calendar = try managedCalendar(identifierKey: identifierKey, writing: writing) else {
            if eventID != nil { throw QuickTodoCalendarSyncError.unverifiedCalendarEvent }
            return nil
        }
        return try findEvent(eventID: eventID, stableIdentity: stableIdentity, in: calendar,
                             now: now, allowNewProjection: false, occurrence: occurrence, projectedStart: projectedStart)
    }

    private func preferredCalendarSource() -> EKSource? {
        if let defaultSource = eventStore.defaultCalendarForNewEvents?.source {
            return defaultSource
        }
        return eventStore.sources.first(where: { $0.sourceType == .calDAV })
            ?? eventStore.sources.first(where: { $0.sourceType == .local })
    }

    /// Resolves an outbox target by stable identity even when EventKit has invalidated the saved
    /// event identifier. EventKit event queries are intentionally chunked into ranges shorter than
    /// four years; one narrow query anchored at replay time can otherwise miss an old all-day
    /// event and incorrectly make a delete look complete.
    private func findEvent(
        eventID: String?,
        stableIdentity: String,
        in calendar: EKCalendar,
        now: Date,
        allowNewProjection: Bool = true,
        occurrence: Date? = nil,
        projectedStart: Date? = nil
    ) throws -> EKEvent? {
        guard let sourceID = calendar.source?.sourceIdentifier else { throw QuickTodoCalendarSyncError.noWritableCalendar }
        let binding = ManagedCalendarBinding(calendarID: calendar.calendarIdentifier, sourceID: sourceID)
        func owns(_ event: EKEvent) -> Bool {
            binding.matchesEvent(calendarID: event.calendar?.calendarIdentifier,
                sourceID: event.calendar?.source?.sourceIdentifier, eventURL: event.url, stableIdentity: stableIdentity)
        }
        func matches(_ event: EKEvent) -> Bool {
            guard owns(event) else { return false }
            if let occurrence, (event.occurrenceDate ?? event.startDate) != occurrence { return false }
            if let projectedStart, event.startDate != projectedStart { return false }
            return true
        }
        let linked = eventID.flatMap { eventStore.calendarItem(withIdentifier: $0) as? EKEvent }
        if let linked, matches(linked) { return linked }

        let systemCalendar = Calendar.current
        let searchStart = systemCalendar.date(byAdding: .year, value: -20, to: now)
            ?? now.addingTimeInterval(-20 * 365 * 24 * 60 * 60)
        let searchEnd = systemCalendar.date(byAdding: .year, value: 5, to: now)
            ?? now.addingTimeInterval(5 * 365 * 24 * 60 * 60)
        var rangeStart = searchStart
        var result: EKEvent?
        while rangeStart < searchEnd {
            let proposedEnd = systemCalendar.date(byAdding: .year, value: 3, to: rangeStart)
                ?? rangeStart.addingTimeInterval(3 * 365 * 24 * 60 * 60)
            let rangeEnd = min(proposedEnd, searchEnd)
            let predicate = eventStore.predicateForEvents(withStart: rangeStart, end: rangeEnd, calendars: [calendar])
            for event in eventStore.events(matching: predicate) where matches(event) {
                if let result, result.calendarItemIdentifier != event.calendarItemIdentifier {
                    throw QuickTodoCalendarSyncError.ambiguousCalendarEvent
                }
                if result == nil { result = event }
            }
            rangeStart = rangeEnd
        }
        if result == nil, let linked, !owns(linked), !allowNewProjection {
            throw QuickTodoCalendarSyncError.unverifiedCalendarEvent
        }
        return result
    }

    private func snapshot(
        _ event: EKEvent,
        scheduleCalendarID: String?,
        anchorCalendarID: String?
    ) -> CalendarEventSnapshot {
        CalendarEventSnapshot(
            eventID: event.calendarItemIdentifier,
            calendarID: event.calendar.calendarIdentifier,
            calendarTitle: event.calendar.title,
            calendarColorHex: Self.hexColor(event.calendar.cgColor),
            title: event.title ?? "",
            location: event.location,
            notes: event.notes,
            startDate: event.startDate,
            endDate: event.endDate,
            isAllDay: event.isAllDay,
            isFree: event.availability == .free,
            isOwnedSchedule: event.calendar.calendarIdentifier == scheduleCalendarID,
            isOwnedAnchor: event.calendar.calendarIdentifier == anchorCalendarID,
            stableIdentity: event.url?.absoluteString
        )
    }

    private func scheduleNotes(for event: ScheduleEvent) -> String {
        let prefix = "TaskReminder Schedule\nID: \(event.id.uuidString)"
        let trimmed = event.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? prefix : "\(prefix)\n\n\(trimmed)"
    }

    private func weekday(for date: Date) -> Weekday {
        Weekday(rawValue: Calendar.current.component(.weekday, from: date)) ?? .monday
    }

    private func eventKitWeekday(_ weekday: Weekday) -> EKWeekday {
        switch weekday {
        case .sunday: return .sunday
        case .monday: return .monday
        case .tuesday: return .tuesday
        case .wednesday: return .wednesday
        case .thursday: return .thursday
        case .friday: return .friday
        case .saturday: return .saturday
        }
    }

    private func span(for scope: RecurringEditScope) -> EKSpan {
        switch scope {
        case .thisEvent: return .thisEvent
        case .thisAndFutureEvents, .allEvents: return .futureEvents
        }
    }

    private static func hexColor(_ color: CGColor) -> String {
        let nsColor = NSColor(cgColor: color) ?? .systemBlue
        guard let rgb = nsColor.usingColorSpace(.deviceRGB) else { return "#5B8DEF" }
        return String(
            format: "#%02X%02X%02X",
            Int(round(rgb.redComponent * 255)),
            Int(round(rgb.greenComponent * 255)),
            Int(round(rgb.blueComponent * 255))
        )
    }
}
