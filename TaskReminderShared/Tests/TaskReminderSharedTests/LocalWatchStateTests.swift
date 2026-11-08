import Foundation
import XCTest
@testable import TaskReminderShared

final class LocalWatchStateTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testSnoozeTargetsOnlyOneBlockAndPreservesDeadline() throws {
        var state = LocalWatchState.examples(at: now)
        let old = state, first = state.blocks[0]
        try state.setReminder(blockID: first.id, date: now.addingTimeInterval(600), at: now)
        XCTAssertEqual(state.blocks[0].reminderOverride, now.addingTimeInterval(600))
        XCTAssertEqual(state.blocks[2], old.blocks[2])
        XCTAssertEqual(state.tasks[0].deadline, old.tasks[0].deadline)
        XCTAssertEqual(state.blocks[0].start, old.blocks[0].start)
    }

    func testSnoozeOutsideBlockIsRejectedWithoutChanges() {
        var state = LocalWatchState.examples(at: now)
        let old = state
        XCTAssertThrowsError(try state.setReminder(blockID: state.blocks[0].id, date: state.blocks[0].end, at: now))
        XCTAssertEqual(state, old)
    }

    func testProgressOneDoesNotCompleteTaskOrStep() throws {
        var state = LocalWatchState.examples(at: now)
        try state.setProgress(taskID: state.tasks[0].id, progress: 1)
        XCTAssertFalse(state.tasks[0].completed)
        XCTAssertFalse(state.tasks[0].steps[0].completed)
    }

    func testCompletingStepDoesNotCompleteParent() throws {
        var state = LocalWatchState.examples(at: now)
        try state.completeStep(taskID: state.tasks[0].id)
        XCTAssertEqual(state.tasks[0].nextStep?.title, "完成练习题")
        XCTAssertFalse(state.tasks[0].completed)
        XCTAssertEqual(state.tasks[0].progress, 0.4)
    }

    func testCompletionCancelsBothTaskNotificationsOnly() throws {
        var state = LocalWatchState.examples(at: now)
        let task = state.tasks[0].id
        XCTAssertEqual(state.notificationRequests(at: now).count, 3)
        try state.completeTask(taskID: task, at: now)
        let requests = state.notificationRequests(at: now)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests[0].taskID, state.tasks[1].id)
    }

    func testPauseAndDurationChangePreserveElapsedWorkAndPause() throws {
        var state = LocalWatchState.examples(at: now)
        try state.start(taskID: state.tasks[0].id, blockID: state.blocks[0].id, at: now)
        try state.pause(at: now.addingTimeInterval(120))
        try state.setDuration(taskID: state.tasks[0].id, minutes: 30, at: now.addingTimeInterval(600))
        let session = try XCTUnwrap(state.session)
        XCTAssertTrue(session.paused)
        XCTAssertEqual(session.remaining(at: now.addingTimeInterval(3600)), 1680)
        XCTAssertEqual(session.elapsed(at: now.addingTimeInterval(3600)), 120)
        XCTAssertNil(session.notificationDate)
    }

    func testDuplicateResumeDoesNotResetRunningTimer() throws {
        var state = LocalWatchState.examples(at: now)
        try state.start(taskID: state.tasks[0].id, blockID: nil, at: now)
        try state.resume(at: now.addingTimeInterval(300))
        XCTAssertEqual(state.session?.remaining(at: now.addingTimeInterval(300)), 1200)
    }

    func testTooShortDurationIsRejectedAtomically() throws {
        var state = LocalWatchState.examples(at: now)
        try state.start(taskID: state.tasks[0].id, blockID: nil, at: now)
        let old = state
        XCTAssertThrowsError(try state.setDuration(taskID: state.tasks[0].id, minutes: 1,
                                                  at: now.addingTimeInterval(120)))
        XCTAssertEqual(state, old)
    }

    func testRecoveryEndsOnlySessionAndContinueAddsFiveMinutes() throws {
        var state = LocalWatchState.examples(at: now)
        try state.start(taskID: state.tasks[0].id, blockID: state.blocks[0].id, at: now)
        XCTAssertTrue(state.recover(at: now.addingTimeInterval(1800)))
        XCTAssertTrue(state.session?.ended == true)
        XCTAssertFalse(state.tasks[0].completed)
        XCTAssertFalse(state.recover(at: now.addingTimeInterval(1900)))
        try state.continueFiveMinutes(at: now.addingTimeInterval(1800))
        XCTAssertEqual(state.session?.remaining(at: now.addingTimeInterval(1801)), 299)
        XCTAssertFalse(state.session?.ended == true)
    }

    func testCannotReplaceAnotherRunningSession() throws {
        var state = LocalWatchState.examples(at: now)
        try state.start(taskID: state.tasks[0].id, blockID: nil, at: now)
        let old = state
        XCTAssertThrowsError(try state.start(taskID: state.tasks[1].id, blockID: nil, at: now))
        XCTAssertEqual(state, old)
    }

    func testNotificationsUseStableBlockIdentitiesAndReplaceMovedTime() throws {
        var state = LocalWatchState.examples(at: now)
        let initial = state.notificationRequests(at: now)
        try state.setReminder(blockID: state.blocks[0].id, date: now.addingTimeInterval(700), at: now)
        let edited = state.notificationRequests(at: now)
        XCTAssertEqual(Set(initial.map(\.id)), Set(edited.map(\.id)))
        XCTAssertEqual(edited.first?.date, now.addingTimeInterval(700))
        XCTAssertNotEqual(initial[0].id, initial[2].id)
    }

    func testDeadlineEditDoesNotMovePlans() throws {
        var state = LocalWatchState.examples(at: now)
        let blocks = state.blocks
        try state.setDeadline(taskID: state.tasks[0].id, date: now.addingTimeInterval(9 * 3600))
        XCTAssertEqual(state.blocks, blocks)
    }

    func testDocumentPersistsDraftUndoAndTimerWithoutCommittingDraft() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        var state = LocalWatchState.examples(at: now)
        let original = state
        try state.start(taskID: state.tasks[0].id, blockID: nil, at: now)
        let draft = LocalWatchDraft(taskID: state.tasks[0].id, blockID: nil, kind: .progress,
                                    value: 80, date: now)
        let value = LocalWatchDocument(state: state, draft: draft, undo: original)
        let url = dir.appendingPathComponent("local.json")
        try value.save(to: url)
        let restored = try LocalWatchDocument.load(from: url)
        XCTAssertEqual(restored, value)
        XCTAssertEqual(restored.state.tasks[0].progress, 0.4)
        XCTAssertEqual(restored.draft?.value, 80)
        XCTAssertEqual(restored.state.session?.remaining(at: now.addingTimeInterval(60)), 1440)
    }

    func testCorruptLocalFileIsPreserved() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let bytes = Data("broken".utf8)
        try bytes.write(to: url)
        XCTAssertThrowsError(try LocalWatchDocument.load(from: url))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testInvalidLocalStateCannotBeSaved() throws {
        var state = LocalWatchState.examples(at: now)
        state.tasks[0].progress = .nan
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertThrowsError(try LocalWatchDocument(state: state).save(to: url))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}
