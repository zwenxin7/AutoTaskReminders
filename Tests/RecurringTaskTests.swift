import Foundation
import SwiftUI
import XCTest
@testable import TaskReminder

@MainActor
final class RecurringTaskTests: XCTestCase {
    private let eastern = TimeZone(identifier: "America/New_York")!

    func testWeeklyAndBiweeklyUseCalendarDaysAcrossDaylightSavingTime() throws {
        var weekly = makeRule(first: day(2026, 3, 4))
        weekly.leadDays = 3
        weekly.dueMinutes = 23 * 60 + 59
        weekly.endDay = day(2026, 3, 18)
        XCTAssertEqual(weekly.nextReleaseDay, day(2026, 3, 1))
        weekly.enqueueReleased(asOf: day(2026, 3, 16))
        XCTAssertEqual(weekly.pending.map(\.dueDay), [day(2026, 3, 4), day(2026, 3, 11), day(2026, 3, 18)])
        XCTAssertNil(weekly.nextReleaseDay)
        let dates = weekly.pending.map { $0.dueDateComponents(in: weekly.calendar) }
        XCTAssertTrue(dates.allSatisfy { $0.hour == 23 && $0.minute == 59 && $0.timeZone == eastern })
        XCTAssertEqual(dates.map { eastern.secondsFromGMT(for: $0.date!) }, [-18_000, -14_400, -14_400])

        var biweekly = makeRule(first: day(2026, 10, 28))
        biweekly.cadence = .everyOtherWeek
        biweekly.endDay = day(2026, 11, 25)
        biweekly.enqueueReleased(asOf: day(2026, 12, 1))
        XCTAssertEqual(biweekly.pending.map(\.dueDay), [day(2026, 10, 28), day(2026, 11, 11), day(2026, 11, 25)])
        let dateOnly = try XCTUnwrap(biweekly.pending.first).dueDateComponents(in: biweekly.calendar)
        XCTAssertNil(dateOnly.hour)
        XCTAssertNil(dateOnly.timeZone)
    }

    func testRuleEditsPreserveReleasedDeadlinesAndUseNewCadenceForUpcomingTasks() throws {
        let store = RecurringTaskStore()
        store.load()
        let original = makeRule(first: day(2026, 3, 4))
        try store.save(original, original: nil, asOf: day(2026, 2, 15))
        var draft = try XCTUnwrap(store.rules.first)
        let openedRule = draft
        draft.cadence = .everyOtherWeek
        draft.leadDays = 0
        draft.dueMinutes = 12 * 60

        let editDay = day(2026, 3, 6)
        let preview = try store.preview(draft, original: openedRule, asOf: editDay)
        XCTAssertTrue(store.rules[0].pending.isEmpty, "Previewing an edit must not change the saved rule.")
        try store.save(draft, original: openedRule, asOf: editDay)
        let saved = try XCTUnwrap(store.rules.first)
        XCTAssertEqual(saved.pending.map(\.dueDay), [day(2026, 3, 4), day(2026, 3, 11)])
        XCTAssertTrue(saved.pending.allSatisfy { $0.dueMinutes == nil })
        XCTAssertEqual(saved.nextDueDay, day(2026, 3, 18))
        XCTAssertEqual(preview.nextReleaseDay, saved.nextReleaseDay)
        var next = saved
        next.enqueueReleased(asOf: day(2026, 4, 1))
        XCTAssertEqual(next.pending.suffix(2).map(\.dueDay), [day(2026, 3, 18), day(2026, 4, 1)])
        XCTAssertTrue(next.pending.suffix(2).allSatisfy { $0.dueMinutes == 12 * 60 })
    }

    func testCatchUpSurvivesRestartAndDeletionWithoutRecreatingAnOccurrence() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = RecurringTaskStore(fileURL: url)
        store.load()
        var rule = makeRule(first: day(2026, 11, 4))
        rule.endDay = day(2026, 12, 2)
        try store.save(rule, original: nil, asOf: day(2026, 10, 1))
        let writer = RecurringReminderFixture()

        let restarted = RecurringTaskStore(fileURL: url)
        let afterSleep = day(2026, 11, 20)
        let errors = await restarted.reconcile(using: writer, asOf: afterSleep) { _, _ in }
        XCTAssertEqual(errors, [])
        let firstCatchUp = await writer.creations()
        XCTAssertEqual(firstCatchUp.compactMap(\.dueDate.day), [4, 11, 18, 25])
        try await writer.completeReminder(withID: "recurring-1")
        try await writer.deleteReminder(withID: "recurring-2")
        try await writer.updateReminderDueDate(withID: "recurring-3", dueDate: day(2026, 11, 29))

        let reopened = RecurringTaskStore(fileURL: url)
        _ = await reopened.reconcile(using: writer, asOf: afterSleep) { _, _ in }
        _ = await reopened.reconcile(using: writer, asOf: day(2026, 11, 25)) { _, _ in }
        let allCreations = await writer.creations()
        XCTAssertEqual(allCreations.compactMap(\.dueDate.day), [4, 11, 18, 25, 2])
        let active = try await writer.fetchIncompleteReminders()
        XCTAssertEqual(Set(active.map(\.id)), ["recurring-3", "recurring-4", "recurring-5"])
        XCTAssertEqual(active.first { $0.id == "recurring-3" }?.dueDate, day(2026, 11, 29))
        try reopened.remove(rule.id)
        _ = await reopened.reconcile(using: writer, asOf: day(2026, 12, 25)) { _, _ in }
        let kept = try await writer.fetchIncompleteReminders()
        XCTAssertEqual(Set(kept.map(\.id)), Set(active.map(\.id)))
    }

    func testResumesFromStagedIdentityAndRetriesAfterListAndMetadataFailures() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let now = day(2026, 11, 20)
        let store = RecurringTaskStore(fileURL: url)
        store.load()
        let rule = makeRule(first: now)
        try store.save(rule, original: nil, asOf: now)
        let writer = RecurringReminderFixture()
        await writer.setWritableList("Other")
        let noList = await store.reconcile(using: writer, asOf: now) { _, _ in }
        XCTAssertEqual(noList.count, 1)
        XCTAssertEqual(store.rules.first?.pending.count, 2)
        let original = try XCTUnwrap(store.rules.first)
        var fixed = original
        fixed.listID = "Other"
        try store.save(fixed, original: original, asOf: now)
        await writer.interruptNextWrite(.afterStaging)
        let firstFailure = await store.reconcile(using: writer, asOf: now) { _, _ in }
        XCTAssertEqual(firstFailure.count, 1)
        XCTAssertFalse(store.unpreparedReminderIDs.isEmpty)
        let beforeNativeCommit = await writer.creations()
        XCTAssertTrue(beforeNativeCommit.isEmpty)

        let restarted = RecurringTaskStore(fileURL: url)
        await writer.interruptNextWrite(.afterCommit)
        let secondFailure = await restarted.reconcile(using: writer, asOf: now) { _, _ in }
        XCTAssertEqual(secondFailure.count, 1)
        let afterNativeCommit = await writer.creations()
        XCTAssertEqual(afterNativeCommit.count, 1)

        let restartedAgain = RecurringTaskStore(fileURL: url)
        let metadataFailure = await restartedAgain.reconcile(using: writer, asOf: now) { _, _ in
            throw RecurringFixtureError.interrupted
        }
        XCTAssertEqual(metadataFailure.count, 1)
        XCTAssertEqual(restartedAgain.unpreparedReminderIDs, ["recurring-2"])
        let beforeEdit = try XCTUnwrap(restartedAgain.rules.first)
        var update = beforeEdit
        update.durationMinutes = 75
        try restartedAgain.save(update, original: beforeEdit, asOf: now)
        var prepared: [String] = []
        var estimates: [Int] = []
        let recovered = await restartedAgain.reconcile(using: writer, asOf: now) { reminder, classification in
            prepared.append(reminder.id)
            estimates.append(classification.durationMinutes)
        }
        XCTAssertEqual(recovered, [])
        XCTAssertEqual(prepared, ["recurring-2", "recurring-3"])
        XCTAssertEqual(estimates, [30, 75], "Changing a rule must preserve the defaults of an already written reminder.")
        XCTAssertTrue(restartedAgain.unpreparedReminderIDs.isEmpty)
        let creations = await writer.creations()
        XCTAssertEqual(creations.map(\.listID), ["Other", "Other"])
    }

    func testSyncRecoversPermissionAndPublishesClassifiedTasksThroughNormalEntryPoint() async throws {
        let now = Date()
        let store = RecurringTaskStore()
        store.load()
        var rule = makeRule(first: now)
        rule.leadDays = 0
        rule.endDay = now
        rule.category = .wantTo
        rule.priority = .high
        rule.durationMinutes = 65
        try store.save(rule, original: nil, asOf: now)
        let writer = RecurringReminderFixture()
        await writer.setAccess(false)
        let stack = CoreDataStack(configuration: .inMemory())
        try await stack.prepare()
        let reconciler = ExternalSyncReconciler(
            operationStoreProvider: { SyncOperationStore(context: stack.viewContext) },
            reminderService: writer, reminderDeleter: writer, calendarService: RecurringCalendarFixture(),
            reminderModeProvider: { .shadow }, calendarModeProvider: { .shadow },
            completionRecognizer: { _, _ in false }
        )
        let engine = ReminderSyncEngine(
            reminderService: writer, recurringTasks: store, transferredQuickTodoLookup: { _ in nil },
            pendingTransferredQuickTodoProvider: { [] }, transferInFlightLookup: { _ in false },
            persistenceContext: stack.viewContext, reconcilerProvider: { reconciler }
        )
        var classificationRequests: [String] = []
        engine.onNewReminderDetected = { classificationRequests.append($0.id) }

        let denied = await engine.requestSyncAndWait(reason: .initial)
        XCTAssertEqual(denied, .authorizationDenied)
        XCTAssertEqual(store.rules.first?.pending.count, 1)
        await writer.setAccess(true)
        let recovered = await engine.requestSyncAndWait(reason: .wake)
        XCTAssertEqual(recovered, .succeeded)
        XCTAssertEqual(engine.allTasks.count, 1)
        let task = try XCTUnwrap(engine.allTasks.first)
        XCTAssertEqual(task.reminderListIdentifier, rule.listID)
        XCTAssertEqual(task.category, .wantTo)
        XCTAssertEqual(task.priority, .high)
        XCTAssertEqual(task.durationMinutes, 65)
        XCTAssertTrue(classificationRequests.isEmpty)
        XCTAssertTrue(engine.updateTaskMetadata(for: task.id, priority: nil, category: nil,
                                                durationMinutes: 85, difficulty: nil, progress: nil, status: nil))
        _ = await engine.requestSyncAndWait(reason: .periodic)
        XCTAssertEqual(engine.allTasks.first?.durationMinutes, 85)
        let creations = await writer.creations()
        XCTAssertEqual(creations.count, 1)
    }

    func testNativeEditorKeepsDateDraftUntilSave() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        for attribute in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: true), with: attribute)
        }
        let store = RecurringTaskStore()
        var changes = 0
        let view = RecurringTasksView(store: store, fetchLists: { [
            ReminderListSnapshot(calendarIdentifier: "School", title: "School")
        ] }) {
            changes += 1
        }
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 470, height: 440),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        func nodes(_ object: Any) -> [AnyObject] {
            let node = object as AnyObject
            return [node] + (node.accessibilityChildren?() ?? []).flatMap(nodes)
        }
        func settle() async throws {
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        func press(_ id: String) async throws {
            let button = try XCTUnwrap(nodes(window).first { $0.accessibilityIdentifier?() == id }, id)
            XCTAssertTrue(button.accessibilityPerformPress?() ?? false, id)
            try await settle()
        }
        func textFields(_ view: NSView) -> [NSTextField] {
            (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(textFields)
        }

        try await settle()
        try await press("recurring-task-add-rule")
        let field = try XCTUnwrap(textFields(try XCTUnwrap(window.contentView)).first {
            $0.placeholderString == "e.g. ECON assignment"
        })
        window.makeFirstResponder(field)
        let editor = try XCTUnwrap(window.fieldEditor(true, for: field) as? NSTextView)
        editor.insertText("PHIL reading", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try await settle()
        let deadline = try XCTUnwrap(nodes(window).first {
            $0.accessibilityLabel?() == "Recurring task deadline date"
        })
        XCTAssertTrue(deadline.accessibilityPerformIncrement?() ?? false)
        try await settle()
        XCTAssertTrue(store.rules.isEmpty)
        XCTAssertEqual(changes, 0)
        XCTAssertTrue(nodes(window).contains { $0.accessibilityIdentifier?() == "recurring-task-preview" })

        if let directory = ProcessInfo.processInfo.environment["TASKREMINDER_UI_OUTPUT"],
           let content = window.contentView, let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
            content.cacheDisplay(in: content.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(
                to: URL(fileURLWithPath: directory).appendingPathComponent("recurring-task-editor.png")
            )
        }

        try await press("recurring-task-save")
        let rule = try XCTUnwrap(store.rules.first)
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(rule.title, "PHIL reading")
        XCTAssertEqual(rule.listID, "School")
        let first = try XCTUnwrap(rule.calendar.date(byAdding: .day, value: 8,
                                                   to: rule.calendar.startOfDay(for: Date())))
        XCTAssertEqual(rule.nextDueDay, first)
        XCTAssertTrue(rule.pending.isEmpty)
    }

    private func makeRule(first: Date) -> RecurringTaskRule {
        var rule = RecurringTaskRule(now: first, timeZone: eastern)
        rule.title = "ECON assignment"
        rule.listID = "School"
        rule.listName = "School"
        rule.nextDueDay = rule.calendar.startOfDay(for: first)
        return rule
    }

    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = eastern
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }
}

private enum RecurringFixtureError: Error { case interrupted }

private actor RecurringReminderFixture: ReminderServicing, ReminderStateApplying, RecurringReminderWriting {
    enum Interruption { case afterStaging, afterCommit }

    private var granted = true
    private var writableList = "School"
    private var snapshots: [String: ReminderSnapshot] = [:]
    private var inserted: [RecurringReminderCreation] = []
    private var nextID = 0
    private var interruption: Interruption?

    func setAccess(_ value: Bool) { granted = value }
    func setWritableList(_ list: String) { writableList = list }
    func interruptNextWrite(_ point: Interruption) { interruption = point }
    func creations() -> [RecurringReminderCreation] { inserted }

    func ensureRecurringReminder(
        _ request: RecurringReminderCreation,
        record: @escaping @MainActor @Sendable (RecurringTaskNativeReference, Bool) throws -> Void
    ) async throws -> ReminderSnapshot? {
        if let reference = request.previousReference, let existing = snapshots[reference.id] {
            try await record(reference, true)
            return existing
        }
        if request.wasCommitted { return nil }
        guard request.listID == writableList else { throw RecurringTaskError.listUnavailable }
        nextID += 1
        let id = "recurring-\(nextID)"
        let reference = RecurringTaskNativeReference(id: id, externalID: nil, sourceID: nil)
        try await record(reference, false)
        let stop = interruption
        interruption = nil
        if stop == .afterStaging { throw RecurringFixtureError.interrupted }

        let snapshot = ReminderSnapshot(id: id, title: request.title, dueDate: request.dueDate.date,
                                        dueDateHasTime: request.dueDate.hour != nil, isCompleted: false,
                                        completionDate: nil, listIdentifier: request.listID, listName: request.listID)
        snapshots[id] = snapshot
        inserted.append(request)
        if stop == .afterCommit { throw RecurringFixtureError.interrupted }
        try await record(reference, true)
        return snapshot
    }

    func requestAccess() async throws -> Bool { granted }
    func fetchIncompleteReminders() async throws -> [ReminderSnapshot] { snapshots.values.filter { !$0.isCompleted } }
    func fetchCompletedReminders(starting: Date, ending: Date) async throws -> [ReminderSnapshot] {
        snapshots.values.filter(\.isCompleted)
    }
    func fetchReminder(withID id: String) async throws -> ReminderSnapshot? { snapshots[id] }
    func completeReminder(withID id: String) async throws {
        if let old = snapshots[id] {
            snapshots[id] = ReminderSnapshot(id: id, title: old.title, dueDate: old.dueDate,
                                             isCompleted: true, completionDate: Date(),
                                             listIdentifier: old.listIdentifier, listName: old.listName)
        }
    }
    func updateReminderDueDate(withID id: String, dueDate: Date?) async throws {
        if let old = snapshots[id] {
            snapshots[id] = ReminderSnapshot(id: id, title: old.title, dueDate: dueDate,
                                             isCompleted: old.isCompleted, completionDate: old.completionDate,
                                             listIdentifier: old.listIdentifier, listName: old.listName)
        }
    }
    func applyReminderState(_ payload: ReminderStateSyncPayload) async throws -> ReminderSnapshot {
        throw RecurringFixtureError.interrupted
    }
    func deleteReminder(withID id: String) async throws { snapshots.removeValue(forKey: id) }
    nonisolated func startObserving(onChange: @escaping @Sendable () -> Void) {}
    nonisolated func stopObserving() {}
}

private actor RecurringCalendarFixture: QuickTodoCalendarOperationServicing {
    func applyCalendarProjection(_ payload: QuickTodoCalendarProjectionSyncPayload, now: Date) async throws -> String {
        throw RecurringFixtureError.interrupted
    }
    func applyCalendarDelete(_ payload: QuickTodoCalendarDeleteSyncPayload, now: Date) async throws {}
    func observeCalendarEvent(eventID: String?, stableIdentity: String, now: Date) async throws -> QuickTodoCalendarEventSnapshot? {
        nil
    }
}
