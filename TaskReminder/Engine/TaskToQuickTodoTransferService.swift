import Foundation

enum TaskToQuickTodoTransferError: LocalizedError, Equatable {
    case moveAlreadyInProgress
    case couldNotCreateSmallTodo
    case couldNotRemoveAppleReminder(String)
    case couldNotRestoreAfterFailedRemoval(String)

    var errorDescription: String? {
        switch self {
        case .moveAlreadyInProgress:
            return "This Reminder is already being moved to Small To-Dos."
        case .couldNotCreateSmallTodo:
            return "The Small To-Do could not be saved. The Apple Reminder was left unchanged."
        case .couldNotRemoveAppleReminder(let message):
            return "The Apple Reminder could not be removed, so the move was not completed. No duplicate Small To-Do was created. \(message)"
        case .couldNotRestoreAfterFailedRemoval(let message):
            return "The Apple Reminder was left unchanged, but TaskReminder could not clean up its staged Small To-Do. It will reconcile this safely during the next sync. \(message)"
        }
    }
}

enum QuickTodoTransferStorageError: Error {
    case invalidSource
    case missingEntity
    case invalidPersistedItem
}

struct QuickTodoTransferStage: Equatable {
    let item: QuickTodoItem
    let wasCreated: Bool
    /// The exact durable delete intent accepted with the staged Small To-Do. Test stores that do
    /// not persist an outbox may leave this nil.
    let deleteOperation: SyncOperationRecord?
    let calendarOperation: SyncOperationRecord?
    /// Rollback removes only an operation introduced by this attempt. An operation recovered from
    /// an earlier crash remains durable if a repeated move fails.
    let didCreateDeleteOperation: Bool
    let didCreateCalendarOperation: Bool
    let previousCleanupPending: Bool?

    init(
        item: QuickTodoItem,
        wasCreated: Bool,
        deleteOperation: SyncOperationRecord? = nil,
        calendarOperation: SyncOperationRecord? = nil,
        didCreateDeleteOperation: Bool = false,
        didCreateCalendarOperation: Bool = false,
        previousCleanupPending: Bool? = nil
    ) {
        self.item = item
        self.wasCreated = wasCreated
        self.deleteOperation = deleteOperation
        self.calendarOperation = calendarOperation
        self.didCreateDeleteOperation = didCreateDeleteOperation
        self.didCreateCalendarOperation = didCreateCalendarOperation
        self.previousCleanupPending = previousCleanupPending
    }
}

final class ReminderTransferInFlightRegistry: @unchecked Sendable {
    static let shared = ReminderTransferInFlightRegistry()

    private let lock = NSLock()
    private var sourceReminderIDs: Set<String> = []

    @discardableResult
    func begin(sourceReminderID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return sourceReminderIDs.insert(sourceReminderID).inserted
    }

    func end(sourceReminderID: String) {
        lock.lock()
        sourceReminderIDs.remove(sourceReminderID)
        lock.unlock()
    }

    func contains(sourceReminderID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return sourceReminderIDs.contains(sourceReminderID)
    }
}

@MainActor
protocol QuickTodoTransferStoring: AnyObject {
    func stageTransferredTask(
        title: String,
        sourceReminderID: String,
        now: Date
    ) throws -> QuickTodoTransferStage
    func rollbackTransferredTask(_ stage: QuickTodoTransferStage) throws
    func commitTransferredTask(_ stage: QuickTodoTransferStage, now: Date)
    func hasPendingTransferredTaskOperation(_ stage: QuickTodoTransferStage) throws -> Bool
}

extension QuickTodoTransferStoring {
    /// Lightweight stores used by UI/unit tests predate the outbox. Their nil operation means the
    /// active executor has nothing left to acknowledge.
    func hasPendingTransferredTaskOperation(_ stage: QuickTodoTransferStage) throws -> Bool {
        stage.deleteOperation != nil
    }
}

extension QuickTodoStore: QuickTodoTransferStoring {
    func stageTransferredTask(
        title: String,
        sourceReminderID: String,
        now: Date
    ) throws -> QuickTodoTransferStage {
        try stageTransferredReminder(
            title: title,
            sourceReminderID: sourceReminderID,
            now: now
        )
    }

    func rollbackTransferredTask(_ stage: QuickTodoTransferStage) throws {
        try rollbackTransferredReminder(stage)
    }

    func commitTransferredTask(_ stage: QuickTodoTransferStage, now: Date) {
        commitTransferredReminder(stage, now: now)
    }

    func hasPendingTransferredTaskOperation(_ stage: QuickTodoTransferStage) throws -> Bool {
        try hasPendingTransferredReminderOperation(stage)
    }
}

@MainActor
final class TaskToQuickTodoTransferService {
    static let shared = TaskToQuickTodoTransferService()

    private let quickTodoStore: QuickTodoTransferStoring
    private let reminderDeleter: ReminderDeleting
    private let inFlightRegistry: ReminderTransferInFlightRegistry
    private let reminderModeProvider: () -> ExternalSyncExecutionMode
    private let activeReconciler: () async -> Void

    init(
        quickTodoStore: QuickTodoTransferStoring? = nil,
        reminderDeleter: ReminderDeleting = ReminderStore.shared,
        inFlightRegistry: ReminderTransferInFlightRegistry = .shared,
        reminderModeProvider: @escaping () -> ExternalSyncExecutionMode = {
            ReliabilityFeatureFlags.shared.reminderSyncMode
        },
        activeReconciler: @escaping () async -> Void = {
            await ExternalSyncReconciler.shared.reconcileRemindersAndWait(
                forceBlockedRetry: true
            )
        }
    ) {
        self.quickTodoStore = quickTodoStore ?? QuickTodoStore.shared
        self.reminderDeleter = reminderDeleter
        self.inFlightRegistry = inFlightRegistry
        self.reminderModeProvider = reminderModeProvider
        self.activeReconciler = activeReconciler
    }

    @discardableResult
    func move(_ task: TaskItem, now: Date = Date()) async throws -> QuickTodoItem {
        guard inFlightRegistry.begin(sourceReminderID: task.reminderID) else {
            throw TaskToQuickTodoTransferError.moveAlreadyInProgress
        }
        defer { inFlightRegistry.end(sourceReminderID: task.reminderID) }

        let stage: QuickTodoTransferStage
        do {
            stage = try quickTodoStore.stageTransferredTask(
                title: task.title,
                sourceReminderID: task.reminderID,
                now: now
            )
        } catch {
            throw TaskToQuickTodoTransferError.couldNotCreateSmallTodo
        }

        let removalError: Error?
        if reminderModeProvider() == .active {
            await activeReconciler()
            do {
                removalError = try quickTodoStore.hasPendingTransferredTaskOperation(stage)
                    ? ActiveTransferReconciliationError.notAcknowledged
                    : nil
            } catch {
                removalError = error
            }
        } else {
            do {
                try await reminderDeleter.deleteReminder(withID: task.reminderID)
                removalError = nil
            } catch {
                removalError = error
            }
        }

        if let removalError {
            do {
                try quickTodoStore.rollbackTransferredTask(stage)
            } catch let rollbackError {
                throw TaskToQuickTodoTransferError.couldNotRestoreAfterFailedRemoval(
                    "Removal error: \(removalError.localizedDescription) Cleanup error: \(rollbackError.localizedDescription)"
                )
            }
            throw TaskToQuickTodoTransferError.couldNotRemoveAppleReminder(
                removalError.localizedDescription
            )
        }

        quickTodoStore.commitTransferredTask(stage, now: now)
        return stage.item
    }
}

private enum ActiveTransferReconciliationError: LocalizedError {
    case notAcknowledged

    var errorDescription: String? {
        "Apple Reminders did not confirm the durable transfer operation."
    }
}
