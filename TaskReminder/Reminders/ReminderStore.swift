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
    let phoneReference: PhoneTaskReference?
    let creationDate: Date?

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
        hierarchy: TaskHierarchyMetadata? = nil,
        phoneReference: PhoneTaskReference? = nil,
        creationDate: Date? = nil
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
        self.phoneReference = phoneReference
        self.creationDate = creationDate
    }
}

/// The small value projection needed by the Reminders list picker.
struct ReminderListSnapshot: Equatable, Sendable {
    let calendarIdentifier: String
    let title: String
    let colorHex: String
    let isColorEditable: Bool
    let allowsTaskCreation: Bool
    /// The account this list belongs to.
    let sourceIdentifier: String?
    let sourceTitle: String?

    init(calendarIdentifier: String, title: String, colorHex: String = "#5B8DEF", isColorEditable: Bool = false,
         allowsTaskCreation: Bool = true, sourceIdentifier: String? = nil, sourceTitle: String? = nil) {
        self.calendarIdentifier = calendarIdentifier
        self.title = title
        self.colorHex = colorHex
        self.isColorEditable = isColorEditable
        self.allowsTaskCreation = allowsTaskCreation
        self.sourceIdentifier = sourceIdentifier
        self.sourceTitle = sourceTitle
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
    func createReminder(title: String, dueDate: Date?, notes: String?, calendarIdentifier: String?,
                        hierarchy: TaskHierarchyMetadata?) async throws -> ReminderSnapshot
    func fetchCompletedHierarchyReminders() async throws -> [ReminderSnapshot]
}

struct ReminderListCatalog: Equatable, Sendable {
    var lists: [ReminderListSnapshot] = []
    var defaultListID: String?
}

/// What Ideas needs beyond ordinary sync.
protocol ReminderIdeasServicing: ReminderHierarchyServicing, ReminderStateApplying, ReminderDeleting {
    func fetchListCatalog() async throws -> ReminderListCatalog
    /// Creates a list in the same account as the default list.
    func createList(named title: String) async throws -> ReminderListSnapshot
    /// Returns the moved reminder, because its ID can change. Both lists must be in the same account.
    func moveReminder(withID reminderID: String, toList listID: String) async throws -> ReminderSnapshot
}

enum ReminderStoreError: LocalizedError {
    case listAccountMismatch
    case noAccountForNewList
    case accessDenied
    case reminderFetchUnavailable
    case listNotFound
    case listColorNotEditable
    case invalidColor

    var errorDescription: String? {
        switch self {
        case .listAccountMismatch: "Choose a list in the same account as Ideas."
        case .noAccountForNewList: "Choose a default list in Reminders settings, then try again."
        case .accessDenied: "Apple Reminders access is not granted."
        case .reminderFetchUnavailable: "Apple Reminders did not return a task list. Your existing plans were kept."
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
actor ReminderStore: ReminderServicing, ReminderStateApplying, ReminderListAppearanceServicing,
                     ReminderHierarchyServicing, ReminderIdeasServicing, RecurringReminderWriting {
    static let shared = ReminderStore()

    private let eventStore: EKEventStore
    private let hierarchyStore: TaskHierarchyStore
    private let notificationCenter: NotificationCenter
    private let eventKitGate: ReminderStoreAsyncSerialGate
    private let observationLauncher: any ReminderObservationCommandLaunching
    nonisolated private let observationSequence = ReminderObservationSequence()
    private let changeRelay = ReminderChangeRelay()
    private var changeObserver: NSObjectProtocol?
    private var latestAppliedObservationSequence: UInt64 = 0

    init(
        eventStore: EKEventStore = EKEventStore(),
        hierarchyStore: TaskHierarchyStore = .shared,
        notificationCenter: NotificationCenter = .default,
        eventKitGate: ReminderStoreAsyncSerialGate = ReminderStoreAsyncSerialGate(),
        observationLauncher: any ReminderObservationCommandLaunching = ReminderObservationTaskLauncher()
    ) {
        self.eventStore = eventStore
        self.hierarchyStore = hierarchyStore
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
            return try await fetchSnapshotsInsideTransaction(matching: predicate)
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
            return try await fetchSnapshotsInsideTransaction(matching: predicate)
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
            return try await fetchSnapshotsInsideTransaction(matching: predicate)
        }
    }

    func fetchAllLists() async throws -> [ReminderListSnapshot] {
        try await eventKitGate.run { [self] in
            guard try await requestAccessInsideTransaction() else { throw ReminderStoreError.accessDenied }
            return eventStore.calendars(for: .reminder).map(Self.makeListSnapshot)
        }
    }

    func fetchListCatalog() async throws -> ReminderListCatalog {
        try await eventKitGate.run { [self] in
            guard try await requestAccessInsideTransaction() else { throw ReminderStoreError.accessDenied }
            return ReminderListCatalog(lists: eventStore.calendars(for: .reminder).map(Self.makeListSnapshot),
                                       defaultListID: eventStore.defaultCalendarForNewReminders()?.calendarIdentifier)
        }
    }

    func createList(named title: String) async throws -> ReminderListSnapshot {
        try await eventKitGate.run { [self] in
            guard try await requestAccessInsideTransaction() else { throw ReminderStoreError.accessDenied }
            guard let source = eventStore.defaultCalendarForNewReminders()?.source else {
                throw ReminderStoreError.noAccountForNewList
            }
            let list = EKCalendar(for: .reminder, eventStore: eventStore)
            list.title = title
            list.source = source
            do { try eventStore.saveCalendar(list, commit: true) }
            catch { eventStore.reset(); throw error }
            return Self.makeListSnapshot(list)
        }
    }

    func moveReminder(withID reminderID: String, toList listID: String) async throws -> ReminderSnapshot {
        try await eventKitGate.run { [self] in
            guard try await requestAccessInsideTransaction() else { throw ReminderStoreError.accessDenied }
            guard let reminder = eventStore.calendarItem(withIdentifier: reminderID) as? EKReminder else {
                throw Self.notFoundError(reminderID: reminderID)
            }
            guard let list = eventStore.calendar(withIdentifier: listID), list.allowsContentModifications else {
                throw ReminderStoreError.listNotFound
            }
            // Moving between accounts makes a copy, which can lose details.
            guard reminder.calendar?.source?.sourceIdentifier == list.source?.sourceIdentifier else {
                throw ReminderStoreError.listAccountMismatch
            }
            // Read relationships before moving, because their lookup can depend on the list.
            let relationship = try hierarchy(for: Self.content(from: reminder))
            reminder.calendar = list
            do { try eventStore.save(reminder, commit: true) }
            catch { eventStore.reset(); throw error }
            return Self.snapshot(Self.content(from: reminder).snapshot, hierarchy: relationship)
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
                                    isColorEditable: !calendar.isImmutable && calendar.allowsContentModifications,
                                    allowsTaskCreation: calendar.allowsContentModifications,
                                    sourceIdentifier: calendar.source?.sourceIdentifier,
                                    sourceTitle: calendar.source?.title)
    }

    func createReminder(
        title: String,
        dueDate: Date?,
        notes: String? = nil,
        calendarIdentifier: String? = nil,
        hierarchy: TaskHierarchyMetadata? = nil
    ) async throws -> ReminderSnapshot {
        try await eventKitGate.run { [self] in
            guard try await requestAccessInsideTransaction() else { throw ReminderStoreError.accessDenied }
            let hierarchy = hierarchy ?? TaskHierarchyNotes.read(notes)
            if let identity = hierarchy?.id {
                let predicate = eventStore.predicateForReminders(in: nil)
                let matches = try await fetchSnapshotsInsideTransaction(matching: predicate).filter { $0.hierarchy?.id == identity }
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
            let presentation = try hierarchy.map { try TaskHierarchyNotes.presentation($0, in: notes, previous: nil) }
            if let presentation { reminder.notes = presentation.notes }
            else { reminder.notes = notes }
            if let calendarIdentifier {
                guard let calendar = eventStore.calendar(withIdentifier: calendarIdentifier),
                      calendar.allowsContentModifications else { throw ReminderStoreError.listNotFound }
                reminder.calendar = calendar
            } else { reminder.calendar = eventStore.defaultCalendarForNewReminders() }
            do {
                // Stage the native insert to obtain its ID, then durably save the relationship
                // before committing it. A crash cannot leave a committed step without its identity.
                try eventStore.save(reminder, commit: false)
                if let hierarchy, let presentation {
                    try saveHierarchy(hierarchy, presentation: presentation, content: Self.content(from: reminder))
                }
                try eventStore.commit()
            } catch {
                eventStore.reset()
                throw error
            }
            return Self.snapshot(Self.content(from: reminder).snapshot, hierarchy: hierarchy)
        }
    }

    func ensureRecurringReminder(
        _ creation: RecurringReminderCreation,
        record: @escaping @MainActor @Sendable (RecurringTaskNativeReference, Bool) throws -> Void
    ) async throws -> ReminderSnapshot? {
        try await eventKitGate.run { [self] in
            guard try await requestAccessInsideTransaction() else { throw ReminderStoreError.accessDenied }
            if let previous = creation.previousReference,
               let existing = try await recurringReminder(matching: previous) {
                try await record(Self.recurringReference(for: existing), true)
                return Self.content(from: existing).snapshot
            }
            // The native write was acknowledged earlier. A missing item may have been
            // deleted by the user while classification or the local receipt was being saved.
            if creation.wasCommitted { return nil }
            guard let list = eventStore.calendar(withIdentifier: creation.listID),
                  list.allowsContentModifications else { throw RecurringTaskError.listUnavailable }

            let reminder = EKReminder(eventStore: eventStore)
            reminder.calendar = list
            reminder.title = creation.title
            reminder.dueDateComponents = creation.dueDate
            do {
                try eventStore.save(reminder, commit: false)
                // Keep the native identity on disk before commit so the next sync can find
                // the same item even if the process stops before receiving the outcome.
                try await record(Self.recurringReference(for: reminder), false)
                try eventStore.commit()
                try await record(Self.recurringReference(for: reminder), true)
            } catch {
                eventStore.reset()
                throw error
            }
            return Self.content(from: reminder).snapshot
        }
    }

    private func recurringReminder(matching reference: RecurringTaskNativeReference) throws -> EKReminder? {
        if let exact = eventStore.calendarItem(withIdentifier: reference.id) as? EKReminder { return exact }
        guard let externalID = reference.externalID else { return nil }
        let matches = eventStore.calendarItems(withExternalIdentifier: externalID).compactMap { $0 as? EKReminder }
            .filter { reference.sourceID == nil || $0.calendar?.source.sourceIdentifier == reference.sourceID }
        guard matches.count <= 1 else { throw RecurringTaskError.ambiguousNativeIdentity }
        return matches.first
    }

    private nonisolated static func recurringReference(for reminder: EKReminder) throws -> RecurringTaskNativeReference {
        guard !reminder.calendarItemIdentifier.isEmpty else { throw RecurringTaskError.nativeIdentityUnavailable }
        let externalID = reminder.calendarItemExternalIdentifier.flatMap { $0.isEmpty ? nil : $0 }
        return RecurringTaskNativeReference(id: reminder.calendarItemIdentifier, externalID: externalID,
                                            sourceID: reminder.calendar?.source.sourceIdentifier)
    }

    func fetchCompletedHierarchyReminders() async throws -> [ReminderSnapshot] {
        try await eventKitGate.run { [self] in
            // Completed steps must remain in their project after the analytics history window.
            // EventKit cannot predicate on the local relationship store; scan completed reminders once
            // per pull, replacing this with an indexed cache only if real stores make it costly.
            let predicate = eventStore.predicateForCompletedReminders(withCompletionDateStarting: nil, ending: nil, calendars: nil)
            return try await fetchSnapshotsInsideTransaction(matching: predicate).filter { $0.hierarchy != nil }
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
            let content = Self.content(from: reminder)
            return try await reconcileHierarchy(content, hierarchy: hierarchy(for: content))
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
            let content = Self.content(from: reminder)
            let relationship = try payload.hierarchy ?? hierarchy(for: content)
            let previous = try storedHierarchy(for: content)
            let presentation = try relationship.map {
                try TaskHierarchyNotes.presentation($0, in: content.notes, previous: previous)
            }
            if let relationship, let presentation {
                try saveHierarchy(relationship, presentation: presentation, content: content)
            }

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

            if let presentation { reminder.notes = presentation.notes }

            switch payload.completion {
            case .unchanged:
                break
            case .set(let isCompleted, _):
                reminder.isCompleted = isCompleted
            }

            do { try eventStore.save(reminder, commit: true) }
            catch { eventStore.reset(); throw error }
            return Self.snapshot(Self.content(from: reminder).snapshot, hierarchy: relationship)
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

    private struct Content: Sendable {
        var snapshot: ReminderSnapshot
        var notes: String?
        var externalIdentifier: String?
        var sourceIdentifier: String?
    }

    private func fetchSnapshotsInsideTransaction(matching predicate: NSPredicate) async throws -> [ReminderSnapshot] {
        let contents: [Content] = try await withCheckedThrowingContinuation { continuation in
            eventStore.fetchReminders(matching: predicate) { reminders in
                // EventKit owns this callback queue. Copy its reference objects synchronously and
                // resume the actor with immutable Sendable values only.
                guard let reminders else {
                    continuation.resume(throwing: ReminderStoreError.reminderFetchUnavailable)
                    return
                }
                continuation.resume(returning: reminders.map(Self.content(from:)))
            }
        }
        var relationships = try contents.map { try hierarchy(for: $0) }
        let parents = Dictionary(grouping: contents.indices.filter {
            relationships[$0] != nil
        }, by: { relationships[$0]!.id })
        for index in contents.indices {
            if let parentID = relationships[index]?.parentID,
               let matches = parents[parentID], matches.count == 1, let parent = matches.first,
               relationships[parent]?.parentID == nil {
                relationships[index]?.parentTitle = contents[parent].snapshot.title
            }
        }
        return try contents.indices.map { try reconcileHierarchy(contents[$0], hierarchy: relationships[$0]) }
    }

    private nonisolated func storedHierarchy(for content: Content) throws -> TaskHierarchyStore.Record? {
        try hierarchyStore.record(for: content.snapshot.id, externalIdentifier: content.externalIdentifier,
            calendarIdentifier: content.snapshot.listIdentifier, sourceIdentifier: content.sourceIdentifier)
    }

    private nonisolated func hierarchy(for content: Content) throws -> TaskHierarchyMetadata? {
        try storedHierarchy(for: content)?.hierarchy ?? content.snapshot.hierarchy
    }

    private nonisolated func saveHierarchy(_ hierarchy: TaskHierarchyMetadata, presentation: TaskHierarchyNotes.Presentation,
                               content: Content) throws {
        guard !content.snapshot.id.isEmpty else { throw TaskHierarchyError.unavailable }
        try hierarchyStore.stage(hierarchy, presentation: presentation, for: content.snapshot.id,
            notes: content.notes, externalIdentifier: content.externalIdentifier,
            calendarIdentifier: content.snapshot.listIdentifier, sourceIdentifier: content.sourceIdentifier)
    }

    /// Called under the EventKit gate, including for completed history. Preserve the legacy
    /// block until its relationship is durably saved; failed migrations surface as sync errors.
    private func reconcileHierarchy(_ content: Content, hierarchy: TaskHierarchyMetadata?) throws -> ReminderSnapshot {
        guard let hierarchy else { return content.snapshot }
        let previous = try storedHierarchy(for: content)
        let presentation = try TaskHierarchyNotes.presentation(hierarchy, in: content.notes, previous: previous)
        try saveHierarchy(hierarchy, presentation: presentation, content: content)
        if presentation.notes != content.notes {
            guard let reminder = eventStore.calendarItem(withIdentifier: content.snapshot.id) as? EKReminder else {
                throw Self.notFoundError(reminderID: content.snapshot.id)
            }
            // An external edit racing the fetch must be retried, never overwritten.
            guard reminder.notes == content.notes else { throw TaskHierarchyError.notesChanged }
            reminder.notes = presentation.notes
            do { try eventStore.save(reminder, commit: true) }
            catch { eventStore.reset(); throw error }
        }
        return Self.snapshot(content.snapshot, hierarchy: hierarchy)
    }

    private nonisolated static func snapshot(_ value: ReminderSnapshot, hierarchy: TaskHierarchyMetadata?) -> ReminderSnapshot {
        ReminderSnapshot(id: value.id, title: value.title, dueDate: value.dueDate,
            dueDateHasTime: value.dueDateHasTime, reminderMinutesPrior: value.reminderMinutesPrior,
            isCompleted: value.isCompleted, completionDate: value.completionDate,
            listIdentifier: value.listIdentifier, listName: value.listName, hierarchy: hierarchy,
            phoneReference: value.phoneReference, creationDate: value.creationDate)
    }

    private nonisolated static func content(from reminder: EKReminder) -> Content {
        let dueDateComponents = reminder.dueDateComponents
        let dueDate = dueDateComponents.flatMap {
            Calendar.current.date(from: $0)
        }
        let hasTime = dueDateComponents?.hour != nil || dueDateComponents?.minute != nil
        let snapshot = ReminderSnapshot(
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
            hierarchy: TaskHierarchyNotes.read(reminder.notes),
            phoneReference: reminder.calendar?.source.sourceType == .calDAV && !reminder.calendarItemExternalIdentifier.isEmpty
                ? PhoneTaskReference(externalID: reminder.calendarItemExternalIdentifier, listName: reminder.calendar?.title ?? "") : nil,
            creationDate: reminder.creationDate
        )
        return Content(snapshot: snapshot, notes: reminder.notes,
            externalIdentifier: reminder.calendarItemExternalIdentifier,
            sourceIdentifier: reminder.calendar?.source.sourceIdentifier)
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
        let alarms = alarms(byApplying: intent, to: reminder.alarms ?? [])
        reminder.alarms = alarms.isEmpty ? nil : alarms
    }

    /// Deadline edits replace time alerts only. Arrival and departure alerts belong to the user.
    nonisolated static func alarms(byApplying intent: ReminderAlarmIntent, to existing: [EKAlarm]) -> [EKAlarm] {
        let locationAlarms = existing.filter(isLocationAlarm)
        switch intent {
        case .clear:
            return locationAlarms
        case .set(let minutesPrior):
            let normalized = min(max(minutesPrior, 0), 10_080)
            return locationAlarms + [EKAlarm(relativeOffset: -TimeInterval(normalized * 60))]
        }
    }

    private nonisolated static func isLocationAlarm(_ alarm: EKAlarm) -> Bool {
        alarm.structuredLocation != nil || alarm.proximity != .none
    }

    private nonisolated static func reminderMinutesPrior(
        from reminder: EKReminder,
        dueDate: Date?,
        hasTime: Bool
    ) -> Int? {
        minutesPrior(from: reminder.alarms ?? [], dueDate: dueDate, hasTime: hasTime)
    }

    nonisolated static func minutesPrior(from alarms: [EKAlarm], dueDate: Date?, hasTime: Bool) -> Int? {
        guard hasTime, let dueDate else { return nil }
        for alarm in alarms where !isLocationAlarm(alarm) {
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
