import Foundation
import XCTest
@testable import TaskReminder

final class TaskHierarchyStorageTests: XCTestCase {
    private func temporaryStore() -> (TaskHierarchyStore, URL) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("hierarchy.json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        return (TaskHierarchyStore(fileURL: url), url)
    }

    @discardableResult
    private func stage(_ value: TaskHierarchyMetadata, id: String, notes: String?,
                       store: TaskHierarchyStore) throws -> TaskHierarchyNotes.Presentation {
        let previous = try store.record(for: id)
        let result = try TaskHierarchyNotes.presentation(value, in: notes, previous: previous)
        try store.stage(value, presentation: result, for: id, notes: notes)
        return result
    }

    func testLegacyMigrationReloadAndGroupingRetainUserNotesAndCompletedSteps() throws {
        let (store, url) = temporaryStore()
        let parent = TaskHierarchyMetadata()
        let child = TaskHierarchyMetadata(parentID: parent.id, order: 2048, parentTitle: "复习经济 FINAL")
        let userNotes = "Read chapter 3.\nhttps://example.org/reference\n  keep spaces  "
        let old = try TaskHierarchyNotes.writing(child, into: userNotes)
        let parentNotes = try stage(parent, id: "parent", notes: TaskHierarchyNotes.writing(parent, into: nil), store: store)
        let result = try stage(child, id: "child", notes: old, store: store)
        XCTAssertNil(parentNotes.notes)
        XCTAssertEqual(result.notes, userNotes + "\n\n所属任务：复习经济 FINAL")
        XCTAssertFalse(result.notes!.contains(child.id.uuidString))
        XCTAssertFalse(result.notes!.contains(TaskHierarchyNotes.opening))
        XCTAssertEqual(result.userNotes, userNotes)
        let reopened = TaskHierarchyStore(fileURL: url)
        let restored = try XCTUnwrap(reopened.record(for: "child"))
        XCTAssertEqual(restored.hierarchy, child)
        XCTAssertEqual(restored.renderedNotes, result.notes)
        let roots = TaskHierarchyRules.grouped([
            TaskItem(id: "parent", hierarchy: try reopened.record(for: "parent")?.hierarchy)
        ], completed: [TaskItem(id: "child", isCompleted: true, hierarchy: restored.hierarchy)])
        XCTAssertEqual(roots.first?.steps.map(\.id), ["child"])
        XCTAssertEqual(roots.first?.steps.first?.hierarchy?.order, 2048)
    }

    func testRenameDetachAndReattachPreserveExactUserNotesAndDoNotDuplicateSummary() throws {
        let (store, _) = temporaryStore()
        let userNotes = "所属任务：this is MY note\n  Keep this.  \n"
        var child = TaskHierarchyMetadata(parentID: UUID(), order: 1024, parentTitle: "Original")
        let first = try stage(child, id: "child", notes: userNotes, store: store)
        child.parentTitle = "Renamed"
        let renamed = try stage(child, id: "child", notes: first.notes, store: store)
        XCTAssertEqual(renamed.notes, userNotes + "\n\n所属任务：Renamed")
        let repeated = try stage(child, id: "child", notes: renamed.notes, store: store)
        XCTAssertEqual(repeated, renamed)
        child.parentID = nil; child.parentTitle = nil
        let detached = try stage(child, id: "child", notes: repeated.notes, store: store)
        XCTAssertEqual(detached.notes, userNotes)
        child.parentID = UUID(); child.parentTitle = "Other project"
        let attached = try stage(child, id: "child", notes: detached.notes, store: store)
        XCTAssertEqual(attached.notes, userNotes + "\n\n所属任务：Other project")
    }

    func testSaveFailureRecoveryRecognizesBothOldAndNewNativeNotes() throws {
        let (store, url) = temporaryStore()
        var child = TaskHierarchyMetadata(parentID: UUID(), parentTitle: "Old")
        let old = try stage(child, id: "child", notes: "User notes", store: store)
        child.parentTitle = "New"
        let desired = try stage(child, id: "child", notes: old.notes, store: store)
        // A crash may occur on either side of EventKit commit after the local file is saved.
        for actualNotes in [old.notes, desired.notes] {
            let reopened = TaskHierarchyStore(fileURL: url)
            let retried = try stage(child, id: "child", notes: actualNotes, store: reopened)
            XCTAssertEqual(retried.notes, "User notes\n\n所属任务：New")
            XCTAssertEqual(retried.userNotes, "User notes")
        }
    }

    func testDetachedWriteRetryRetainsOriginalUserNotes() throws {
        let (store, _) = temporaryStore()
        var child = TaskHierarchyMetadata(parentID: UUID(), parentTitle: "Parent")
        let attached = try stage(child, id: "child", notes: "  Original\n", store: store)
        child.parentID = nil; child.parentTitle = nil
        let detached = try stage(child, id: "child", notes: attached.notes, store: store)
        XCTAssertEqual(detached.notes, "  Original\n")
        XCTAssertEqual(try stage(child, id: "child", notes: attached.notes, store: store), detached)
    }

    func testExternalEditsRemainAndUntrackedReadableTextIsNeverMetadata() throws {
        let (store, _) = temporaryStore()
        let child = TaskHierarchyMetadata(parentID: UUID(), parentTitle: "Parent")
        let initial = try stage(child, id: "child", notes: "User note", store: store)
        let external = "Added above\n" + initial.notes! + "\nAdded below"
        let edited = try stage(child, id: "child", notes: external, store: store)
        XCTAssertTrue(edited.notes!.contains("Added above\nUser note"))
        XCTAssertTrue(edited.notes!.contains("Added below"))
        XCTAssertEqual(edited.notes!.components(separatedBy: "所属任务：Parent").count, 2)
        XCTAssertNil(TaskHierarchyNotes.read("所属任务：Parent"))
        XCTAssertNil(try store.record(for: "unrelated"))
    }

    func testMalformedOrNewerManagedNotesCannotBeRemovedByMigration() throws {
        let store = TaskHierarchyStore(fileURL: nil)
        let child = TaskHierarchyMetadata(parentID: UUID(), parentTitle: "Parent")
        for text in ["[TaskReminder linkage v1]\nnot JSON\n[/TaskReminder linkage]",
                     "[TaskReminder linkage v2]\nunknown\n[/TaskReminder linkage]",
                     "[TaskReminder linkage v1]\nunfinished"] {
            XCTAssertThrowsError(try stage(child, id: "child", notes: text, store: store))
            XCTAssertNil(try store.record(for: "child"))
        }
    }

    func testCorruptStorageCannotBeOverwrittenOrPermitLegacyCleanup() throws {
        let (store, url) = temporaryStore()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let broken = Data("not a valid relationship file".utf8)
        try broken.write(to: url)
        let child = TaskHierarchyMetadata(parentID: UUID(), parentTitle: "Parent")
        let legacy = try TaskHierarchyNotes.writing(child, into: "User notes")
        XCTAssertThrowsError(try stage(child, id: "child", notes: legacy, store: store))
        XCTAssertEqual(try Data(contentsOf: url), broken)
        XCTAssertEqual(TaskHierarchyNotes.read(legacy), child)
    }

    func testStorageWriteFailureDoesNotPublishRelationshipInMemory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TaskHierarchyStore(fileURL: dir.appendingPathComponent("hierarchy.json"))
        XCTAssertNil(try store.record(for: "child"))
        try Data("blocking file".utf8).write(to: dir)
        let child = TaskHierarchyMetadata(parentID: UUID(), parentTitle: "Parent")
        XCTAssertThrowsError(try stage(child, id: "child", notes: nil, store: store))
        XCTAssertNil(try store.record(for: "child"), "A failed atomic write must not publish its new record")
        XCTAssertEqual(try String(contentsOf: dir), "blocking file")
    }

    func testExternalIdentityRecoveryRequiresUniqueCalendarAndSourceMatch() throws {
        let store = TaskHierarchyStore(fileURL: nil)
        let child = TaskHierarchyMetadata(parentID: UUID(), parentTitle: "Parent")
        let presentation = try TaskHierarchyNotes.presentation(child, in: nil, previous: nil)
        try store.stage(child, presentation: presentation, for: "old-local-id", notes: nil,
                        externalIdentifier: "server-id", calendarIdentifier: "list", sourceIdentifier: "account")
        XCTAssertEqual(try store.record(for: "new-local-id", externalIdentifier: "server-id",
            calendarIdentifier: "list", sourceIdentifier: "account")?.hierarchy, child)
        XCTAssertNil(try store.record(for: "new-local-id", externalIdentifier: "server-id",
            calendarIdentifier: "other-list", sourceIdentifier: "account"))
        XCTAssertNil(try store.record(for: "new-local-id", externalIdentifier: "server-id"))
        let copy = TaskHierarchyMetadata(parentID: UUID(), parentTitle: "Other")
        try store.stage(copy, presentation: presentation, for: "copy", notes: nil,
                        externalIdentifier: "server-id", calendarIdentifier: "list", sourceIdentifier: "account")
        XCTAssertNil(try store.record(for: "unknown-local-id", externalIdentifier: "server-id",
            calendarIdentifier: "list", sourceIdentifier: "account"))
        XCTAssertEqual(try store.record(for: "old-local-id")?.hierarchy, child)
        try store.stage(child, presentation: presentation, for: "identical-copy", notes: nil,
                        externalIdentifier: "server-id", calendarIdentifier: "list", sourceIdentifier: "account")
        XCTAssertEqual(try store.record(for: "old-local-id")?.hierarchy, child)
        XCTAssertEqual(try store.record(for: "identical-copy")?.hierarchy, child)
    }
}
