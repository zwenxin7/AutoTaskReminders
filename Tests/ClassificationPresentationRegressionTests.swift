import XCTest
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
            onSnooze: { _ in true }, onComplete: { _ in true }
        )
        XCTAssertEqual(controller.popupHidesOnDeactivateForTesting(id: task.id), false)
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
