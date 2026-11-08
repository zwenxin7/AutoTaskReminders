import Foundation
import XCTest
@testable import TaskReminderShared

final class LocalReminderContentTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testNotificationRendersOfflineWithTaskAndExactBlock() throws {
        let state = LocalWatchState.examples(at: now)
        let block = state.blocks[2]
        let value = try XCTUnwrap(LocalReminderContent(state: state, taskID: block.taskID, blockID: block.id))
        let decoded = try LocalReminderContent.decode(value.encoded())
        XCTAssertEqual(decoded, value)
        XCTAssertEqual(decoded.blockID, block.id)
        XCTAssertEqual(decoded.plannedStart, block.start)
        XCTAssertEqual(decoded.plannedEnd, block.end)
        XCTAssertEqual(decoded.title, state.tasks[0].title)
        XCTAssertEqual(decoded.step, "抽样分布")
        XCTAssertEqual(decoded.progress, 0.4)
        XCTAssertEqual(decoded.deadline, state.tasks[0].deadline)
    }

    func testWrongTaskBlockAndDeletedBlockCannotBecomeReminder() {
        let state = LocalWatchState.examples(at: now)
        XCTAssertNil(LocalReminderContent(state: state, taskID: state.tasks[1].id, blockID: state.blocks[0].id))
        XCTAssertNil(LocalReminderContent(state: state, taskID: state.tasks[0].id, blockID: UUID()))
    }

    func testCompletedTaskDoesNotSupplyActionableNotification() throws {
        var state = LocalWatchState.examples(at: now)
        let block = state.blocks[0]
        try state.completeTask(taskID: block.taskID, at: now)
        XCTAssertNil(LocalReminderContent(state: state, taskID: block.taskID, blockID: block.id))
    }

    func testSessionNotificationCarriesElapsedWorkAndNotTaskCompletion() throws {
        var state = LocalWatchState.examples(at: now)
        let block = state.blocks[0]
        try state.start(taskID: block.taskID, blockID: block.id, at: now)
        try state.end(at: now.addingTimeInterval(120))
        let value = try XCTUnwrap(LocalReminderContent(state: state, taskID: block.taskID, blockID: block.id,
                                                      isSessionEnd: true, at: now.addingTimeInterval(600)))
        XCTAssertTrue(value.isSessionEnd)
        XCTAssertEqual(value.spentMinutes, 2)
        XCTAssertFalse(state.tasks[0].completed)
    }

    func testStandaloneTaskHasNoInventedPlannedTime() throws {
        let state = LocalWatchState.examples(at: now)
        let value = try XCTUnwrap(LocalReminderContent(state: state, taskID: state.tasks[0].id, blockID: nil))
        XCTAssertNil(value.blockID)
        XCTAssertNil(value.plannedStart)
        XCTAssertNil(value.plannedEnd)
        XCTAssertFalse(value.isSessionEnd)
    }
}
