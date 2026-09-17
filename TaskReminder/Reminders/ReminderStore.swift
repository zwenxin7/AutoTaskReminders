import Foundation
import EventKit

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
    let isCompleted: Bool
    let completionDate: Date?
    let listIdentifier: String?
    let listName: String?
}

/// The small value projection needed by the Reminders list picker.
struct ReminderListSnapshot: Equatable, Sendable {
    let calendarIdentifier: String
    let title: String
}

protocol ReminderDueDateWriting: Sendable {
    func updateReminderDueDate(withID reminderID: String, dueDate: Date?) async throws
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

enum ReminderStoreError: LocalizedError {
    case accessDenied

    var errorDescription: String? {
        "Apple Reminders access is not granted."
    }
}

/// Serializes every direct interaction with the shared `EKEventStore`.
///
/// EventKit's callback APIs are converted to immutable snapshots before their results leave this
/// actor. The synchronous observation methods enqueue their work back onto this actor so existing
/// app lifecycle call sites can remain synchronous.
actor ReminderStore: ReminderServicing, ReminderStateApplying {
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
            eventStore.calendars(for: .reminder).map {
                ReminderListSnapshot(
                    calendarIdentifier: $0.calendarIdentifier,
                    title: $0.title
                )
            }
        }
    }

    func createReminder(
        title: String,
        dueDate: Date?,
        notes: String? = nil,
        calendarIdentifier: String? = nil
    ) async throws -> ReminderSnapshot {
        try await eventKitGate.run { [self] in
            let reminder = EKReminder(eventStore: eventStore)
            reminder.title = title
            if let dueDate {
                reminder.dueDateComponents = Calendar.current.dateComponents(
                    [.year, .month, .day],
                    from: dueDate
                )
            }
            reminder.notes = notes
            reminder.calendar = calendarIdentifier.flatMap(eventStore.calendar(withIdentifier:))
                ?? eventStore.defaultCalendarForNewReminders()
            try eventStore.save(reminder, commit: true)
            return Self.makeSnapshot(from: reminder)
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

            switch payload.dueDate {
            case .unchanged:
                break
            case .clear:
                reminder.dueDateComponents = nil
            case .set(let date):
                reminder.dueDateComponents = Calendar.current.dateComponents(
                    [.year, .month, .day],
                    from: date
                )
            }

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
                reminder.dueDateComponents = Calendar.current.dateComponents(
                    [.year, .month, .day],
                    from: dueDate
                )
            } else {
                reminder.dueDateComponents = nil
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
        let dueDate = reminder.dueDateComponents.flatMap {
            Calendar.current.date(from: $0)
        }
        return ReminderSnapshot(
            id: reminder.calendarItemIdentifier,
            title: reminder.title,
            dueDate: dueDate,
            isCompleted: reminder.isCompleted,
            completionDate: reminder.completionDate,
            listIdentifier: reminder.calendar?.calendarIdentifier,
            listName: reminder.calendar?.title
        )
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
