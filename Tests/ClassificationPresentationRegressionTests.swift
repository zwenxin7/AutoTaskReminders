import XCTest
import SwiftUI
@testable import TaskReminder

/// Regression coverage for the standard Apple Reminder classification protocol.
final class ClassificationPresentationRegressionTests: XCTestCase {
    func testRepeatedDetectionQueuesOneStandardClassification() {
        var queue = NewTaskClassificationQueue()
        let newlyCreatedReminder = TaskItem(
            id: "new-apple-reminder",
            title: "Classify me",
            reminderID: "new-apple-reminder"
        )

        // EventKit can notify more than once for the same save. The classification popup
        // protocol must still receive this reminder exactly once.
        XCTAssertTrue(queue.enqueue(newlyCreatedReminder))
        XCTAssertFalse(queue.enqueue(newlyCreatedReminder))
        XCTAssertEqual(queue.tasks, [newlyCreatedReminder])
        XCTAssertEqual(queue.first, newlyCreatedReminder)
    }

    @MainActor
    func testGlobalSnoozeAllowsNewReviewAndQueuedReviewButStillPausesTaskReminders() {
        let now = Date()
        let defaults = UserDefaults.standard
        let keys = ["taskReminderSettings", "dailyPlan.globalSnoozeUntil", "dailyPlan.calendarPlans.v1",
                    "dailyPlan.todayTaskIDs", "dailyPlan.recentlyProgressedTaskID"]
        let savedDefaults = keys.map { (key: $0, value: defaults.object(forKey: $0)) }
        let settings = SettingsManager.shared
        let oldSettings = settings.settings
        let engine = ReminderSyncEngine.shared
        let oldTasks = engine.allTasks
        let health = AppHealthState.shared
        let oldStorage = health.storage, oldReminders = health.reminders, oldPhase = health.lifecycle
        let oldSessionAvailable = health.isUserSessionAvailable
        let controller = AlertWindowController.shared
        let scheduler = TaskScheduler(stateStore: UserDefaultsSchedulerStateStore(), stateMode: .memoryOnly,
                                      nowProvider: { now }, hasClassificationMetadata: { _ in false },
                                      availabilityBlocks: {
                                          [AvailabilityBlock(startDate: Calendar.current.startOfDay(for: now),
                                              endDate: Calendar.current.date(bySettingHour: 23, minute: 59, second: 59, of: now)!,
                                              taskTypeListIDs: ["snooze-test-list"])]
                                      })
        defer {
            scheduler.stop()
            controller.closeAllPopups()
            engine.allTasks = oldTasks
            health.setStorage(oldStorage)
            health.setReminders(oldReminders)
            health.setLifecycle(oldPhase)
            health.setUserSessionAvailable(oldSessionAvailable)
            settings.settings = oldSettings
            for entry in savedDefaults {
                if let value = entry.value { defaults.set(value, forKey: entry.key) }
                else { defaults.removeObject(forKey: entry.key) }
            }
        }
        controller.closeAllPopups()
        settings.settings = SettingsModel()
        health.setStorage(.ready(lastSuccess: now))
        health.setReminders(.ready(lastSuccess: now))
        health.setLifecycle(.running)
        health.setUserSessionAvailable(true)
        defaults.removeObject(forKey: "dailyPlan.calendarPlans.v1")
        defaults.removeObject(forKey: "dailyPlan.recentlyProgressedTaskID")
        let snoozeUntil = now.addingTimeInterval(1800)
        DailyPlanManager.shared.globalSnoozeUntil = snoozeUntil
        let first = TaskItem(id: "snoozed-review-first", title: "First new Reminder")
        let second = TaskItem(id: "snoozed-review-second", title: "Second new Reminder")
        engine.allTasks = [first, second]
        scheduler.start()

        scheduler.enqueueNewTask(first)
        XCTAssertEqual(controller.popupHidesOnDeactivateForTesting(id: "form_\(first.id)"), false,
                       "A newly synced task must open review even during global reminder snooze")
        controller.closePopup(for: "form_\(first.id)")
        scheduler.skipNewTaskClassification(taskID: first.id)
        XCTAssertEqual(scheduler.eligibleClassificationTaskIDs(at: now), [],
                       "Review's own Skip remains independent of task reminder snooze")

        controller.showCelebration()
        scheduler.enqueueNewTask(second)
        XCTAssertNil(controller.popupHidesOnDeactivateForTesting(id: "form_\(second.id)"),
                     "New reviews still wait for an existing blocking popup")
        controller.closePopup(for: "celebration")
        scheduler.evaluateNow()
        XCTAssertEqual(controller.popupHidesOnDeactivateForTesting(id: "form_\(second.id)"), false,
                       "The periodic retry path must also open queued reviews during snooze")
        XCTAssertEqual(DailyPlanManager.shared.globalSnoozeUntil, snoozeUntil,
                       "Showing review must not cancel or shorten the task reminder snooze")
        controller.closePopup(for: "form_\(second.id)")
        scheduler.skipNewTaskClassification(taskID: second.id)

        let existing = TaskItem(id: "snoozed-existing-task", title: "Existing urgent task",
                                dueDate: now.addingTimeInterval(-86400), priority: .high,
                                reminderListIdentifier: "snooze-test-list")
        engine.allTasks = [existing]
        scheduler.evaluateNow()
        XCTAssertNil(controller.popupHidesOnDeactivateForTesting(id: existing.id),
                     "Ordinary task reminders must remain snoozed")
        DailyPlanManager.shared.globalSnoozeUntil = nil
        scheduler.evaluateNow()
        XCTAssertEqual(controller.popupHidesOnDeactivateForTesting(id: existing.id), false,
                       "The same task can remind again after the snooze ends")
    }

    func testTickPolicyForEveryPendingBlockingAndScheduleCombination() {
        for hasPendingClassification in [false, true] {
            for hasBlockingPopup in [false, true] {
                for isWithinActiveTime in [false, true] {
                    for isInDND in [false, true] {
                        let actual = TaskSchedulerTickPolicy.action(
                            hasPendingClassification: hasPendingClassification,
                            hasBlockingPopup: hasBlockingPopup,
                            isWithinActiveTime: isWithinActiveTime,
                            isInDND: isInDND
                        )
                        let expected: TaskSchedulerTickAction
                        if !isWithinActiveTime || isInDND {
                            expected = .stopForSchedule
                        } else if hasBlockingPopup {
                            expected = .waitForBlockingPopup
                        } else if hasPendingClassification {
                            expected = .presentClassification
                        } else {
                            expected = .continueRegularScheduling
                        }

                        XCTAssertEqual(
                            actual,
                            expected,
                            "Unexpected action for pending=\(hasPendingClassification), " +
                            "blocking=\(hasBlockingPopup), active=\(isWithinActiveTime), " +
                            "DND=\(isInDND)"
                        )
                    }
                }
            }
        }
    }

    func testInfoPlistIncludesLegacyAndFullRemindersPermissionDescriptions() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        let infoPlist = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("TaskReminder/App/Info.plist")
        let data = try Data(contentsOf: infoPlist)
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any]
        )

        for key in [
            "NSRemindersUsageDescription",
            "NSRemindersFullAccessUsageDescription"
        ] {
            let description = try XCTUnwrap(plist[key] as? String, "Missing \(key)")
            XCTAssertFalse(
                description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                "\(key) must explain why TaskReminder reads Apple Reminders"
            )
        }
    }

    @MainActor
    func testAutomaticPlanAndReminderPanelsStayVisibleWhenAppLosesFocus() {
        let controller = AlertWindowController.shared
        controller.closeAllPopups()
        defer { controller.closeAllPopups() }
        controller.showDailyPlan(today: [], later: [], onConfirm: { _ in })
        XCTAssertEqual(controller.popupHidesOnDeactivateForTesting(id: "daily_plan"), false)
        let task = TaskItem(id: "background-alert", title: "Stay visible")
        controller.showTaskAlert(
            for: task, onStart: { _ in true }, onUpdate: { _ in true },
            onSnooze: { _, _ in true }, onComplete: { _ in true }
        )
        XCTAssertEqual(controller.popupHidesOnDeactivateForTesting(id: task.id), false)
    }

    @MainActor
    func testPlanTodayLeavesMouseDraggingToItsTaskCards() throws {
        let controller = AlertWindowController()
        defer { controller.closeAllPopups() }
        let task = TaskItem(id: "plan-drag-regression", title: "Drag this task")
        controller.showDailyPlan(today: [task], later: [], onConfirm: { _ in })
        let hostingView = try XCTUnwrap(NSApp.windows.compactMap {
            $0.contentView as? NSHostingView<DailyPlanView>
        }.first { $0.rootView.initialToday.first?.id == task.id })
        let panel = try XCTUnwrap(hostingView.window)
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(
            panel.isMovableByWindowBackground,
            "Dragging a task card must reach its drag source, not move the Plan Today window"
        )
    }

    @MainActor
    func testBlockingPopupsClearedNotificationWaitsForLastVisiblePopup() async {
        let controller = AlertWindowController.shared
        controller.closeAllPopups()

        // Let any animation completion and notification queued by a previous UI test drain
        // before this test begins observing the shared controller.
        try? await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertFalse(controller.hasBlockingPopup())

        let noPrematureNotification = expectation(
            description: "Closing one of two popups must not announce that all popups cleared"
        )
        noPrematureNotification.isInverted = true
        let prematureObserver = NotificationCenter.default.addObserver(
            forName: .taskReminderBlockingPopupsDidClear,
            object: nil,
            queue: .main
        ) { _ in
            noPrematureNotification.fulfill()
        }
        defer {
            NotificationCenter.default.removeObserver(prematureObserver)
            controller.closeAllPopups()
        }

        controller.showCelebration()
        XCTAssertTrue(controller.showQuickTodoList(manual: true, onClose: {}))
        XCTAssertTrue(controller.isCelebrationVisible)
        XCTAssertTrue(controller.isQuickTodoVisible)

        controller.closePopup(for: "celebration")
        await fulfillment(of: [noPrematureNotification], timeout: 0.4)
        NotificationCenter.default.removeObserver(prematureObserver)
        XCTAssertTrue(controller.isQuickTodoVisible)

        let didClearLastPopup = expectation(
            description: "Closing the last blocking popup announces that classification can resume"
        )
        didClearLastPopup.assertForOverFulfill = true
        let finalObserver = NotificationCenter.default.addObserver(
            forName: .taskReminderBlockingPopupsDidClear,
            object: nil,
            queue: .main
        ) { _ in
            didClearLastPopup.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(finalObserver) }

        guard let quickTodoPanel = controller.quickTodoPanel else {
            return XCTFail("Expected a visible Small To-Dos panel")
        }
        quickTodoPanel.close()
        await fulfillment(of: [didClearLastPopup], timeout: 1.0)
        XCTAssertFalse(controller.hasBlockingPopup())
    }
}
