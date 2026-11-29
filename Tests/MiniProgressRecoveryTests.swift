import XCTest
@testable import TaskReminder

@MainActor
final class MiniProgressRecoveryTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        MiniProgressController.addGlobalClickMonitor = { _, _ in nil }
    }

    private func withController(_ body: (MiniProgressController, UserDefaults) -> Void) {
        let suite = "MiniProgressRecoveryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let controller = MiniProgressController(defaults: defaults)
        defer {
            controller.closeAll()
            defaults.removePersistentDomain(forName: suite)
        }
        body(controller, defaults)
    }

    private func show(_ controller: MiniProgressController, id: String = "task") {
        XCTAssertTrue(controller.show(title: "Recovery task", id: id, progress: 0.2,
                                      estimatedMinutes: 30, type: .task))
    }

    func testPausedQuitRestoreAndForcedEndDoesNotReturnAfterRelaunch() {
        withController { controller, defaults in
            controller.onItemUpdated = { _, _ in true }
            show(controller)
            XCTAssertTrue(controller.hasActiveTaskWindow())
            XCTAssertTrue(controller.togglePause(id: "task"))
            XCTAssertFalse(controller.hasActiveTaskWindow())
            controller.saveAllState()
            let restored = MiniProgressController(defaults: defaults)
            defer { restored.closeAll() }
            restored.restoreAllState()
            XCTAssertTrue(restored.activeItem(for: "task")?.isPaused == true)
            XCTAssertFalse(restored.hasActiveTaskWindow())
            restored.onItemUpdated = { _, _ in false }
            XCTAssertFalse(restored.finishSession(id: "task", progress: 0.3))
            XCTAssertTrue(restored.forceEndSession(id: "task", progress: 0.3, note: "Unsaved note"))
            XCTAssertFalse(restored.hasMiniWindow(for: "task"))
            XCTAssertEqual(restored.activeTimerCountForTesting, 0)
            XCTAssertEqual(restored.recoveryRecords.first?.item.noteHistory?.last?.note, "Unsaved note")
            let relaunched = MiniProgressController(defaults: defaults)
            defer { relaunched.closeAll() }
            relaunched.restoreAllState()
            XCTAssertTrue(relaunched.activeItems.isEmpty)
            XCTAssertEqual(relaunched.recoveryRecords.count, 1)
        }
    }

    func testOnlyTheBoundPartOfAPlanIsReleasedAfterRelaunch() throws {
        let suite = "MiniProgressBlockTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 20)))
        let plan = DailyPlanManager(defaults: defaults, nowProvider: { day }, calendar: calendar)
        let task = TaskItem(id: "task")
        let first = DailyPlanBlock(task: task, startDate: day.addingTimeInterval(9 * 3600), durationMinutes: 30)
        let second = DailyPlanBlock(task: task, startDate: day.addingTimeInterval(14 * 3600), durationMinutes: 60)
        XCTAssertNil(plan.saveCalendarPlan([first, second], on: day, tasks: [task]))
        plan.markScheduledState(blockID: first.id, state: .started)
        plan.markScheduledState(blockID: second.id, state: .started)

        let controller = MiniProgressController(defaults: defaults, dailyPlan: plan)
        defer { controller.closeAll() }
        XCTAssertTrue(controller.show(title: "Task", id: task.id, progress: 0, estimatedMinutes: 60,
                                      type: .task, scheduledWorkMinutes: 60, plannedBlockID: second.id))
        XCTAssertFalse(controller.show(title: "Task", id: task.id, progress: 0, estimatedMinutes: 30,
                                       type: .task, scheduledWorkMinutes: 30, plannedBlockID: first.id))
        controller.saveAllState()

        let restored = MiniProgressController(defaults: defaults, dailyPlan: plan)
        defer { restored.closeAll() }
        restored.restoreAllState()
        XCTAssertEqual(restored.activeItem(for: task.id)?.plannedBlockID, second.id)
        XCTAssertTrue(restored.forceEndSession(id: task.id))
        XCTAssertEqual(plan.scheduledBlock(id: second.id)?.state, .needsReplan)
        XCTAssertEqual(plan.scheduledBlock(id: first.id)?.state, .started)
    }

    func testForcedEndBypassesRejectedSaveAndKeepsExactDraftWithoutCompletion() {
        withController { controller, _ in
            show(controller)
            var saveCalls = 0
            var releaseCalls = 0
            controller.onItemUpdated = { _, _ in saveCalls += 1; return false }
            controller.onSessionReleased = { releaseCalls += 1 }
            XCTAssertFalse(controller.finishSession(id: "task", progress: 0.4))
            XCTAssertEqual(controller.activeItem(for: "task")?.progress, 0.2)
            XCTAssertTrue(controller.forceEndSession(id: "task", progress: 1, note: "Draft"))
            XCTAssertEqual(saveCalls, 1)
            XCTAssertEqual(releaseCalls, 1)
            XCTAssertFalse(controller.hasActiveTaskWindow())
            XCTAssertEqual(controller.recoveryRecords.first?.item.progress, 1)
            XCTAssertNotNil(controller.recoveryRecords.first?.item.sessions.last?.endTime)
        }
    }

    func testInterruptedRemovalDoesNotResurrectArchivedSessionButNewSessionCanRestore() {
        withController { controller, defaults in
            show(controller)
            controller.saveAllState()
            let staleItems = defaults.data(forKey: "miniProgressItems")!
            XCTAssertTrue(controller.forceEndSession(id: "task"))
            defaults.set(staleItems, forKey: "miniProgressItems")
            let restored = MiniProgressController(defaults: defaults)
            defer { restored.closeAll() }
            restored.restoreAllState()
            XCTAssertTrue(restored.activeItems.isEmpty)
            show(restored)
            restored.saveAllState()
            let fresh = MiniProgressController(defaults: defaults)
            defer { fresh.closeAll() }
            fresh.restoreAllState()
            XCTAssertEqual(fresh.activeItems.count, 1)
        }
    }

    func testSuccessfulSnapshotArchivesMissingAndCompletedTasksAndKeepsValidTasks() {
        withController { controller, _ in
            show(controller, id: "missing")
            show(controller, id: "completed")
            show(controller, id: "valid")
            controller.onItemUpdated = { _, _ in XCTFail("Cleanup must not require task saving"); return false }
            controller.reconcileSessions(availableTasks: [
                TaskItem(id: "valid"), TaskItem(id: "completed", isCompleted: true)
            ])
            XCTAssertEqual(controller.activeItems.map(\.id), ["valid"])
            XCTAssertEqual(controller.recoveryRecords.count, 2)
            XCTAssertEqual(controller.activeTimerCountForTesting, 1)
        }
    }

    func testRecoveryRetryRetainsHistoryAndNeverSubmitsCompletion() {
        withController { controller, _ in
            show(controller)
            XCTAssertTrue(controller.forceEndSession(id: "task", progress: 1, note: "Keep history"))
            let id = controller.recoveryRecords[0].id
            XCTAssertFalse(controller.retryRecoveryRecord(id: id))
            XCTAssertNil(controller.recoveryRecords[0].savedAt)
            var calls = 0
            controller.onRecoverySaved = { item in
                calls += 1
                XCTAssertLessThan(item.progress, 1)
                XCTAssertEqual(item.noteHistory?.last?.note, "Keep history")
                return true
            }
            show(controller)
            XCTAssertFalse(controller.retryRecoveryRecord(id: id))
            XCTAssertEqual(calls, 0)
            controller.closeWindow(id: "task")
            XCTAssertTrue(controller.retryRecoveryRecord(id: id))
            XCTAssertNotNil(controller.recoveryRecords[0].savedAt)
            XCTAssertEqual(controller.recoveryRecords[0].item.progress, 1)
            XCTAssertTrue(controller.retryRecoveryRecord(id: id))
            XCTAssertEqual(calls, 1)
        }
    }

    func testSaveFailureExplainsProblemAndMenuForceEndKeepsSharedDraft() {
        withController { controller, _ in
            show(controller)
            let model = controller.viewModelForTesting(id: "task")!
            model.draftNote = "Draft from the text field"
            model.draftProgress = 0.7
            controller.onItemUpdated = { _, _ in false }
            controller.itemUpdateFailureMessage = { _ in "Task unavailable" }
            XCTAssertFalse(controller.finishSession(id: "task", progress: 0.7))
            XCTAssertEqual(model.saveError, "Task unavailable")
            XCTAssertEqual(model.draftNote, "Draft from the text field")
            XCTAssertTrue(controller.forceEndSession(id: "task"))
            XCTAssertEqual(controller.recoveryRecords[0].item.progress, 0.7)
            XCTAssertEqual(controller.recoveryRecords[0].item.noteHistory?.last?.note, "Draft from the text field")
        }
    }

    func testCorruptArchivePreventsDataLossAndKeepsSessionOpen() {
        withController { controller, defaults in
            show(controller)
            let corrupt = Data("broken archive".utf8)
            defaults.set(corrupt, forKey: "miniProgressRecoveryRecords")
            XCTAssertFalse(controller.forceEndSession(id: "task", note: "Retain"))
            XCTAssertTrue(controller.hasMiniWindow(for: "task"))
            XCTAssertEqual(defaults.data(forKey: "miniProgressRecoveryRecords"), corrupt)
        }
    }
}
