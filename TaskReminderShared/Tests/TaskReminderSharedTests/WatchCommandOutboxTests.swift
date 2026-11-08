import Foundation
import XCTest
@testable import TaskReminderShared

final class WatchCommandOutboxTests: XCTestCase {
    private func location() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("WatchOutboxTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("outbox.json")
    }

    private func command(id: UUID = UUID(), action: WatchAction = .setProgress(0.6)) -> WatchCommand {
        WatchCommand(id: id, taskID: UUID(), sourceDeviceID: UUID(), baseRevision: 7,
                     createdAt: Date(timeIntervalSince1970: 1_800_000_000.123), action: action)
    }

    func testQueuedCommandSurvivesProcessRecreation() async throws {
        let file = try location()
        let outbox = try WatchCommandOutbox(fileURL: file)
        let value = command()
        try await outbox.enqueue(value)
        let reopened = try WatchCommandOutbox(fileURL: file)
        let saved = await reopened.pendingCommands()
        XCTAssertEqual(saved.map(\.command), [value])
        XCTAssertEqual(saved.first?.state, .waitingForUpload)
    }

    func testUploadedIsStillPendingUntilMacAcknowledges() async throws {
        let file = try location()
        let outbox = try WatchCommandOutbox(fileURL: file)
        let value = command()
        try await outbox.enqueue(value)
        _ = try await outbox.markUploaded(commandID: value.id)
        let restored = try WatchCommandOutbox(fileURL: file)
        let uploaded = await restored.pendingCommands()
        XCTAssertEqual(uploaded.count, 1)
        XCTAssertEqual(uploaded.first?.state, .awaitingMacConfirmation)
        _ = try await restored.receive(.init(commandID: value.id, outcome: .applied(revision: 8)))
        let final = try WatchCommandOutbox(fileURL: file)
        let remaining = await final.pendingCommands()
        XCTAssertTrue(remaining.isEmpty)
    }

    func testDuplicateEnqueueIsIdempotentAcrossReload() async throws {
        let file = try location()
        let outbox = try WatchCommandOutbox(fileURL: file)
        let value = command()
        try await outbox.enqueue(value)
        try await outbox.enqueue(value)
        let restored = try WatchCommandOutbox(fileURL: file)
        try await restored.enqueue(value)
        let pending = await restored.pendingCommands()
        XCTAssertEqual(pending.count, 1)
    }

    func testReusingIDForDifferentPayloadFailsWithoutReplacingOriginal() async throws {
        let outbox = try WatchCommandOutbox(fileURL: location())
        let original = command()
        try await outbox.enqueue(original)
        let changed = command(id: original.id, action: .completeTask)
        do {
            try await outbox.enqueue(changed)
            XCTFail("Conflicting command ID was accepted")
        } catch { XCTAssertEqual(error as? WatchProtocolError, .duplicateCommandID) }
        let pending = await outbox.pendingCommands()
        XCTAssertEqual(pending.map(\.command), [original])
    }

    func testOfflineFailurePersistsAndCanRetry() async throws {
        let file = try location()
        let outbox = try WatchCommandOutbox(fileURL: file)
        let value = command()
        try await outbox.enqueue(value)
        _ = try await outbox.recordUploadFailure(commandID: value.id, message: "Offline")
        let restored = try WatchCommandOutbox(fileURL: file)
        var pending = await restored.pendingCommands()
        XCTAssertEqual(pending.first?.lastError, "Offline")
        XCTAssertEqual(pending.first?.state, .waitingForUpload)
        _ = try await restored.markUploaded(commandID: value.id)
        pending = await restored.pendingCommands()
        XCTAssertEqual(pending.first?.uploadAttempts, 2)
        XCTAssertEqual(pending.first?.state, .awaitingMacConfirmation)
        XCTAssertNil(pending.first?.lastError)
    }

    func testConflictAndRejectionRemainVisibleAndCannotAutoRetry() async throws {
        for outcome in [WatchCommandResult.Outcome.conflict(currentRevision: 9, reason: "Changed on Mac"),
                        .rejected(reason: "Task deleted")] {
            let file = try location()
            let outbox = try WatchCommandOutbox(fileURL: file)
            let value = command()
            try await outbox.enqueue(value)
            _ = try await outbox.receive(.init(commandID: value.id, outcome: outcome))
            let restored = try WatchCommandOutbox(fileURL: file)
            let pending = await restored.pendingCommands()
            XCTAssertEqual(pending.first?.state, .needsReview)
            XCTAssertNotNil(pending.first?.lastError)
            let retried = try await restored.markUploaded(commandID: value.id)
            XCTAssertFalse(retried)
        }
    }

    func testUnknownOrDuplicateAcknowledgementDoesNotRemoveOtherCommands() async throws {
        let outbox = try WatchCommandOutbox(fileURL: location())
        let first = command(), second = command()
        try await outbox.enqueue(first)
        try await outbox.enqueue(second)
        let unknown = try await outbox.receive(.init(commandID: UUID(), outcome: .applied(revision: 8)))
        XCTAssertFalse(unknown)
        _ = try await outbox.receive(.init(commandID: first.id, outcome: .applied(revision: 8)))
        let duplicate = try await outbox.receive(.init(commandID: first.id, outcome: .applied(revision: 8)))
        XCTAssertFalse(duplicate)
        let remaining = await outbox.pendingCommands()
        XCTAssertEqual(remaining.map(\.command), [second])
    }

    func testStaleAcknowledgementRetainsPendingCommand() async throws {
        let outbox = try WatchCommandOutbox(fileURL: location())
        let value = command()
        try await outbox.enqueue(value)
        do {
            _ = try await outbox.receive(.init(commandID: value.id, outcome: .applied(revision: 6)))
            XCTFail("Stale acknowledgement was accepted")
        } catch { XCTAssertEqual(error as? WatchProtocolError, .invalidAcknowledgementRevision) }
        let pending = await outbox.pendingCommands()
        XCTAssertEqual(pending.count, 1)
    }

    func testWriteFailureDoesNotPretendCommandWasRecorded() async throws {
        let file = try location()
        let outbox = try WatchCommandOutbox(fileURL: file)
        // Make the storage destination unwritable without relying on user permissions.
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        do {
            try await outbox.enqueue(command())
            XCTFail("Write to a directory succeeded")
        } catch { }
        let pending = await outbox.pendingCommands()
        XCTAssertTrue(pending.isEmpty)
    }

    func testCorruptOrFutureVersionFileIsNotSilentlyReset() throws {
        let file = try location()
        let corrupt = Data("not json".utf8)
        try corrupt.write(to: file)
        XCTAssertThrowsError(try WatchCommandOutbox(fileURL: file))
        XCTAssertEqual(try Data(contentsOf: file), corrupt)
        let future = Data("{\"version\":2,\"entries\":[]}".utf8)
        try future.write(to: file)
        XCTAssertThrowsError(try WatchCommandOutbox(fileURL: file)) {
            XCTAssertEqual($0 as? WatchProtocolError, .unsupportedOutboxVersion(2))
        }
        XCTAssertEqual(try Data(contentsOf: file), future)
    }

    func testIndependentBlocksAndCompletionIntentsRoundTripSeparately() throws {
        let morning = UUID(), evening = UUID(), step = UUID(), session = UUID()
        let actions: [WatchAction] = [
            .snooze(blockID: morning, until: Date(timeIntervalSince1970: 100)),
            .snooze(blockID: evening, until: Date(timeIntervalSince1970: 200)),
            .setProgress(1), .endSession(sessionID: session), .completeStep(stepID: step), .completeTask
        ]
        let encoded = try JSONEncoder().encode(actions)
        XCTAssertEqual(try JSONDecoder().decode([WatchAction].self, from: encoded), actions)
        XCTAssertNotEqual(actions[0], actions[1])
        XCTAssertNotEqual(actions[2], .completeTask)
        XCTAssertNotEqual(actions[3], .completeTask)
        XCTAssertNotEqual(actions[4], .completeTask)
    }

    func testInvalidCommandsDoNotReachDisk() async throws {
        let file = try location()
        let outbox = try WatchCommandOutbox(fileURL: file)
        let actions: [WatchAction] = [.setProgress(.nan), .setProgress(1.1),
                                     .startSession(sessionID: UUID(), blockID: nil, durationSeconds: 0),
                                     .setDeadline(nil, hasTime: true)]
        for action in actions {
            do { try await outbox.enqueue(command(action: action)); XCTFail("Invalid command accepted") }
            catch { }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testSnapshotBoundariesValidateBeforeUse() throws {
        let task = UUID()
        XCTAssertThrowsError(try WatchTaskSnapshot(id: task, title: "Example", progress: -.infinity,
                                                   revision: 0).validate())
        XCTAssertThrowsError(try WatchPlanBlockSnapshot(id: UUID(), taskID: task, start: Date(),
                                                        end: .distantPast, revision: 0).validate())
        let snapshot = WatchTaskSnapshot(id: task, title: "Example", progress: 1, revision: 2)
        try snapshot.validate()
        XCTAssertFalse(snapshot.isCompleted)
    }
}
