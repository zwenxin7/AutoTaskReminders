import EventKit
import Foundation
import XCTest
@testable import TaskReminder

final class ReminderStoreSerializationTests: XCTestCase {
    func testAsyncSerialGateKeepsSuspendingTransactionsAtMaximumConcurrencyOne() async throws {
        let gate = ReminderStoreAsyncSerialGate()
        let probe = ConcurrentTransactionProbe()

        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<24 {
                group.addTask {
                    try await gate.run {
                        await probe.enter()
                        try await Task.sleep(nanoseconds: 1_000_000)
                        await probe.leave()
                    }
                }
            }
            try await group.waitForAll()
        }

        let result = await probe.result()
        XCTAssertEqual(result.completed, 24)
        XCTAssertEqual(result.maximumConcurrent, 1)
        XCTAssertEqual(result.active, 0)
    }

    @MainActor
    func testOutOfOrderObserverCommandsConvergeToLatestDesiredStateWithoutDuplicates() async {
        let eventStore = EKEventStore()
        let notificationCenter = NotificationCenter()
        let launcher = BufferedObservationCommandLauncher()
        let store = ReminderStore(
            eventStore: eventStore,
            notificationCenter: notificationCenter,
            observationLauncher: launcher
        )
        let firstCallbackCount = LockedInt()
        let latestCallbackCount = LockedInt()

        store.startObserving { firstCallbackCount.increment() } // sequence 1
        store.stopObserving()                                   // sequence 2
        store.startObserving { latestCallbackCount.increment() } // sequence 3
        let expectedActiveSequence = store.latestIssuedObservationSequence

        // Deliberately deliver 3, 2, 1. Sequence checks must prevent stale commands from undoing 3.
        await launcher.drainInReverseOrder()
        var status = await store.observationStatus()
        XCTAssertEqual(status.appliedSequence, expectedActiveSequence)
        XCTAssertTrue(status.isObserving)

        notificationCenter.post(name: .EKEventStoreChanged, object: eventStore)
        XCTAssertEqual(firstCallbackCount.value, 0)
        XCTAssertEqual(latestCallbackCount.value, 1)

        // Repeated starts update the relay but retain one NotificationCenter registration.
        store.startObserving { latestCallbackCount.increment() }
        store.startObserving { latestCallbackCount.increment() }
        await launcher.drainInReverseOrder()
        notificationCenter.post(name: .EKEventStoreChanged, object: eventStore)
        XCTAssertEqual(latestCallbackCount.value, 2)

        store.startObserving { firstCallbackCount.increment() } // older than final stop
        store.stopObserving()
        let expectedStoppedSequence = store.latestIssuedObservationSequence
        await launcher.drainInReverseOrder()
        status = await store.observationStatus()
        XCTAssertEqual(status.appliedSequence, expectedStoppedSequence)
        XCTAssertFalse(status.isObserving)

        notificationCenter.post(name: .EKEventStoreChanged, object: eventStore)
        XCTAssertEqual(firstCallbackCount.value, 0)
        XCTAssertEqual(latestCallbackCount.value, 2)
    }
}

private actor ConcurrentTransactionProbe {
    private var active = 0
    private var maximumConcurrent = 0
    private var completed = 0

    func enter() {
        active += 1
        maximumConcurrent = max(maximumConcurrent, active)
    }

    func leave() {
        active -= 1
        completed += 1
    }

    func result() -> (active: Int, maximumConcurrent: Int, completed: Int) {
        (active, maximumConcurrent, completed)
    }
}

private final class BufferedObservationCommandLauncher: ReminderObservationCommandLaunching, @unchecked Sendable {
    private let lock = NSLock()
    private var operations: [@Sendable () async -> Void] = []

    func launch(_ operation: @escaping @Sendable () async -> Void) {
        lock.lock()
        operations.append(operation)
        lock.unlock()
    }

    func drainInReverseOrder() async {
        lock.lock()
        let pending = operations.reversed()
        operations.removeAll()
        lock.unlock()

        for operation in pending {
            await operation()
        }
    }
}

private final class LockedInt: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func increment() {
        lock.lock()
        storage += 1
        lock.unlock()
    }
}

extension ReminderStoreSerializationTests {
    func testEventKitMissingResultIsAnErrorButEmptyListIsSuccessful() async throws {
        let unavailable = ReminderStore(eventStore: ReminderFetchResultStore(result: nil))
        do {
            _ = try await unavailable.fetchIncompleteReminders()
            XCTFail("An unavailable fetch must not publish an empty task snapshot")
        } catch ReminderStoreError.reminderFetchUnavailable {
            // The sync engine preserves its previous snapshot on errors.
        }

        let empty = ReminderStore(eventStore: ReminderFetchResultStore(result: []))
        let tasks = try await empty.fetchIncompleteReminders()
        XCTAssertTrue(tasks.isEmpty)
    }
}

private final class ReminderFetchResultStore: EKEventStore {
    private let result: [EKReminder]?

    init(result: [EKReminder]?) {
        self.result = result
        super.init()
    }

    override func fetchReminders(matching predicate: NSPredicate, completion: @escaping ([EKReminder]?) -> Void) -> Any {
        completion(result)
        return UUID()
    }
}
