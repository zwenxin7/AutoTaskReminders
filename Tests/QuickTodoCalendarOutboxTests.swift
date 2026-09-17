import XCTest
import CoreData
@testable import TaskReminder

@MainActor
final class QuickTodoCalendarOutboxTests: XCTestCase {
    func testAddRenameCompleteAndReopenCoalesceToLatestProjection() async throws {
        let stack = try await makeStack()
        let calendar = CalendarCallSpy()
        let analytics = QuickTodoCompletionSpy()
        let store = makeStore(stack: stack, mode: .active, calendar: calendar, analytics: analytics)
        let createdAt = Date(timeIntervalSince1970: 2_000_000)
        let completedAt = createdAt.addingTimeInterval(60)
        let reopenedAt = completedAt.addingTimeInterval(60)

        let added = try XCTUnwrap(store.add(title: "First", now: createdAt))
        var currentOperation = try XCTUnwrap(operation(for: added.id, in: stack))
        XCTAssertEqual(currentOperation.coalescingKey, "calendar:\(added.id.uuidString)")
        XCTAssertEqual(currentOperation.generation, 1)

        store.rename(added, to: "Latest")
        let renamed = try XCTUnwrap(store.items.first(where: { $0.id == added.id }))
        currentOperation = try XCTUnwrap(operation(for: added.id, in: stack))
        XCTAssertEqual(currentOperation.generation, 2)

        store.setCompleted(renamed, completed: true, now: completedAt)
        let completed = try XCTUnwrap(store.items.first(where: { $0.id == added.id }))
        currentOperation = try XCTUnwrap(operation(for: added.id, in: stack))
        XCTAssertEqual(currentOperation.generation, 3)

        store.setCompleted(completed, completed: false, now: reopenedAt)
        currentOperation = try XCTUnwrap(operation(for: added.id, in: stack))

        XCTAssertEqual(try SyncOperationStore(context: stack.viewContext).count(), 1)
        XCTAssertEqual(currentOperation.generation, 4)
        guard case .quickTodoCalendarProjection(let payload) = currentOperation.payload else {
            return XCTFail("Expected the latest Calendar projection")
        }
        XCTAssertEqual(payload.quickTodoID, added.id)
        XCTAssertEqual(payload.title, "Latest")
        XCTAssertEqual(payload.createdAt, createdAt)
        XCTAssertNil(payload.completedAt)
        XCTAssertEqual(
            payload.stableIdentity,
            "taskreminder://small-todo/\(added.id.uuidString)"
        )
        XCTAssertEqual(
            analytics.events,
            [
                .init(itemID: added.id, completed: true, date: completedAt),
                .init(itemID: added.id, completed: false, date: reopenedAt)
            ]
        )
        let upsertCallCount = await calendar.upsertCallCount()
        let deleteCallCount = await calendar.deleteCallCount()
        XCTAssertEqual(upsertCallCount, 0)
        XCTAssertEqual(deleteCallCount, 0)
    }

    func testFailedAddRollsBackItemAndIntentWithoutCallingCalendar() async throws {
        let stack = try await makeStack()
        let calendar = CalendarCallSpy()
        let saveController = ContextSaveController(shouldFail: true)
        let store = makeStore(
            stack: stack,
            mode: .legacy,
            calendar: calendar,
            saveController: saveController
        )

        XCTAssertNil(store.add(title: "Must roll back"))

        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(try entityCount("QuickTodoEntity", in: stack), 0)
        XCTAssertEqual(try SyncOperationStore(context: stack.viewContext).count(), 0)
        let upsertCallCount = await calendar.upsertCallCount()
        let deleteCallCount = await calendar.deleteCallCount()
        XCTAssertEqual(upsertCallCount, 0)
        XCTAssertEqual(deleteCallCount, 0)
    }

    func testFailedCompletionRollsBackLocalStateGenerationAndAnalytics() async throws {
        let stack = try await makeStack()
        let calendar = CalendarCallSpy()
        let analytics = QuickTodoCompletionSpy()
        let saveController = ContextSaveController()
        let store = makeStore(
            stack: stack,
            mode: .active,
            calendar: calendar,
            analytics: analytics,
            saveController: saveController
        )
        let item = try XCTUnwrap(store.add(title: "Stay pending"))
        XCTAssertEqual(try operation(for: item.id, in: stack)?.generation, 1)

        saveController.shouldFail = true
        store.setCompleted(item, completed: true, now: Date(timeIntervalSince1970: 3_000_000))

        XCTAssertFalse(try XCTUnwrap(store.items.first(where: { $0.id == item.id })).isCompleted)
        let operation = try XCTUnwrap(operation(for: item.id, in: stack))
        XCTAssertEqual(operation.generation, 1)
        guard case .quickTodoCalendarProjection(let payload) = operation.payload else {
            return XCTFail("The original projection should survive rollback")
        }
        XCTAssertNil(payload.completedAt)
        XCTAssertTrue(analytics.events.isEmpty)
        let upsertCallCount = await calendar.upsertCallCount()
        XCTAssertEqual(upsertCallCount, 0)
    }

    func testDeleteCommitsRecoveryPayloadAndSupersedesProjection() async throws {
        let stack = try await makeStack()
        let calendar = CalendarCallSpy()
        let store = makeStore(stack: stack, mode: .active, calendar: calendar)
        let item = try XCTUnwrap(store.add(title: "Delete me", syncCalendar: false))
        try setCalendarEventID("event-123", itemID: item.id, in: stack)
        store.reload()
        let linked = try XCTUnwrap(store.items.first(where: { $0.id == item.id }))

        store.delete(linked, syncCalendar: false)

        XCTAssertEqual(try entityCount("QuickTodoEntity", in: stack), 0)
        let operation = try XCTUnwrap(operation(for: item.id, in: stack))
        XCTAssertEqual(operation.generation, 2)
        XCTAssertEqual(operation.kind, .quickTodoCalendarDelete)
        guard case .quickTodoCalendarDelete(let payload) = operation.payload else {
            return XCTFail("Expected a durable Calendar deletion")
        }
        XCTAssertEqual(payload.quickTodoID, item.id)
        XCTAssertEqual(payload.calendarEventID, "event-123")
        XCTAssertEqual(
            payload.stableIdentity,
            "taskreminder://small-todo/\(item.id.uuidString)"
        )
        let deleteCallCount = await calendar.deleteCallCount()
        XCTAssertEqual(deleteCallCount, 0)
    }

    func testFailedDeleteRollsBackRowAndOriginalProjection() async throws {
        let stack = try await makeStack()
        let calendar = CalendarCallSpy()
        let saveController = ContextSaveController()
        let store = makeStore(
            stack: stack,
            mode: .active,
            calendar: calendar,
            saveController: saveController
        )
        let item = try XCTUnwrap(store.add(title: "Keep me", syncCalendar: false))
        saveController.shouldFail = true

        store.delete(item)

        XCTAssertEqual(try entityCount("QuickTodoEntity", in: stack), 1)
        XCTAssertNotNil(store.items.first(where: { $0.id == item.id }))
        let operation = try XCTUnwrap(operation(for: item.id, in: stack))
        XCTAssertEqual(operation.generation, 1)
        XCTAssertEqual(operation.kind, .quickTodoCalendarProjection)
        let deleteCallCount = await calendar.deleteCallCount()
        XCTAssertEqual(deleteCallCount, 0)
    }

    func testMutationFetchFailureDoesNotPublishOrAdvanceOutboxGeneration() async throws {
        let stack = try await makeStack()
        let calendar = CalendarCallSpy()
        let healthyStore = makeStore(stack: stack, mode: .active, calendar: calendar)
        let item = try XCTUnwrap(healthyStore.add(title: "Keep original"))
        let originalOperation = try XCTUnwrap(operation(for: item.id, in: stack))

        let failingStore = QuickTodoStore(
            coreDataStack: stack,
            calendarMode: .active,
            calendarUpsert: { item, now in
                try await calendar.upsert(item, now: now)
            },
            calendarDelete: { item, now in
                try await calendar.delete(item, now: now)
            },
            completionRecorder: { _, _, _ in
                XCTFail("Analytics must not run when the local fetch failed")
            },
            entityFetcher: { _, _ in
                throw QuickTodoCalendarOutboxTestError.forcedFetchFailure
            },
            operationRecorded: {}
        )
        failingStore.reload()
        failingStore.rename(item, to: "Must not publish")
        failingStore.setCompleted(item, completed: true)
        failingStore.delete(item)

        let persistedRequest = NSFetchRequest<NSManagedObject>(entityName: "QuickTodoEntity")
        persistedRequest.predicate = NSPredicate(format: "id == %@", item.id as CVarArg)
        let persisted = try XCTUnwrap(stack.viewContext.fetch(persistedRequest).first)
        XCTAssertEqual(persisted.value(forKey: "title") as? String, "Keep original")
        XCTAssertNil(persisted.value(forKey: "completedAt"))
        let unchangedOperation = try XCTUnwrap(operation(for: item.id, in: stack))
        XCTAssertEqual(unchangedOperation.generation, originalOperation.generation)
        XCTAssertEqual(try entityCount("QuickTodoEntity", in: stack), 1)
    }

    func testShadowProjectionAcknowledgesOnlyAfterCalendarSuccess() async throws {
        let stack = try await makeStack()
        let calendar = CalendarCallSpy(upsertEventID: "calendar-event")
        let store = makeStore(stack: stack, mode: .shadow, calendar: calendar)
        let item = try XCTUnwrap(store.add(title: "Sync now"))

        let didAcknowledge = await eventually {
            do {
                return try self.operation(for: item.id, in: stack) == nil
            } catch {
                return false
            }
        }
        XCTAssertTrue(didAcknowledge)

        let upsertCallCount = await calendar.upsertCallCount()
        XCTAssertEqual(upsertCallCount, 1)
        XCTAssertEqual(
            store.items.first(where: { $0.id == item.id })?.calendarEventID,
            "calendar-event"
        )
        XCTAssertEqual(store.calendarSyncStatus, .synced)
    }

    func testLegacyCalendarFailureLeavesProjectionPending() async throws {
        let stack = try await makeStack()
        let calendar = CalendarCallSpy(shouldFailUpsert: true)
        let store = makeStore(stack: stack, mode: .shadow, calendar: calendar)
        let item = try XCTUnwrap(store.add(title: "Retry later"))

        let didAttemptUpsert = await eventually {
            await calendar.upsertCallCount() == 1
        }
        XCTAssertTrue(didAttemptUpsert)

        let operation = try XCTUnwrap(operation(for: item.id, in: stack))
        XCTAssertEqual(operation.generation, 1)
        XCTAssertEqual(operation.state, .pending)
        guard case .quickTodoCalendarProjection = operation.payload else {
            return XCTFail("Failed Calendar writes must retain the desired projection")
        }
    }

    func testStaleShadowSuccessCannotAcknowledgeOrMutateNewerProjectionGeneration() async throws {
        let stack = try await makeStack()
        let gate = ControlledCalendarUpsert()
        let store = QuickTodoStore(
            coreDataStack: stack,
            calendarMode: .shadow,
            calendarUpsert: { item, now in
                await gate.upsert(item, now: now)
            },
            calendarDelete: { _, _ in },
            completionRecorder: { _, _, _ in },
            operationRecorded: {}
        )
        let item = try XCTUnwrap(store.add(title: "Generation one"))
        let firstCallStarted = await eventually { await gate.callCount() == 1 }
        XCTAssertTrue(firstCallStarted)

        store.rename(item, to: "Generation two")
        let secondCallStarted = await eventually { await gate.callCount() == 2 }
        XCTAssertTrue(secondCallStarted)
        XCTAssertEqual(try operation(for: item.id, in: stack)?.generation, 2)

        await gate.resolve(call: 0, eventID: "event-one")
        await Task.yield()
        XCTAssertNil(
            store.items.first(where: { $0.id == item.id })?.calendarEventID,
            "A stale direct success must not publish its Calendar identifier"
        )
        XCTAssertEqual(
            try operation(for: item.id, in: stack)?.generation,
            2,
            "Generation one must not acknowledge generation two"
        )

        await gate.resolve(call: 1, eventID: "event-two")
        let latestAcknowledged = await eventually {
            do {
                return try self.operation(for: item.id, in: stack) == nil
            } catch {
                return false
            }
        }
        XCTAssertTrue(latestAcknowledged)
        XCTAssertEqual(
            store.items.first(where: { $0.id == item.id })?.calendarEventID,
            "event-two"
        )
        let titles = await gate.titles()
        XCTAssertEqual(titles, ["Generation one", "Generation two"])
    }

    func testShadowDeleteFailureLeavesRecoverableDeleteAfterLocalRowIsGone() async throws {
        let stack = try await makeStack()
        let calendar = CalendarCallSpy(shouldFailDelete: true)
        let store = makeStore(stack: stack, mode: .shadow, calendar: calendar)
        let item = try XCTUnwrap(store.add(title: "Delete reliably", syncCalendar: false))
        try setCalendarEventID("delete-event", itemID: item.id, in: stack)
        store.reload()
        let linked = try XCTUnwrap(store.items.first(where: { $0.id == item.id }))

        store.delete(linked)
        let didAttemptDelete = await eventually {
            await calendar.deleteCallCount() == 1
        }
        XCTAssertTrue(didAttemptDelete)

        XCTAssertEqual(try entityCount("QuickTodoEntity", in: stack), 0)
        let operation = try XCTUnwrap(operation(for: item.id, in: stack))
        XCTAssertEqual(operation.kind, .quickTodoCalendarDelete)
        XCTAssertEqual(operation.state, .pending)
        guard case .quickTodoCalendarDelete(let payload) = operation.payload else {
            return XCTFail("Expected a replayable Calendar delete")
        }
        XCTAssertEqual(payload.calendarEventID, "delete-event")
        let lastDeletedItem = await calendar.lastDeletedItem()
        XCTAssertEqual(lastDeletedItem?.calendarEventID, "delete-event")
    }

    private func makeStack() async throws -> CoreDataStack {
        let stack = CoreDataStack(configuration: .inMemory())
        try await stack.prepare()
        return stack
    }

    private func makeStore(
        stack: CoreDataStack,
        mode: ExternalSyncExecutionMode,
        calendar: CalendarCallSpy,
        analytics: QuickTodoCompletionSpy = QuickTodoCompletionSpy(),
        saveController: ContextSaveController? = nil
    ) -> QuickTodoStore {
        QuickTodoStore(
            coreDataStack: stack,
            calendarMode: mode,
            calendarUpsert: { item, now in
                try await calendar.upsert(item, now: now)
            },
            calendarDelete: { item, now in
                try await calendar.delete(item, now: now)
            },
            completionRecorder: { item, completed, date in
                analytics.record(item: item, completed: completed, date: date)
            },
            contextSaver: saveController.map { controller in
                { context in try controller.save(context) }
            },
            operationRecorded: {}
        )
    }

    private func operation(
        for itemID: UUID,
        in stack: CoreDataStack
    ) throws -> SyncOperationRecord? {
        try SyncOperationStore(context: stack.viewContext).fetch(
            coalescingKey: "calendar:\(itemID.uuidString)"
        )
    }

    private func entityCount(_ entityName: String, in stack: CoreDataStack) throws -> Int {
        try stack.viewContext.count(for: NSFetchRequest<NSManagedObject>(entityName: entityName))
    }

    private func setCalendarEventID(
        _ eventID: String,
        itemID: UUID,
        in stack: CoreDataStack
    ) throws {
        let request = NSFetchRequest<NSManagedObject>(entityName: "QuickTodoEntity")
        request.predicate = NSPredicate(format: "id == %@", itemID as CVarArg)
        request.fetchLimit = 1
        let entity = try XCTUnwrap(stack.viewContext.fetch(request).first)
        entity.setValue(eventID, forKey: "calendarEventID")
        try stack.saveContextThrowing()
    }

    private func eventually(
        attempts: Int = 100,
        condition: @escaping @MainActor () async -> Bool
    ) async -> Bool {
        for _ in 0..<attempts {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return false
    }
}

private enum QuickTodoCalendarOutboxTestError: Error {
    case forcedSaveFailure
    case forcedCalendarFailure
    case forcedFetchFailure
}

private final class ContextSaveController {
    var shouldFail: Bool

    init(shouldFail: Bool = false) {
        self.shouldFail = shouldFail
    }

    func save(_ context: NSManagedObjectContext) throws {
        if shouldFail {
            throw QuickTodoCalendarOutboxTestError.forcedSaveFailure
        }
        try context.save()
    }
}

private final class QuickTodoCompletionSpy {
    struct Event: Equatable {
        let itemID: UUID
        let completed: Bool
        let date: Date
    }

    private let lock = NSLock()
    private var recordedEvents: [Event] = []

    var events: [Event] {
        lock.lock()
        defer { lock.unlock() }
        return recordedEvents
    }

    func record(item: QuickTodoItem, completed: Bool, date: Date) {
        lock.lock()
        recordedEvents.append(Event(itemID: item.id, completed: completed, date: date))
        lock.unlock()
    }
}

private actor CalendarCallSpy {
    private let upsertEventID: String
    private let shouldFailUpsert: Bool
    private let shouldFailDelete: Bool
    private var upsertCalls: [(QuickTodoItem, Date)] = []
    private var deleteCalls: [(QuickTodoItem, Date)] = []

    init(
        upsertEventID: String = "event-id",
        shouldFailUpsert: Bool = false,
        shouldFailDelete: Bool = false
    ) {
        self.upsertEventID = upsertEventID
        self.shouldFailUpsert = shouldFailUpsert
        self.shouldFailDelete = shouldFailDelete
    }

    func upsert(_ item: QuickTodoItem, now: Date) throws -> String {
        upsertCalls.append((item, now))
        if shouldFailUpsert {
            throw QuickTodoCalendarOutboxTestError.forcedCalendarFailure
        }
        return upsertEventID
    }

    func delete(_ item: QuickTodoItem, now: Date) throws {
        deleteCalls.append((item, now))
        if shouldFailDelete {
            throw QuickTodoCalendarOutboxTestError.forcedCalendarFailure
        }
    }

    func upsertCallCount() -> Int {
        upsertCalls.count
    }

    func deleteCallCount() -> Int {
        deleteCalls.count
    }

    func lastDeletedItem() -> QuickTodoItem? {
        deleteCalls.last?.0
    }
}

private actor ControlledCalendarUpsert {
    private var calledItems: [QuickTodoItem] = []
    private var continuations: [CheckedContinuation<String, Never>?] = []

    func upsert(_ item: QuickTodoItem, now: Date) async -> String {
        await withCheckedContinuation { continuation in
            calledItems.append(item)
            continuations.append(continuation)
        }
    }

    func callCount() -> Int {
        calledItems.count
    }

    func titles() -> [String] {
        calledItems.map(\.title)
    }

    func resolve(call index: Int, eventID: String) {
        guard continuations.indices.contains(index), let continuation = continuations[index] else {
            return
        }
        continuations[index] = nil
        continuation.resume(returning: eventID)
    }
}
