import XCTest
import CoreData
@testable import TaskReminder

@MainActor
final class TransferOutboxTests: XCTestCase {
    func testStagePersistsQuickTodoReminderDeleteAndCalendarProjectionAtomically() async throws {
        let stack = try await makeStack()
        let store = makeStore(stack: stack)
        let sourceID = "transfer-atomic-source"
        let now = Date(timeIntervalSince1970: 5_000_000)

        let stage = try store.stageTransferredReminder(
            title: "Durable transfer",
            sourceReminderID: sourceID,
            now: now
        )

        XCTAssertTrue(stage.wasCreated)
        XCTAssertEqual(stage.deleteOperation?.kind, .transferredReminderDelete)
        XCTAssertEqual(stage.calendarOperation?.kind, .quickTodoCalendarProjection)
        XCTAssertEqual(try entityCount("QuickTodoEntity", in: stack), 1)
        XCTAssertEqual(try SyncOperationStore(context: stack.viewContext).count(), 2)
        XCTAssertEqual(store.transferredItem(sourceReminderID: sourceID)?.sourceReminderCleanupPending, true)

        let transfer = try XCTUnwrap(transferOperation(sourceID: sourceID, in: stack))
        guard case .transferredReminderDelete(let payload) = transfer.payload else {
            return XCTFail("Expected a durable Reminder deletion")
        }
        XCTAssertEqual(payload.reminderID, sourceID)
        let calendar = try XCTUnwrap(calendarOperation(itemID: stage.item.id, in: stack))
        guard case .quickTodoCalendarProjection(let calendarPayload) = calendar.payload else {
            return XCTFail("Expected a durable Calendar projection")
        }
        XCTAssertEqual(calendarPayload.quickTodoID, stage.item.id)
        XCTAssertEqual(calendarPayload.title, "Durable transfer")
    }

    func testFailedAtomicStageLeavesNeitherRowNorOperation() async throws {
        let stack = try await makeStack()
        let saves = TransferSaveController(failingCalls: [1])
        let store = makeStore(stack: stack, saveController: saves)

        XCTAssertThrowsError(try store.stageTransferredReminder(
            title: "Cannot persist",
            sourceReminderID: "transfer-stage-save-failure",
            now: Date()
        ))

        XCTAssertEqual(try entityCount("QuickTodoEntity", in: stack), 0)
        XCTAssertEqual(try SyncOperationStore(context: stack.viewContext).count(), 0)
    }

    func testShadowSuccessAcknowledgesExactTransferAndCleanupTogether() async throws {
        let stack = try await makeStack()
        let store = makeStore(stack: stack)
        let deleter = TransferReminderDeleterSpy()
        let service = TaskToQuickTodoTransferService(
            quickTodoStore: store,
            reminderDeleter: deleter,
            reminderModeProvider: { .shadow },
            activeReconciler: {}
        )
        let task = TaskItem(
            id: "transfer-shadow-success",
            title: "Move safely",
            reminderID: "transfer-shadow-reminder"
        )

        let item = try await service.move(task)

        XCTAssertNil(try transferOperation(sourceID: task.reminderID, in: stack))
        XCTAssertEqual(
            store.transferredItem(sourceReminderID: task.reminderID)?.sourceReminderCleanupPending,
            false
        )
        XCTAssertNotNil(try calendarOperation(itemID: item.id, in: stack))
        let deletedIDs = await deleter.deletedIDs
        XCTAssertEqual(deletedIDs, [task.reminderID])
    }

    func testShadowDeleteFailureRollsBackRowAndBothOperations() async throws {
        let stack = try await makeStack()
        let store = makeStore(stack: stack)
        let deleter = TransferReminderDeleterSpy(shouldFail: true)
        let service = TaskToQuickTodoTransferService(
            quickTodoStore: store,
            reminderDeleter: deleter,
            reminderModeProvider: { .shadow },
            activeReconciler: {}
        )
        let task = TaskItem(
            id: "transfer-shadow-failure",
            title: "Leave unchanged",
            reminderID: "transfer-shadow-failure-reminder"
        )

        do {
            _ = try await service.move(task)
            XCTFail("The transfer should fail when EventKit deletion fails")
        } catch let error as TaskToQuickTodoTransferError {
            guard case .couldNotRemoveAppleReminder = error else {
                return XCTFail("Expected an Apple Reminder deletion error")
            }
        }

        XCTAssertEqual(try entityCount("QuickTodoEntity", in: stack), 0)
        XCTAssertEqual(try SyncOperationStore(context: stack.viewContext).count(), 0)
    }

    func testRollbackSaveFailureLeavesRowAndOperationsRecoverable() async throws {
        let stack = try await makeStack()
        let saves = TransferSaveController(failingCalls: [2])
        let store = makeStore(stack: stack, saveController: saves)
        let deleter = TransferReminderDeleterSpy(shouldFail: true)
        let service = TaskToQuickTodoTransferService(
            quickTodoStore: store,
            reminderDeleter: deleter,
            reminderModeProvider: { .legacy },
            activeReconciler: {}
        )
        let task = TaskItem(
            id: "transfer-rollback-save-failure",
            title: "Recover after restart",
            reminderID: "transfer-rollback-save-failure-reminder"
        )

        do {
            _ = try await service.move(task)
            XCTFail("A rollback save failure must be reported")
        } catch let error as TaskToQuickTodoTransferError {
            guard case .couldNotRestoreAfterFailedRemoval = error else {
                return XCTFail("Expected the explicit rollback recovery error")
            }
        }

        XCTAssertEqual(try entityCount("QuickTodoEntity", in: stack), 1)
        XCTAssertEqual(try SyncOperationStore(context: stack.viewContext).count(), 2)
        XCTAssertNotNil(try transferOperation(sourceID: task.reminderID, in: stack))
        let recovered = try XCTUnwrap(store.transferredItem(sourceReminderID: task.reminderID))
        XCTAssertTrue(recovered.needsSourceReminderCleanup)
        XCTAssertNotNil(try calendarOperation(itemID: recovered.id, in: stack))
    }

    func testActiveTransferUsesOnlyReconcilerAndClearsCleanupOnExactAck() async throws {
        let stack = try await makeStack()
        let executor = ActiveTransferReminderServiceSpy()
        let forbiddenDirectDeleter = TransferReminderDeleterSpy()
        let reconciler = ExternalSyncReconciler(
            operationStoreProvider: {
                SyncOperationStore(context: stack.viewContext)
            },
            reminderService: executor,
            reminderDeleter: executor,
            reminderModeProvider: { .active },
            calendarModeProvider: { .shadow }
        )
        try await reconciler.prepareForLaunch()
        let store = makeStore(stack: stack)
        let service = TaskToQuickTodoTransferService(
            quickTodoStore: store,
            reminderDeleter: forbiddenDirectDeleter,
            reminderModeProvider: { .active },
            activeReconciler: {
                await reconciler.reconcileRemindersAndWait(forceBlockedRetry: true)
            }
        )
        let task = TaskItem(
            id: "transfer-active",
            title: "One executor",
            reminderID: "transfer-active-reminder"
        )

        _ = try await service.move(task)

        let executorDeletedIDs = await executor.deletedIDs
        let forbiddenDeletedIDs = await forbiddenDirectDeleter.deletedIDs
        XCTAssertEqual(executorDeletedIDs, [task.reminderID])
        XCTAssertTrue(forbiddenDeletedIDs.isEmpty)
        XCTAssertNil(try transferOperation(sourceID: task.reminderID, in: stack))
        XCTAssertEqual(
            store.transferredItem(sourceReminderID: task.reminderID)?.sourceReminderCleanupPending,
            false
        )
        XCTAssertTrue(store.pendingTransferredItems().isEmpty)
    }

    func testActiveTransferFailureRollsBackBeforeCalendarProjectionRuns() async throws {
        let stack = try await makeStack()
        let executor = ActiveTransferReminderServiceSpy(shouldFailDelete: true)
        let calendar = TransferCalendarExecutorSpy()
        let forbiddenDirectDeleter = TransferReminderDeleterSpy()
        let reconciler = ExternalSyncReconciler(
            operationStoreProvider: {
                SyncOperationStore(context: stack.viewContext)
            },
            reminderService: executor,
            reminderDeleter: executor,
            calendarService: calendar,
            reminderModeProvider: { .active },
            calendarModeProvider: { .active }
        )
        try await reconciler.prepareForLaunch()
        let store = makeStore(stack: stack)
        let service = TaskToQuickTodoTransferService(
            quickTodoStore: store,
            reminderDeleter: forbiddenDirectDeleter,
            reminderModeProvider: { .active },
            activeReconciler: {
                await reconciler.reconcileRemindersAndWait(forceBlockedRetry: true)
            }
        )
        let task = TaskItem(
            id: "transfer-active-failure",
            title: "Do not project",
            reminderID: "transfer-active-failure-reminder"
        )

        do {
            _ = try await service.move(task)
            XCTFail("The active transfer must fail without a Reminder acknowledgment")
        } catch let error as TaskToQuickTodoTransferError {
            guard case .couldNotRemoveAppleReminder = error else {
                return XCTFail("Expected an unacknowledged Reminder deletion")
            }
        }

        let projectionCallCount = await calendar.projectionCallCount()
        XCTAssertEqual(projectionCallCount, 0)
        XCTAssertEqual(try entityCount("QuickTodoEntity", in: stack), 0)
        XCTAssertEqual(try SyncOperationStore(context: stack.viewContext).count(), 0)
        let directDeletedIDs = await forbiddenDirectDeleter.deletedIDs
        XCTAssertTrue(directDeletedIDs.isEmpty)
    }

    func testCrashRecoveryGatesCalendarWhileReminderDeleteIsRetrying() async throws {
        let stack = try await makeStack()
        let store = makeStore(stack: stack)
        let sourceID = "transfer-crash-retry-reminder"
        let stage = try store.stageTransferredReminder(
            title: "Wait for Reminder",
            sourceReminderID: sourceID,
            now: Date(timeIntervalSince1970: 6_000_000)
        )
        let executor = ActiveTransferReminderServiceSpy(shouldFailDelete: true)
        let calendar = TransferCalendarExecutorSpy()
        let reconciler = ExternalSyncReconciler(
            operationStoreProvider: {
                SyncOperationStore(context: stack.viewContext)
            },
            reminderService: executor,
            reminderDeleter: executor,
            calendarService: calendar,
            reminderModeProvider: { .active },
            calendarModeProvider: { .active }
        )
        try await reconciler.prepareForLaunch()

        await reconciler.reconcileAndWait()

        let projectionCallCount = await calendar.projectionCallCount()
        XCTAssertEqual(projectionCallCount, 0)
        XCTAssertTrue(try XCTUnwrap(
            store.transferredItem(sourceReminderID: sourceID)
        ).needsSourceReminderCleanup)
        let transfer = try XCTUnwrap(transferOperation(sourceID: sourceID, in: stack))
        XCTAssertEqual(transfer.state, .pending)
        XCTAssertNotNil(transfer.nextAttemptAt)
        XCTAssertNotNil(try calendarOperation(itemID: stage.item.id, in: stack))
    }

    func testLegacyCalendarExecutorAlsoGatesPendingTransferProjection() async throws {
        let stack = try await makeStack()
        let calendar = TransferCalendarExecutorSpy()
        let store = QuickTodoStore(
            coreDataStack: stack,
            calendarMode: .legacy,
            calendarUpsert: { item, now in
                try await calendar.applyCalendarProjection(
                    QuickTodoCalendarProjectionSyncPayload(
                        quickTodoID: item.id,
                        title: item.title,
                        createdAt: item.createdAt,
                        completedAt: item.completedAt,
                        calendarEventID: item.calendarEventID,
                        stableIdentity: "taskreminder://small-todo/\(item.id.uuidString)"
                    ),
                    now: now
                )
            },
            calendarDelete: { _, _ in },
            completionRecorder: { _, _, _ in },
            operationRecorded: {},
            reminderOperationRecorded: {}
        )
        _ = try store.stageTransferredReminder(
            title: "Do not project early",
            sourceReminderID: "transfer-legacy-calendar-gate",
            now: Date(timeIntervalSince1970: 6_100_000)
        )
        store.reload()

        let status = await store.syncAllWithCalendarAndWait()

        let projectionCallCount = await calendar.projectionCallCount()
        XCTAssertEqual(projectionCallCount, 0)
        XCTAssertEqual(status, .syncing)
        XCTAssertEqual(try SyncOperationStore(context: stack.viewContext).count(), 2)
    }

    func testSuccessfulReminderRetryReleasesGatedCalendarProjection() async throws {
        let stack = try await makeStack()
        let store = makeStore(stack: stack)
        let sourceID = "transfer-retry-release-reminder"
        _ = try store.stageTransferredReminder(
            title: "Release Calendar after retry",
            sourceReminderID: sourceID,
            now: Date(timeIntervalSince1970: 8_000_000)
        )
        let executor = ActiveTransferReminderServiceSpy(shouldFailDelete: true)
        let calendar = TransferCalendarExecutorSpy()
        var clock = Date(timeIntervalSince1970: 8_000_000)
        let reconciler = ExternalSyncReconciler(
            operationStoreProvider: {
                SyncOperationStore(context: stack.viewContext)
            },
            reminderService: executor,
            reminderDeleter: executor,
            calendarService: calendar,
            nowProvider: { clock },
            jitterProvider: { 0 },
            reminderModeProvider: { .active },
            calendarModeProvider: { .active }
        )
        try await reconciler.prepareForLaunch()

        await reconciler.reconcileRemindersAndWait()
        let initialProjectionCallCount = await calendar.projectionCallCount()
        XCTAssertEqual(initialProjectionCallCount, 0)

        await executor.setShouldFailDelete(false)
        clock = clock.addingTimeInterval(6)
        await reconciler.reconcileRemindersAndWait()

        let projectionCallCount = await calendar.projectionCallCount()
        XCTAssertEqual(projectionCallCount, 1)
        XCTAssertFalse(try XCTUnwrap(
            store.transferredItem(sourceReminderID: sourceID)
        ).needsSourceReminderCleanup)
        XCTAssertEqual(try SyncOperationStore(context: stack.viewContext).count(), 0)
    }

    func testReminderSyncActiveRecoveryNeverUsesLegacyDeleter() async throws {
        let stack = try await makeStack()
        let store = makeStore(stack: stack)
        let sourceID = "transfer-engine-active-reminder"
        _ = try store.stageTransferredReminder(
            title: "Engine recovery",
            sourceReminderID: sourceID,
            now: Date(timeIntervalSince1970: 7_000_000)
        )
        let executor = ActiveTransferReminderServiceSpy()
        let forbiddenDirectDeleter = TransferReminderDeleterSpy()
        let reconciler = ExternalSyncReconciler(
            operationStoreProvider: {
                SyncOperationStore(context: stack.viewContext)
            },
            reminderService: executor,
            reminderDeleter: executor,
            reminderModeProvider: { .active },
            calendarModeProvider: { .shadow }
        )
        try await reconciler.prepareForLaunch()
        var calendarRecoveryCount = 0
        let engine = ReminderSyncEngine(
            reminderService: executor,
            reminderDeleter: forbiddenDirectDeleter,
            transferredQuickTodoLookup: {
                store.transferredItem(sourceReminderID: $0)
            },
            transferredQuickTodoProvider: { store.transferredItems() },
            pendingTransferredQuickTodoProvider: { store.pendingTransferredItems() },
            transferredQuickTodoCleanupCompleter: {
                try store.markTransferredReminderCleanupComplete($0)
            },
            transferredQuickTodoCalendarSync: { _, _ in
                calendarRecoveryCount += 1
            },
            transferredQuickTodoOperationEnsurer: { item, now in
                guard let reminderID = item.sourceReminderID else { return }
                _ = try store.stageTransferredReminder(
                    title: item.title,
                    sourceReminderID: reminderID,
                    now: now
                )
            },
            transferInFlightLookup: { _ in false },
            transferReservationBegin: { _ in true },
            transferReservationEnd: { _ in },
            persistenceContext: stack.viewContext,
            reminderSyncModeProvider: { .active },
            calendarSyncModeProvider: { .shadow },
            reconcilerProvider: { reconciler }
        )

        let outcome = await engine.recoverTransferredReminderIfNeeded(
            sourceReminderID: sourceID
        )

        XCTAssertEqual(outcome, .recovered)
        let executorDeletedIDs = await executor.deletedIDs
        let directDeletedIDs = await forbiddenDirectDeleter.deletedIDs
        XCTAssertEqual(executorDeletedIDs, [sourceID])
        XCTAssertTrue(directDeletedIDs.isEmpty)
        XCTAssertEqual(calendarRecoveryCount, 1)
        XCTAssertFalse(try XCTUnwrap(
            store.transferredItem(sourceReminderID: sourceID)
        ).needsSourceReminderCleanup)
    }

    func testReminderSyncLegacyCrashRecoveryUsesDurableExecutor() async throws {
        let stack = try await makeStack()
        let store = makeStore(stack: stack)
        let sourceID = "transfer-engine-legacy-reminder"
        _ = try store.stageTransferredReminder(
            title: "Legacy fallback recovery",
            sourceReminderID: sourceID,
            now: Date(timeIntervalSince1970: 7_100_000)
        )
        let executor = ActiveTransferReminderServiceSpy()
        let forbiddenDirectDeleter = TransferReminderDeleterSpy()
        let reconciler = ExternalSyncReconciler(
            operationStoreProvider: {
                SyncOperationStore(context: stack.viewContext)
            },
            reminderService: executor,
            reminderDeleter: executor,
            reminderModeProvider: { .legacy },
            calendarModeProvider: { .shadow }
        )
        try await reconciler.prepareForLaunch()
        let engine = ReminderSyncEngine(
            reminderService: executor,
            reminderDeleter: forbiddenDirectDeleter,
            transferredQuickTodoLookup: {
                store.transferredItem(sourceReminderID: $0)
            },
            transferredQuickTodoProvider: { store.transferredItems() },
            pendingTransferredQuickTodoProvider: { store.pendingTransferredItems() },
            transferredQuickTodoCleanupCompleter: {
                try store.markTransferredReminderCleanupComplete($0)
            },
            transferredQuickTodoCalendarSync: { _, _ in },
            transferredQuickTodoOperationEnsurer: { item, now in
                guard let reminderID = item.sourceReminderID else { return }
                _ = try store.stageTransferredReminder(
                    title: item.title,
                    sourceReminderID: reminderID,
                    now: now
                )
            },
            transferInFlightLookup: { _ in false },
            transferReservationBegin: { _ in true },
            transferReservationEnd: { _ in },
            persistenceContext: stack.viewContext,
            reminderSyncModeProvider: { .legacy },
            calendarSyncModeProvider: { .shadow },
            reconcilerProvider: { reconciler }
        )

        let outcome = await engine.recoverTransferredReminderIfNeeded(
            sourceReminderID: sourceID
        )

        XCTAssertEqual(outcome, .recovered)
        let executorDeletedIDs = await executor.deletedIDs
        let directDeletedIDs = await forbiddenDirectDeleter.deletedIDs
        XCTAssertEqual(executorDeletedIDs, [sourceID])
        XCTAssertTrue(directDeletedIDs.isEmpty)
    }

    private func makeStack() async throws -> CoreDataStack {
        let stack = CoreDataStack(configuration: .inMemory())
        try await stack.prepare()
        return stack
    }

    private func makeStore(
        stack: CoreDataStack,
        saveController: TransferSaveController? = nil
    ) -> QuickTodoStore {
        QuickTodoStore(
            coreDataStack: stack,
            calendarMode: .active,
            calendarUpsert: { _, _ in "unused-event" },
            calendarDelete: { _, _ in },
            completionRecorder: { _, _, _ in },
            contextSaver: saveController.map { controller in
                { context in try controller.save(context) }
            },
            operationRecorded: {},
            reminderOperationRecorded: {}
        )
    }

    private func transferOperation(
        sourceID: String,
        in stack: CoreDataStack
    ) throws -> SyncOperationRecord? {
        try SyncOperationStore(context: stack.viewContext).fetch(
            coalescingKey: SyncOperationKey.transferredReminderDelete(sourceID)
        )
    }

    private func calendarOperation(
        itemID: UUID,
        in stack: CoreDataStack
    ) throws -> SyncOperationRecord? {
        try SyncOperationStore(context: stack.viewContext).fetch(
            coalescingKey: SyncOperationKey.quickTodoCalendar(itemID)
        )
    }

    private func entityCount(_ name: String, in stack: CoreDataStack) throws -> Int {
        try stack.viewContext.count(
            for: NSFetchRequest<NSManagedObject>(entityName: name)
        )
    }
}

private enum TransferOutboxTestError: LocalizedError {
    case forcedSaveFailure
    case forcedReminderFailure

    var errorDescription: String? {
        switch self {
        case .forcedSaveFailure: return "Forced transfer save failure."
        case .forcedReminderFailure: return "Forced Reminder deletion failure."
        }
    }
}

private final class TransferSaveController {
    private let failingCalls: Set<Int>
    private var callCount = 0

    init(failingCalls: Set<Int>) {
        self.failingCalls = failingCalls
    }

    func save(_ context: NSManagedObjectContext) throws {
        callCount += 1
        if failingCalls.contains(callCount) {
            throw TransferOutboxTestError.forcedSaveFailure
        }
        try context.save()
    }
}

private actor TransferReminderDeleterSpy: ReminderDeleting {
    let shouldFail: Bool
    private(set) var deletedIDs: [String] = []

    init(shouldFail: Bool = false) {
        self.shouldFail = shouldFail
    }

    func deleteReminder(withID reminderID: String) async throws {
        deletedIDs.append(reminderID)
        if shouldFail { throw TransferOutboxTestError.forcedReminderFailure }
    }
}

private actor ActiveTransferReminderServiceSpy: ReminderServicing, ReminderStateApplying {
    private var shouldFailDelete: Bool
    private(set) var deletedIDs: [String] = []

    init(shouldFailDelete: Bool = false) {
        self.shouldFailDelete = shouldFailDelete
    }

    func setShouldFailDelete(_ shouldFail: Bool) {
        shouldFailDelete = shouldFail
    }

    func requestAccess() async throws -> Bool { true }
    func fetchIncompleteReminders() async throws -> [ReminderSnapshot] { [] }
    func fetchCompletedReminders(
        starting startDate: Date,
        ending endDate: Date
    ) async throws -> [ReminderSnapshot] { [] }
    func completeReminder(withID reminderID: String) async throws {}
    func updateReminderDueDate(withID reminderID: String, dueDate: Date?) async throws {}
    func deleteReminder(withID reminderID: String) async throws {
        deletedIDs.append(reminderID)
        if shouldFailDelete { throw TransferOutboxTestError.forcedReminderFailure }
    }
    nonisolated func startObserving(onChange: @escaping @Sendable () -> Void) {}
    nonisolated func stopObserving() {}
    func fetchReminder(withID reminderID: String) async throws -> ReminderSnapshot? { nil }
    func applyReminderState(_ payload: ReminderStateSyncPayload) async throws -> ReminderSnapshot {
        ReminderSnapshot(
            id: payload.reminderID,
            title: "",
            dueDate: nil,
            isCompleted: false,
            completionDate: nil,
            listIdentifier: nil,
            listName: nil
        )
    }
}

private actor TransferCalendarExecutorSpy: QuickTodoCalendarOperationServicing {
    private var projections = 0

    func applyCalendarProjection(
        _ payload: QuickTodoCalendarProjectionSyncPayload,
        now: Date
    ) async throws -> String {
        projections += 1
        return "transfer-calendar-event"
    }

    func applyCalendarDelete(
        _ payload: QuickTodoCalendarDeleteSyncPayload,
        now: Date
    ) async throws {}

    func observeCalendarEvent(
        eventID: String?,
        stableIdentity: String,
        now: Date
    ) async throws -> QuickTodoCalendarEventSnapshot? {
        nil
    }

    func projectionCallCount() -> Int { projections }
}
