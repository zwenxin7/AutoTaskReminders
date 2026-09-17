import Foundation
import XCTest
@testable import TaskReminder

struct ReminderSyncEngineTests {
    @MainActor
    static func runAll() -> (passed: Int, failed: Int) {
        var passed = 0
        var failed = 0

        func assert(_ condition: Bool, _ name: String) {
            if condition { passed += 1 }
            else { failed += 1; print("FAIL: \(name)") }
        }

        var removedDailyPlanIDs: [String] = []
        var removedMetadataIDs: [String] = []
        let engine = ReminderSyncEngine(
            transferredTaskMetadataRemover: { removedMetadataIDs.append($0) },
            dailyPlanTaskRemover: { removedDailyPlanIDs.append($0) }
        )
        let original = TaskItem(
            id: "edited-task",
            title: "Edited task",
            reminderID: "edited-task",
            priority: .medium,
            category: .mustDo
        )
        let untouched = TaskItem(id: "untouched", title: "Untouched", reminderID: "untouched")
        engine.allTasks = [original, untouched]

        let dueDate = Calendar.current.startOfDay(for: Date()).addingTimeInterval(86400 * 4)
        var edited = original
        edited.priority = .low
        edited.category = .mustDo
        edited.durationMinutes = 95
        edited.difficulty = 9
        edited.dueDate = dueDate
        edited.progress = 0.35
        edited.timeSegments = [
            ProgressSegment(
                timestamp: Date(timeIntervalSince1970: 100),
                progress: 0.35,
                note: "First progress note"
            )
        ]

        let stored = engine.applyTaskToInMemoryStore(edited, status: .pending, isCompleted: false)
        let mainRecord = engine.allTasks.first(where: { $0.id == edited.id })

        assert(mainRecord != nil, "Edited task should remain in the main in-memory store")
        assert(mainRecord?.priority == .medium, "Must Do Low should normalize before storing")
        assert(mainRecord?.durationMinutes == 95, "Time duration should update immediately")
        assert(mainRecord?.difficulty == 9, "Difficulty should update immediately")
        assert(mainRecord?.dueDate == dueDate, "Due date should update immediately")
        assert(mainRecord?.progress == 0.35, "Progress should update immediately")
        assert(mainRecord?.progressNotes.first?.note == "First progress note", "Progress notes should update immediately")
        assert(mainRecord?.status == .pending, "Snooze should be able to preserve task status")
        assert(stored.durationMinutes == mainRecord?.durationMinutes &&
               stored.difficulty == mainRecord?.difficulty &&
               stored.dueDate == mainRecord?.dueDate &&
               stored.progress == mainRecord?.progress,
               "Returned task should match the updated fields in the main record")
        assert(engine.allTasks.contains(where: { $0.id == untouched.id }), "Updating one task should preserve other tasks")

        _ = engine.applyTaskToInMemoryStore(edited, status: .completed, isCompleted: true)
        assert(!engine.allTasks.contains(where: { $0.id == edited.id }), "Completed task should leave the pending main store immediately")

        engine.allTasks = [original, untouched]
        engine.removeTransferredTask(original)
        assert(!engine.allTasks.contains(where: { $0.id == original.id }), "A transferred task should leave the main task store immediately")
        assert(engine.allTasks.contains(where: { $0.id == untouched.id }), "Transferring one task should preserve unrelated main tasks")
        assert(removedMetadataIDs == [original.reminderID], "A transferred task should remove its main-task metadata")
        assert(removedDailyPlanIDs == [original.id], "A transferred task should also leave today's saved plan")

        let metadataEntity = CoreDataStack.shared.createManagedObjectModel().entitiesByName["ReminderMetadata"]
        let notesAttribute = metadataEntity?.attributesByName["progressSegmentsData"]
        assert(notesAttribute?.attributeType == .binaryDataAttributeType, "Core Data should persist progress notes as binary data")
        assert(notesAttribute?.isOptional == true, "Progress notes migration should remain compatible with old stores")

        let mapped = engine.mapToTaskItem(
            ReminderSnapshot(
                id: "typed-task",
                title: "Typed task",
                dueDate: nil,
                isCompleted: false,
                completionDate: nil,
                listIdentifier: "school-list-id",
                listName: "School"
            )
        )
        assert(mapped.reminderListIdentifier == "school-list-id", "Task Type should retain the stable Apple Reminders list identifier")
        assert(mapped.reminderListName == "School", "Task Type should display the Apple Reminders list name")
        assert(mapped.category == .mustDo, "Task Type should not replace the existing TaskCategory")

        print("ReminderSyncEngineTests: \(passed)/\(passed + failed) passed")
        return (passed, failed)
    }
}

@MainActor
final class TransferredReminderRecoveryTests: XCTestCase {
    func testFinalizedTransferPurgesCrashStaleLocalStateOnLaunch() {
        let sourceID = "finalized-before-local-cleanup"
        let finalizedItem = QuickTodoItem(
            title: "Already moved",
            sourceReminderID: sourceID,
            sourceReminderCleanupPending: false
        )
        var removedMetadataIDs: [String] = []
        var removedDailyPlanIDs: [String] = []
        let engine = ReminderSyncEngine(
            transferredQuickTodoProvider: { [finalizedItem] },
            transferredTaskMetadataRemover: { removedMetadataIDs.append($0) },
            dailyPlanTaskRemover: { removedDailyPlanIDs.append($0) }
        )
        let transferredTask = TaskItem(
            id: sourceID,
            title: "Stale main task",
            reminderID: sourceID
        )
        let unrelatedTask = TaskItem(id: "unrelated-after-crash", title: "Keep me")
        engine.allTasks = [transferredTask, unrelatedTask]

        engine.purgeTransferredLocalState()

        XCTAssertEqual(engine.allTasks, [unrelatedTask])
        XCTAssertEqual(removedMetadataIDs, [sourceID])
        XCTAssertEqual(removedDailyPlanIDs, [sourceID])
    }

    func testRecoveryReservationBlocksAnOverlappingServiceMove() async {
        let sourceID = "recovery-first-overlap"
        let linkedItem = QuickTodoItem(
            title: "Recovery owns deletion",
            sourceReminderID: sourceID,
            sourceReminderCleanupPending: true
        )
        let registry = ReminderTransferInFlightRegistry()
        let deleter = BlockingRecoveryReminderDeletingSpy()
        let engine = ReminderSyncEngine(
            reminderDeleter: deleter,
            transferredQuickTodoLookup: { $0 == sourceID ? linkedItem : nil },
            transferredQuickTodoCleanupCompleter: { _ in },
            transferredQuickTodoCalendarSync: { _, _ in },
            transferInFlightLookup: {
                registry.contains(sourceReminderID: $0)
            },
            transferReservationBegin: {
                registry.begin(sourceReminderID: $0)
            },
            transferReservationEnd: {
                registry.end(sourceReminderID: $0)
            }
        )

        let recoveryTask = Task {
            await engine.recoverTransferredReminderIfNeeded(
                sourceReminderID: sourceID
            )
        }
        await deleter.waitUntilDeletionBegins()

        XCTAssertFalse(
            registry.begin(sourceReminderID: sourceID),
            "A service move must not acquire a source while recovery owns it"
        )

        await deleter.allowDeletion()
        let outcome = await recoveryTask.value
        XCTAssertEqual(outcome, .recovered)
        XCTAssertFalse(registry.contains(sourceReminderID: sourceID))
        let deletedReminderIDs = await deleter.deletedReminderIDs
        XCTAssertEqual(deletedReminderIDs, [sourceID])
    }

    func testInFlightMoveIsSuppressedWithoutCompetingForSourceDeletion() async {
        let sourceID = "in-flight-source"
        let linkedItem = QuickTodoItem(
            title: "Currently moving",
            sourceReminderID: sourceID
        )
        let deleter = ReminderRecoveryDeletingSpy()
        var calendarRetryCount = 0
        let engine = ReminderSyncEngine(
            reminderDeleter: deleter,
            transferredQuickTodoLookup: { $0 == sourceID ? linkedItem : nil },
            transferredQuickTodoCalendarSync: { _, _ in calendarRetryCount += 1 },
            transferInFlightLookup: { $0 == sourceID }
        )

        let outcome = await engine.recoverTransferredReminderIfNeeded(
            sourceReminderID: sourceID
        )
        let completedDecision = await engine.completedReminderImportDecision(
            sourceReminderID: sourceID
        )
        let deletedReminderIDs = await deleter.deletedReminderIDs()

        XCTAssertEqual(outcome, .inProgress)
        XCTAssertTrue(outcome.shouldSuppressTask)
        XCTAssertFalse(completedDecision.shouldImportAnalytics)
        XCTAssertNil(completedDecision.recoveryErrorMessage)
        XCTAssertTrue(deletedReminderIDs.isEmpty)
        XCTAssertEqual(calendarRetryCount, 0)
        XCTAssertTrue(engine.knownReminderIDs.contains(sourceID))
    }

    func testLinkedCompletedReminderIsNotImportedAsMainTaskAnalytics() async {
        let sourceID = "completed-linked-source"
        let linkedItem = QuickTodoItem(
            title: "Moved before completion",
            sourceReminderID: sourceID
        )
        let deleter = ReminderRecoveryDeletingSpy()
        var calendarRetryCount = 0
        let engine = ReminderSyncEngine(
            reminderDeleter: deleter,
            transferredQuickTodoLookup: { $0 == sourceID ? linkedItem : nil },
            transferredQuickTodoCleanupCompleter: { _ in },
            transferredQuickTodoCalendarSync: { _, _ in calendarRetryCount += 1 }
        )

        let decision = await engine.completedReminderImportDecision(
            sourceReminderID: sourceID
        )
        let deletedReminderIDs = await deleter.deletedReminderIDs()

        XCTAssertFalse(decision.shouldImportAnalytics)
        XCTAssertNil(decision.recoveryErrorMessage)
        XCTAssertEqual(deletedReminderIDs, [sourceID])
        XCTAssertEqual(calendarRetryCount, 1)
    }

    func testOrdinaryCompletedReminderRemainsEligibleForAnalytics() async {
        let deleter = ReminderRecoveryDeletingSpy()
        let engine = ReminderSyncEngine(
            reminderDeleter: deleter,
            transferredQuickTodoLookup: { _ in nil }
        )

        let decision = await engine.completedReminderImportDecision(
            sourceReminderID: "ordinary-completed-source"
        )
        let deletedReminderIDs = await deleter.deletedReminderIDs()

        XCTAssertTrue(decision.shouldImportAnalytics)
        XCTAssertNil(decision.recoveryErrorMessage)
        XCTAssertTrue(deletedReminderIDs.isEmpty)
    }

    func testLinkedReminderIsDeletedSuppressedAndCalendarProjectionRetried() async {
        let sourceID = "linked-source"
        let now = Date(timeIntervalSince1970: 1_725_000_000)
        let linkedItem = QuickTodoItem(
            id: UUID(uuidString: "A99D784E-B734-46FA-9BC8-42EBCAD35651")!,
            title: "Transferred item",
            createdAt: now.addingTimeInterval(-30),
            sourceReminderID: sourceID
        )
        let deleter = ReminderRecoveryDeletingSpy()
        var calendarRetries: [(QuickTodoItem, Date)] = []
        let engine = ReminderSyncEngine(
            reminderDeleter: deleter,
            transferredQuickTodoLookup: { $0 == sourceID ? linkedItem : nil },
            transferredQuickTodoCleanupCompleter: { _ in },
            transferredQuickTodoCalendarSync: { calendarRetries.append(($0, $1)) },
            transferredTaskMetadataRemover: { _ in }
        )

        let outcome = await engine.recoverTransferredReminderIfNeeded(
            sourceReminderID: sourceID,
            now: now
        )
        let deletedReminderIDs = await deleter.deletedReminderIDs()

        XCTAssertEqual(outcome, .recovered)
        XCTAssertTrue(outcome.shouldSuppressTask)
        XCTAssertEqual(deletedReminderIDs, [sourceID])
        XCTAssertEqual(calendarRetries.count, 1)
        XCTAssertEqual(calendarRetries.first?.0, linkedItem)
        XCTAssertEqual(calendarRetries.first?.1, now)
        XCTAssertTrue(engine.knownReminderIDs.contains(sourceID))

        let sourceTask = TaskItem(id: sourceID, title: "Source", reminderID: sourceID)
        engine.allTasks = [sourceTask]
        engine.removeTransferredTask(sourceTask)
        XCTAssertTrue(
            engine.knownReminderIDs.contains(sourceID),
            "Immediate cleanup must retain the known ID until a later sync observes source absence"
        )
    }

    func testPendingTransferRecoveryRunsWithoutReminderListOrDateFiltering() async {
        let sourceID = "pending-outbox-source"
        let pendingItem = QuickTodoItem(
            title: "Recover independently",
            sourceReminderID: sourceID,
            sourceReminderCleanupPending: true
        )
        let deleter = ReminderRecoveryDeletingSpy()
        var completedCleanupItems: [QuickTodoItem] = []
        var calendarRetryCount = 0
        let engine = ReminderSyncEngine(
            reminderDeleter: deleter,
            transferredQuickTodoLookup: { $0 == sourceID ? pendingItem : nil },
            pendingTransferredQuickTodoProvider: { [pendingItem] },
            transferredQuickTodoCleanupCompleter: { completedCleanupItems.append($0) },
            transferredQuickTodoCalendarSync: { _, _ in calendarRetryCount += 1 }
        )

        let errors = await engine.recoverPendingTransferredReminders()
        let deletedReminderIDs = await deleter.deletedReminderIDs()

        XCTAssertTrue(errors.isEmpty)
        XCTAssertEqual(deletedReminderIDs, [sourceID])
        XCTAssertEqual(completedCleanupItems, [pendingItem])
        XCTAssertEqual(calendarRetryCount, 1)
    }

    func testCleanupMarkerFailureStaysPendingAfterSourceDeletion() async {
        struct CleanupFailure: LocalizedError {
            var errorDescription: String? { "Test cleanup marker failed." }
        }

        let sourceID = "cleanup-marker-failure"
        let linkedItem = QuickTodoItem(
            title: "Cleanup marker",
            sourceReminderID: sourceID,
            sourceReminderCleanupPending: true
        )
        let deleter = ReminderRecoveryDeletingSpy()
        var calendarRetryCount = 0
        let engine = ReminderSyncEngine(
            reminderDeleter: deleter,
            transferredQuickTodoLookup: { $0 == sourceID ? linkedItem : nil },
            transferredQuickTodoCleanupCompleter: { _ in throw CleanupFailure() },
            transferredQuickTodoCalendarSync: { _, _ in calendarRetryCount += 1 }
        )

        let outcome = await engine.recoverTransferredReminderIfNeeded(
            sourceReminderID: sourceID
        )
        let deletedReminderIDs = await deleter.deletedReminderIDs()

        guard case .deferred(let message) = outcome else {
            return XCTFail("Expected cleanup marker recovery to remain pending")
        }
        XCTAssertTrue(message.contains("cleanup state could not be saved"))
        XCTAssertEqual(deletedReminderIDs, [sourceID])
        XCTAssertEqual(calendarRetryCount, 0)
    }

    func testFailedDeletionRemainsSuppressedAndReportsRetryableError() async {
        let sourceID = "temporarily-stuck-source"
        let linkedItem = QuickTodoItem(title: "Still transferred", sourceReminderID: sourceID)
        let deleter = ReminderRecoveryDeletingSpy(shouldFail: true)
        var calendarRetryCount = 0
        let engine = ReminderSyncEngine(
            reminderDeleter: deleter,
            transferredQuickTodoLookup: { $0 == sourceID ? linkedItem : nil },
            transferredQuickTodoCalendarSync: { _, _ in calendarRetryCount += 1 }
        )

        let outcome = await engine.recoverTransferredReminderIfNeeded(sourceReminderID: sourceID)
        let deletedReminderIDs = await deleter.deletedReminderIDs()

        guard case .deferred(let message) = outcome else {
            return XCTFail("Expected a deferred transfer recovery")
        }
        XCTAssertTrue(outcome.shouldSuppressTask)
        XCTAssertTrue(message.contains("Still transferred"))
        XCTAssertTrue(message.contains("will retry automatically"))
        XCTAssertEqual(engine.lastSyncError, message)
        XCTAssertEqual(deletedReminderIDs, [sourceID])
        XCTAssertEqual(calendarRetryCount, 0)
        XCTAssertTrue(engine.knownReminderIDs.contains(sourceID))
    }

    func testOrdinaryReminderContinuesThroughNormalSyncPipeline() async {
        let deleter = ReminderRecoveryDeletingSpy()
        var calendarRetryCount = 0
        let engine = ReminderSyncEngine(
            reminderDeleter: deleter,
            transferredQuickTodoLookup: { _ in nil },
            transferredQuickTodoCalendarSync: { _, _ in calendarRetryCount += 1 }
        )

        let outcome = await engine.recoverTransferredReminderIfNeeded(
            sourceReminderID: "ordinary-reminder"
        )
        let deletedReminderIDs = await deleter.deletedReminderIDs()

        XCTAssertEqual(outcome, .notTransferred)
        XCTAssertFalse(outcome.shouldSuppressTask)
        XCTAssertEqual(deletedReminderIDs, [])
        XCTAssertEqual(calendarRetryCount, 0)
        XCTAssertFalse(engine.knownReminderIDs.contains("ordinary-reminder"))
    }
}

private actor ReminderRecoveryDeletingSpy: ReminderDeleting {
    enum Failure: LocalizedError {
        case unavailable

        var errorDescription: String? { "EventKit is temporarily unavailable." }
    }

    private let shouldFail: Bool
    private var deletedIDs: [String] = []

    init(shouldFail: Bool = false) {
        self.shouldFail = shouldFail
    }

    func deleteReminder(withID reminderID: String) async throws {
        deletedIDs.append(reminderID)
        if shouldFail {
            throw Failure.unavailable
        }
    }

    func deletedReminderIDs() -> [String] {
        deletedIDs
    }
}

private actor BlockingRecoveryReminderDeletingSpy: ReminderDeleting {
    private(set) var deletedReminderIDs: [String] = []
    private var deletionStarted = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var deletionRelease: CheckedContinuation<Void, Never>?

    func deleteReminder(withID reminderID: String) async throws {
        deletedReminderIDs.append(reminderID)
        deletionStarted = true
        startWaiters.forEach { $0.resume() }
        startWaiters.removeAll()
        await withCheckedContinuation { continuation in
            deletionRelease = continuation
        }
    }

    func waitUntilDeletionBegins() async {
        guard !deletionStarted else { return }
        await withCheckedContinuation { continuation in
            startWaiters.append(continuation)
        }
    }

    func allowDeletion() {
        deletionRelease?.resume()
        deletionRelease = nil
    }
}
