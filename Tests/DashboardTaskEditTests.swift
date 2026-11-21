import XCTest
import Combine
@testable import TaskReminder

@MainActor
final class DashboardTaskEditTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private func date(_ day: Int, hour: Int = 0, minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: minute))!
    }

    func testCollapseSavesChangedDeadlineAndDetailsExactlyOnce() {
        var edit = DashboardTaskEdit(task: TaskItem(id: "edit", dueDate: date(20)))
        var accepted: [TaskItem] = []
        edit.toggleExpanded { accepted.append($0); return true }
        XCTAssertTrue(edit.isExpanded)
        XCTAssertTrue(accepted.isEmpty)
        edit.task.dueDate = date(15)
        edit.task.priority = .high
        edit.task.difficulty = 9
        edit.task.durationMinutes = 90
        edit.toggleExpanded { accepted.append($0); return true }
        XCTAssertFalse(edit.isExpanded)
        XCTAssertEqual(accepted.count, 1)
        XCTAssertEqual(accepted.first?.dueDate, date(15))
        XCTAssertEqual(accepted.first?.priority, .high)
        XCTAssertEqual(accepted.first?.difficulty, 9)
        XCTAssertEqual(accepted.first?.durationMinutes, 90)
        XCTAssertEqual(accepted.first?.status, .pending)
        XCTAssertFalse(edit.hasChanges)
        edit.toggleExpanded { accepted.append($0); return true }
        edit.toggleExpanded { accepted.append($0); return true }
        XCTAssertEqual(accepted.count, 1, "Opening and closing unchanged details must not write again")
    }

    func testFailedCollapseRetainsDraftAndExpandedDetailsUntilRetrySucceeds() {
        var edit = DashboardTaskEdit(task: TaskItem(id: "retry", dueDate: date(20)))
        edit.toggleExpanded { _ in true }
        edit.task.dueDate = date(15)
        edit.toggleExpanded { _ in false }
        XCTAssertTrue(edit.isExpanded)
        XCTAssertTrue(edit.hasChanges)
        XCTAssertNotNil(edit.saveError)
        XCTAssertEqual(edit.task.dueDate, date(15))
        edit.toggleExpanded { _ in true }
        XCTAssertFalse(edit.isExpanded)
        XCTAssertFalse(edit.hasChanges)
        XCTAssertNil(edit.saveError)
    }

    func testUnchangedUndatedTaskDoesNotGainADeadlineOrGenerateAWrite() {
        var edit = DashboardTaskEdit(task: TaskItem(id: "undated"))
        var writes = 0
        edit.toggleExpanded { _ in writes += 1; return true }
        edit.toggleExpanded { _ in writes += 1; return true }
        XCTAssertNil(edit.task.dueDate)
        XCTAssertEqual(writes, 0)
    }

    func testRemovingDeadlineClearsTimeAndReminderOffsetBeforeSaving() {
        var edit = DashboardTaskEdit(task: TaskItem(
            id: "remove", dueDate: date(15, hour: 18), dueDateHasTime: true, reminderMinutesPrior: 15
        ))
        edit.task.dueDate = nil
        var accepted: TaskItem?
        XCTAssertTrue(edit.saveChanges { accepted = $0; return true })
        XCTAssertNil(accepted?.dueDate)
        XCTAssertEqual(accepted?.dueDateHasTime, false)
        XCTAssertNil(accepted?.reminderMinutesPrior)
    }

    func testSavingEditsPreservesNewerSyncedTitleListAndNotes() {
        let original = TaskItem(id: "merge", title: "Old title", dueDate: date(20))
        var edit = DashboardTaskEdit(task: original)
        edit.task.dueDate = date(15)
        edit.task.priority = .high
        var latest = original
        latest.title = "New synced title"
        latest.reminderListIdentifier = "new-list"
        latest.reminderListName = "New list"
        latest.status = .paused
        latest.timeSegments = [ProgressSegment(timestamp: date(13), progress: 0, note: "New synced note")]
        let updated = DashboardTaskEdit.applyingEdits(edit.preparedTask, to: latest)
        XCTAssertEqual(updated.dueDate, date(15))
        XCTAssertEqual(updated.priority, .high)
        XCTAssertEqual(updated.title, latest.title)
        XCTAssertEqual(updated.reminderListIdentifier, latest.reminderListIdentifier)
        XCTAssertEqual(updated.timeSegments, latest.timeSegments)
        XCTAssertEqual(updated.status, .paused)
    }

    func testExpandedDeadlineEditorSavesProgressAndKeepsDetailsOpen() {
        var edit = DashboardTaskEdit(task: TaskItem(
            id: "side-edit", dueDate: date(15, hour: 18), dueDateHasTime: true, reminderMinutesPrior: 15
        ), initiallyExpanded: true)
        XCTAssertTrue(edit.isExpanded)
        XCTAssertFalse(edit.hasChanges)
        edit.task.progress = 0.45
        var accepted: TaskItem?
        XCTAssertTrue(edit.saveChanges { accepted = $0; return true })
        XCTAssertEqual(accepted?.progress, 0.45)
        XCTAssertEqual(accepted?.dueDate, date(15, hour: 18))
        XCTAssertEqual(accepted?.reminderMinutesPrior, 15)
        XCTAssertTrue(edit.isExpanded)
        XCTAssertFalse(edit.hasChanges)
    }

    func testExplicitSaveCommitsMultipleAdjustmentsAndRefreshKeepsEditorOpen() {
        let original = TaskItem(id: "explicit-save", dueDate: date(20), durationMinutes: 30)
        var edit = DashboardTaskEdit(task: original, initiallyExpanded: true)
        edit.task.durationMinutes = 31
        edit.task.durationMinutes = 32
        edit.task.dueDate = date(22)
        edit.task.progress = 0.4
        var latest = original
        latest.title = "Synced while editing"
        latest.lastModifiedAt = date(21, hour: 12)
        edit.receive(latest)
        XCTAssertTrue(edit.isExpanded)
        XCTAssertTrue(edit.hasChanges)
        XCTAssertEqual(latest.durationMinutes, 30, "Adjustments must remain in the draft")

        var writes = 0
        XCTAssertTrue(edit.saveChanges { updated in
            writes += 1
            latest = DashboardTaskEdit.applyingEdits(updated, to: latest)
            latest.lastModifiedAt = date(21, hour: 13)
            return true
        })
        edit.receive(latest)
        XCTAssertEqual(latest.durationMinutes, 32)
        XCTAssertEqual(latest.dueDate, date(22))
        XCTAssertEqual(latest.progress, 0.4)
        XCTAssertEqual(edit.task.title, "Synced while editing")
        XCTAssertTrue(edit.isExpanded, "Save and its sync refresh must keep details open")
        XCTAssertFalse(edit.hasChanges)
        edit.toggleExpanded { _ in writes += 1; return true }
        XCTAssertFalse(edit.isExpanded)
        XCTAssertEqual(writes, 1, "Closing after Save must not write twice")
    }

    func testLiveProgressUpdatesKeepUnsavedDeadlineEditsAndInspectorOpen() {
        let original = TaskItem(id: "live", dueDate: date(15), progress: 0.1)
        var edit = DashboardTaskEdit(task: original, initiallyExpanded: true)
        edit.task.dueDate = date(18, hour: 18)
        edit.task.dueDateHasTime = true
        edit.task.reminderMinutesPrior = 15
        var latest = original
        latest.progress = 0.3
        latest.status = .inProgress
        latest.title = "Updated live title"
        edit.receive(latest)
        XCTAssertTrue(edit.isExpanded)
        XCTAssertTrue(edit.hasChanges)
        XCTAssertEqual(edit.task.dueDate, date(18, hour: 18))
        XCTAssertTrue(edit.task.dueDateHasTime)
        XCTAssertEqual(edit.task.reminderMinutesPrior, 15)
        XCTAssertEqual(edit.task.progress, 0.3)
        XCTAssertEqual(edit.task.status, .inProgress)
        XCTAssertEqual(edit.task.title, latest.title)
        edit.task.progress = 0.6
        latest.progress = 0.4
        edit.receive(latest)
        XCTAssertEqual(edit.task.progress, 0.6, "The progress slider draft must survive a live update too")
    }

    func testDeadlineTaskActionsPublishProgressAndCompletionForTheSameTask() async throws {
        let stack = CoreDataStack(configuration: .inMemory())
        try await stack.prepare()
        let original = TaskItem(
            id: "deadline-actions", title: "Work through the deadline column", reminderID: "deadline-actions",
            dueDate: date(15, hour: 18), dueDateHasTime: true, reminderMinutesPrior: 15, progress: 0.1
        )
        let service = TaskEditReminderService(snapshot: ReminderSnapshot(
            id: original.id, title: original.title, dueDate: original.dueDate,
            dueDateHasTime: true, reminderMinutesPrior: 15, isCompleted: false, completionDate: nil,
            listIdentifier: nil, listName: nil
        ))
        let reconciler = ExternalSyncReconciler(
            operationStoreProvider: { SyncOperationStore(context: stack.viewContext) },
            reminderService: service, reminderDeleter: service, calendarService: TaskEditCalendarService(),
            reminderModeProvider: { .shadow }, calendarModeProvider: { .legacy },
            completionRecognizer: { _, _ in false }
        )
        defer { reconciler.stop() }
        let engine = ReminderSyncEngine(
            reminderService: service, persistenceContext: stack.viewContext,
            reminderSyncModeProvider: { .active }, reconcilerProvider: { reconciler }
        )
        engine.allTasks = [original]
        var edit = DashboardTaskEdit(task: original, initiallyExpanded: true)
        XCTAssertTrue(engine.updateTask(edit.preparedTask, status: .inProgress))
        XCTAssertEqual(engine.allTasks.first?.status, .inProgress)
        edit = DashboardTaskEdit(task: try XCTUnwrap(engine.allTasks.first), initiallyExpanded: true)
        edit.task.progress = 0.6
        XCTAssertTrue(edit.saveChanges { engine.updateTask($0, status: .inProgress) })
        let updated = try XCTUnwrap(engine.allTasks.first)
        XCTAssertEqual(updated.id, original.id)
        XCTAssertEqual(updated.progress, 0.6)
        let now = date(13, hour: 10)
        let cutoff = DeadlineColumnRules.cutoff(for: .nextDays(5), now: now, calendar: calendar)
        XCTAssertEqual(DeadlineColumnRules.tasks(engine.allTasks, through: cutoff, now: now, calendar: calendar).upcoming.first?.progress, 0.6)
        // Complete with an unsaved date edit, just like the column's Mark Complete button.
        edit.task.dueDate = date(18, hour: 18)
        let completed = DashboardTaskEdit.applyingEdits(edit.preparedTask, to: updated)
        XCTAssertTrue(engine.completeTask(completed))
        XCTAssertTrue(engine.allTasks.isEmpty)
        XCTAssertTrue(DeadlineColumnRules.tasks(engine.allTasks, through: cutoff, now: now, calendar: calendar).upcoming.isEmpty)
        let record = try XCTUnwrap(SyncOperationStore(context: stack.viewContext).fetch(
            coalescingKey: SyncOperationKey.reminderState(original.reminderID)
        ))
        guard case .reminderState(let payload) = record.payload else { return XCTFail("Expected Reminder state") }
        XCTAssertEqual(payload.dueDate, .set(date(18, hour: 18)))
        XCTAssertEqual(payload.completion, .set(isCompleted: true, completionDate: nil))
        let outcome = await engine.requestSyncAndWait(reason: .manual)
        XCTAssertEqual(outcome, .succeeded)
        XCTAssertTrue(engine.allTasks.isEmpty, "An old external snapshot must not resurrect the completed task")
    }

    func testReminderProgressDraftKeepsSyncedDeadlineAndOnlyQueuesExplicitScheduleChanges() async throws {
        let stack = CoreDataStack(configuration: .inMemory())
        try await stack.prepare()
        let original = TaskItem(
            id: "popup-progress", reminderID: "popup-progress",
            dueDate: date(15, hour: 18), dueDateHasTime: true, reminderMinutesPrior: 15
        )
        var latest = original
        latest.dueDate = date(16, hour: 19)
        latest.reminderMinutesPrior = 30
        let service = TaskEditReminderService(snapshot: ReminderSnapshot(
            id: latest.id, title: latest.title, dueDate: latest.dueDate, dueDateHasTime: true,
            reminderMinutesPrior: 30, isCompleted: false, completionDate: nil,
            listIdentifier: nil, listName: nil
        ))
        let outbox = SyncOperationStore(context: stack.viewContext)
        let reconciler = ExternalSyncReconciler(
            operationStoreProvider: { outbox }, reminderService: service, reminderDeleter: service,
            calendarService: TaskEditCalendarService(), reminderModeProvider: { .shadow }
        )
        defer { reconciler.stop() }
        let engine = ReminderSyncEngine(
            reminderService: service, persistenceContext: stack.viewContext,
            reminderSyncModeProvider: { .shadow }, reconcilerProvider: { reconciler }
        )
        engine.allTasks = [latest]
        var draft = TaskFieldDraft(original)
        draft.edited.progress = 0.4

        XCTAssertTrue(engine.updateTask(draft.merging(into: latest)))
        XCTAssertEqual(engine.allTasks.first?.dueDate, latest.dueDate)
        XCTAssertEqual(engine.allTasks.first?.reminderMinutesPrior, 30)
        XCTAssertEqual(engine.allTasks.first?.progress, 0.4)
        let key = SyncOperationKey.reminderState(latest.reminderID)
        guard case .reminderState(let progress) = try outbox.fetch(coalescingKey: key)?.payload else {
            return XCTFail("Expected Reminder state")
        }
        XCTAssertEqual(progress.dueDate, .unchanged)
        XCTAssertNil(progress.alarm)

        draft.edited.dueDate = date(17, hour: 20)
        XCTAssertTrue(engine.updateTask(draft.merging(into: latest)))
        var afterEdit = try XCTUnwrap(engine.allTasks.first)
        afterEdit.progress = 0.5
        XCTAssertTrue(engine.updateTask(afterEdit))
        guard case .reminderState(let combined) = try outbox.fetch(coalescingKey: key)?.payload else {
            return XCTFail("Expected coalesced Reminder state")
        }
        XCTAssertEqual(combined.dueDate, .set(date(17, hour: 20)))
        XCTAssertEqual(combined.alarm, .set(minutesPrior: 30))
    }

    func testCollapsingEditedTaskPublishesFreshDeadlineSnapshotAndSurvivesStaleExternalSync() async throws {
        let stack = CoreDataStack(configuration: .inMemory())
        try await stack.prepare()
        let original = TaskItem(
            id: "deadline-edit", title: "Edit after creation", reminderID: "deadline-edit",
            dueDate: date(20, hour: 18, minute: 35), dueDateHasTime: true, reminderMinutesPrior: 15
        )
        let oldSnapshot = ReminderSnapshot(
            id: original.id, title: original.title,
            dueDate: original.dueDate, dueDateHasTime: original.dueDateHasTime,
            reminderMinutesPrior: original.reminderMinutesPrior, isCompleted: false, completionDate: nil,
            listIdentifier: nil, listName: nil
        )
        let service = TaskEditReminderService(snapshot: oldSnapshot)
        let reconciler = ExternalSyncReconciler(
            operationStoreProvider: { SyncOperationStore(context: stack.viewContext) },
            reminderService: service, reminderDeleter: service,
            calendarService: TaskEditCalendarService(),
            reminderModeProvider: { .shadow }, calendarModeProvider: { .legacy },
            completionRecognizer: { _, _ in false }
        )
        defer { reconciler.stop() }
        let engine = ReminderSyncEngine(
            reminderService: service, persistenceContext: stack.viewContext,
            reminderSyncModeProvider: { .active }, reconcilerProvider: { reconciler }
        )
        engine.allTasks = [original]
        let now = date(13, hour: 10)
        let cutoff = DeadlineColumnRules.cutoff(for: .nextDays(5), now: now, calendar: calendar)
        XCTAssertTrue(DeadlineColumnRules.tasks(engine.allTasks, through: cutoff, now: now, calendar: calendar).upcoming.isEmpty)
        var published: [TaskItem] = []
        let observation = engine.$allTasks.sink { published = $0 }
        defer { observation.cancel() }
        var edit = DashboardTaskEdit(task: original)
        edit.toggleExpanded { _ in XCTFail("Opening details must not save"); return false }
        edit.task.dueDate = DueDateEditorRules.selectingDate(
            date(15), existingDueDate: edit.task.dueDate,
            hasSpecificTime: edit.task.dueDateHasTime, calendar: calendar
        )
        edit.task.priority = .high
        edit.task.category = .wantTo
        edit.task.difficulty = 8
        edit.task.durationMinutes = 75
        edit.toggleExpanded { engine.updateTask($0, status: $0.status) }
        XCTAssertFalse(edit.isExpanded)
        let latest = try XCTUnwrap(published.first)
        XCTAssertEqual(latest.dueDate, date(15, hour: 18, minute: 35))
        XCTAssertTrue(latest.dueDateHasTime)
        XCTAssertEqual(latest.reminderMinutesPrior, 15)
        XCTAssertEqual(latest.priority, .high)
        XCTAssertEqual(latest.category, .wantTo)
        XCTAssertEqual(latest.difficulty, 8)
        XCTAssertEqual(latest.durationMinutes, 75)
        XCTAssertEqual(latest.status, .pending)
        XCTAssertEqual(DeadlineColumnRules.tasks(published, through: cutoff, now: now, calendar: calendar).upcoming.map(\.id), [original.id])
        let outcome = await engine.requestSyncAndWait(reason: .manual)
        XCTAssertEqual(outcome, .succeeded)
        let afterSync = try XCTUnwrap(engine.allTasks.first)
        XCTAssertEqual(afterSync.dueDate, latest.dueDate)
        XCTAssertEqual(afterSync.priority, latest.priority)
        XCTAssertEqual(afterSync.category, latest.category)
        XCTAssertEqual(afterSync.difficulty, latest.difficulty)
        XCTAssertEqual(afterSync.durationMinutes, latest.durationMinutes)
        XCTAssertEqual(DeadlineColumnRules.tasks(engine.allTasks, through: cutoff, now: now, calendar: calendar).upcoming.map(\.id), [original.id])
    }

    func testSyncedDeadlineChangeSurvivesUnsavedReminderOffsetDraft() {
        let original = TaskItem(
            id: "sync-deadline", dueDate: date(15, hour: 18), dueDateHasTime: true, reminderMinutesPrior: 15
        )
        var edit = DashboardTaskEdit(task: original, initiallyExpanded: true)
        edit.task.reminderMinutesPrior = 30
        var latest = original
        latest.dueDate = date(18, hour: 9)
        latest.lastModifiedAt = date(17, hour: 8)
        edit.receive(latest)

        XCTAssertEqual(edit.task.dueDate, date(18, hour: 9), "A synced deadline must survive an unsaved offset draft")
        XCTAssertTrue(edit.task.dueDateHasTime)
        XCTAssertEqual(edit.task.reminderMinutesPrior, 30)

        let saved = DashboardTaskEdit.applyingEdits(edit.preparedTask, to: latest)
        XCTAssertEqual(saved.dueDate, date(18, hour: 9))
        XCTAssertTrue(saved.dueDateHasTime)
        XCTAssertEqual(saved.reminderMinutesPrior, 30)
    }

    func testSyncedReminderOffsetSurvivesUnsavedDeadlineDraft() {
        let original = TaskItem(
            id: "sync-offset", dueDate: date(15, hour: 18), dueDateHasTime: true, reminderMinutesPrior: 15
        )
        var edit = DashboardTaskEdit(task: original, initiallyExpanded: true)
        edit.task.dueDate = date(20, hour: 18)
        var latest = original
        latest.reminderMinutesPrior = 60
        edit.receive(latest)

        XCTAssertEqual(edit.task.dueDate, date(20, hour: 18), "The deadline draft must stay in the editor")
        XCTAssertEqual(edit.task.reminderMinutesPrior, 60, "A synced offset must survive an unsaved deadline draft")

        let saved = DashboardTaskEdit.applyingEdits(edit.preparedTask, to: latest)
        XCTAssertEqual(saved.dueDate, date(20, hour: 18))
        XCTAssertEqual(saved.reminderMinutesPrior, 60)
    }

    func testExternallyRemovedDeadlineIsNotResurrectedByOffsetDraft() {
        let original = TaskItem(
            id: "removed-deadline", dueDate: date(15, hour: 18), dueDateHasTime: true, reminderMinutesPrior: 15
        )
        var edit = DashboardTaskEdit(task: original, initiallyExpanded: true)
        edit.task.reminderMinutesPrior = 30
        var latest = original
        latest.dueDate = nil
        latest.dueDateHasTime = false
        latest.reminderMinutesPrior = nil
        edit.receive(latest)

        XCTAssertNil(edit.task.dueDate, "A deadline removed elsewhere must not be resurrected by an offset draft")
        XCTAssertFalse(edit.task.dueDateHasTime)
        XCTAssertNil(edit.preparedTask.reminderMinutesPrior)

        let saved = DashboardTaskEdit.applyingEdits(edit.preparedTask, to: latest)
        XCTAssertNil(saved.dueDate)
        XCTAssertFalse(saved.dueDateHasTime)
        XCTAssertNil(saved.reminderMinutesPrior)
    }

    func testFailedSaveKeepsOffsetDraftWithoutRevertingSyncedDeadline() {
        let original = TaskItem(
            id: "failed-save", dueDate: date(15, hour: 18), dueDateHasTime: true, reminderMinutesPrior: 15
        )
        var edit = DashboardTaskEdit(task: original, initiallyExpanded: true)
        edit.task.reminderMinutesPrior = 30
        var latest = original
        latest.dueDate = date(18, hour: 9)
        edit.receive(latest)

        XCTAssertFalse(edit.saveChanges { _ in false })
        XCTAssertNotNil(edit.saveError)
        XCTAssertTrue(edit.hasChanges)
        XCTAssertEqual(edit.task.dueDate, date(18, hour: 9), "A failed save must keep the synced deadline")
        XCTAssertEqual(edit.task.reminderMinutesPrior, 30, "A failed save must keep the offset draft")
    }
}

private actor TaskEditReminderService: ReminderServicing, ReminderStateApplying {
    let snapshot: ReminderSnapshot
    init(snapshot: ReminderSnapshot) { self.snapshot = snapshot }
    func requestAccess() async throws -> Bool { true }
    func fetchIncompleteReminders() async throws -> [ReminderSnapshot] { [snapshot] }
    func fetchCompletedReminders(starting startDate: Date, ending endDate: Date) async throws -> [ReminderSnapshot] { [] }
    func fetchReminder(withID reminderID: String) async throws -> ReminderSnapshot? { snapshot }
    func applyReminderState(_ payload: ReminderStateSyncPayload) async throws -> ReminderSnapshot { snapshot }
    func completeReminder(withID reminderID: String) async throws {}
    func updateReminderDueDate(withID reminderID: String, dueDate: Date?) async throws {}
    func deleteReminder(withID reminderID: String) async throws {}
    nonisolated func startObserving(onChange: @escaping @Sendable () -> Void) {}
    nonisolated func stopObserving() {}
}

private actor TaskEditCalendarService: QuickTodoCalendarOperationServicing {
    func applyCalendarProjection(_ payload: QuickTodoCalendarProjectionSyncPayload, now: Date) async throws -> String {
        payload.calendarEventID ?? "unused"
    }
    func applyCalendarDelete(_ payload: QuickTodoCalendarDeleteSyncPayload, now: Date) async throws {}
    func observeCalendarEvent(eventID: String?, stableIdentity: String, now: Date) async throws -> QuickTodoCalendarEventSnapshot? { nil }
}
