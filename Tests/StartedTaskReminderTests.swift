import XCTest
@testable import TaskReminder

/// An unfinished task must come back after a focus session, without interrupting an open one.
@MainActor
final class StartedTaskReminderTests: XCTestCase {
    private let listID = "started-task-test-list"
    private let defaults = UserDefaults.standard
    private let defaultsKeys = [
        "taskReminderSettings", "dailyPlan.globalSnoozeUntil", "dailyPlan.calendarPlans.v1",
        "dailyPlan.todayTaskIDs", "dailyPlan.recentlyProgressedTaskID", "miniProgressRecoveryRecords"
    ]

    func testStatusDoesNotHideStartedTasksFromAutomaticReminders() {
        let now = Date()
        var task = criticalTask(dueDate: now.addingTimeInterval(3600))
        for status in [TaskStatus.pending, .inProgress, .paused] {
            task.status = status
            XCTAssertEqual(TaskRanker.shared.reminderTier(for: task, at: now), .critical, "\(status)")
            XCTAssertEqual(TaskRanker.shared.activeReminderCandidates([task], at: now).map(\.id), [task.id])
        }
        // Tasks left in progress by earlier versions recover without a data migration.
        task.status = .inProgress
        task.dueDate = now.addingTimeInterval(-3 * 86_400)
        XCTAssertEqual(TaskRanker.shared.reminderTier(for: task, at: now), .focus)
        task.isCompleted = true
        XCTAssertEqual(TaskRanker.shared.reminderTier(for: task, at: now), .passive)
    }

    func testFinishedSessionRemindsAgainAfterOneInterval() throws {
        try assertReminderJourney { sessions, id in sessions.finishSession(id: id, progress: 0.3) }
    }

    func testForceEndedSessionRemindsAgainAfterOneInterval() throws {
        try assertReminderJourney { sessions, id in sessions.forceEndSession(id: id, progress: 0.3) }
    }

    private func criticalTask(dueDate: Date) -> TaskItem {
        TaskItem(id: "started-task-\(UUID().uuidString)", title: "Unfinished task", dueDate: dueDate,
                 dueDateHasTime: true, priorityAssessment: PriorityAssessment(importance: 0.95, urgency: 0.95),
                 reminderListIdentifier: listID)
    }

    /// Remind, start, pause, end, then remind again through the real scheduler tick and popup.
    private func assertReminderJourney(
        endingWith end: (MiniProgressController, String) -> Bool,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        // Noon keeps the simulated session within one day whenever the tests run.
        let noon = try XCTUnwrap(Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date()))
        var now = noon
        let alerts = AlertWindowController.shared
        let sessions = MiniProgressController.shared
        let engine = ReminderSyncEngine.shared
        let health = AppHealthState.shared
        let settings = SettingsManager.shared
        let savedDefaults = defaultsKeys.map { (key: $0, value: defaults.object(forKey: $0)) }
        let oldSettings = settings.settings, oldTasks = engine.allTasks
        let oldStorage = health.storage, oldReminders = health.reminders, oldPhase = health.lifecycle
        let oldSessionAvailable = health.isUserSessionAvailable
        let oldUpdated = sessions.onItemUpdated, oldEnded = sessions.onSessionEnded
        let oldReleased = sessions.onSessionReleased
        let block = AvailabilityBlock(
            startDate: Calendar.current.startOfDay(for: noon),
            endDate: try XCTUnwrap(Calendar.current.date(bySettingHour: 23, minute: 59, second: 0, of: noon)),
            taskTypeListIDs: [listID]
        )
        let scheduler = TaskScheduler(stateStore: UserDefaultsSchedulerStateStore(), stateMode: .memoryOnly,
                                      nowProvider: { now }, hasClassificationMetadata: { _ in true },
                                      availabilityBlocks: { [block] })
        let task = criticalTask(dueDate: noon.addingTimeInterval(8 * 3600))
        defer {
            scheduler.stop()
            alerts.closeAllPopups()
            sessions.closeWindow(id: task.id)
            sessions.onItemUpdated = oldUpdated
            sessions.onSessionEnded = oldEnded
            sessions.onSessionReleased = oldReleased
            engine.allTasks = oldTasks
            health.setStorage(oldStorage)
            health.setReminders(oldReminders)
            health.setLifecycle(oldPhase)
            health.setUserSessionAvailable(oldSessionAvailable)
            settings.settings = oldSettings
            for entry in savedDefaults {
                if let value = entry.value { defaults.set(value, forKey: entry.key) }
                else { defaults.removeObject(forKey: entry.key) }
            }
        }
        alerts.closeAllPopups()
        settings.settings = SettingsModel()
        settings.settings.weekendMode = false
        health.setStorage(.ready(lastSuccess: noon))
        health.setReminders(.ready(lastSuccess: noon))
        health.setLifecycle(.running)
        health.setUserSessionAvailable(true)
        for key in defaultsKeys where key.hasPrefix("dailyPlan.") { defaults.removeObject(forKey: key) }
        sessions.onItemUpdated = { _, _ in true }
        sessions.onSessionReleased = nil
        var endedIDs: [String] = []
        sessions.onSessionEnded = { item in
            endedIDs.append(item.id)
            scheduler.restartReminderInterval(for: item.id)
        }
        engine.allTasks = [task]
        func isReminding() -> Bool { alerts.popupHidesOnDeactivateForTesting(id: task.id) != nil }

        scheduler.evaluateNow()
        XCTAssertTrue(isReminding(), "The task reminds before it is started", file: file, line: line)
        alerts.closeAllPopups()

        // Starting saves this status; nothing resets it when the session ends.
        engine.applyTaskToInMemoryStore(task, status: .inProgress, isCompleted: false)
        XCTAssertTrue(sessions.show(title: task.title, id: task.id, progress: 0, estimatedMinutes: 45,
                                    type: .task, reminderListIdentifier: listID), file: file, line: line)
        now = noon.addingTimeInterval(45 * 60)
        scheduler.evaluateNow()
        XCTAssertFalse(isReminding(), "A running session is not interrupted", file: file, line: line)

        XCTAssertTrue(sessions.togglePause(id: task.id), file: file, line: line)
        scheduler.evaluateNow()
        XCTAssertFalse(isReminding(), "A paused session is still open", file: file, line: line)
        XCTAssertEqual(endedIDs, [], "Pausing does not end the session", file: file, line: line)

        XCTAssertTrue(end(sessions, task.id), file: file, line: line)
        XCTAssertEqual(endedIDs, [task.id], file: file, line: line)
        for seconds in [0, 30, 19 * 60] {
            now = noon.addingTimeInterval(TimeInterval(45 * 60 + seconds))
            scheduler.evaluateNow()
            XCTAssertFalse(isReminding(), "No reminder \(seconds)s after stopping", file: file, line: line)
        }
        now = noon.addingTimeInterval(TimeInterval(65 * 60))
        scheduler.evaluateNow()
        XCTAssertTrue(isReminding(), "The unfinished task reminds again after its interval", file: file, line: line)
    }
}
