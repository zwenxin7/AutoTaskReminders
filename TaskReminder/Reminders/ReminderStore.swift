import Foundation
import EventKit
import AppKit

/// A non-blocking FIFO gate used to hold one EventKit transaction across suspension points.
///
/// An actor alone is not sufficient here: while `fetchReminders` or an authorization request is
/// suspended, the actor is reentrant and another method could otherwise touch the same
/// `EKEventStore`. Every ReminderStore entry point enters this gate before accessing EventKit.
actor ReminderStoreAsyncSerialGate {
    private var isOccupied = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func run<Value: Sendable>(
        _ operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        await acquire()
        do {
            let value = try await operation()
            release()
            return value
        } catch {
            release()
            throw error
        }
    }

    private func acquire() async {
        guard isOccupied else {
            isOccupied = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func release() {
        guard !waiters.isEmpty else {
            isOccupied = false
            return
        }
        waiters.removeFirst().resume()
    }
}

protocol ReminderObservationCommandLaunching: Sendable {
    func launch(_ operation: @escaping @Sendable () async -> Void)
}

private struct ReminderObservationTaskLauncher: ReminderObservationCommandLaunching {
    func launch(_ operation: @escaping @Sendable () async -> Void) {
        Task { await operation() }
    }
}

/// Issues observer commands synchronously at the API boundary. The sequence lets the actor reject
/// stale commands even when the unstructured tasks carrying them are scheduled out of order.
private final class ReminderObservationSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64 = 0

    func issue() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        value &+= 1
        return value
    }

    var current: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// NotificationCenter can invoke observers on a callback queue. This relay keeps the callback
/// mutable without exposing ReminderStore actor state or any EventKit reference to that queue.
private final class ReminderChangeRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var callback: (@Sendable () -> Void)?

    func update(_ callback: @escaping @Sendable () -> Void) {
        lock.lock()
        self.callback = callback
        lock.unlock()
    }

    func clear() {
        lock.lock()
        callback = nil
        lock.unlock()
    }

    func notify() {
        lock.lock()
        let callback = callback
        lock.unlock()
        callback?()
    }
}

/// An immutable, concurrency-safe representation of the EventKit fields used by TaskReminder.
/// `EKReminder` instances remain inside `ReminderStore` and never cross its actor boundary.
struct ReminderSnapshot: Equatable, Sendable {
    let id: String
    let title: String
    let dueDate: Date?
    let dueDateHasTime: Bool
    let reminderMinutesPrior: Int?
    let isCompleted: Bool
    let completionDate: Date?
    let listIdentifier: String?
    let listName: String?
    let hierarchy: TaskHierarchyMetadata?

    init(
        id: String,
        title: String,
        dueDate: Date?,
        dueDateHasTime: Bool = false,
        reminderMinutesPrior: Int? = nil,
        isCompleted: Bool,
        completionDate: Date?,
        listIdentifier: String?,
        listName: String?,
        hierarchy: TaskHierarchyMetadata? = nil
    ) {
        self.id = id
        self.title = title
        self.dueDate = dueDate
        self.dueDateHasTime = dueDate != nil && dueDateHasTime
        self.reminderMinutesPrior = TaskItem.normalizedMinutesPrior(
            reminderMinutesPrior,
            hasDueDateAndTime: dueDate != nil && dueDateHasTime
        )
        self.isCompleted = isCompleted
        self.completionDate = completionDate
        self.listIdentifier = listIdentifier
        self.listName = listName
        self.hierarchy = hierarchy
    }
}

/// The small value projection needed by the Reminders list picker.
struct ReminderListSnapshot: Equatable, Sendable {
    let calendarIdentifier: String
    let title: String
    let colorHex: String
    let isColorEditable: Bool

    init(calendarIdentifier: String, title: String, colorHex: String = "#5B8DEF", isColorEditable: Bool = false) {
        self.calendarIdentifier = calendarIdentifier
        self.title = title
        self.colorHex = colorHex
        self.isColorEditable = isColorEditable
    }
}

protocol ReminderListAppearanceServicing: Sendable {
    func fetchAllLists() async throws -> [ReminderListSnapshot]
    func updateListColor(withID listID: String, colorHex: String) async throws -> ReminderListSnapshot
}

protocol ReminderDueDateWriting: Sendable {
    func updateReminderDueDate(withID reminderID: String, dueDate: Date?) async throws
    func updateReminderSchedule(
        withID reminderID: String,
        dueDate: Date?,
        hasTime: Bool,
        minutesPrior: Int?
    ) async throws
}

extension ReminderDueDateWriting {
    func updateReminderSchedule(
        withID reminderID: String,
        dueDate: Date?,
        hasTime: Bool,
        minutesPrior: Int?
    ) async throws {
        try await updateReminderDueDate(withID: reminderID, dueDate: dueDate)
    }
}

protocol ReminderDeleting: Sendable {
    func deleteReminder(withID reminderID: String) async throws
}

/// The complete EventKit seam used by synchronization. Implementations must not return EventKit
/// reference types; this keeps UI/Core Data work on the main actor and EventKit work isolated.
protocol ReminderServicing: ReminderDueDateWriting, ReminderDeleting {
    func requestAccess() async throws -> Bool
    func fetchIncompleteReminders() async throws -> [ReminderSnapshot]
    func fetchCompletedReminders(starting startDate: Date, ending endDate: Date) async throws -> [ReminderSnapshot]
    func completeReminder(withID reminderID: String) async throws
    func startObserving(onChange: @escaping @Sendable () -> Void)
    func stopObserving()
}

protocol ReminderStateApplying: Sendable {
    func fetchReminder(withID reminderID: String) async throws -> ReminderSnapshot?
    func applyReminderState(_ payload: ReminderStateSyncPayload) async throws -> ReminderSnapshot
}

protocol ReminderHierarchyServicing: Sendable {
    func createReminder(title: String, dueDate: Date?, notes: String?, calendarIdentifier: String?) async throws -> ReminderSnapshot
    func fetchCompletedHierarchyReminders() async throws -> [ReminderSnapshot]
}

enum ReminderStoreError: LocalizedError {
    case accessDenied
    case listNotFound
    case listColorNotEditable
    case invalidColor

    var errorDescription: String? {
        switch self {
        case .accessDenied: "Apple Reminders access is not granted."
        case .listNotFound: "This Apple Reminders list no longer exists."
        case .listColorNotEditable: "Apple Reminders does not allow editing this list's color."
        case .invalidColor: "Choose a valid solid color."
        }
    }
}

/// Serializes every direct interaction with the shared `EKEventStore`.
///
/// EventKit's callback APIs are converted to immutable snapshots before their results leave this
/// actor. The synchronous observation methods enqueue their work back onto this actor so existing
/// app lifecycle call sites can remain synchronous.
actor ReminderStore: ReminderServicing, ReminderStateApplying, ReminderListAppearanceServicing, ReminderHierarchyServicing {
    static let shared = ReminderStore()

    private let eventStore: EKEventStore
    private let notificationCenter: NotificationCenter
    private let eventKitGate: ReminderStoreAsyncSerialGate
    private let observationLauncher: any ReminderObservationCommandLaunching
    nonisolated private let observationSequence = ReminderObservationSequence()
    private let changeRelay = ReminderChangeRelay()
    private var changeObserver: NSObjectProtocol?
    private var latestAppliedObservationSequence: UInt64 = 0

    init(
        eventStore: EKEventStore = EKEventStore(),
        notificationCenter: NotificationCenter = .default,
        eventKitGate: ReminderStoreAsyncSerialGate = ReminderStoreAsyncSerialGate(),
        observationLauncher: any ReminderObservationCommandLaunching = ReminderObservationTaskLauncher()
    ) {
        self.eventStore = eventStore
        self.notificationCenter = notificationCenter
        self.eventKitGate = eventKitGate
        self.observationLauncher = observationLauncher
    }

    func requestAccess() async throws -> Bool {
        try await eventKitGate.run { [self] in
            try await requestAccessInsideTransaction()
        }
    }

    private func requestAccessInsideTransaction() async throws -> Bool {
        let status = EKEventStore.authorizationStatus(for: .reminder)
        switch status {
        case .notDetermined:
            if #available(macOS 14.0, *) {
                return try await eventStore.requestFullAccessToReminders()
            } else {
                return try await eventStore.requestAccess(to: .reminder)
            }
        case .fullAccess, .authorized:
            return true
        case .writeOnly:
            return false
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    func fetchIncompleteReminders() async throws -> [ReminderSnapshot] {
        try await eventKitGate.run { [self] in
            let predicate = eventStore.predicateForIncompleteReminders(
                withDueDateStarting: nil,
                ending: nil,
                calendars: nil
            )
            return await fetchSnapshotsInsideTransaction(matching: predicate)
        }
    }

    /// Compatibility alias for call sites that still describe incomplete reminders as "all".
    func fetchAllReminders() async throws -> [ReminderSnapshot] {
        try await fetchIncompleteReminders()
    }

    func fetchCompletedReminders(
        starting startDate: Date,
        ending endDate: Date
    ) async throws -> [ReminderSnapshot] {
        try await eventKitGate.run { [self] in
            let predicate = eventStore.predicateForCompletedReminders(
                withCompletionDateStarting: startDate,
                ending: endDate,
                calendars: nil
            )
            return await fetchSnapshotsInsideTransaction(matching: predicate)
        }
    }

    func fetchReminders(inCalendarWithIdentifier calendarIdentifier: String) async throws -> [ReminderSnapshot] {
        try await eventKitGate.run { [self] in
            guard let calendar = eventStore.calendar(withIdentifier: calendarIdentifier) else {
                return []
            }
            let predicate = eventStore.predicateForIncompleteReminders(
                withDueDateStarting: nil,
                ending: nil,
                calendars: [calendar]
            )
            return await fetchSnapshotsInsideTransaction(matching: predicate)
        }
    }

    func fetchAllLists() async throws -> [ReminderListSnapshot] {
        try await eventKitGate.run { [self] in
            guard try await requestAccessInsideTransaction() else { throw ReminderStoreError.accessDenied }
            return eventStore.calendars(for: .reminder).map(Self.makeListSnapshot)
        }
    }

    func updateListColor(withID listID: String, colorHex: String) async throws -> ReminderListSnapshot {
        try await eventKitGate.run { [self] in
            guard try await requestAccessInsideTransaction() else { throw ReminderStoreError.accessDenied }
            guard let calendar = eventStore.calendar(withIdentifier: listID),
                  calendar.allowedEntityTypes.contains(.reminder) else {
                throw ReminderStoreError.listNotFound
            }
            guard !calendar.isImmutable, calendar.allowsContentModifications else {
                throw ReminderStoreError.listColorNotEditable
            }
            guard let color = Self.solidColor(colorHex) else { throw ReminderStoreError.invalidColor }
            calendar.cgColor = color.cgColor
            do {
                try eventStore.saveCalendar(calendar, commit: true)
            } catch {
                eventStore.reset()
                throw error
            }
            guard let saved = eventStore.calendar(withIdentifier: listID) else {
                throw ReminderStoreError.listNotFound
            }
            return Self.makeListSnapshot(saved)
        }
    }

    private static func solidColor(_ hex: String) -> NSColor? {
        guard hex.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil else { return nil }
        let value = UInt32(hex.dropFirst(), radix: 16) ?? 0
        return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
                       green: CGFloat((value >> 8) & 0xFF) / 255,
                       blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    private static func makeListSnapshot(_ calendar: EKCalendar) -> ReminderListSnapshot {
        let rgb = calendar.cgColor.flatMap(NSColor.init(cgColor:))?.usingColorSpace(.sRGB)
        let colorHex = rgb.map {
            func channel(_ value: CGFloat) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
            return String(format: "#%02X%02X%02X", channel($0.redComponent),
                          channel($0.greenComponent), channel($0.blueComponent))
        } ?? "#5B8DEF"
        return ReminderListSnapshot(calendarIdentifier: calendar.calendarIdentifier, title: calendar.title,
                                    colorHex: colorHex,
                                    isColorEditable: !calendar.isImmutable && calendar.allowsContentModifications)
    }

    func createReminder(
        title: String,
        dueDate: Date?,
        notes: String? = nil,
        calendarIdentifier: String? = nil
    ) async throws -> ReminderSnapshot {
        try await eventKitGate.run { [self] in
            guard try await requestAccessInsideTransaction() else { throw ReminderStoreError.accessDenied }
            if let identity = TaskHierarchyNotes.read(notes)?.id {
                let predicate = eventStore.predicateForReminders(in: nil)
                let matches = await fetchSnapshotsInsideTransaction(matching: predicate).filter { $0.hierarchy?.id == identity }
                guard matches.count <= 1 else { throw TaskHierarchyError.invalidRelationship }
                if let existing = matches.first { return existing }
            }
            let reminder = EKReminder(eventStore: eventStore)
            reminder.title = title
            if let dueDate {
                reminder.dueDateComponents = Self.dueDateComponents(
                    for: dueDate,
                    hasTime: false
                )
            }
            reminder.notes = notes
            if let calendarIdentifier {
                guard let calendar = eventStore.calendar(withIdentifier: calendarIdentifier),
                      calendar.allowsContentModifications else { throw ReminderStoreError.listNotFound }
                reminder.calendar = calendar
            } else { reminder.calendar = eventStore.defaultCalendarForNewReminders() }
            try eventStore.save(reminder, commit: true)
            return Self.makeSnapshot(from: reminder)
        }
    }

    func fetchCompletedHierarchyReminders() async throws -> [ReminderSnapshot] {
        try await eventKitGate.run { [self] in
            // Completed steps must remain in their project after the analytics history window.
            // ponytail: EventKit cannot predicate on our notes; scan completed reminders once
            // per pull, replacing this with an indexed cache only if real stores make it costly.
            let predicate = eventStore.predicateForCompletedReminders(withCompletionDateStarting: nil, ending: nil, calendars: nil)
            return await fetchSnapshotsInsideTransaction(matching: predicate).filter { $0.hierarchy != nil }
        }
    }

    func completeReminder(withID reminderID: String) async throws {
        try await eventKitGate.run { [self] in
            guard let reminder = eventStore.calendarItem(withIdentifier: reminderID) as? EKReminder else {
                throw Self.notFoundError(reminderID: reminderID)
            }
            reminder.isCompleted = true
            try eventStore.save(reminder, commit: true)
        }
    }

    func fetchReminder(withID reminderID: String) async throws -> ReminderSnapshot? {
        try await eventKitGate.run { [self] in
            guard let reminder = eventStore.calendarItem(withIdentifier: reminderID) as? EKReminder else {
                return nil
            }
            return Self.makeSnapshot(from: reminder)
        }
    }

    /// Applies the complete desired Reminder projection in one EventKit save. Repeating the
    /// same payload is harmless, which makes crash recovery and retry safe.
    func applyReminderState(_ payload: ReminderStateSyncPayload) async throws -> ReminderSnapshot {
        try await eventKitGate.run { [self] in
            guard try await requestAccessInsideTransaction() else {
                throw ReminderStoreError.accessDenied
            }
            guard let reminder = eventStore.calendarItem(withIdentifier: payload.reminderID) as? EKReminder else {
                throw Self.notFoundError(reminderID: payload.reminderID)
            }
            // Validate and merge notes before mutating the EventKit object. A malformed section
            // must not leave unrelated unsaved field changes behind in EventKit's cache.
            let updatedNotes = try payload.hierarchy.map { try TaskHierarchyNotes.writing($0, into: reminder.notes) }

            switch payload.dueDate {
            case .unchanged:
                break
            case .clear:
                reminder.dueDateComponents = nil
            case .set(let date):
                reminder.dueDateComponents = Self.dueDateComponents(
                    for: date,
                    hasTime: payload.dueDateHasTime == true
                )
            }

            if let alarm = payload.alarm {
                Self.applyAlarmIntent(alarm, to: reminder)
            }

            if let updatedNotes { reminder.notes = updatedNotes }

            switch payload.completion {
            case .unchanged:
                break
            case .set(let isCompleted, _):
                reminder.isCompleted = isCompleted
            }

            try eventStore.save(reminder, commit: true)
            return Self.makeSnapshot(from: reminder)
        }
    }

    func updateReminderDueDate(withID reminderID: String, dueDate: Date?) async throws {
        try await eventKitGate.run { [self] in
            guard let reminder = eventStore.calendarItem(withIdentifier: reminderID) as? EKReminder else {
                throw Self.notFoundError(reminderID: reminderID)
            }
            if let dueDate {
                reminder.dueDateComponents = Self.dueDateComponents(
                    for: dueDate,
                    hasTime: false
                )
            } else {
                reminder.dueDateComponents = nil
            }
            try eventStore.save(reminder, commit: true)
        }
    }

    func updateReminderSchedule(
        withID reminderID: String,
        dueDate: Date?,
        hasTime: Bool,
        minutesPrior: Int?
    ) async throws {
        try await eventKitGate.run { [self] in
            guard let reminder = eventStore.calendarItem(withIdentifier: reminderID) as? EKReminder else {
                throw Self.notFoundError(reminderID: reminderID)
            }
            reminder.dueDateComponents = dueDate.map {
                Self.dueDateComponents(for: $0, hasTime: hasTime)
            }
            if let minutesPrior = TaskItem.normalizedMinutesPrior(
                minutesPrior,
                hasDueDateAndTime: dueDate != nil && hasTime
            ) {
                Self.applyAlarmIntent(.set(minutesPrior: minutesPrior), to: reminder)
            } else {
                Self.applyAlarmIntent(.clear, to: reminder)
            }
            try eventStore.save(reminder, commit: true)
        }
    }

    func deleteReminder(withID reminderID: String) async throws {
        try await eventKitGate.run { [self] in
            guard try await requestAccessInsideTransaction() else {
                throw ReminderStoreError.accessDenied
            }
            guard let reminder = eventStore.calendarItem(withIdentifier: reminderID) as? EKReminder else {
                return
            }
            try eventStore.remove(reminder, commit: true)
        }
    }

    nonisolated func startObserving(onChange: @escaping @Sendable () -> Void) {
        let sequence = observationSequence.issue()
        observationLauncher.launch { [weak self] in
            await self?.applyObservationCommand(
                sequence: sequence,
                desiredCallback: onChange
            )
        }
    }

    nonisolated func stopObserving() {
        let sequence = observationSequence.issue()
        observationLauncher.launch { [weak self] in
            await self?.applyObservationCommand(
                sequence: sequence,
                desiredCallback: nil
            )
        }
    }

    private func applyObservationCommand(
        sequence: UInt64,
        desiredCallback: (@Sendable () -> Void)?
    ) async {
        // This method contains no suspension point, so the ReminderStore actor applies each
        // sequence atomically. EventKit data transactions use `eventKitGate`; observer lifecycle
        // is ordered here because its mutable tokens belong to this actor, not the gate actor.
        guard sequence > latestAppliedObservationSequence else { return }
        latestAppliedObservationSequence = sequence

        guard let desiredCallback else {
            changeRelay.clear()
            removeChangeObserverInsideTransaction()
            return
        }

        changeRelay.update(desiredCallback)
        guard changeObserver == nil else { return }
        changeObserver = notificationCenter.addObserver(
            forName: .EKEventStoreChanged,
            object: eventStore,
            queue: .main
        ) { [changeRelay] _ in
            changeRelay.notify()
        }
    }

    private func removeChangeObserverInsideTransaction() {
        if let changeObserver {
            notificationCenter.removeObserver(changeObserver)
            self.changeObserver = nil
        }
    }

    /// Internal observability for deterministic reliability tests. No EventKit reference escapes.
    func observationStatus() -> (appliedSequence: UInt64, isObserving: Bool) {
        (latestAppliedObservationSequence, changeObserver != nil)
    }

    nonisolated var latestIssuedObservationSequence: UInt64 {
        observationSequence.current
    }

    private func fetchSnapshotsInsideTransaction(matching predicate: NSPredicate) async -> [ReminderSnapshot] {
        await withCheckedContinuation { continuation in
            eventStore.fetchReminders(matching: predicate) { reminders in
                // EventKit owns this callback queue. Copy its reference objects synchronously and
                // resume the actor with immutable Sendable values only.
                continuation.resume(
                    returning: (reminders ?? []).map(Self.makeSnapshot(from:))
                )
            }
        }
    }

    private nonisolated static func makeSnapshot(from reminder: EKReminder) -> ReminderSnapshot {
        let dueDateComponents = reminder.dueDateComponents
        let dueDate = dueDateComponents.flatMap {
            Calendar.current.date(from: $0)
        }
        let hasTime = dueDateComponents?.hour != nil || dueDateComponents?.minute != nil
        return ReminderSnapshot(
            id: reminder.calendarItemIdentifier,
            title: reminder.title,
            dueDate: dueDate,
            dueDateHasTime: hasTime,
            reminderMinutesPrior: reminderMinutesPrior(
                from: reminder,
                dueDate: dueDate,
                hasTime: hasTime
            ),
            isCompleted: reminder.isCompleted,
            completionDate: reminder.completionDate,
            listIdentifier: reminder.calendar?.calendarIdentifier,
            listName: reminder.calendar?.title,
            hierarchy: TaskHierarchyNotes.read(reminder.notes)
        )
    }

    private nonisolated static func dueDateComponents(
        for date: Date,
        hasTime: Bool
    ) -> DateComponents {
        Calendar.current.dateComponents(
            hasTime ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day],
            from: date
        )
    }

    private nonisolated static func applyAlarmIntent(
        _ intent: ReminderAlarmIntent,
        to reminder: EKReminder
    ) {
        switch intent {
        case .clear:
            reminder.alarms = nil
        case .set(let minutesPrior):
            let normalized = min(max(minutesPrior, 0), 10_080)
            reminder.alarms = [
                EKAlarm(relativeOffset: -TimeInterval(normalized * 60))
            ]
        }
    }

    private nonisolated static func reminderMinutesPrior(
        from reminder: EKReminder,
        dueDate: Date?,
        hasTime: Bool
    ) -> Int? {
        guard hasTime, let dueDate else { return nil }
        for alarm in reminder.alarms ?? [] {
            let minutes: Int
            if let absoluteDate = alarm.absoluteDate {
                minutes = Int((dueDate.timeIntervalSince(absoluteDate) / 60).rounded())
            } else {
                minutes = Int((-alarm.relativeOffset / 60).rounded())
            }
            if (0...10_080).contains(minutes) {
                return minutes
            }
        }
        return nil
    }

    private nonisolated static func notFoundError(reminderID: String) -> NSError {
        NSError(
            domain: "TaskReminder.ReminderStore",
            code: 404,
            userInfo: [
                NSLocalizedDescriptionKey: "Could not find reminder with id \(reminderID)."
            ]
        )
    }
}
