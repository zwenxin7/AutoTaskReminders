import XCTest
@testable import TaskReminder

final class TaskFormProgressionTests: XCTestCase {
    func testClassificationStartsWithNoDefaultPoint() {
        let progress = TaskClassificationProgress()
        XCTAssertEqual(progress.mode, .task)
        XCTAssertNil(progress.assessment)
        XCTAssertFalse(progress.isComplete)
    }

    func testReminderCanContinueWithoutAPlotSelection() {
        XCTAssertTrue(TaskClassificationProgress(mode: .reminder).isComplete)
    }

    func testOnePointUnlocksExistingPlanningAndSave() {
        var progress = TaskClassificationProgress()
        progress.assessment = PriorityAssessment(importance: 0.1, urgency: 0.2)
        XCTAssertTrue(progress.isComplete)
        XCTAssertEqual(progress.assessment?.priority, .low)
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
