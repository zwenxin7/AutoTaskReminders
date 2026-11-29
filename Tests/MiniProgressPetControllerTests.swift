import XCTest
@testable import TaskReminder

@MainActor
final class MiniProgressPetControllerTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        MiniProgressController.addGlobalClickMonitor = { _, _ in nil }
    }

    func testCollapseKeepsTimersAndCreatesExactlyOneSharedPet() {
        let controller = MiniProgressController()
        controller.onItemUpdated = { _, _ in true }
        defer { controller.closeAll() }

        XCTAssertTrue(controller.show(
            title: "First task",
            id: "pet-first",
            progress: 0.25,
            estimatedMinutes: 30,
            type: .task
        ))
        XCTAssertTrue(controller.show(
            title: "Second task",
            id: "pet-second",
            progress: 0.60,
            estimatedMinutes: 45,
            type: .task
        ))
        XCTAssertEqual(controller.activeTimerCountForTesting, 2)

        controller.collapseAllToPet(animated: false)
        controller.collapseAllToPet(animated: false)

        XCTAssertEqual(controller.petPanelCountForTesting, 1)
        XCTAssertTrue(controller.isPetVisibleForTesting)
        XCTAssertEqual(controller.petStateForTesting.taskCount, 2)
        XCTAssertEqual(controller.activeTimerCountForTesting, 2)
        XCTAssertNil(controller.visibleTaskIDForTesting)
        XCTAssertEqual(controller.petHidesOnDeactivateForTesting, false)
        XCTAssertEqual(controller.taskPanelHidesOnDeactivateForTesting(id: "pet-first"), false)
    }

    func testSelectorRestoresOnlyTheChosenTaskAndCompletionFallsBackToPet() {
        let controller = MiniProgressController()
        controller.onItemUpdated = { _, _ in true }
        defer { controller.closeAll() }
        _ = controller.show(
            title: "First task",
            id: "selector-first",
            progress: 0.10,
            estimatedMinutes: 20,
            type: .task
        )
        _ = controller.show(
            title: "Second task",
            id: "selector-second",
            progress: 0.40,
            estimatedMinutes: 20,
            type: .task
        )
        controller.collapseAllToPet(animated: false)

        controller.showPetSelector()
        XCTAssertTrue(controller.isPetSelectorVisibleForTesting)

        controller.restoreTask(id: "selector-first")
        XCTAssertEqual(controller.visibleTaskIDForTesting, "selector-first")
        XCTAssertFalse(controller.isPetVisibleForTesting)

        controller.closeWindow(id: "selector-first")
        XCTAssertTrue(controller.isPetVisibleForTesting)
        XCTAssertEqual(controller.petStateForTesting.tasks.map(\.id), ["selector-second"])

        controller.closeWindow(id: "selector-second")
        XCTAssertFalse(controller.isPetVisibleForTesting)
        XCTAssertEqual(controller.activeTimerCountForTesting, 0)
    }

    func testSleepWakeRetainsItemsAndRestartsTimersInPetMode() {
        let controller = MiniProgressController()
        controller.onItemUpdated = { _, _ in true }
        defer { controller.closeAll() }
        _ = controller.show(
            title: "Wake task",
            id: "sleep-wake-pet",
            progress: 0.30,
            estimatedMinutes: 30,
            type: .task
        )

        controller.prepareForSleep()
        XCTAssertNotNil(controller.activeItem(for: "sleep-wake-pet"))
        XCTAssertEqual(controller.activeTimerCountForTesting, 0)
        XCTAssertTrue(controller.isPetVisibleForTesting)

        controller.resumeAfterWake()
        XCTAssertEqual(controller.activeTimerCountForTesting, 1)
        XCTAssertTrue(controller.isPetVisibleForTesting)
        XCTAssertNil(controller.visibleTaskIDForTesting)
    }
}
