import CoreData
import Foundation
import XCTest
@testable import TaskReminder

@MainActor
final class ExternalSyncReconcilerTests: XCTestCase {
    func testRecurringChangesReplayIndependentlyWithoutReplacingSeriesLink() async throws {
        let stack = try await makeStack()
        let store = LongTermStore(coreDataStack: stack)
        let outbox = SyncOperationStore(context: stack.viewContext)
        let first = reconciliationNow.addingTimeInterval(3600)
        let second = first.addingTimeInterval(7 * 86400)
        let series = ScheduleEvent(title: "Class", startDate: first,
            endDate: first.addingTimeInterval(3600), recurrence: .weekly)
        XCTAssertTrue(store.saveScheduleEvent(series))
        XCTAssertTrue(store.deleteScheduleEvent(id: series.id, scope: .thisEvent, occurrenceStartDate: first))
        var edited = series
        edited.title = "Second class"
        edited.startDate = second.addingTimeInterval(3600)
        edited.endDate = second.addingTimeInterval(7200)
        XCTAssertTrue(store.saveScheduleEvent(edited, scope: .thisEvent, occurrenceStartDate: second))
        XCTAssertEqual(try outbox.scheduleOperations(for: series.id).count, 3)

        let reminders = ReconcilerReminderService()
        let calendar = RecurringCalendarFixture()
        let later = Date().addingTimeInterval(30)
        let reconciler = ExternalSyncReconciler(
            operationStoreProvider: { outbox }, reminderService: reminders, reminderDeleter: reminders,
            calendarService: calendar, nowProvider: { later }, longTermCalendarModeProvider: { .active }
        )
        defer { reconciler.stop() }
        await reconciler.reconcileCalendarAndWait()

        let reads = await calendar.observed
        let writes = await calendar.written
        XCTAssertEqual(writes.first, .series)
        XCTAssertTrue(writes.contains(.deleted(first)))
        XCTAssertTrue(writes.contains(.edited(second)))
        XCTAssertTrue(reads.contains(RecurringCalendarFixture.Read(occurrence: first, projectedStart: nil)))
        XCTAssertTrue(reads.contains(RecurringCalendarFixture.Read(occurrence: second, projectedStart: edited.startDate)))
        XCTAssertTrue(try outbox.scheduleOperations(for: series.id).isEmpty)
        try store.reload()
        XCTAssertEqual(store.scheduleEvents.first?.calendarEventID, "series-event")
        XCTAssertEqual(store.scheduleExceptions.count, 2)
    }

    func testActiveCalendarProjectionPersistsEventIDAndAcknowledgesOperation() async throws {
        let stack = try await makeStack()
        let store = SyncOperationStore(context: stack.viewContext)
        let reminderService = ReconcilerReminderService()
        let calendarService = ReconcilerCalendarService(projectionEventIDs: ["calendar-event-1"])
        let todoID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_800_000_000)
        insertQuickTodo(id: todoID, title: "Project me", createdAt: createdAt, into: stack.viewContext)
        let payload = QuickTodoCalendarProjectionSyncPayload(
            quickTodoID: todoID,
            title: "Project me",
            createdAt: createdAt,
            completedAt: nil,
            calendarEventID: nil,
            stableIdentity: "taskreminder://small-todo/\(todoID.uuidString)"
        )
        let operation = try store.enqueue(
            coalescingKey: SyncOperationKey.quickTodoCalendar(todoID),
            targetID: todoID.uuidString,
            payload: .quickTodoCalendarProjection(payload),
            now: createdAt
        )
        try stack.saveContextThrowing()

        let reconciler = makeReconciler(
            stack: stack,
            service: reminderService,
            mode: ReconcilerModeBox(.shadow),
            calendarService: calendarService,
            calendarMode: ReconcilerModeBox(.active)
        )
        defer { reconciler.stop() }
        await reconciler.reconcileAndWait()

        let calls = await calendarService.projectionCalls()
        XCTAssertEqual(calls, [.init(payload: payload, now: reconciliationNow)])
        XCTAssertEqual(try calendarEventID(for: todoID, in: stack.viewContext), "calendar-event-1")
        XCTAssertNil(try store.fetch(id: operation.id))
    }

    func testActiveCalendarDeleteExecutesAndAcknowledgesOperation() async throws {
        let stack = try await makeStack()
        let store = SyncOperationStore(context: stack.viewContext)
        let reminderService = ReconcilerReminderService()
        let calendarService = ReconcilerCalendarService()
        let todoID = UUID()
        let payload = QuickTodoCalendarDeleteSyncPayload(
            quickTodoID: todoID,
            calendarEventID: "calendar-event-delete",
            stableIdentity: "taskreminder://small-todo/\(todoID.uuidString)"
        )
        let operation = try store.enqueue(
            coalescingKey: SyncOperationKey.quickTodoCalendar(todoID),
            targetID: todoID.uuidString,
            payload: .quickTodoCalendarDelete(payload)
        )
        try stack.saveContextThrowing()

        let reconciler = makeReconciler(
            stack: stack,
            service: reminderService,
            mode: ReconcilerModeBox(.shadow),
            calendarService: calendarService,
            calendarMode: ReconcilerModeBox(.active)
        )
        defer { reconciler.stop() }
        await reconciler.reconcileAndWait()

        let calls = await calendarService.deleteCalls()
        XCTAssertEqual(calls, [.init(payload: payload, now: reconciliationNow)])
        XCTAssertNil(try store.fetch(id: operation.id))
    }

    func testActiveCalendarDeleteRetriesWhenReadbackStillFindsEvent() async throws {
        let stack = try await makeStack()
        let store = SyncOperationStore(context: stack.viewContext)
        let reminderService = ReconcilerReminderService()
        let todoID = UUID()
        let stableIdentity = "taskreminder://small-todo/\(todoID.uuidString)"
        let oldDate = Calendar.current.date(
            byAdding: .year,
            value: -8,
            to: reconciliationNow
        )!
        let observed = QuickTodoCalendarEventSnapshot(
            eventID: "actual-old-event",
            title: "Old todo",
            startDate: oldDate,
            endDate: oldDate.addingTimeInterval(24 * 60 * 60),
            isAllDay: true,
            notes: "ID: \(todoID.uuidString)",
            stableIdentity: stableIdentity
        )
        let calendarService = ReconcilerCalendarService(
            observedEvent: observed,
            deleteRemovesObservedEvent: false
        )
        let payload = QuickTodoCalendarDeleteSyncPayload(
            quickTodoID: todoID,
            calendarEventID: "stale-event-id",
            stableIdentity: stableIdentity
        )
        let operation = try store.enqueue(
            coalescingKey: SyncOperationKey.quickTodoCalendar(todoID),
            targetID: todoID.uuidString,
            payload: .quickTodoCalendarDelete(payload)
        )
        try stack.saveContextThrowing()

        let reconciler = makeReconciler(
            stack: stack,
            service: reminderService,
            calendarService: calendarService,
            calendarMode: ReconcilerModeBox(.active)
        )
        defer { reconciler.stop() }
        await reconciler.reconcileCalendarAndWait()

        let pending = try XCTUnwrap(store.fetch(id: operation.id))
        XCTAssertEqual(pending.state, .pending)
        XCTAssertEqual(pending.attemptCount, 1)
        XCTAssertNotNil(pending.nextAttemptAt)
        XCTAssertEqual(
            pending.lastError,
            "Apple Calendar still contains the event after deletion."
        )
    }

    func testActiveCalendarDeleteFindsOldEventByStableIdentityWhenIdentifierIsStale() async throws {
        let stack = try await makeStack()
        let store = SyncOperationStore(context: stack.viewContext)
        let reminderService = ReconcilerReminderService()
        let todoID = UUID()
        let stableIdentity = "taskreminder://small-todo/\(todoID.uuidString)"
        let oldDate = Calendar.current.date(
            byAdding: .year,
            value: -8,
            to: reconciliationNow
        )!
        let calendarService = ReconcilerCalendarService(
            observedEvent: QuickTodoCalendarEventSnapshot(
                eventID: "actual-old-event",
                title: "Old todo",
                startDate: oldDate,
                endDate: oldDate.addingTimeInterval(24 * 60 * 60),
                isAllDay: true,
                notes: "ID: \(todoID.uuidString)",
                stableIdentity: stableIdentity
            ),
            deleteRemovesObservedEvent: true
        )
        let payload = QuickTodoCalendarDeleteSyncPayload(
            quickTodoID: todoID,
            calendarEventID: "stale-event-id",
            stableIdentity: stableIdentity
        )
        let operation = try store.enqueue(
            coalescingKey: SyncOperationKey.quickTodoCalendar(todoID),
            targetID: todoID.uuidString,
            payload: .quickTodoCalendarDelete(payload)
        )
        try stack.saveContextThrowing()

        let reconciler = makeReconciler(
            stack: stack,
            service: reminderService,
            calendarService: calendarService,
            calendarMode: ReconcilerModeBox(.active)
        )
        defer { reconciler.stop() }
        await reconciler.reconcileCalendarAndWait()

        XCTAssertNil(try store.fetch(id: operation.id))
        let deletePayloads = await calendarService.deleteCalls().map(\.payload)
        let observedIdentities = await calendarService.observedStableIdentities()
        XCTAssertEqual(deletePayloads, [payload])
        XCTAssertEqual(observedIdentities, [stableIdentity])
    }

    func testCalendarPermissionDenialDoesNotBlockReminderDomain() async throws {
        let stack = try await makeStack()
        let store = SyncOperationStore(context: stack.viewContext)
        let reminderService = ReconcilerReminderService()
        let calendarService = ReconcilerCalendarService(permissionDenied: true)
        let reminderPayload = ReminderStateSyncPayload(
            reminderID: "domain-isolation",
            dueDate: .clear
        )
        let reminderOperation = try store.enqueue(
            coalescingKey: SyncOperationKey.reminderState(reminderPayload.reminderID),
            targetID: reminderPayload.reminderID,
            payload: .reminderState(reminderPayload)
        )
        let todoID = UUID()
        let calendarPayload = QuickTodoCalendarProjectionSyncPayload(
            quickTodoID: todoID,
            title: "Calendar denied",
            createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            completedAt: nil,
            calendarEventID: nil,
            stableIdentity: "taskreminder://small-todo/\(todoID.uuidString)"
        )
        let calendarOperation = try store.enqueue(
            coalescingKey: SyncOperationKey.quickTodoCalendar(todoID),
            targetID: todoID.uuidString,
            payload: .quickTodoCalendarProjection(calendarPayload)
        )
        try stack.saveContextThrowing()

        let reconciler = makeReconciler(
            stack: stack,
            service: reminderService,
            mode: ReconcilerModeBox(.active),
            calendarService: calendarService,
            calendarMode: ReconcilerModeBox(.active)
        )
        defer { reconciler.stop() }
        await reconciler.reconcileAndWait()

        let appliedReminders = await reminderService.appliedPayloads()
        let calendarCalls = await calendarService.projectionCalls()
        XCTAssertEqual(appliedReminders, [reminderPayload])
        XCTAssertNil(try store.fetch(id: reminderOperation.id))
        XCTAssertEqual(calendarCalls, [.init(payload: calendarPayload, now: reconciliationNow)])
        let blockedCalendar = try XCTUnwrap(store.fetch(id: calendarOperation.id))
        XCTAssertEqual(blockedCalendar.state, .blocked)
        XCTAssertNil(blockedCalendar.nextAttemptAt)
        XCTAssertEqual(reconciler.blockedOperationCount, 1)
    }

    func testCalendarProjectionStaleGenerationCannotAckOrPersistOldEventID() async throws {
        let stack = try await makeStack()
        let store = SyncOperationStore(context: stack.viewContext)
        let reminderService = ReconcilerReminderService()
        let calendarService = ReconcilerCalendarService(
            projectionEventIDs: ["stale-event", "latest-event"]
        )
        let todoID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_800_000_000)
        insertQuickTodo(id: todoID, title: "First", createdAt: createdAt, into: stack.viewContext)
        let firstPayload = QuickTodoCalendarProjectionSyncPayload(
            quickTodoID: todoID,
            title: "First",
            createdAt: createdAt,
            completedAt: nil,
            calendarEventID: nil,
            stableIdentity: "taskreminder://small-todo/\(todoID.uuidString)"
        )
        let first = try store.enqueue(
            coalescingKey: SyncOperationKey.quickTodoCalendar(todoID),
            targetID: todoID.uuidString,
            payload: .quickTodoCalendarProjection(firstPayload)
        )
        try stack.saveContextThrowing()
        await calendarService.pauseProjection(callNumber: 1)
        await calendarService.pauseProjection(callNumber: 2)

        let reconciler = makeReconciler(
            stack: stack,
            service: reminderService,
            mode: ReconcilerModeBox(.shadow),
            calendarService: calendarService,
            calendarMode: ReconcilerModeBox(.active)
        )
        defer { reconciler.stop() }
        let firstPass = Task { @MainActor in
            await reconciler.reconcileAndWait()
        }
        await calendarService.waitForProjection(callNumber: 1)

        let latestPayload = QuickTodoCalendarProjectionSyncPayload(
            quickTodoID: todoID,
            title: "Latest",
            createdAt: createdAt,
            completedAt: createdAt.addingTimeInterval(60),
            calendarEventID: nil,
            stableIdentity: firstPayload.stableIdentity
        )
        let latest = try store.enqueue(
            coalescingKey: first.coalescingKey,
            targetID: first.targetID,
            payload: .quickTodoCalendarProjection(latestPayload)
        )
        try stack.saveContextThrowing()
        await calendarService.resumeProjection(callNumber: 1)
        await calendarService.waitForProjection(callNumber: 2)

        // Generation 1 has finished externally, but its stale acknowledgement must neither
        // delete generation 2 nor persist the old EventKit identifier into the local row.
        XCTAssertEqual(try store.fetch(id: first.id)?.generation, latest.generation)
        XCTAssertNil(try calendarEventID(for: todoID, in: stack.viewContext))

        // The reconciler notices the generation mismatch and immediately runs the latest
        // desired projection in a trailing pass.
        await calendarService.resumeProjection(callNumber: 2)
        await firstPass.value

        let calls = await calendarService.projectionCalls()
        XCTAssertEqual(calls.map(\.payload), [firstPayload, latestPayload])
        XCTAssertEqual(try calendarEventID(for: todoID, in: stack.viewContext), "latest-event")
        XCTAssertNil(try store.fetch(id: first.id))
    }

    func testActiveReminderOperationAppliesVerifiesAndAcknowledges() async throws {
        let stack = try await makeStack()
        let store = SyncOperationStore(context: stack.viewContext)
        let service = ReconcilerReminderService()
        let dueDate = Date(timeIntervalSince1970: 1_800_000_000)
        let payload = ReminderStateSyncPayload(
            reminderID: "active-apply",
            dueDate: .set(dueDate),
            completion: .set(isCompleted: true, completionDate: dueDate)
        )
        _ = try store.enqueue(
            coalescingKey: SyncOperationKey.reminderState(payload.reminderID),
            targetID: payload.reminderID,
            payload: .reminderState(payload),
            now: dueDate
        )
        try stack.saveContextThrowing()

        let reconciler = makeReconciler(stack: stack, service: service)
        defer { reconciler.stop() }
        await reconciler.reconcileAndWait()

        let appliedPayloads = await service.appliedPayloads()
        XCTAssertEqual(appliedPayloads, [payload])
        XCTAssertEqual(try store.count(), 0)
        XCTAssertEqual(reconciler.pendingOperationCount, 0)
        let fetched = try await service.fetchReminder(withID: payload.reminderID)
        let saved = try XCTUnwrap(fetched)
        XCTAssertEqual(saved.dueDate, dueDate)
        XCTAssertTrue(saved.isCompleted)
    }

    func testRapidEditDuringInFlightPreservesAndAppliesNewestGeneration() async throws {
        let stack = try await makeStack()
        let store = SyncOperationStore(context: stack.viewContext)
        let service = ReconcilerReminderService()
        let firstDate = Date(timeIntervalSince1970: 1_800_000_000)
        let latestDate = firstDate.addingTimeInterval(86_400)
        let firstPayload = ReminderStateSyncPayload(
            reminderID: "rapid-edit",
            dueDate: .set(firstDate)
        )
        let first = try store.enqueue(
            coalescingKey: SyncOperationKey.reminderState(firstPayload.reminderID),
            targetID: firstPayload.reminderID,
            payload: .reminderState(firstPayload),
            now: firstDate
        )
        try stack.saveContextThrowing()
        await service.pauseApply(callNumber: 1)

        let reconciler = makeReconciler(stack: stack, service: service)
        defer { reconciler.stop() }
        let reconciliation = Task { @MainActor in
            await reconciler.reconcileAndWait()
        }
        await service.waitForApply(callNumber: 1)

        let latestPayload = ReminderStateSyncPayload(
            reminderID: firstPayload.reminderID,
            dueDate: .set(latestDate),
            completion: .set(isCompleted: true, completionDate: latestDate)
        )
        let latest = try store.enqueue(
            coalescingKey: first.coalescingKey,
            targetID: first.targetID,
            payload: .reminderState(latestPayload),
            now: latestDate
        )
        try stack.saveContextThrowing()

        XCTAssertEqual(latest.id, first.id)
        XCTAssertEqual(latest.generation, first.generation + 1)
        XCTAssertEqual(latest.state, .pending)
        XCTAssertEqual(try store.fetch(id: first.id)?.generation, latest.generation)

        await service.resumeApply(callNumber: 1)
        await reconciliation.value

        // The generation-1 acknowledgement must not delete generation 2. The immediate
        // trailing pass then applies and acknowledges the newest absolute desired state.
        let appliedPayloads = await service.appliedPayloads()
        XCTAssertEqual(appliedPayloads, [firstPayload, latestPayload])
        XCTAssertNil(try store.fetch(id: first.id))
        let fetched = try await service.fetchReminder(withID: firstPayload.reminderID)
        let saved = try XCTUnwrap(fetched)
        XCTAssertEqual(saved.dueDate, latestDate)
        XCTAssertTrue(saved.isCompleted)
    }

    func testPrepareRecoversInFlightOperationAndReplaysIt() async throws {
        let stack = try await makeStack()
        let store = SyncOperationStore(context: stack.viewContext)
        let service = ReconcilerReminderService()
        let payload = ReminderStateSyncPayload(
            reminderID: "crash-recovery",
            dueDate: .clear
        )
        let operation = try store.enqueue(
            coalescingKey: SyncOperationKey.reminderState(payload.reminderID),
            targetID: payload.reminderID,
            payload: .reminderState(payload)
        )
        _ = try XCTUnwrap(
            store.markInFlight(
                id: operation.id,
                expectedGeneration: operation.generation
            )
        )
        try stack.saveContextThrowing()

        let mode = ReconcilerModeBox(.shadow)
        let reconciler = makeReconciler(stack: stack, service: service, mode: mode)
        defer { reconciler.stop() }
        try await reconciler.prepareForLaunch()

        let recovered = try XCTUnwrap(store.fetch(id: operation.id))
        XCTAssertEqual(recovered.state, .pending)
        XCTAssertNil(recovered.inFlightAt)
        XCTAssertEqual(reconciler.pendingOperationCount, 1)

        mode.value = .active
        await reconciler.reconcileAndWait()

        let appliedPayloads = await service.appliedPayloads()
        XCTAssertEqual(appliedPayloads, [payload])
        XCTAssertNil(try store.fetch(id: operation.id))
    }

    func testStopThenPrepareWaitsForOldEventKitCallBeforeRecoveringInFlight() async throws {
        let stack = try await makeStack()
        let store = SyncOperationStore(context: stack.viewContext)
        let service = ReconcilerReminderService()
        let payload = ReminderStateSyncPayload(
            reminderID: "sleep-wake-quiescence",
            dueDate: .clear
        )
        let operation = try store.enqueue(
            coalescingKey: SyncOperationKey.reminderState(payload.reminderID),
            targetID: payload.reminderID,
            payload: .reminderState(payload)
        )
        try stack.saveContextThrowing()
        await service.pauseApply(callNumber: 1)

        let reconciler = makeReconciler(stack: stack, service: service)
        let firstPass = Task { @MainActor in await reconciler.reconcileAndWait() }
        await service.waitForApply(callNumber: 1)
        reconciler.stop()

        let completion = PreparationCompletionBox()
        let preparation = Task { @MainActor in
            try await reconciler.prepareForLaunch()
            completion.finished = true
        }
        await Task.yield()
        XCTAssertFalse(completion.finished)

        await service.resumeApply(callNumber: 1)
        await firstPass.value
        try await preparation.value

        let recovered = try XCTUnwrap(store.fetch(id: operation.id))
        XCTAssertEqual(recovered.state, .pending)
        XCTAssertNil(recovered.inFlightAt)

        await reconciler.reconcileRemindersAndWait()
        let maximumConcurrent = await service.maximumConcurrentApplyCount()
        let appliedPayloads = await service.appliedPayloads()
        XCTAssertEqual(maximumConcurrent, 1)
        XCTAssertEqual(appliedPayloads, [payload, payload])
        XCTAssertNil(try store.fetch(id: operation.id))
        reconciler.stop()
    }

    func testAutomaticStartDrainsFreshPendingOperationWithoutRetryDate() async throws {
        let stack = try await makeStack()
        let store = SyncOperationStore(context: stack.viewContext)
        let service = ReconcilerReminderService()
        let payload = ReminderStateSyncPayload(
            reminderID: "automatic-fresh-pending",
            dueDate: .clear
        )
        let operation = try store.enqueue(
            coalescingKey: SyncOperationKey.reminderState(payload.reminderID),
            targetID: payload.reminderID,
            payload: .reminderState(payload)
        )
        try stack.saveContextThrowing()

        let reconciler = makeReconciler(stack: stack, service: service)
        try await reconciler.prepareForLaunch()
        reconciler.startAutomaticReconciliation()
        await reconciler.reconcileRemindersAndWait()

        let appliedPayloads = await service.appliedPayloads()
        XCTAssertEqual(appliedPayloads, [payload])
        XCTAssertNil(try store.fetch(id: operation.id))
        reconciler.stop()
    }

    func testStoppedRetryTimerCallbackCannotRestartReconciliation() async throws {
        let stack = try await makeStack()
        let store = SyncOperationStore(context: stack.viewContext)
        let service = ReconcilerReminderService()
        let payload = ReminderStateSyncPayload(
            reminderID: "stale-timer",
            dueDate: .clear
        )
        let operation = try store.enqueue(
            coalescingKey: SyncOperationKey.reminderState(payload.reminderID),
            targetID: payload.reminderID,
            payload: .reminderState(payload)
        )
        _ = try store.markRetry(
            id: operation.id,
            generation: operation.generation,
            error: "later",
            nextAttemptAt: reconciliationNow.addingTimeInterval(100),
            now: reconciliationNow
        )
        try stack.saveContextThrowing()
        let actionBox = RetryActionBox()
        let reconciler = makeReconciler(
            stack: stack,
            service: service,
            retryTimerFactory: { _, action in
                actionBox.action = action
                return Timer(timeInterval: 10_000, repeats: false) { _ in }
            }
        )

        try await reconciler.prepareForLaunch()
        reconciler.startAutomaticReconciliation()
        let staleAction = try XCTUnwrap(actionBox.action)
        reconciler.stop()
        staleAction()
        await Task.yield()

        let appliedPayloads = await service.appliedPayloads()
        XCTAssertEqual(appliedPayloads, [])
        XCTAssertNotNil(try store.fetch(id: operation.id))
    }

    func testPendingOverlayHonorsDueDateClearSetAndCompletion() async throws {
        let stack = try await makeStack()
        let store = SyncOperationStore(context: stack.viewContext)
        let service = ReconcilerReminderService()
        let reminderID = "pending-overlay"
        let staleDate = Date(timeIntervalSince1970: 1_800_000_000)
        let desiredDate = staleDate.addingTimeInterval(86_400)
        let staleSnapshot = ReminderSnapshot(
            id: reminderID,
            title: "Pending reminder",
            dueDate: staleDate,
            isCompleted: false,
            completionDate: nil,
            listIdentifier: "list",
            listName: "Inbox"
        )
        _ = try store.enqueue(
            coalescingKey: SyncOperationKey.reminderState(reminderID),
            targetID: reminderID,
            payload: .reminderState(
                ReminderStateSyncPayload(
                    reminderID: reminderID,
                    dueDate: .clear,
                    completion: .set(isCompleted: true, completionDate: staleDate)
                )
            )
        )
        try stack.saveContextThrowing()

        let reconciler = makeReconciler(
            stack: stack,
            service: service,
            mode: ReconcilerModeBox(.shadow)
        )
        defer { reconciler.stop() }
        let cleared = reconciler.overlayPendingState(on: staleSnapshot)
        XCTAssertNil(cleared.dueDate)
        XCTAssertTrue(cleared.isCompleted)

        _ = try store.enqueue(
            coalescingKey: SyncOperationKey.reminderState(reminderID),
            targetID: reminderID,
            payload: .reminderState(
                ReminderStateSyncPayload(
                    reminderID: reminderID,
                    dueDate: .set(desiredDate),
                    completion: .set(isCompleted: false, completionDate: nil)
                )
            )
        )
        try stack.saveContextThrowing()

        let replaced = reconciler.overlayPendingState(on: staleSnapshot)
        XCTAssertEqual(replaced.dueDate, desiredDate)
        XCTAssertFalse(replaced.isCompleted)
    }

    func testDeniedPermissionBlocksUntilExplicitManualRetry() async throws {
        let stack = try await makeStack()
        let store = SyncOperationStore(context: stack.viewContext)
        let service = ReconcilerReminderService(accessGranted: false)
        let payload = ReminderStateSyncPayload(
            reminderID: "permission-retry",
            dueDate: .clear
        )
        let operation = try store.enqueue(
            coalescingKey: SyncOperationKey.reminderState(payload.reminderID),
            targetID: payload.reminderID,
            payload: .reminderState(payload)
        )
        try stack.saveContextThrowing()

        let reconciler = makeReconciler(stack: stack, service: service)
        defer { reconciler.stop() }
        await reconciler.reconcileAndWait()

        let blocked = try XCTUnwrap(store.fetch(id: operation.id))
        XCTAssertEqual(blocked.state, .blocked)
        XCTAssertNil(blocked.nextAttemptAt)
        XCTAssertEqual(reconciler.blockedOperationCount, 1)
        let blockedAccessRequestCount = await service.accessRequestCount()
        let blockedAppliedPayloads = await service.appliedPayloads()
        XCTAssertEqual(blockedAccessRequestCount, 1)
        XCTAssertEqual(blockedAppliedPayloads, [])

        await service.setAccessGranted(true)
        await reconciler.reconcileAndWait(forceBlockedRetry: true)

        let resumedAccessRequestCount = await service.accessRequestCount()
        let resumedAppliedPayloads = await service.appliedPayloads()
        XCTAssertEqual(resumedAccessRequestCount, 2)
        XCTAssertEqual(resumedAppliedPayloads, [payload])
        XCTAssertNil(try store.fetch(id: operation.id))
        XCTAssertEqual(reconciler.blockedOperationCount, 0)
    }

    private func makeStack() async throws -> CoreDataStack {
        let stack = CoreDataStack(configuration: .inMemory())
        try await stack.prepare()
        return stack
    }

    private func makeReconciler(
        stack: CoreDataStack,
        service: ReconcilerReminderService,
        mode: ReconcilerModeBox = ReconcilerModeBox(.active),
        calendarService: ReconcilerCalendarService = ReconcilerCalendarService(),
        calendarMode: ReconcilerModeBox = ReconcilerModeBox(.legacy),
        retryTimerFactory: @escaping ExternalSyncReconciler.RetryTimerFactory = {
            fireDate, action in
            Timer(fire: fireDate, interval: 0, repeats: false) { _ in
                Task { @MainActor in action() }
            }
        }
    ) -> ExternalSyncReconciler {
        let fixedNow = reconciliationNow
        return ExternalSyncReconciler(
            operationStoreProvider: {
                SyncOperationStore(context: stack.viewContext)
            },
            reminderService: service,
            reminderDeleter: service,
            calendarService: calendarService,
            nowProvider: { fixedNow },
            jitterProvider: { 0 },
            reminderModeProvider: { mode.value },
            calendarModeProvider: { calendarMode.value },
            completionRecognizer: { _, _ in false },
            retryTimerFactory: retryTimerFactory
        )
    }

    private var reconciliationNow: Date {
        Date(timeIntervalSince1970: 1_900_000_000)
    }

    private func insertQuickTodo(
        id: UUID,
        title: String,
        createdAt: Date,
        into context: NSManagedObjectContext
    ) {
        let entity = NSEntityDescription.insertNewObject(
            forEntityName: "QuickTodoEntity",
            into: context
        )
        entity.setValue(id, forKey: "id")
        entity.setValue(title, forKey: "title")
        entity.setValue(createdAt, forKey: "createdAt")
    }

    private func calendarEventID(
        for todoID: UUID,
        in context: NSManagedObjectContext
    ) throws -> String? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "QuickTodoEntity")
        request.predicate = NSPredicate(format: "id == %@", todoID as CVarArg)
        request.fetchLimit = 1
        return try context.fetch(request).first?.value(forKey: "calendarEventID") as? String
    }
}

private actor RecurringCalendarFixture: QuickTodoCalendarOperationServicing, ScheduleCalendarServicing {
    enum Write: Equatable {
        case series
        case edited(Date)
        case deleted(Date)
    }
    struct Read: Equatable {
        let occurrence: Date?
        let projectedStart: Date?
    }

    private var base: ScheduleEvent?
    private var overrides: [Date: ScheduleEvent] = [:]
    private(set) var written: [Write] = []
    private(set) var observed: [Read] = []

    func applyScheduleProjection(_ payload: ScheduleEventProjectionSyncPayload, now: Date) async throws -> String {
        if let occurrence = payload.occurrenceStartDate {
            written.append(.edited(occurrence))
            overrides[occurrence] = payload.event
            return "detached-event"
        }
        written.append(.series)
        base = payload.event
        return "series-event"
    }

    func applyScheduleDelete(_ payload: ScheduleEventDeleteSyncPayload, now: Date) async throws {
        if let occurrence = payload.occurrenceStartDate {
            written.append(.deleted(occurrence))
            overrides.removeValue(forKey: occurrence)
        } else {
            base = nil
        }
    }

    func observeScheduleEvent(eventID: String?, stableIdentity: String, occurrence: Date?,
                              projectedStart: Date?, now: Date) async throws -> CalendarEventSnapshot? {
        observed.append(Read(occurrence: occurrence, projectedStart: projectedStart))
        guard let event = occurrence.map({ overrides[$0] }) ?? base else { return nil }
        return CalendarEventSnapshot(eventID: eventID ?? "series-event", calendarID: "managed",
            calendarTitle: "Schedule", calendarColorHex: "#123456", title: event.title, location: nil, notes: nil,
            startDate: event.startDate, endDate: event.endDate, isAllDay: event.isAllDay, isFree: false,
            isOwnedSchedule: true, isOwnedAnchor: false, stableIdentity: stableIdentity)
    }

    func applyCalendarProjection(_ payload: QuickTodoCalendarProjectionSyncPayload, now: Date) async throws -> String {
        throw QuickTodoCalendarSyncError.noWritableCalendar
    }
    func applyCalendarDelete(_ payload: QuickTodoCalendarDeleteSyncPayload, now: Date) async throws {}
    func observeCalendarEvent(eventID: String?, stableIdentity: String,
                              now: Date) async throws -> QuickTodoCalendarEventSnapshot? { nil }
}

private final class ReconcilerModeBox {
    var value: ExternalSyncExecutionMode

    init(_ value: ExternalSyncExecutionMode) {
        self.value = value
    }
}

@MainActor
private final class PreparationCompletionBox {
    var finished = false
}

@MainActor
private final class RetryActionBox {
    var action: (@MainActor () -> Void)?
}

private actor ReconcilerReminderService: ReminderServicing, ReminderStateApplying {
    private var accessGranted: Bool
    private var accessRequests = 0
    private var reminders: [String: ReminderSnapshot] = [:]
    private var payloads: [ReminderStateSyncPayload] = []
    private var applyCalls = 0
    private var activeApplyCalls = 0
    private var maximumActiveApplyCalls = 0
    private var pausedApplyCalls: Set<Int> = []
    private var applyReleases: [Int: CheckedContinuation<Void, Never>] = [:]
    private var applyStartWaiters: [Int: [CheckedContinuation<Void, Never>]] = [:]

    init(accessGranted: Bool = true) {
        self.accessGranted = accessGranted
    }

    func requestAccess() async throws -> Bool {
        accessRequests += 1
        return accessGranted
    }

    func fetchIncompleteReminders() async throws -> [ReminderSnapshot] {
        reminders.values.filter { !$0.isCompleted }
    }

    func fetchCompletedReminders(
        starting startDate: Date,
        ending endDate: Date
    ) async throws -> [ReminderSnapshot] {
        reminders.values.filter { $0.isCompleted }
    }

    func fetchReminder(withID reminderID: String) async throws -> ReminderSnapshot? {
        reminders[reminderID]
    }

    func applyReminderState(_ payload: ReminderStateSyncPayload) async throws -> ReminderSnapshot {
        applyCalls += 1
        activeApplyCalls += 1
        maximumActiveApplyCalls = max(maximumActiveApplyCalls, activeApplyCalls)
        defer { activeApplyCalls -= 1 }
        let callNumber = applyCalls
        payloads.append(payload)
        applyStartWaiters.removeValue(forKey: callNumber)?.forEach { $0.resume() }
        if pausedApplyCalls.contains(callNumber) {
            await withCheckedContinuation { continuation in
                applyReleases[callNumber] = continuation
            }
        }

        let existing = reminders[payload.reminderID]
        let dueDate: Date?
        switch payload.dueDate {
        case .unchanged:
            dueDate = existing?.dueDate
        case .clear:
            dueDate = nil
        case .set(let date):
            dueDate = date
        }

        let isCompleted: Bool
        let completionDate: Date?
        switch payload.completion {
        case .unchanged:
            isCompleted = existing?.isCompleted ?? false
            completionDate = existing?.completionDate
        case .set(let desiredCompletion, let desiredDate):
            isCompleted = desiredCompletion
            completionDate = desiredCompletion ? desiredDate : nil
        }

        let snapshot = ReminderSnapshot(
            id: payload.reminderID,
            title: existing?.title ?? "Reminder \(payload.reminderID)",
            dueDate: dueDate,
            isCompleted: isCompleted,
            completionDate: completionDate,
            listIdentifier: existing?.listIdentifier ?? "list",
            listName: existing?.listName ?? "Inbox"
        )
        reminders[payload.reminderID] = snapshot
        return snapshot
    }

    func completeReminder(withID reminderID: String) async throws {
        let payload = ReminderStateSyncPayload(
            reminderID: reminderID,
            completion: .set(isCompleted: true, completionDate: Date())
        )
        _ = try await applyReminderState(payload)
    }

    func updateReminderDueDate(withID reminderID: String, dueDate: Date?) async throws {
        let payload = ReminderStateSyncPayload(
            reminderID: reminderID,
            dueDate: dueDate.map(ReminderDueDateIntent.set) ?? .clear
        )
        _ = try await applyReminderState(payload)
    }

    func deleteReminder(withID reminderID: String) async throws {
        reminders.removeValue(forKey: reminderID)
    }

    nonisolated func startObserving(onChange: @escaping @Sendable () -> Void) {}
    nonisolated func stopObserving() {}

    func setAccessGranted(_ granted: Bool) {
        accessGranted = granted
    }

    func accessRequestCount() -> Int {
        accessRequests
    }

    func appliedPayloads() -> [ReminderStateSyncPayload] {
        payloads
    }

    func maximumConcurrentApplyCount() -> Int {
        maximumActiveApplyCalls
    }

    func pauseApply(callNumber: Int) {
        pausedApplyCalls.insert(callNumber)
    }

    func waitForApply(callNumber: Int) async {
        guard applyCalls < callNumber else { return }
        await withCheckedContinuation { continuation in
            applyStartWaiters[callNumber, default: []].append(continuation)
        }
    }

    func resumeApply(callNumber: Int) {
        pausedApplyCalls.remove(callNumber)
        applyReleases.removeValue(forKey: callNumber)?.resume()
    }
}

private actor ReconcilerCalendarService: QuickTodoCalendarOperationServicing {
    struct ProjectionCall: Equatable {
        let payload: QuickTodoCalendarProjectionSyncPayload
        let now: Date
    }

    struct DeleteCall: Equatable {
        let payload: QuickTodoCalendarDeleteSyncPayload
        let now: Date
    }

    private let projectionEventIDs: [String]
    private var permissionDenied: Bool
    private var recordedProjectionCalls: [ProjectionCall] = []
    private var recordedDeleteCalls: [DeleteCall] = []
    private var observedEvent: QuickTodoCalendarEventSnapshot?
    private let deleteRemovesObservedEvent: Bool
    private var observationStableIdentities: [String] = []
    private var pausedProjectionCalls: Set<Int> = []
    private var projectionReleases: [Int: CheckedContinuation<Void, Never>] = [:]
    private var projectionStartWaiters: [Int: [CheckedContinuation<Void, Never>]] = [:]

    init(
        projectionEventIDs: [String] = ["calendar-event"],
        permissionDenied: Bool = false,
        observedEvent: QuickTodoCalendarEventSnapshot? = nil,
        deleteRemovesObservedEvent: Bool = true
    ) {
        self.projectionEventIDs = projectionEventIDs
        self.permissionDenied = permissionDenied
        self.observedEvent = observedEvent
        self.deleteRemovesObservedEvent = deleteRemovesObservedEvent
    }

    func applyCalendarProjection(
        _ payload: QuickTodoCalendarProjectionSyncPayload,
        now: Date
    ) async throws -> String {
        let callNumber = recordedProjectionCalls.count + 1
        recordedProjectionCalls.append(.init(payload: payload, now: now))
        projectionStartWaiters.removeValue(forKey: callNumber)?.forEach { $0.resume() }
        if pausedProjectionCalls.contains(callNumber) {
            await withCheckedContinuation { continuation in
                projectionReleases[callNumber] = continuation
            }
        }
        if permissionDenied {
            throw QuickTodoCalendarSyncError.accessDenied
        }
        let index = min(callNumber - 1, max(projectionEventIDs.count - 1, 0))
        guard projectionEventIDs.indices.contains(index) else {
            throw QuickTodoCalendarSyncError.missingEventIdentifier
        }
        return projectionEventIDs[index]
    }

    func applyCalendarDelete(
        _ payload: QuickTodoCalendarDeleteSyncPayload,
        now: Date
    ) async throws {
        recordedDeleteCalls.append(.init(payload: payload, now: now))
        if permissionDenied {
            throw QuickTodoCalendarSyncError.accessDenied
        }
        if deleteRemovesObservedEvent,
           observedEvent?.stableIdentity == payload.stableIdentity {
            observedEvent = nil
        }
    }

    func observeCalendarEvent(
        eventID: String?,
        stableIdentity: String,
        now: Date
    ) async throws -> QuickTodoCalendarEventSnapshot? {
        observationStableIdentities.append(stableIdentity)
        guard let observedEvent else { return nil }
        if observedEvent.eventID == eventID ||
            observedEvent.stableIdentity == stableIdentity {
            return observedEvent
        }
        return nil
    }

    func projectionCalls() -> [ProjectionCall] {
        recordedProjectionCalls
    }

    func deleteCalls() -> [DeleteCall] {
        recordedDeleteCalls
    }

    func observedStableIdentities() -> [String] {
        observationStableIdentities
    }

    func pauseProjection(callNumber: Int) {
        pausedProjectionCalls.insert(callNumber)
    }

    func waitForProjection(callNumber: Int) async {
        guard recordedProjectionCalls.count < callNumber else { return }
        await withCheckedContinuation { continuation in
            projectionStartWaiters[callNumber, default: []].append(continuation)
        }
    }

    func resumeProjection(callNumber: Int) {
        pausedProjectionCalls.remove(callNumber)
        projectionReleases.removeValue(forKey: callNumber)?.resume()
    }
}
