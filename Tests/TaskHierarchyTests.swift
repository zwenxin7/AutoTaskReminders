import CoreData
import Foundation
import XCTest
import SwiftUI
@testable import TaskReminder

final class TaskHierarchyRulesTests: XCTestCase {
    func testNotesRoundTripPreservesUserTextAndChangesOnlyManagedSection() throws {
        let original = "Keep this exact text.\nhttps://example.org/reference\n  trailing spaces  "
        let parent = UUID()
        var value = TaskHierarchyMetadata(parentID: parent, order: 1024, parentTitle: "Research proposal")
        let notes = try TaskHierarchyNotes.writing(value, into: original)
        XCTAssertTrue(notes.hasPrefix(original + "\n\n"))
        XCTAssertEqual(TaskHierarchyNotes.read(notes), value)
        value.parentID = nil; value.parentTitle = nil
        let changed = try TaskHierarchyNotes.writing(value, into: notes)
        XCTAssertTrue(changed.hasPrefix(original + "\n\n"))
        XCTAssertEqual(TaskHierarchyNotes.read(changed), value)
        XCTAssertEqual(changed.components(separatedBy: TaskHierarchyNotes.opening).count, 2)
    }

    func testMalformedNotesAndCyclesAreRejectedWithoutReplacingText() throws {
        let malformed = "User text\n" + TaskHierarchyNotes.opening + "\nnot JSON\n" + TaskHierarchyNotes.closing
        XCTAssertNil(TaskHierarchyNotes.read(malformed))
        XCTAssertThrowsError(try TaskHierarchyNotes.writing(TaskHierarchyMetadata(), into: malformed))
        let id = UUID()
        XCTAssertThrowsError(try TaskHierarchyNotes.writing(.init(id: id, parentID: id), into: nil))
        XCTAssertNil(TaskHierarchyNotes.read("ordinary reminder notes"))
    }

    func testGroupingOrdersStepsKeepsCompletedHistoryAndInheritsOnlyClassification() {
        let p = UUID()
        let parent = TaskItem(id: "parent", title: "Project", priority: .high, category: .wantTo,
            reminderListIdentifier: "research", hierarchy: .init(id: p))
        let step = TaskItem(id: "step", title: "Write", dueDate: Date(timeIntervalSince1970: 100),
            durationMinutes: 15, hierarchy: .init(parentID: p, order: 2))
        let done = TaskItem(id: "done", title: "Read", isCompleted: true, hierarchy: .init(parentID: p, order: 1))
        let roots = TaskHierarchyRules.grouped([step, parent], completed: [done])
        XCTAssertEqual(roots.map(\.id), ["parent"])
        XCTAssertEqual(roots[0].steps.map(\.id), ["done", "step"])
        XCTAssertEqual(roots[0].nextStep?.id, "step")
        XCTAssertEqual(roots[0].nextStep?.priority, .high)
        XCTAssertEqual(roots[0].nextStep?.category, .wantTo)
        XCTAssertEqual(roots[0].nextStep?.reminderListIdentifier, "research")
        XCTAssertEqual(roots[0].nextStep?.durationMinutes, 15)
        XCTAssertEqual(roots[0].nextStep?.dueDate, step.dueDate)
        XCTAssertEqual(roots[0].stepSummary, "1/2 steps")
        XCTAssertEqual(roots[0].progress, 0)
    }

    func testParentDurationSumsEveryStepAndPreservesStandaloneEstimate() throws {
        var parent = TaskItem(id: "duration-parent", durationMinutes: 30)
        parent.steps = [20, 20, 20, 15, 15].enumerated().map {
            TaskItem(id: "duration-step-\($0.offset)", durationMinutes: $0.element)
        }
        XCTAssertEqual(parent.durationMinutes, 90)
        parent.steps[0].isCompleted = true
        XCTAssertEqual(parent.durationMinutes, 90, "Completion does not reduce the project's total estimate")
        parent.steps[1].durationMinutes = 45
        XCTAssertEqual(parent.durationMinutes, 115)
        parent.durationMinutes = 5
        XCTAssertEqual(parent.durationMinutes, 115, "Parent edits cannot override the derived total")
        let restored = try JSONDecoder().decode(TaskItem.self, from: JSONEncoder().encode(parent))
        XCTAssertEqual(restored.durationMinutes, 30, "Projection must not overwrite the standalone estimate on disk")
        parent.steps.removeLast()
        XCTAssertEqual(parent.durationMinutes, 100)
        parent.steps.removeAll()
        XCTAssertEqual(parent.durationMinutes, 30)
        parent.durationMinutes = 60
        XCTAssertEqual(parent.durationMinutes, 60)
        parent.steps = [TaskItem(id: "long-a", durationMinutes: 480), TaskItem(id: "long-b", durationMinutes: 480)]
        XCTAssertEqual(parent.durationMinutes, 960, "Totals are not capped at a single step's picker limit")
    }

    func testMissingOrCopiedParentNeverHidesAChild() {
        let p = UUID()
        let step = TaskItem(id: "child", hierarchy: .init(parentID: p, order: 1))
        XCTAssertEqual(TaskHierarchyRules.grouped([step]).map(\.id), ["child"])
        let a = TaskItem(id: "copy-a", hierarchy: .init(id: p))
        let b = TaskItem(id: "copy-b", hierarchy: .init(id: p))
        XCTAssertEqual(Set(TaskHierarchyRules.grouped([a, b, step]).map(\.id)), ["copy-a", "copy-b", "child"])
    }

    func testCompletedParentStopsAutomaticRemindersButLeavesUnfinishedChildrenRecoverable() {
        let p = UUID()
        let parent = TaskItem(id: "parent", isCompleted: true, hierarchy: .init(id: p))
        let step = TaskItem(id: "child", hierarchy: .init(parentID: p))
        XCTAssertEqual(TaskHierarchyRules.grouped([step], completed: [parent]).map(\.id), ["child"])
        XCTAssertTrue(TaskHierarchyRules.automaticRoots([step], completed: [parent]).isEmpty)
    }

    func testEarlierStepDeadlineAffectsRankingWithoutChangingParentDate() {
        let now = Date()
        var parent = TaskItem(id: "parent", dueDate: now.addingTimeInterval(10 * 86400))
        parent.steps = [TaskItem(id: "soon", dueDate: now.addingTimeInterval(3600)),
                        TaskItem(id: "done", dueDate: now.addingTimeInterval(-86400), isCompleted: true)]
        XCTAssertEqual(TaskHierarchyRules.rankingTask(parent).dueDate, parent.steps[0].dueDate)
        XCTAssertEqual(parent.dueDate, now.addingTimeInterval(10 * 86400))
    }

    func testLegacyTaskAndOutboxDecodeWithoutHierarchy() throws {
        let data = Data("{\"id\":\"old\"}".utf8)
        XCTAssertNil(try JSONDecoder().decode(TaskItem.self, from: data).hierarchy)
        let payload = ReminderStateSyncPayload(reminderID: "old")
        let encoded = try JSONEncoder().encode(payload)
        XCTAssertNil(try JSONDecoder().decode(ReminderStateSyncPayload.self, from: encoded).hierarchy)
    }
}

@MainActor
final class TaskHierarchyIntegrationTests: XCTestCase {
    func testAttachReorderCompleteReopenAndDetachUseTheSameReminders() async throws {
        let service = HierarchyReminderService()
        await service.seed([snapshot("parent", title: "Project"), snapshot("a", title: "First"), snapshot("b", title: "Second")])
        let (engine, _, reconciler) = try await makeEngine(service)
        defer { reconciler.stop() }
        _ = await engine.sync()
        XCTAssertTrue(engine.attachStep("a", to: "parent"))
        XCTAssertTrue(engine.attachStep("b", to: "parent"))
        _ = await engine.sync()
        XCTAssertEqual(engine.task(withID: "parent")?.steps.map(\.id), ["a", "b"])
        XCTAssertTrue(engine.moveStep("b", by: -1))
        _ = await engine.sync()
        XCTAssertEqual(engine.task(withID: "parent")?.steps.map(\.id), ["b", "a"])
        XCTAssertFalse(engine.completeTask(try XCTUnwrap(engine.task(withID: "parent"))))
        XCTAssertTrue(engine.completeTask(try XCTUnwrap(engine.task(withID: "b"))))
        _ = await engine.sync()
        XCTAssertEqual(engine.task(withID: "parent")?.stepSummary, "1/2 steps")
        XCTAssertEqual(engine.task(withID: "parent")?.nextStep?.id, "a")
        XCTAssertEqual(engine.task(withID: "parent")?.progress, 0)
        XCTAssertTrue(engine.reopenStep("b"))
        _ = await engine.sync()
        XCTAssertFalse(try XCTUnwrap(engine.task(withID: "b")).isCompleted)
        XCTAssertTrue(engine.detachStep("b"))
        _ = await engine.sync()
        XCTAssertEqual(Set(engine.topLevelTasks.map(\.id)), ["parent", "b"])
        let ids = await service.identifiers()
        XCTAssertEqual(ids, ["parent", "a", "b"])
    }

    func testFinishedTasksShowImmediatelySurviveFailedSyncAndKeepTheirDateWhenReordered() async throws {
        let service = HierarchyReminderService()
        await service.seed([snapshot("parent", title: "Project"), snapshot("a", title: "First"),
                            snapshot("b", title: "Second"), snapshot("single", title: "Standalone")])
        let (engine, _, reconciler) = try await makeEngine(service)
        defer { reconciler.stop() }
        _ = await engine.sync()
        XCTAssertTrue(engine.attachStep("a", to: "parent"))
        XCTAssertTrue(engine.attachStep("b", to: "parent"))
        _ = await engine.sync()

        await service.setFailing(true)
        let before = Date()
        XCTAssertTrue(engine.completeTask(try XCTUnwrap(engine.task(withID: "single"))))
        let finished = try XCTUnwrap(engine.recentlyCompletedTasks.first { $0.id == "single" }?.completedAt)
        XCTAssertGreaterThanOrEqual(finished, before)
        _ = await engine.sync()
        XCTAssertEqual(engine.recentlyCompletedTasks.filter { $0.id == "single" }.map(\.completedAt), [finished],
                       "A completion that is waiting to sync must stay visible")
        XCTAssertNil(engine.task(withID: "single"))

        await service.setFailing(false)
        XCTAssertTrue(engine.completeTask(try XCTUnwrap(engine.task(withID: "a"))))
        reconciler.requestReminderReconcile(forceBlockedRetry: true)
        await reconciler.reconcileRemindersAndWait()
        _ = await engine.sync()
        XCTAssertEqual(engine.recentlyCompletedTasks.filter { $0.id == "single" }.count, 1)
        let stepDate = try XCTUnwrap(engine.recentlyCompletedTasks.first { $0.id == "a" }?.completedAt)

        // Reordering publishes every step, including finished ones.
        XCTAssertTrue(engine.moveStep("b", by: -1))
        XCTAssertEqual(engine.recentlyCompletedTasks.filter { $0.id == "a" }.map(\.completedAt), [stepDate])

        await service.setFailing(true)
        XCTAssertTrue(engine.reopenStep("a"))
        XCTAssertFalse(engine.recentlyCompletedTasks.contains { $0.id == "a" })
        _ = await engine.sync()
        XCTAssertFalse(engine.recentlyCompletedTasks.contains { $0.id == "a" },
                       "A reopened task must not return as finished while its change waits to sync")
    }

    func testDurationUpdatesThroughAddAttachEditSyncCompletionRestartAndDetach() async throws {
        let service = HierarchyReminderService()
        await service.seed([snapshot("parent", title: "Project"), snapshot("existing", title: "Existing")])
        let (engine, stack, reconciler) = try await makeEngine(service)
        defer { reconciler.stop() }
        _ = await engine.sync()
        try await engine.addStep(title: "New step", to: "parent", identity: UUID())
        var parent = try XCTUnwrap(engine.task(withID: "parent"))
        XCTAssertEqual(parent.durationMinutes, 15)
        let addedID = try XCTUnwrap(parent.steps.first?.id)
        XCTAssertTrue(engine.attachStep("existing", to: "parent"))
        XCTAssertEqual(engine.task(withID: "parent")?.durationMinutes, 45)
        var step = try XCTUnwrap(engine.task(withID: addedID))
        step.durationMinutes = 75
        XCTAssertTrue(engine.updateTask(step, status: step.status))
        XCTAssertEqual(engine.task(withID: "parent")?.durationMinutes, 105)
        // Save an editor captured before the other step was attached/edited.
        parent.difficulty = 8
        XCTAssertTrue(engine.updateTask(parent, status: parent.status))
        XCTAssertEqual(engine.task(withID: "parent")?.durationMinutes, 105)
        XCTAssertTrue(engine.completeTask(try XCTUnwrap(engine.task(withID: addedID))))
        _ = await engine.sync()
        XCTAssertEqual(engine.task(withID: "parent")?.durationMinutes, 105)
        XCTAssertTrue(engine.reopenStep(addedID))
        _ = await engine.sync()
        XCTAssertEqual(engine.task(withID: "parent")?.durationMinutes, 105)
        let restarted = ReminderSyncEngine(reminderService: service,
            transferredQuickTodoLookup: { _ in nil }, transferredQuickTodoProvider: { [] },
            pendingTransferredQuickTodoProvider: { [] }, transferredQuickTodoCleanupCompleter: { _ in },
            transferredQuickTodoCalendarSync: { _, _ in }, transferredTaskMetadataRemover: { _ in }, dailyPlanTaskRemover: { _ in },
            persistenceContext: stack.viewContext, reminderSyncModeProvider: { .active }, reconcilerProvider: { reconciler })
        _ = await restarted.sync()
        XCTAssertEqual(restarted.task(withID: "parent")?.durationMinutes, 105)
        XCTAssertTrue(restarted.detachStep(addedID))
        XCTAssertEqual(restarted.task(withID: "parent")?.durationMinutes, 30)
        XCTAssertTrue(restarted.detachStep("existing"))
        _ = await restarted.sync()
        XCTAssertEqual(restarted.task(withID: "parent")?.durationMinutes, 30)
        XCTAssertTrue(try XCTUnwrap(restarted.task(withID: "parent")).steps.isEmpty)
    }

    func testRelationshipsSurviveNewEngineAndEventKitIdentifierChanges() async throws {
        let p = UUID()
        let service = HierarchyReminderService()
        await service.seed([snapshot("parent-after-sync", title: "Project", hierarchy: .init(id: p)),
            snapshot("step-after-sync", title: "Step", hierarchy: .init(parentID: p, order: 1)),
            snapshot("old-completed", title: "Earlier step", completed: true, hierarchy: .init(parentID: p, order: 0))])
        let (engine, _, reconciler) = try await makeEngine(service)
        defer { reconciler.stop() }
        _ = await engine.sync()
        XCTAssertEqual(engine.topLevelTasks.map(\.id), ["parent-after-sync"])
        XCTAssertEqual(engine.task(withID: "parent-after-sync")?.steps.count, 2)
        XCTAssertEqual(engine.task(withID: "parent-after-sync")?.nextStep?.id, "step-after-sync")
    }

    func testCompletedOnlyHierarchyIsRefreshedWithoutAnActiveParent() async throws {
        let service = HierarchyReminderService()
        let identity = UUID()
        await service.seed([snapshot("completed-parent", title: "Old project", completed: true,
                                    hierarchy: .init(id: identity)),
                            snapshot("completed-step", title: "Old step", completed: true,
                                    hierarchy: .init(parentID: identity, order: 1024))])
        let (engine, _, reconciler) = try await makeEngine(service)
        defer { reconciler.stop() }
        _ = await engine.sync()
        XCTAssertTrue(engine.allTasks.isEmpty)
        XCTAssertEqual(Set(engine.completedHierarchyTasks.map(\.id)), ["completed-parent", "completed-step"])
    }

    func testAddIsUndatedIdempotentAndDoesNotQueueChildClassification() async throws {
        let service = HierarchyReminderService()
        await service.seed([snapshot("parent", title: "Project")])
        let (engine, _, reconciler) = try await makeEngine(service)
        defer { reconciler.stop() }
        _ = await engine.sync()
        var classifications: [String] = []
        engine.onNewReminderDetected = { classifications.append($0.id) }
        let identity = UUID()
        try await engine.addStep(title: "Write an outline", to: "parent", identity: identity)
        try await engine.addStep(title: "Write an outline", to: "parent", identity: identity)
        _ = await engine.sync()
        let children = try XCTUnwrap(engine.task(withID: "parent")).steps
        XCTAssertEqual(children.count, 1)
        XCTAssertNil(children[0].dueDate)
        XCTAssertNil(children[0].reminderMinutesPrior)
        XCTAssertEqual(children[0].durationMinutes, 15)
        XCTAssertTrue(classifications.isEmpty)
    }

    func testFailedWriteRetainsDurableGroupingUntilRetry() async throws {
        let service = HierarchyReminderService()
        await service.seed([snapshot("parent", title: "Project"), snapshot("child", title: "Step")])
        let (engine, stack, reconciler) = try await makeEngine(service)
        defer { reconciler.stop() }
        _ = await engine.sync()
        await service.setFailing(true)
        XCTAssertTrue(engine.attachStep("child", to: "parent"))
        _ = await engine.sync()
        XCTAssertEqual(engine.topLevelTasks.map(\.id), ["parent"])
        let outbox = SyncOperationStore(context: stack.viewContext)
        XCTAssertEqual(try outbox.fetchAll().count, 2)
        await service.setFailing(false)
        // Make retries due without waiting for wall clock backoff.
        for record in try outbox.fetchAll() {
            _ = try outbox.markRetry(id: record.id, generation: record.generation, error: "test retry", nextAttemptAt: .distantPast)
        }
        try stack.saveContextThrowing()
        _ = await engine.sync()
        XCTAssertTrue(try outbox.fetchAll().isEmpty)
        XCTAssertEqual(engine.task(withID: "parent")?.steps.map(\.id), ["child"])
    }

    func testPlanningAStepReservesFamilyButKeepsUnrelatedAutomaticWork() {
        let suite = "SubtaskPlan-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        // Midday, so the session 15–30 minutes ahead never crosses midnight.
        let now = Calendar.autoupdatingCurrent.date(bySettingHour: 12, minute: 7, second: 0, of: Date())!
        let manager = DailyPlanManager(defaults: defaults, nowProvider: { now })
        let p = UUID()
        let root = TaskItem(id: "parent", hierarchy: .init(id: p))
        let step = TaskItem(id: "child", hierarchy: .init(parentID: p))
        let other = TaskItem(id: "other")
        let start = Date(timeIntervalSinceReferenceDate: ceil(now.timeIntervalSinceReferenceDate / 900) * 900 + 900)
        XCTAssertNil(manager.saveCalendarPlan([DailyPlanBlock(task: step, startDate: start, durationMinutes: 15)], on: now, tasks: [root, step, other]))
        let roots = TaskHierarchyRules.grouped([root, step, other])
        XCTAssertEqual(manager.automaticReminderTasks(from: roots, at: now).map(\.id), ["other"])
    }

    func testGroupedTaskLayoutsStayCompactAndRenderNativeControls() throws {
        let shared = ReminderSyncEngine.shared
        let previous = shared.allTasks
        defer { shared.allTasks = previous }
        let identity = UUID()
        let parent = TaskItem(id: "layout-parent", title: "Submit research proposal", reminderID: "layout-parent",
            dueDate: Date().addingTimeInterval(3 * 86400), priority: .high,
            priorityAssessment: .init(importance: 0.8, urgency: 0.6), progress: 0.35, hierarchy: .init(id: identity))
        let steps = ["Read submission requirements", "Draft the outline", "Write the proposal", "Review and submit"].enumerated().map { index, title in
            TaskItem(id: "layout-step-\(index)", title: title, reminderID: "layout-step-\(index)",
                durationMinutes: index == 2 ? 45 : 15, hierarchy: .init(parentID: identity, order: Double(index), parentTitle: parent.title))
        }
        shared.allTasks = [parent] + steps
        let grouped = try XCTUnwrap(shared.task(withID: parent.id))
        let dashboard = try render(DashboardTaskRow(task: grouped, initiallyExpanded: true), width: 620, name: "subtasks-dashboard")
        let deadlines = try render(DashboardTaskRow(task: grouped, initiallyExpanded: true, presentation: .deadlines), width: 310, name: "subtasks-deadlines")
        XCTAssertLessThanOrEqual(dashboard.height, 500)
        XCTAssertLessThanOrEqual(deadlines.height, 590)
        _ = try render(StepTaskAlertView(parentID: parent.id, onStart: { _ in false }, onSnooze: { _, _ in false },
            onComplete: { _ in false }, onShuffle: nil, plannedBlock: nil, later: nil, onSelectStandalone: { _ in })
                .frame(height: 320), width: 580, name: "subtasks-popup")
        let scheduled = DailyPlanBlock(task: steps[2], startDate: Date(), durationMinutes: 45)
        _ = try render(TaskAlertView(task: steps[2], onStart: { _ in false }, onUpdate: { _ in false },
            onSnooze: { _, _ in false }, onComplete: { _ in false }, plannedBlock: scheduled)
                .frame(height: 320), width: 580, name: "subtasks-planned-step")
        XCTAssertNil(shared.task(withID: steps[2].id)?.dueDate)

    }

    private func render<V: View>(_ view: V, width: CGFloat, name: String) throws -> CGSize {
        let host = NSHostingView(rootView: view.frame(width: width).fixedSize(horizontal: false, vertical: true).preferredColorScheme(.dark))
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        host.frame = NSRect(origin: .zero, size: size); host.layoutSubtreeIfNeeded(); window.displayIfNeeded()
        defer { window.close() }
        if let path = ProcessInfo.processInfo.environment["TASKREMINDER_UI_OUTPUT"] {
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
        }
        return size
    }

    private func snapshot(_ id: String, title: String, completed: Bool = false, hierarchy: TaskHierarchyMetadata? = nil) -> ReminderSnapshot {
        ReminderSnapshot(id: id, title: title, dueDate: nil, isCompleted: completed,
            completionDate: completed ? Date.distantPast : nil, listIdentifier: "research", listName: "Research", hierarchy: hierarchy)
    }

    private func makeEngine(_ service: HierarchyReminderService) async throws -> (ReminderSyncEngine, CoreDataStack, ExternalSyncReconciler) {
        let stack = CoreDataStack(configuration: .inMemory())
        try await stack.prepare()
        let reconciler = ExternalSyncReconciler(operationStoreProvider: { SyncOperationStore(context: stack.viewContext) },
            reminderService: service, reminderDeleter: service, reminderModeProvider: { .active }, calendarModeProvider: { .shadow },
            completionRecognizer: { _, _ in false })
        let engine = ReminderSyncEngine(reminderService: service,
            transferredQuickTodoLookup: { _ in nil }, transferredQuickTodoProvider: { [] },
            pendingTransferredQuickTodoProvider: { [] }, transferredQuickTodoCleanupCompleter: { _ in },
            transferredQuickTodoCalendarSync: { _, _ in }, transferredTaskMetadataRemover: { _ in }, dailyPlanTaskRemover: { _ in },
            persistenceContext: stack.viewContext, reminderSyncModeProvider: { .active }, reconcilerProvider: { reconciler })
        return (engine, stack, reconciler)
    }
}

private actor HierarchyReminderService: ReminderServicing, ReminderStateApplying, ReminderHierarchyServicing {
    var reminders: [String: ReminderSnapshot] = [:]
    var failing = false
    func seed(_ values: [ReminderSnapshot]) { reminders = Dictionary(uniqueKeysWithValues: values.map { ($0.id, $0) }) }
    func identifiers() -> Set<String> { Set(reminders.keys) }
    func setFailing(_ value: Bool) { failing = value }
    func requestAccess() async throws -> Bool { true }
    func fetchIncompleteReminders() async throws -> [ReminderSnapshot] { reminders.values.filter { !$0.isCompleted }.sorted { $0.id < $1.id } }
    func fetchCompletedReminders(starting startDate: Date, ending endDate: Date) async throws -> [ReminderSnapshot] {
        reminders.values.filter { $0.isCompleted && ($0.completionDate ?? .distantPast) >= startDate && ($0.completionDate ?? .distantPast) <= endDate }
    }
    func fetchCompletedHierarchyReminders() async throws -> [ReminderSnapshot] { reminders.values.filter { $0.isCompleted && $0.hierarchy != nil } }
    func fetchReminder(withID id: String) async throws -> ReminderSnapshot? { reminders[id] }
    func deleteReminder(withID id: String) async throws { reminders[id] = nil }
    func completeReminder(withID id: String) async throws { _ = try await applyReminderState(.init(reminderID: id, completion: .set(isCompleted: true, completionDate: nil))) }
    func updateReminderDueDate(withID id: String, dueDate: Date?) async throws { _ = try await applyReminderState(.init(reminderID: id, dueDate: dueDate.map(ReminderDueDateIntent.set) ?? .clear)) }
    func createReminder(title: String, dueDate: Date?, notes: String?, calendarIdentifier: String?,
                        hierarchy: TaskHierarchyMetadata?) async throws -> ReminderSnapshot {
        XCTAssertNil(notes, "Step creation sends structured metadata separately from visible notes")
        if let existing = reminders.values.first(where: { $0.hierarchy?.id == hierarchy?.id }) { return existing }
        let id = UUID().uuidString
        let snapshot = ReminderSnapshot(id: id, title: title, dueDate: dueDate, isCompleted: false, completionDate: nil,
            listIdentifier: calendarIdentifier, listName: "Research", hierarchy: hierarchy)
        reminders[id] = snapshot
        return snapshot
    }
    func applyReminderState(_ payload: ReminderStateSyncPayload) async throws -> ReminderSnapshot {
        if failing { throw NSError(domain: "Network", code: 500) }
        guard let old = reminders[payload.reminderID] else { throw NSError(domain: "TaskReminder.ReminderStore", code: 404) }
        let due: Date?
        switch payload.dueDate { case .unchanged: due = old.dueDate; case .clear: due = nil; case .set(let date): due = date }
        let completed: Bool
        switch payload.completion { case .unchanged: completed = old.isCompleted; case .set(let value, _): completed = value }
        let snapshot = ReminderSnapshot(id: old.id, title: old.title, dueDate: due, dueDateHasTime: payload.dueDateHasTime ?? old.dueDateHasTime,
            isCompleted: completed, completionDate: completed ? old.completionDate ?? Date() : nil,
            listIdentifier: old.listIdentifier, listName: old.listName, hierarchy: payload.hierarchy ?? old.hierarchy)
        reminders[old.id] = snapshot
        return snapshot
    }
    nonisolated func startObserving(onChange: @escaping @Sendable () -> Void) {}
    nonisolated func stopObserving() {}
}
