import XCTest
@testable import TaskReminder

final class TaskFormProgressionTests: XCTestCase {
    func testClassificationStartsWithNoSelectionsAndOnlyFirstStepVisible() {
        let progress = TaskClassificationProgress()

        XCTAssertNil(progress.mode)
        XCTAssertNil(progress.priority)
        XCTAssertNil(progress.category)
        XCTAssertFalse(progress.showsPriorityStep)
        XCTAssertFalse(progress.showsCategoryStep)
        XCTAssertFalse(progress.isComplete)
    }

    func testReminderSkipsPlanningClassificationAndCanContinueImmediately() {
        let progress = TaskClassificationProgress(mode: .reminder)

        XCTAssertFalse(progress.showsPriorityStep)
        XCTAssertFalse(progress.showsCategoryStep)
        XCTAssertTrue(progress.isComplete)
    }

    func testTaskStepsRevealOnlyAfterPriorChoice() {
        var progress = TaskClassificationProgress(mode: .task)
        XCTAssertTrue(progress.showsPriorityStep)
        XCTAssertFalse(progress.showsCategoryStep)
        XCTAssertFalse(progress.isComplete)

        progress.priority = .high
        XCTAssertTrue(progress.showsCategoryStep)
        XCTAssertFalse(progress.isComplete)

        progress.category = .mustDo
        XCTAssertTrue(progress.isComplete)
    }

    func testLowPriorityCannotCompleteAsMustDo() {
        let progress = TaskClassificationProgress(
            mode: .task,
            priority: .low,
            category: .mustDo
        )

        XCTAssertFalse(progress.categoryIsAvailable(.mustDo))
        XCTAssertTrue(progress.categoryIsAvailable(.wantTo))
        XCTAssertFalse(progress.isComplete)
    }

    @MainActor
    func testClassificationPanelStaysVisibleWhenAppDeactivates() {
        let controller = AlertWindowController.shared
        let task = TaskItem(id: "panel-space-test", title: "Stay visible")
        let panelID = "form_\(task.id)"

        controller.showTaskForm(
            for: task,
            onSave: { _, _ in true },
            onMoveToQuickTodos: {},
            onSkip: {}
        )
        defer { controller.closePopup(for: panelID) }

        XCTAssertEqual(
            controller.popupHidesOnDeactivateForTesting(id: panelID),
            false
        )
    }
}
