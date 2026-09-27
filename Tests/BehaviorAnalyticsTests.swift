import Foundation
@testable import TaskReminder

struct BehaviorAnalyticsTests {
    @MainActor
    static func runAll() -> (passed: Int, failed: Int) {
        var passed = 0
        var failed = 0

        func assert(_ condition: Bool, _ name: String) {
            if condition { passed += 1 }
            else { failed += 1; print("FAIL: \(name)") }
        }

        assert(BehaviorAnalyticsStore.creditedProgress(after: 0.6, previousHigh: 0.3) == 0.3, "Progress should credit only the new high-water delta")
        assert(BehaviorAnalyticsStore.creditedProgress(after: 0.4, previousHigh: 0.6) == 0, "Progress decreases should not earn credit")
        assert(BehaviorAnalyticsStore.creditedProgress(after: 0.6, previousHigh: 0.6) == 0, "Returning to an old high should not earn credit")
        assert(abs(BehaviorAnalyticsStore.creditedProgress(after: 0.8, previousHigh: 0.6) - 0.2) < 0.0001, "A new high should earn only the additional progress")

        let completionDate = Date(timeIntervalSince1970: 1_721_337_600.125)
        let completionKey = BehaviorAnalyticsStore.externalCompletionDedupeKey(itemID: "reminder-1", completionDate: completionDate)
        assert(completionKey == BehaviorAnalyticsStore.externalCompletionDedupeKey(itemID: "reminder-1", completionDate: completionDate), "External completion dedupe keys should be stable")
        assert(completionKey != BehaviorAnalyticsStore.externalCompletionDedupeKey(itemID: "reminder-1", completionDate: completionDate.addingTimeInterval(1)), "A later external completion should have a distinct dedupe key")

        let wakeDate = Date(timeIntervalSince1970: 2_000)
        assert(MiniProgressController.resumedStartDate(elapsedTime: 125, now: wakeDate) == Date(timeIntervalSince1970: 1_875), "Wake should resume from saved active seconds instead of counting sleep time")

        assert(SettingsModel().behaviorTrackingEnabled, "Behavior tracking should default to enabled")

        print("BehaviorAnalyticsTests: \(passed)/\(passed + failed) passed")
        return (passed, failed)
    }
}
