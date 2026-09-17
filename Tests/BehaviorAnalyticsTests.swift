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

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 7, day: 18, hour: 12))!
        let period = BehaviorReportPeriod.lastSevenCompleteDays(before: now, calendar: calendar)
        assert(period.start == calendar.date(from: DateComponents(year: 2026, month: 7, day: 11)), "Report should start seven complete days before today")
        assert(period.end == calendar.date(from: DateComponents(year: 2026, month: 7, day: 18)), "Report should end at the start of today")
        assert(!period.contains(period.end), "Report end should be exclusive")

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

        func event(
            id: String,
            type: BehaviorEventType,
            day: Int,
            hour: Int,
            difficulty: Int? = nil,
            priority: TaskPriority? = nil,
            credited: Double = 0,
            active: Double? = nil,
            estimated: Int? = nil
        ) -> BehaviorEvent {
            BehaviorEvent(
                id: UUID(),
                type: type,
                occurredAt: calendar.date(from: DateComponents(year: 2026, month: 7, day: day, hour: hour))!,
                itemID: id,
                itemKind: type == .quickTodoCompleted || type == .quickTodoReopened ? .quickTodo : .task,
                title: id,
                difficulty: difficulty,
                priority: priority,
                category: priority == nil ? nil : .wantTo,
                estimatedMinutes: estimated,
                progressBefore: nil,
                progressAfter: nil,
                creditedProgress: credited,
                activeSeconds: active,
                source: .app,
                dedupeKey: nil
            )
        }

        let events: [BehaviorEvent] = [
            event(id: "s1", type: .snoozed, day: 12, hour: 9, difficulty: 8),
            event(id: "s2", type: .snoozed, day: 13, hour: 10, difficulty: 8),
            event(id: "full1", type: .progress, day: 14, hour: 9, difficulty: 5, priority: .high, credited: 1, active: 3600, estimated: 60),
            event(id: "full2", type: .progress, day: 14, hour: 10, difficulty: 5, priority: .high, credited: 1, active: 3600, estimated: 60),
            event(id: "full3", type: .progress, day: 14, hour: 11, difficulty: 5, priority: .high, credited: 1, active: 3600, estimated: 60),
            event(id: "partial1", type: .progress, day: 14, hour: 12, difficulty: 5, priority: .high, credited: 0.3, active: 1800, estimated: 60),
            event(id: "partial2", type: .progress, day: 14, hour: 13, difficulty: 5, priority: .high, credited: 0.3, active: nil, estimated: 60),
            event(id: "quick1", type: .quickTodoCompleted, day: 14, hour: 8),
            event(id: "quick2", type: .quickTodoCompleted, day: 14, hour: 17),
            event(id: "quick2", type: .quickTodoReopened, day: 14, hour: 18),
            event(id: "quick2", type: .quickTodoCompleted, day: 14, hour: 19)
        ]

        let store = BehaviorAnalyticsStore(defaults: UserDefaults(suiteName: "BehaviorAnalyticsTests")!)
        let report = store.makeReport(for: period, events: events, calendar: calendar)
        assert(report.snoozes.first(where: { $0.difficulty == 8 })?.count == 2, "Snooze report should group counts by difficulty")
        let july14 = report.dailyCompletion.first { calendar.component(.day, from: $0.date) == 14 }
        assert(abs((july14?.mainProgressPercent ?? 0) - 360) < 0.001, "Three full tasks plus two 30 percent updates should total 360 percent")
        assert(july14?.quickTodoCount == 2, "A same-day reopen and recompletion should count the item once")

        let efficiency = report.efficiency.first { $0.difficulty == 5 && $0.priority == .high }
        let expectedProjected = (3 * 3600 + 1800) / 60 / 3.3
        assert(abs((efficiency?.projectedCompletionMinutes ?? 0) - expectedProjected) < 0.001, "Efficiency should use total active time divided by total timed progress")
        assert(efficiency?.sampleCount == 4, "Untimed progress should be excluded from efficiency samples")
        assert(report.hourlyCompletion.first?.hour == 8, "Hourly chart should start at the earliest completion hour")
        assert(report.hourlyCompletion.last?.hour == 19, "Hourly chart should end at the latest final completion hour")

        let mondayAtNine = calendar.date(from: DateComponents(year: 2026, month: 7, day: 13, hour: 9))!
        let mondayAtEight = calendar.date(from: DateComponents(year: 2026, month: 7, day: 13, hour: 8))!
        let scheduler = WeeklyReportScheduler.shared
        assert(scheduler.mostRecentOccurrence(now: mondayAtNine, weekday: 2, minutes: 540, calendar: calendar) == mondayAtNine, "Weekly occurrence should trigger at the configured boundary")
        let previousOccurrence = scheduler.mostRecentOccurrence(now: mondayAtEight, weekday: 2, minutes: 540, calendar: calendar)
        assert(previousOccurrence == calendar.date(from: DateComponents(year: 2026, month: 7, day: 6, hour: 9)), "Before the configured time, the previous weekly occurrence should be used")

        assert(SettingsModel().behaviorTrackingEnabled, "Behavior tracking should default to enabled")
        assert(SettingsModel().weeklyReportEnabled, "Weekly reports should default to enabled")
        assert(SettingsModel().weeklyReportWeekday == 2, "Weekly reports should default to Monday")
        assert(SettingsModel().weeklyReportTimeMinutes == 540, "Weekly reports should default to 09:00")

        print("BehaviorAnalyticsTests: \(passed)/\(passed + failed) passed")
        return (passed, failed)
    }
}
