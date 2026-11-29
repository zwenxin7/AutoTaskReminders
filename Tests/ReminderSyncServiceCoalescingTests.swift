import Foundation
import XCTest
@testable import TaskReminder

@MainActor
final class ReminderSyncServiceCoalescingTests: XCTestCase {
    func testRequestsDuringBlockedFetchProduceOneTrailingPassAndAllCallersCanAwaitIt() async throws {
        let service = BlockingReminderService()
        let engine = try await makeEngine(service: service)

        let initialRequest = Task { @MainActor in
            await engine.requestSyncAndWait(reason: .initial)
        }
        await service.waitUntilFirstIncompleteFetchStarts()

        for _ in 0..<10 {
            engine.requestSync(reason: .eventStoreChanged)
        }

        await service.releaseFirstIncompleteFetch()
        let outcome = await initialRequest.value
        let counts = await service.counts()

        XCTAssertEqual(outcome, .succeeded)
        XCTAssertEqual(counts.accessRequests, 2)
        XCTAssertEqual(counts.incompleteFetches, 2)
        XCTAssertEqual(counts.completedFetches, 2)
        XCTAssertEqual(counts.maximumConcurrentFetches, 1)
        XCTAssertEqual(engine.initialSyncOutcome, .succeeded)
        XCTAssertEqual(engine.lastSyncOutcome, .succeeded)
        XCTAssertFalse(engine.isSyncing)
    }

    func testAwaitedInitialSyncDistinguishesAuthorizationDenialFromSnapshotSuccess() async throws {
        let service = BlockingReminderService(accessGranted: false)
        let engine = try await makeEngine(service: service)

        let outcome = await engine.requestSyncAndWait(reason: .initial)
        let counts = await service.counts()

        XCTAssertEqual(outcome, .authorizationDenied)
        XCTAssertEqual(engine.initialSyncOutcome, .authorizationDenied)
        XCTAssertEqual(engine.lastSyncOutcome, .authorizationDenied)
        XCTAssertFalse(outcome.hasUsableSnapshot)
        XCTAssertEqual(counts.accessRequests, 1)
        XCTAssertEqual(counts.incompleteFetches, 0)
        XCTAssertEqual(counts.completedFetches, 0)
    }

    func testAutoSyncStartAndStopAreIdempotent() async throws {
        let service = ObservationCountingReminderService()
        let engine = try await makeEngine(service: service)

        engine.startAutoSync()
        engine.startAutoSync()

        XCTAssertTrue(engine.isAutoSyncRunning)
        XCTAssertEqual(service.startObservingCount, 1)

        engine.stopAutoSync()
        engine.stopAutoSync()

        XCTAssertFalse(engine.isAutoSyncRunning)
        XCTAssertEqual(service.stopObservingCount, 1)
    }

    func testSuccessfulSyncPublishesSnapshotUpdateForBackgroundReasonsWithoutActivation() async throws {
        let service = ObservationCountingReminderService()
        let engine = try await makeEngine(service: service)
        var updateCount = 0
        engine.onSnapshotUpdated = {
            updateCount += 1
        }

        for reason in [ReminderSyncReason.initial, .periodic, .eventStoreChanged] {
            let outcome = await engine.requestSyncAndWait(reason: reason)
            XCTAssertEqual(outcome, .succeeded)
        }

        XCTAssertEqual(updateCount, 3)
    }

    func testFailedOrDeniedSyncDoesNotPublishSnapshotUpdate() async throws {
        let service = BlockingReminderService(accessGranted: false)
        let engine = try await makeEngine(service: service)
        var updateCount = 0
        engine.onSnapshotUpdated = {
            updateCount += 1
        }

        let outcome = await engine.requestSyncAndWait(reason: .periodic)

        XCTAssertEqual(outcome, .authorizationDenied)
        XCTAssertEqual(updateCount, 0)
    }

    func testCompletedReminderListsRemainAvailableForLegacyFocusWithoutReopeningTasks() async throws {
        let now = Date()
        let snapshot = ReminderSnapshot(
            id: "completed-focus", title: "Finished project", dueDate: nil,
            isCompleted: true, completionDate: now,
            listIdentifier: "projects", listName: "Projects"
        )
        let service = ObservationCountingReminderService(completedReminders: [snapshot])
        let engine = try await makeEngine(service: service)
        let outcome = await engine.requestSyncAndWait(reason: .initial)
        XCTAssertEqual(outcome, .succeeded)
        XCTAssertTrue(engine.allTasks.isEmpty, "History must not reopen a completed reminder.")
        XCTAssertEqual(engine.recentlyCompletedTasks.map(\.id), ["completed-focus"])
        XCTAssertEqual(engine.recentlyCompletedTasks.first?.completedAt, now)
        let calendar = Calendar.current
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)!
        let event = BehaviorEvent(
            id: UUID(), type: .progress, occurredAt: yesterday, itemID: snapshot.id,
            itemKind: .task, title: snapshot.title, difficulty: nil, priority: nil,
            category: nil, estimatedMinutes: nil, progressBefore: nil, progressAfter: nil,
            creditedProgress: 0, activeSeconds: 3600, source: .app, dedupeKey: nil
        )
        let report = ListFocusReport.make(
            events: [event], tasks: engine.recentlyCompletedTasks + engine.allTasks,
            now: now, calendar: calendar
        )
        XCTAssertEqual(report.lists.first?.name, "Projects")
        XCTAssertEqual(report.share(for: "list:projects"), 1)
        XCTAssertFalse(report.lists.contains { $0.id == "unassigned" })
        service.failCompletedFetch = true
        _ = await engine.requestSyncAndWait(reason: .periodic)
        XCTAssertEqual(engine.recentlyCompletedTasks.map(\.id), ["completed-focus"],
                       "A transient read failure must preserve the last known List associations.")
        XCTAssertTrue(engine.lastSyncError?.contains("Recently completed tasks") == true,
                      "An empty past day must not hide a failed read.")
    }

    private func makeEngine<Service>(service: Service) async throws -> ReminderSyncEngine
    where Service: ReminderServicing & ReminderStateApplying {
        let stack = CoreDataStack(configuration: .inMemory())
        try await stack.prepare()
        let reconciler = ExternalSyncReconciler(
            operationStoreProvider: {
                SyncOperationStore(context: stack.viewContext)
            },
            reminderService: service,
            reminderDeleter: service,
            calendarService: CoalescingCalendarService(),
            reminderModeProvider: { .shadow },
            calendarModeProvider: { .shadow },
            completionRecognizer: { _, _ in false }
        )
        return ReminderSyncEngine(
            reminderService: service,
            transferredQuickTodoLookup: { _ in nil },
            transferredQuickTodoProvider: { [] },
            pendingTransferredQuickTodoProvider: { [] },
            transferredQuickTodoCleanupCompleter: { _ in },
            transferredQuickTodoCalendarSync: { _, _ in },
            transferInFlightLookup: { _ in false },
            transferReservationBegin: { _ in true },
            transferReservationEnd: { _ in },
            transferredTaskMetadataRemover: { _ in },
            dailyPlanTaskRemover: { _ in },
            persistenceContext: stack.viewContext,
            reminderSyncModeProvider: { .shadow },
            calendarSyncModeProvider: { .shadow },
            reconcilerProvider: { reconciler }
        )
    }
}

private actor BlockingReminderService: ReminderServicing, ReminderStateApplying {
    struct Counts: Equatable {
        let accessRequests: Int
        let incompleteFetches: Int
        let completedFetches: Int
        let maximumConcurrentFetches: Int
    }

    private let accessGranted: Bool
    private var accessRequestCount = 0
    private var incompleteFetchCount = 0
    private var completedFetchCount = 0
    private var activeFetchCount = 0
    private var maximumConcurrentFetchCount = 0
    private var firstIncompleteFetchStarted = false
    private var firstFetchStartWaiters: [CheckedContinuation<Void, Never>] = []
    private var firstFetchRelease: CheckedContinuation<Void, Never>?

    init(accessGranted: Bool = true) {
        self.accessGranted = accessGranted
    }

    func requestAccess() async throws -> Bool {
        accessRequestCount += 1
        return accessGranted
    }

    func fetchIncompleteReminders() async throws -> [ReminderSnapshot] {
        incompleteFetchCount += 1
        activeFetchCount += 1
        maximumConcurrentFetchCount = max(maximumConcurrentFetchCount, activeFetchCount)

        if incompleteFetchCount == 1 {
            firstIncompleteFetchStarted = true
            firstFetchStartWaiters.forEach { $0.resume() }
            firstFetchStartWaiters.removeAll()
            await withCheckedContinuation { continuation in
                firstFetchRelease = continuation
            }
        }

        activeFetchCount -= 1
        return []
    }

    func fetchCompletedReminders(
        starting startDate: Date,
        ending endDate: Date
    ) async throws -> [ReminderSnapshot] {
        completedFetchCount += 1
        activeFetchCount += 1
        maximumConcurrentFetchCount = max(maximumConcurrentFetchCount, activeFetchCount)
        activeFetchCount -= 1
        return []
    }

    func completeReminder(withID reminderID: String) async throws {}
    func updateReminderDueDate(withID reminderID: String, dueDate: Date?) async throws {}
    func deleteReminder(withID reminderID: String) async throws {}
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

    nonisolated func startObserving(onChange: @escaping @Sendable () -> Void) {}
    nonisolated func stopObserving() {}

    func waitUntilFirstIncompleteFetchStarts() async {
        guard !firstIncompleteFetchStarted else { return }
        await withCheckedContinuation { continuation in
            firstFetchStartWaiters.append(continuation)
        }
    }

    func releaseFirstIncompleteFetch() {
        firstFetchRelease?.resume()
        firstFetchRelease = nil
    }

    func counts() -> Counts {
        Counts(
            accessRequests: accessRequestCount,
            incompleteFetches: incompleteFetchCount,
            completedFetches: completedFetchCount,
            maximumConcurrentFetches: maximumConcurrentFetchCount
        )
    }
}

private final class ObservationCountingReminderService: ReminderServicing, ReminderStateApplying, @unchecked Sendable {
    private let completedReminders: [ReminderSnapshot]
    var failCompletedFetch = false

    init(completedReminders: [ReminderSnapshot] = []) {
        self.completedReminders = completedReminders
    }

    private let lock = NSLock()
    private var _startObservingCount = 0
    private var _stopObservingCount = 0

    var startObservingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _startObservingCount
    }

    var stopObservingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _stopObservingCount
    }

    func requestAccess() async throws -> Bool { true }
    func fetchIncompleteReminders() async throws -> [ReminderSnapshot] { [] }
    func fetchCompletedReminders(starting startDate: Date, ending endDate: Date) async throws -> [ReminderSnapshot] {
        if failCompletedFetch { throw NSError(domain: "TestReadFailure", code: 1) }
        return completedReminders
    }
    func completeReminder(withID reminderID: String) async throws {}
    func updateReminderDueDate(withID reminderID: String, dueDate: Date?) async throws {}
    func deleteReminder(withID reminderID: String) async throws {}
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

    func startObserving(onChange: @escaping @Sendable () -> Void) {
        lock.lock()
        _startObservingCount += 1
        lock.unlock()
    }

    func stopObserving() {
        lock.lock()
        _stopObservingCount += 1
        lock.unlock()
    }
}

private actor CoalescingCalendarService: QuickTodoCalendarOperationServicing {
    func applyCalendarProjection(
        _ payload: QuickTodoCalendarProjectionSyncPayload,
        now: Date
    ) async throws -> String {
        "unused"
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
}
