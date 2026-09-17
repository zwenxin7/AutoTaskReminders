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
    case missingEventIdentifier

    var errorDescription: String? {
        switch self {
        case .accessDenied:
            return "Apple Calendar access is not granted."
        case .noWritableCalendar:
            return "No writable Apple Calendar is available."
        case .missingEventIdentifier:
            return "Apple Calendar did not return an event identifier."
        }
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
        now: Date
    ) async throws -> CalendarEventSnapshot?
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

    private let eventStore = EKEventStore()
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

        let targetCalendar = try writableCalendar()
        let event: EKEvent
        if let eventID = item.calendarEventID,
           let existing = eventStore.calendarItem(withIdentifier: eventID) as? EKEvent {
            event = existing
        } else if let existing = findExistingEvent(
            for: item,
            now: now,
            calendar: systemCalendar,
            eventCalendar: targetCalendar
        ) {
            event = existing
        } else {
            event = EKEvent(eventStore: eventStore)
            event.calendar = targetCalendar
            event.url = URL(string: "taskreminder://small-todo/\(item.id.uuidString)")
        }

        let projection = QuickTodoCalendarProjection.make(
            from: item,
            now: now,
            calendar: systemCalendar
        )
        event.url = URL(string: "taskreminder://small-todo/\(item.id.uuidString)")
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
        let event: EKEvent?
        if let eventID = item.calendarEventID,
           let linkedEvent = eventStore.calendarItem(withIdentifier: eventID) as? EKEvent {
            event = linkedEvent
        } else {
            let targetCalendar = try writableCalendar()
            event = findExistingEvent(
                for: item,
                now: now,
                calendar: systemCalendar,
                eventCalendar: targetCalendar
            )
        }
        guard let event else { return }
        try eventStore.remove(event, span: .thisEvent, commit: true)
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
        guard let event = findEvent(
            eventID: payload.calendarEventID,
            stableIdentity: payload.stableIdentity,
            now: now
        ) else { return }
        try eventStore.remove(event, span: .thisEvent, commit: true)
    }

    func observeCalendarEvent(
        eventID: String?,
        stableIdentity: String,
        now: Date
    ) async throws -> QuickTodoCalendarEventSnapshot? {
        guard try await requestAccess() else {
            throw QuickTodoCalendarSyncError.accessDenied
        }

        let event = findEvent(
            eventID: eventID,
            stableIdentity: stableIdentity,
            now: now
        )
        guard let event else { return nil }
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
        let ownedIDs = Set([
            UserDefaults.standard.string(forKey: scheduleCalendarIdentifierKey),
            UserDefaults.standard.string(forKey: anchorCalendarIdentifierKey)
        ].compactMap { $0 })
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
                scheduleCalendarID: UserDefaults.standard.string(
                    forKey: scheduleCalendarIdentifierKey
                ),
                anchorCalendarID: UserDefaults.standard.string(
                    forKey: anchorCalendarIdentifierKey
                )
            )
        }
    }

    func applyScheduleProjection(
        _ payload: ScheduleEventProjectionSyncPayload,
        now: Date
    ) async throws -> String {
        guard try await requestAccess() else { throw QuickTodoCalendarSyncError.accessDenied }
        let desired = payload.event
        let targetCalendar = try writableCalendar(
            identifierKey: scheduleCalendarIdentifierKey,
            title: scheduleCalendarTitle
        )
        let event = findEvent(
            eventID: desired.calendarEventID,
            stableIdentity: desired.stableIdentity,
            now: now
        ) ?? EKEvent(eventStore: eventStore)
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
        if desired.recurrence == .weekly {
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
        guard let event = findEvent(
            eventID: payload.calendarEventID,
            stableIdentity: payload.stableIdentity,
            now: now
        ) else { return }
        try eventStore.remove(event, span: span(for: payload.editScope), commit: true)
    }

    func observeScheduleEvent(
        eventID: String?,
        stableIdentity: String,
        now: Date
    ) async throws -> CalendarEventSnapshot? {
        guard try await requestAccess() else { throw QuickTodoCalendarSyncError.accessDenied }
        guard let event = findEvent(eventID: eventID, stableIdentity: stableIdentity, now: now) else {
            return nil
        }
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
        let event = findEvent(
            eventID: anchor.calendarEventID,
            stableIdentity: anchor.stableIdentity,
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
        guard let event = findEvent(
            eventID: payload.calendarEventID,
            stableIdentity: payload.stableIdentity,
            now: now
        ) else { return }
        try eventStore.remove(event, span: .thisEvent, commit: true)
    }

    func observeLongTermAnchor(
        eventID: String?,
        stableIdentity: String,
        now: Date
    ) async throws -> CalendarEventSnapshot? {
        guard try await requestAccess() else { throw QuickTodoCalendarSyncError.accessDenied }
        guard let event = findEvent(eventID: eventID, stableIdentity: stableIdentity, now: now) else {
            return nil
        }
        return snapshot(
            event,
            scheduleCalendarID: nil,
            anchorCalendarID: event.calendar.calendarIdentifier
        )
    }

    private func requestAccess() async throws -> Bool {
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

    private func writableCalendar() throws -> EKCalendar {
        try writableCalendar(identifierKey: calendarIdentifierKey, title: calendarTitle)
    }

    private func writableCalendar(identifierKey: String, title: String) throws -> EKCalendar {
        if let identifier = UserDefaults.standard.string(forKey: identifierKey),
           let calendar = eventStore.calendar(withIdentifier: identifier),
           calendar.allowsContentModifications {
            return calendar
        }

        if let existing = eventStore.calendars(for: .event).first(where: {
            $0.title == title && $0.allowsContentModifications
        }) {
            UserDefaults.standard.set(existing.calendarIdentifier, forKey: identifierKey)
            return existing
        }

        if let source = preferredCalendarSource() {
            let calendar = EKCalendar(for: .event, eventStore: eventStore)
            calendar.title = title
            calendar.source = source
            do {
                try eventStore.saveCalendar(calendar, commit: true)
                UserDefaults.standard.set(calendar.calendarIdentifier, forKey: identifierKey)
                return calendar
            } catch {
                // Some managed accounts do not allow calendar creation; use their default event calendar.
            }
        }

        if let fallback = eventStore.defaultCalendarForNewEvents,
           fallback.allowsContentModifications {
            return fallback
        }
        throw QuickTodoCalendarSyncError.noWritableCalendar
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
        now: Date
    ) -> EKEvent? {
        if let eventID,
           let linked = eventStore.calendarItem(withIdentifier: eventID) as? EKEvent,
           event(linked, matchesStableIdentity: stableIdentity) {
            return linked
        }

        let systemCalendar = Calendar.current
        let searchStart = systemCalendar.date(byAdding: .year, value: -20, to: now)
            ?? now.addingTimeInterval(-20 * 365 * 24 * 60 * 60)
        let searchEnd = systemCalendar.date(byAdding: .year, value: 5, to: now)
            ?? now.addingTimeInterval(5 * 365 * 24 * 60 * 60)
        let calendars = eventStore.calendars(for: .event)
        var rangeStart = searchStart

        while rangeStart < searchEnd {
            let proposedEnd = systemCalendar.date(
                byAdding: .year,
                value: 3,
                to: rangeStart
            ) ?? rangeStart.addingTimeInterval(3 * 365 * 24 * 60 * 60)
            let rangeEnd = min(proposedEnd, searchEnd)
            let predicate = eventStore.predicateForEvents(
                withStart: rangeStart,
                end: rangeEnd,
                calendars: calendars
            )
            if let match = eventStore.events(matching: predicate).first(where: {
                event($0, matchesStableIdentity: stableIdentity)
            }) {
                return match
            }
            rangeStart = rangeEnd
        }
        return nil
    }

    private func event(_ event: EKEvent, matchesStableIdentity stableIdentity: String) -> Bool {
        if event.url?.absoluteString == stableIdentity { return true }
        guard let identityID = URL(string: stableIdentity)?.lastPathComponent else {
            return false
        }
        return event.notes?.contains("ID: \(identityID)") ?? false
    }

    private func findExistingEvent(
        for item: QuickTodoItem,
        now: Date,
        calendar systemCalendar: Calendar,
        eventCalendar: EKCalendar
    ) -> EKEvent? {
        let earliest = min(item.createdAt, item.completedAt ?? now)
        let start = systemCalendar.date(
            byAdding: .day,
            value: -1,
            to: systemCalendar.startOfDay(for: earliest)
        ) ?? earliest.addingTimeInterval(-24 * 60 * 60)
        let end = systemCalendar.date(
            byAdding: .day,
            value: 2,
            to: systemCalendar.startOfDay(for: now)
        ) ?? now.addingTimeInterval(2 * 24 * 60 * 60)
        let predicate = eventStore.predicateForEvents(
            withStart: start,
            end: end,
            calendars: [eventCalendar]
        )
        let expectedURL = "taskreminder://small-todo/\(item.id.uuidString)"
        let expectedID = "ID: \(item.id.uuidString)"
        return eventStore.events(matching: predicate).first {
            $0.url?.absoluteString == expectedURL || ($0.notes?.contains(expectedID) ?? false)
        }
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
