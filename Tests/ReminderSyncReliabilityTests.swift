import XCTest
@testable import TaskReminder

final class ReminderSyncGateTests: XCTestCase {
    func testBusyRequestRequiresExactlyOneFollowUpPass() {
        var gate = CoalescingReminderSyncGate()

        XCTAssertTrue(gate.requestRun(), "The first request should own the sync loop")
        XCTAssertFalse(gate.requestRun(), "A request received while syncing should be coalesced")
        XCTAssertTrue(gate.finishPass(), "The active loop must perform a trailing pass")
        XCTAssertFalse(gate.finishPass(), "One busy request must require exactly one trailing pass")
        XCTAssertFalse(gate.isRunning)
    }

    func testMultipleBusyRequestsCoalesceIntoOneFollowUpPass() {
        var gate = CoalescingReminderSyncGate()

        XCTAssertTrue(gate.requestRun())
        XCTAssertFalse(gate.requestRun())
        XCTAssertFalse(gate.requestRun())
        XCTAssertFalse(gate.requestRun())

        XCTAssertTrue(gate.finishPass(), "All requests during one pass should produce a follow-up")
        XCTAssertFalse(gate.finishPass(), "The busy requests should coalesce rather than queue many passes")
        XCTAssertFalse(gate.isRunning)
    }
}

@MainActor
final class ReminderChangeDebouncerTests: XCTestCase {
    func testRapidNotificationsRunOnlyTheLatestTrailingAction() async {
        let latestActionRan = expectation(description: "latest trailing action ran")
        var executedActions: [Int] = []
        let debouncer = ReminderChangeDebouncer(
            delayNanoseconds: 1,
            sleeper: { _ in
                await Task.yield()
                try Task.checkCancellation()
            }
        )

        for action in 1...3 {
            debouncer.schedule {
                executedActions.append(action)
                if action == 3 {
                    latestActionRan.fulfill()
                }
            }
        }

        await fulfillment(of: [latestActionRan], timeout: 1.0)
        XCTAssertEqual(executedActions, [3], "A burst must retain its latest notification without running stale actions")
    }

    func testCancellationPreventsPendingAction() async {
        let sleeperObservedCancellation = expectation(description: "sleeper observed cancellation")
        var actionRan = false
        let debouncer = ReminderChangeDebouncer(
            delayNanoseconds: 1,
            sleeper: { _ in
                await Task.yield()
                do {
                    try Task.checkCancellation()
                } catch {
                    sleeperObservedCancellation.fulfill()
                    throw error
                }
            }
        )

        debouncer.schedule {
            actionRan = true
        }
        debouncer.cancel()

        await fulfillment(of: [sleeperObservedCancellation], timeout: 1.0)
        XCTAssertFalse(actionRan, "Cancelling the debouncer must prevent its pending action")
    }
}
