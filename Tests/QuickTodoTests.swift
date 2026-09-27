import Foundation
import CoreData
@testable import TaskReminder

struct QuickTodoTests {
    static func runAll() -> (passed: Int, failed: Int) {
        var passed = 0
        var failed = 0

        func assert(_ condition: Bool, _ name: String) {
            if condition {
                passed += 1
            } else {
                failed += 1
                print("FAIL: \(name)")
            }
        }

        let policy = QuickTodoReminderPolicy()
        let now = Date(timeIntervalSince1970: 1_000_000)
        let next = policy.nextReminder(after: now)
        assert(policy.intervalMinutes == 30, "Quick to-do interval should default to 30 minutes")
        assert(next.timeIntervalSince(now) == 1_800, "Next reminder should be exactly 30 minutes later")
        assert(
            QuickTodoReminderPolicy.intervalRangeMinutes == 1...1_440,
            "Quick to-do settings should support any interval from one minute to one day"
        )
        for minutes in [1, 17, 75, 240, 1_439, 1_440] {
            let configuredPolicy = QuickTodoReminderPolicy(intervalMinutes: minutes)
            assert(
                configuredPolicy.nextReminder(after: now).timeIntervalSince(now) == TimeInterval(minutes * 60),
                "Configured interval should schedule exactly \(minutes) minutes later"
            )
        }
        assert(
            QuickTodoReminderPolicy(intervalMinutes: 0).intervalMinutes == 1,
            "Quick to-do intervals should clamp to at least one minute"
        )
        assert(
            QuickTodoReminderPolicy(intervalMinutes: 2_000).intervalMinutes == 1_440,
            "Quick to-do intervals should clamp to at most one day"
        )

        let suiteName = "QuickTodoDeadlineStoreTests-\(UUID().uuidString)"
        let deadlineDefaults = UserDefaults(suiteName: suiteName)!
        deadlineDefaults.removePersistentDomain(forName: suiteName)
        let deadlineStore = QuickTodoReminderDeadlineStore(defaults: deadlineDefaults)
        deadlineStore.save(next)
        let restoredStore = QuickTodoReminderDeadlineStore(defaults: deadlineDefaults)
        assert(restoredStore.load() == next, "Reminder deadline should survive scheduler recreation")
        assert(restoredStore.load()! < next.addingTimeInterval(1), "An overdue restored deadline should not be moved forward")
        restoredStore.save(nil)
        assert(deadlineStore.load() == nil, "Clearing a deadline should persist across store instances")
        deadlineDefaults.removePersistentDomain(forName: suiteName)

        func shouldPresent(
            at date: Date = next,
            hasIncomplete: Bool = true,
            enabled: Bool = true,
            active: Bool = true,
            dnd: Bool = false,
            blocking: Bool = false,
            visible: Bool = false
        ) -> Bool {
            policy.shouldPresent(
                now: date,
                nextReminderAt: next,
                hasIncompleteItems: hasIncomplete,
                remindersEnabled: enabled,
                isWithinActiveTime: active,
                isInDND: dnd,
                hasBlockingPopup: blocking,
                isListVisible: visible
            )
        }

        assert(!shouldPresent(at: next.addingTimeInterval(-1)), "Reminder should not appear before 30 minutes")
        assert(shouldPresent(), "Reminder should appear at the 30-minute boundary")
        assert(!shouldPresent(hasIncomplete: false), "Empty list should not trigger reminders")
        assert(!shouldPresent(enabled: false), "Disabled reminders should not appear")
        assert(!shouldPresent(active: false), "Reminder should respect active hours")
        assert(!shouldPresent(dnd: true), "Reminder should respect DND")
        assert(!shouldPresent(blocking: true), "Another popup should defer the reminder")
        assert(!shouldPresent(visible: true), "Visible quick to-do window should not duplicate")
        assert(
            QuickTodoReminderPolicy.shouldDeferForBlockingPopup(
                manual: false,
                hasBlockingPopup: true
            ),
            "Automatic Small To-Dos should wait while another popup is visible"
        )
        assert(
            !QuickTodoReminderPolicy.shouldDeferForBlockingPopup(
                manual: true,
                hasBlockingPopup: true
            ),
            "A manual Small To-Dos request should open immediately"
        )

        let pending = QuickTodoItem(title: "Pending")
        let completed = QuickTodoItem(title: "Completed", completedAt: now)
        let archived = QuickTodoItem(title: "Archived", completedAt: now, archivedAt: next)
        assert(!pending.isCompleted, "Pending item should not be completed")
        assert(completed.isCompleted, "Completed item should report completed state")
        assert(completed.shouldArchive(before: next), "Yesterday's completed item should archive")
        assert(!completed.shouldArchive(before: now), "Today's completed item should remain visible")
        assert(!archived.shouldArchive(before: next), "Already archived item should not archive again")

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let calendarNow = calendar.date(from: DateComponents(year: 2026, month: 7, day: 18, hour: 15))!
        let pendingProjection = QuickTodoCalendarProjection.make(
            from: pending,
            now: calendarNow,
            calendar: calendar
        )
        assert(pendingProjection.title == "Pending", "Pending Small To-Dos should keep their title in Apple Calendar")
        assert(pendingProjection.startDate == calendar.startOfDay(for: calendarNow), "Pending Small To-Dos should appear on the current calendar day")
        assert(pendingProjection.endDate == calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: calendarNow)), "Small To-Dos should be one-day all-day Calendar entries")
        assert(pendingProjection.notes.contains("Status: Pending"), "Calendar notes should identify a pending Small To-Do")

        let completedProjection = QuickTodoCalendarProjection.make(
            from: completed,
            now: calendarNow,
            calendar: calendar
        )
        assert(completedProjection.title == "[Done] Completed", "Completed Small To-Dos should be marked done in Apple Calendar")
        assert(completedProjection.notes.contains("Status: Completed"), "Calendar notes should identify a completed Small To-Do")

        let linked = QuickTodoItem(
            title: "Linked",
            calendarEventID: "calendar-event-1",
            sourceReminderID: "apple-reminder-1",
            sourceReminderCleanupPending: true
        )
        do {
            let decoded = try JSONDecoder().decode(QuickTodoItem.self, from: JSONEncoder().encode(linked))
            assert(decoded.calendarEventID == "calendar-event-1", "Calendar event identifiers should persist with Small To-Dos")
            assert(decoded.sourceReminderID == "apple-reminder-1", "Source Reminder identifiers should persist with transferred Small To-Dos")
            assert(decoded.sourceReminderCleanupPending == true, "Pending source cleanup state should persist with transferred Small To-Dos")
            assert(decoded.needsSourceReminderCleanup, "A staged transfer should remain eligible for cleanup recovery")

            var legacyObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(linked)) as? [String: Any] ?? [:]
            legacyObject.removeValue(forKey: "calendarEventID")
            legacyObject.removeValue(forKey: "sourceReminderID")
            legacyObject.removeValue(forKey: "sourceReminderCleanupPending")
            let legacyData = try JSONSerialization.data(withJSONObject: legacyObject)
            let legacyItem = try JSONDecoder().decode(QuickTodoItem.self, from: legacyData)
            assert(legacyItem.calendarEventID == nil, "Small To-Dos saved before Calendar sync should still decode")
            assert(legacyItem.sourceReminderID == nil, "Small To-Dos saved before Reminder transfers should still decode")
            assert(legacyItem.sourceReminderCleanupPending == nil, "Small To-Dos saved before transfer recovery should still decode")
            assert(!legacyItem.needsSourceReminderCleanup, "Manual legacy Small To-Dos should not enter source cleanup")
        } catch {
            assert(false, "Calendar-linked Small To-Dos should encode and decode: \(error)")
        }

        let quickTodoAttributes = CoreDataStack.shared.createManagedObjectModel()
            .entitiesByName["QuickTodoEntity"]?
            .attributesByName
        let sourceReminderAttribute = quickTodoAttributes?["sourceReminderID"]
        assert(sourceReminderAttribute != nil, "QuickTodoEntity should include a source Reminder identifier")
        assert(sourceReminderAttribute?.attributeType == .stringAttributeType, "The source Reminder identifier should use a Core Data string attribute")
        assert(sourceReminderAttribute?.isOptional == true, "The source Reminder identifier should be optional for legacy and manually-created Small To-Dos")
        let cleanupPendingAttribute = quickTodoAttributes?["sourceReminderCleanupPending"]
        assert(cleanupPendingAttribute?.attributeType == .booleanAttributeType, "Source cleanup state should use a Core Data boolean attribute")
        assert(cleanupPendingAttribute?.isOptional == true, "Source cleanup state should be optional for legacy Small To-Dos")

        let legacyLinked = QuickTodoItem(title: "Legacy linked", sourceReminderID: "legacy-source")
        let finalizedLinked = QuickTodoItem(
            title: "Finalized linked",
            sourceReminderID: "finalized-source",
            sourceReminderCleanupPending: false
        )
        assert(legacyLinked.needsSourceReminderCleanup, "A legacy source-linked item without a cleanup marker should be recovered")
        assert(!finalizedLinked.needsSourceReminderCleanup, "A finalized source-linked item should leave the cleanup outbox")

        let defaultSettings = SettingsModel()
        assert(defaultSettings.quickTodoRemindersEnabled, "Quick to-do reminders should default to enabled")
        assert(defaultSettings.quickTodoReminderIntervalMinutes == 30, "Quick to-do interval should default to 30 minutes")

        do {
            let encoded = try JSONEncoder().encode(defaultSettings)
            var object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] ?? [:]
            object.removeValue(forKey: "quickTodoRemindersEnabled")
            object.removeValue(forKey: "quickTodoReminderIntervalMinutes")
            let legacyData = try JSONSerialization.data(withJSONObject: object)
            let decoded = try JSONDecoder().decode(SettingsModel.self, from: legacyData)
            assert(decoded.quickTodoRemindersEnabled, "Legacy settings should enable quick to-do reminders by default")
            assert(decoded.quickTodoReminderIntervalMinutes == 30, "Legacy settings should migrate to a 30-minute interval")
        } catch {
            assert(false, "Legacy settings should decode: \(error)")
        }

        print("QuickTodoTests: \(passed)/\(passed + failed) passed")
        return (passed, failed)
    }
}
