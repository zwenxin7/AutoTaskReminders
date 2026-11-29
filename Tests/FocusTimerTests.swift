import XCTest
import SwiftUI
@testable import TaskReminder

final class FocusTimerTests: XCTestCase {
    func testDefaultsValidationAndLegacySessionDecode() throws {
        let initial = FocusTimerSettings()
        XCTAssertEqual(initial.workMinutes, 25)
        XCTAssertEqual(initial.breakMinutes, 5)
        XCTAssertNil(initial.cyclesBeforeSwitch)
        var invalid = initial
        invalid.workMinutes = 0; invalid.breakMinutes = 999; invalid.cyclesBeforeSwitch = -4
        XCTAssertEqual(invalid.normalized.workMinutes, 1)
        XCTAssertEqual(invalid.normalized.breakMinutes, 60)
        XCTAssertEqual(invalid.normalized.cyclesBeforeSwitch, 1)
        let old = MiniProgressItem(id: "legacy", title: "Old timer", progress: 0.4, elapsedTime: 80,
                                   isPaused: true, estimatedMinutes: 30, notes: "Keep", sessions: [], type: .task)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        json.removeValue(forKey: "focusTimer")
        let restored = try JSONDecoder().decode(MiniProgressItem.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(restored.focusTimer)
        XCTAssertEqual(restored.elapsedTime, 80)
        XCTAssertEqual(restored.notes, "Keep")
    }

    func testWorkRestAndCycleCountWaitForExplicitContinuation() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var settings = FocusTimerSettings(); settings.mode = .pomodoro; settings.cyclesBeforeSwitch = 2
        var timer = FocusTimerState(settings: settings, at: now)
        XCTAssertEqual(timer.advance(to: now.addingTimeInterval(2_000), paused: false), 1_500)
        XCTAssertEqual(timer.phase, .workComplete)
        let alert = timer.alertID
        XCTAssertEqual(timer.advance(to: now.addingTimeInterval(8_000), paused: false), 0)
        XCTAssertEqual(timer.alertID, alert)
        XCTAssertEqual(timer.completedCycles, 0)
        timer.startBreak(at: now.addingTimeInterval(8_000))
        XCTAssertEqual(timer.advance(to: now.addingTimeInterval(8_300), paused: false), 0)
        XCTAssertEqual(timer.completedCycles, 1)
        XCTAssertFalse(timer.shouldChooseNextTask)
        timer.startWork(at: now.addingTimeInterval(9_000))
        _ = timer.advance(to: now.addingTimeInterval(10_500), paused: false)
        timer.startBreak(at: now.addingTimeInterval(10_500))
        timer.skipBreak(at: now.addingTimeInterval(10_501))
        XCTAssertEqual(timer.completedCycles, 2)
        XCTAssertTrue(timer.shouldChooseNextTask)
        timer.startWork(at: now.addingTimeInterval(11_000))
        XCTAssertEqual(timer.completedCycles, 0)
        XCTAssertEqual(timer.remaining, 1_500)
    }

    func testContinuedBreakSurvivesRestoreAndCanBeRepeatedWithoutAddingCycles() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let settings = FocusTimerSettings(mode: .pomodoro, workMinutes: 1, breakMinutes: 5, cyclesBeforeSwitch: 1)
        var timer = FocusTimerState(settings: settings, at: start)
        XCTAssertFalse(timer.continueBreak(minutes: 5, at: start))
        let workEnd = start.addingTimeInterval(60)
        XCTAssertEqual(timer.advance(to: workEnd, paused: false), 60)
        timer.startBreak(at: workEnd)
        let breakEnd = workEnd.addingTimeInterval(300)
        XCTAssertEqual(timer.advance(to: breakEnd, paused: false), 0)
        XCTAssertTrue(timer.shouldChooseNextTask)
        let firstAlert = timer.alertID
        XCTAssertFalse(timer.continueBreak(minutes: 0, at: breakEnd))
        XCTAssertFalse(timer.continueBreak(minutes: 61, at: breakEnd))
        XCTAssertEqual(timer.alertID, firstAlert)

        // A saved timer with no extension flag still supports the new action.
        timer = try JSONDecoder().decode(FocusTimerState.self, from: JSONEncoder().encode(timer))
        XCTAssertTrue(timer.continueBreak(minutes: 10, at: breakEnd))
        XCTAssertFalse(timer.continueBreak(minutes: 5, at: breakEnd))
        XCTAssertEqual(timer.remaining, 600)
        XCTAssertEqual(timer.currentCycle, 1)
        XCTAssertNil(timer.alertID)
        timer = try JSONDecoder().decode(FocusTimerState.self, from: JSONEncoder().encode(timer))
        let extensionEnd = breakEnd.addingTimeInterval(600)
        timer.recover(at: extensionEnd, wasPaused: false)
        XCTAssertTrue(timer.shouldChooseNextTask)
        XCTAssertEqual(timer.completedCycles, 1)
        XCTAssertNotNil(timer.alertID)
        XCTAssertNotEqual(timer.alertID, firstAlert)

        XCTAssertTrue(timer.continueBreak(minutes: 7, at: extensionEnd))
        XCTAssertEqual(timer.remaining, 420)
        timer.skipBreak(at: extensionEnd.addingTimeInterval(30))
        XCTAssertEqual(timer.completedCycles, 1)
        XCTAssertTrue(timer.shouldChooseNextTask)
        XCTAssertEqual(timer.settings, settings)
        timer.startWork(at: extensionEnd.addingTimeInterval(30))
        XCTAssertEqual(timer.completedCycles, 0)
        XCTAssertEqual(timer.currentCycle, 1)
    }

    func testPauseDurationEditAndSleepDoNotEarnUnworkedTime() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var settings = FocusTimerSettings(); settings.mode = .pomodoro
        var timer = FocusTimerState(settings: settings, at: now)
        XCTAssertEqual(timer.advance(to: now.addingTimeInterval(30), paused: false), 30)
        XCTAssertEqual(timer.advance(to: now.addingTimeInterval(500), paused: true), 0)
        timer.settings.workMinutes = 10
        XCTAssertEqual(timer.remaining, 1_470)
        XCTAssertEqual(timer.phaseDuration, 1_500)
        XCTAssertEqual(timer.advance(to: now.addingTimeInterval(510), paused: false), 10)
        let workBeforeRecovery = timer.remaining
        timer.recover(at: now.addingTimeInterval(540), wasPaused: false)
        XCTAssertEqual(timer.remaining, workBeforeRecovery - 30)
        timer.recover(at: now.addingTimeInterval(86_400), wasPaused: false)
        XCTAssertEqual(timer.phase, .workComplete)
        XCTAssertEqual(timer.completedCycles, 0)
        XCTAssertEqual(timer.advance(to: now.addingTimeInterval(100_000), paused: false), 0)
        timer.startBreak(at: now.addingTimeInterval(100_000))
        timer.recover(at: now.addingTimeInterval(200_000), wasPaused: false)
        XCTAssertEqual(timer.completedCycles, 1)
        XCTAssertEqual(timer.phase, .restComplete)
        timer.startWork(at: now.addingTimeInterval(200_000))
        XCTAssertEqual(timer.remaining, 600)
    }

    func testDeadlinePoolUsesImportanceAndIgnoresAutomaticEligibilityFilters() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func task(_ id: String, hours: Double, importance: Double, urgency: Double = 0) -> TaskItem {
            TaskItem(id: id, dueDate: now.addingTimeInterval(hours * 3_600), dueDateHasTime: true,
                     category: .wantTo, priorityAssessment: PriorityAssessment(importance: importance, urgency: urgency))
        }
        let important = task("important", hours: 32, importance: 0.92)
        let urgent = task("urgent", hours: 2, importance: 0.2)
        var done = task("done", hours: 1, importance: 1); done.isCompleted = true
        let later = task("far", hours: 240, importance: 1)
        let overdue = task("overdue", hours: -24, importance: 1)
        let tieA = task("a", hours: 48, importance: 0.6)
        let tieB = task("b", hours: 48, importance: 0.6)
        let result = TaskRanker.shared.focusCandidates([urgent, important, done, later, overdue, tieB, tieA,
            TaskItem(id: "undated"), task("current", hours: 1, importance: 1)], excluding: ["current"], at: now)
        XCTAssertEqual(result.first?.id, important.id)
        XCTAssertEqual(Set(result.map(\.id)), Set(["important", "urgent", "a", "b"]))
        XCTAssertLessThan(result.firstIndex { $0.id == "a" }!, result.firstIndex { $0.id == "b" }!)
        XCTAssertEqual(important.priorityAssessment?.importance, 0.92)
    }
}

@MainActor
final class FocusTimerControllerTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        MiniProgressController.addGlobalClickMonitor = { _, _ in nil }
    }

    private func withController(_ body: (MiniProgressController, UserDefaults) throws -> Void) rethrows {
        let suite = "FocusTimerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let controller = MiniProgressController(defaults: defaults)
        controller.onItemUpdated = { _, _ in true }
        controller.onTimerAlert = {}
        defer { controller.closeAll(); defaults.removePersistentDomain(forName: suite) }
        try body(controller, defaults)
    }

    func testScheduledSessionsUseTheirOwnFullDurationWithoutChangingDefaults() throws {
        try withController { controller, defaults in
            let preferences = FocusTimerSettings(mode: .pomodoro, workMinutes: 25, breakMinutes: 7)
            defaults.set(try JSONEncoder().encode(preferences), forKey: "focusTimerSettings")
            // Separate blocks for the same task must each supply their own duration.
            for minutes in [15, 45, 240] {
                XCTAssertTrue(controller.show(title: "Scheduled", id: "scheduled", progress: 0.8,
                    estimatedMinutes: minutes, type: .task, scheduledWorkMinutes: minutes))
                let item = try XCTUnwrap(controller.activeItem(for: "scheduled"))
                XCTAssertEqual(item.focusTimer?.phaseDuration, Double(minutes * 60))
                XCTAssertEqual(item.focusTimer?.settings.workMinutes, minutes)
                XCTAssertEqual(item.focusTimer?.settings.breakMinutes, 7)
                controller.closeAll()
            }
            XCTAssertTrue(controller.show(title: "Unscheduled", id: "normal", progress: 0,
                estimatedMinutes: 90, type: .task))
            XCTAssertEqual(controller.activeItem(for: "normal")?.focusTimer?.phaseDuration, 25 * 60)
            XCTAssertEqual(try JSONDecoder().decode(FocusTimerSettings.self,
                from: XCTUnwrap(defaults.data(forKey: "focusTimerSettings"))), preferences)
        }
    }

    func testEnablingPomodoroAfterScheduledSimpleSessionRestoresBlockDuration() throws {
        try withController { controller, defaults in
            XCTAssertTrue(controller.show(title: "Scheduled", id: "scheduled", progress: 0.5,
                estimatedMinutes: 45, type: .task, scheduledWorkMinutes: 45))
            XCTAssertNil(controller.activeItem(for: "scheduled")?.focusTimer)
            controller.saveAllState()
            // Rehydrate the saved session rather than relying on current Calendar state.
            let restored = MiniProgressController(defaults: defaults)
            restored.onItemUpdated = { _, _ in true }
            restored.onTimerAlert = {}
            defer { restored.closeAll() }
            restored.restoreAllState()
            let model = try XCTUnwrap(restored.viewModelForTesting(id: "scheduled"))
            XCTAssertEqual(model.timerSettings.workMinutes, 45)
            var settings = model.timerSettings
            settings.mode = .pomodoro
            XCTAssertTrue(restored.configureTimer(id: "scheduled", settings: settings))
            XCTAssertEqual(restored.activeItem(for: "scheduled")?.focusTimer?.phaseDuration, 45 * 60)
            let preferences = try JSONDecoder().decode(FocusTimerSettings.self,
                from: XCTUnwrap(defaults.data(forKey: "focusTimerSettings")))
            XCTAssertEqual(preferences.workMinutes, 25)
            XCTAssertEqual(preferences.mode, .pomodoro)
        }
    }

    func testScheduledCountdownPauseCompletionAndRestoreKeepChosenDuration() throws {
        try withController { controller, defaults in
            defaults.set(try JSONEncoder().encode(FocusTimerSettings(mode: .pomodoro)),
                         forKey: "focusTimerSettings")
            XCTAssertTrue(controller.show(title: "Scheduled", id: "scheduled", progress: 0,
                estimatedMinutes: 45, type: .task, scheduledWorkMinutes: 45))
            let initial = try XCTUnwrap(controller.activeItem(for: "scheduled")?.focusTimer)
            let start = initial.lastTick
            let expectedRemaining = initial.remaining - 1_500
            controller.updateTimer(id: "scheduled", at: start.addingTimeInterval(1_500))
            XCTAssertEqual(controller.activeItem(for: "scheduled")?.focusTimer?.phase, .work)
            XCTAssertEqual(controller.activeItem(for: "scheduled")?.focusTimer?.remaining, expectedRemaining)
            XCTAssertTrue(controller.togglePause(id: "scheduled"))
            controller.saveAllState()
            let restored = MiniProgressController(defaults: defaults)
            restored.onItemUpdated = { _, _ in true }
            restored.onTimerAlert = {}
            defer { restored.closeAll() }
            restored.restoreAllState()
            XCTAssertEqual(restored.activeItem(for: "scheduled")?.focusTimer?.phaseDuration, 2_700)
            XCTAssertEqual(restored.activeItem(for: "scheduled")?.focusTimer?.remaining, expectedRemaining)
            XCTAssertTrue(restored.togglePause(id: "scheduled"))
            let resume = try XCTUnwrap(restored.activeItem(for: "scheduled")?.focusTimer?.lastTick)
            restored.updateTimer(id: "scheduled", at: resume.addingTimeInterval(1_201))
            XCTAssertEqual(restored.activeItem(for: "scheduled")?.focusTimer?.phase, .workComplete)
        }
    }

    private func readyToRotate(_ controller: MiniProgressController, scheduledMinutes: Int? = nil) -> Date {
        let now = Date()
        XCTAssertTrue(controller.show(title: "Current", id: "current", progress: 0.2, estimatedMinutes: scheduledMinutes ?? 10, type: .task, scheduledWorkMinutes: scheduledMinutes))
        var settings = FocusTimerSettings(); settings.mode = .pomodoro
        settings.workMinutes = 1; settings.breakMinutes = 1; settings.cyclesBeforeSwitch = 1
        XCTAssertTrue(controller.configureTimer(id: "current", settings: settings, at: now))
        controller.updateTimer(id: "current", at: now.addingTimeInterval(61))
        XCTAssertTrue(controller.performTimerAction(id: "current", action: .startBreak, at: now.addingTimeInterval(61)))
        controller.updateTimer(id: "current", at: now.addingTimeInterval(122))
        XCTAssertEqual(controller.activeItem(for: "current")?.focusTimer?.shouldChooseNextTask, true)
        XCTAssertEqual(controller.activeItem(for: "current")?.elapsedTime ?? -1, 60, accuracy: 0.2)
        return now
    }

    func testContinueBreakRestartsCountdownAndPreservesTaskDraftAndWorkedTime() throws {
        try withController { controller, defaults in
            let start = readyToRotate(controller)
            let completed = try XCTUnwrap(controller.activeItem(for: "current"))
            let model = try XCTUnwrap(controller.viewModelForTesting(id: "current"))
            model.draftNote = "Keep this draft"
            model.draftProgress = 0.65
            var alerts = 0
            controller.onTimerAlert = { alerts += 1 }
            let extensionStart = start.addingTimeInterval(130)

            controller.onItemUpdated = { _, _ in false }
            XCTAssertFalse(controller.performTimerAction(id: "current", action: .continueBreak(minutes: 5), at: extensionStart))
            XCTAssertEqual(controller.activeItem(for: "current")?.focusTimer, completed.focusTimer)
            XCTAssertNotNil(model.saveError)

            controller.onItemUpdated = { _, _ in true }
            XCTAssertTrue(controller.performTimerAction(id: "current", action: .continueBreak(minutes: 5), at: extensionStart))
            XCTAssertEqual(model.item.focusTimer?.phase, .rest)
            XCTAssertEqual(model.item.focusTimer?.remaining, 300)
            XCTAssertFalse(model.item.isPaused)
            XCTAssertNil(model.saveError)
            XCTAssertEqual(alerts, 0)
            let preferences = try XCTUnwrap(defaults.data(forKey: "focusTimerSettings"))
            XCTAssertEqual(try JSONDecoder().decode(FocusTimerSettings.self, from: preferences).breakMinutes, 1)

            controller.updateTimer(id: "current", at: extensionStart.addingTimeInterval(300))
            controller.updateTimer(id: "current", at: extensionStart.addingTimeInterval(301))
            XCTAssertEqual(alerts, 1)
            XCTAssertEqual(model.item.focusTimer?.phase, .restComplete)
            XCTAssertEqual(model.item.focusTimer?.completedCycles, 1)
            XCTAssertTrue(model.item.focusTimer?.shouldChooseNextTask == true)
            XCTAssertEqual(model.item.elapsedTime, completed.elapsedTime)
            XCTAssertEqual(model.item.sessions.map(\.startTime), completed.sessions.map(\.startTime))
            XCTAssertEqual(model.draftNote, "Keep this draft")
            XCTAssertEqual(model.draftProgress, 0.65)
        }
    }

    func testRotatingFromScheduledTaskUsesUnscheduledWorkDefault() {
        withController { controller, _ in
            _ = readyToRotate(controller, scheduledMinutes: 45)
            let next = TaskItem(id: "next", title: "Next", dueDate: Date().addingTimeInterval(3_600), dueDateHasTime: true)
            controller.taskSnapshot = { [next] }
            controller.startNextTask = { task in
                controller.show(title: task.title, id: task.id, progress: task.progress,
                                estimatedMinutes: 90, type: .task)
            }
            XCTAssertTrue(controller.switchFocusTask(from: "current", to: "next"))
            XCTAssertEqual(controller.activeItem(for: "next")?.focusTimer?.phaseDuration, 25 * 60)
            XCTAssertNil(controller.activeItem(for: "next")?.scheduledWorkMinutes)
        }
    }

    func testRejectedSwitchRetainsTaskDraftAndSelectionAndDoesNotStartAnotherTask() {
        withController { controller, _ in
            _ = readyToRotate(controller)
            controller.taskSnapshot = { [TaskItem(id: "next", title: "Next", dueDate: Date().addingTimeInterval(3_600), dueDateHasTime: true)] }
            let model = controller.viewModelForTesting(id: "current")!
            model.draftNote = "Keep this exact draft"
            model.draftProgress = 0.45
            var starts = 0
            controller.startNextTask = { _ in starts += 1; return false }
            controller.onItemUpdated = { _, _ in false }
            XCTAssertFalse(controller.switchFocusTask(from: "current", to: "next"))
            XCTAssertEqual(starts, 0)
            XCTAssertEqual(model.draftNote, "Keep this exact draft")
            XCTAssertEqual(model.draftProgress, 0.45)
            XCTAssertTrue(controller.hasMiniWindow(for: "current"))
        }
    }

    func testSuccessfulSwitchAtCapacitySavesOldTaskWithoutCompletingIt() {
        withController { controller, defaults in
            XCTAssertTrue(controller.show(title: "Other A", id: "other-a", progress: 0, estimatedMinutes: 10, type: .task))
            XCTAssertTrue(controller.show(title: "Other B", id: "other-b", progress: 0, estimatedMinutes: 10, type: .task))
            _ = readyToRotate(controller)
            var unrelatedPreferences = FocusTimerSettings()
            unrelatedPreferences.mode = .pomodoro; unrelatedPreferences.workMinutes = 77
            defaults.set(try! JSONEncoder().encode(unrelatedPreferences), forKey: "focusTimerSettings")
            let next = TaskItem(id: "next", title: "Next", dueDate: Date().addingTimeInterval(3_600), dueDateHasTime: true)
            controller.taskSnapshot = { [next] }
            var saved: MiniProgressItem?
            controller.onItemUpdated = { id, item in if id == "current" { saved = item }; return true }
            controller.viewModelForTesting(id: "current")?.draftNote = "Switching note"
            controller.viewModelForTesting(id: "current")?.draftProgress = 0.45
            controller.startNextTask = { task in
                controller.show(title: task.title, id: task.id, progress: task.progress, estimatedMinutes: task.durationMinutes, type: .task)
            }
            var endedIDs: [String] = []
            controller.onSessionEnded = { endedIDs.append($0.id) }
            XCTAssertTrue(controller.switchFocusTask(from: "current", to: "next"))
            XCTAssertEqual(endedIDs, ["current"], "Switching ends only the previous task's session")
            XCTAssertFalse(controller.hasMiniWindow(for: "current"))
            XCTAssertTrue(controller.hasMiniWindow(for: "next"))
            XCTAssertEqual(controller.activeItems.count, 3)
            XCTAssertEqual(saved?.progress, 0.45)
            XCTAssertEqual(saved?.noteHistory?.last?.note, "Switching note")
            XCTAssertNotNil(saved?.sessions.last?.endTime)
            XCTAssertEqual(controller.activeItem(for: "next")?.focusTimer?.completedCycles, 0)
            XCTAssertEqual(controller.activeItem(for: "next")?.focusTimer?.phaseDuration, 60)
        }
    }

    func testStartFailureKeepsSavedNoteAndAllowsContinuingCurrentTask() {
        withController { controller, _ in
            let now = readyToRotate(controller)
            controller.taskSnapshot = { [TaskItem(id: "next", title: "Next", dueDate: Date().addingTimeInterval(3_600), dueDateHasTime: true)] }
            controller.viewModelForTesting(id: "current")?.draftNote = "Do not lose this"
            controller.startNextTask = { _ in false }
            controller.onSessionEnded = { _ in XCTFail("A failed switch keeps the session open") }
            XCTAssertFalse(controller.switchFocusTask(from: "current", to: "next"))
            XCTAssertTrue(controller.hasMiniWindow(for: "current"))
            XCTAssertEqual(controller.activeItem(for: "current")?.noteHistory?.last?.note, "Do not lose this")
            XCTAssertTrue(controller.activeItem(for: "current")?.isPaused == true)
            XCTAssertTrue(controller.performTimerAction(id: "current", action: .continueTask, at: now.addingTimeInterval(123)))
            XCTAssertEqual(controller.activeItem(for: "current")?.focusTimer?.completedCycles, 0)
            XCTAssertEqual(controller.activeItem(for: "current")?.sessions.count, 2)
        }
    }

    func testEditingPausedTimerDoesNotInterruptOtherFocusAndSimpleModeKeepsWorkTime() {
        withController { controller, _ in
            let now = Date()
            _ = controller.show(title: "A", id: "a", progress: 0, estimatedMinutes: 10, type: .task)
            var settings = FocusTimerSettings(); settings.mode = .pomodoro
            XCTAssertTrue(controller.configureTimer(id: "a", settings: settings, at: now))
            controller.updateTimer(id: "a", at: now.addingTimeInterval(20))
            _ = controller.show(title: "B", id: "b", progress: 0, estimatedMinutes: 10, type: .task)
            XCTAssertTrue(controller.activeItem(for: "a")?.isPaused == true)
            settings.workMinutes = 30
            XCTAssertTrue(controller.configureTimer(id: "a", settings: settings))
            XCTAssertTrue(controller.activeItem(for: "b")?.isPaused == false)
            let elapsed = controller.activeItem(for: "a")!.elapsedTime
            settings.mode = .simple
            XCTAssertTrue(controller.configureTimer(id: "a", settings: settings))
            XCTAssertNil(controller.activeItem(for: "a")?.focusTimer)
            XCTAssertEqual(controller.activeItem(for: "a")!.elapsedTime, elapsed, accuracy: 0.1)
        }
    }

    func testNativeTimerPickerDoesNotSubmitSettingsDuringViewUpdates() throws {
        for mode in FocusTimerMode.allCases {
            var settings = FocusTimerSettings()
            settings.mode = mode
            let item = MiniProgressItem(id: "picker-render", title: "Render timer picker", progress: 0.3,
                elapsedTime: 0, isPaused: false, estimatedMinutes: 30, notes: "", sessions: [], type: .task,
                focusTimer: mode == .pomodoro ? FocusTimerState(settings: settings) : nil)
            let model = MiniProgressViewModel(item: item)
            model.timerSettings = settings
            var submitted: [FocusTimerSettings] = []
            let view = MiniProgressView(model: model, onUpdateProgress: { _ in true }, onPauseResume: { true },
                onFinishSession: { _ in true }, onForceEnd: { _, _ in true }, onAddNote: { _, _ in true },
                onCollapseRequested: {}, onExpandRequested: {}, onTimerSettings: { submitted.append($0); return true },
                onTimerAction: { _ in true }, nextTasks: { [] }, onNextTask: { _ in true })
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: MiniProgressLayout.expandedSize),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.frame = NSRect(origin: .zero, size: MiniProgressLayout.expandedSize)
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            model.item.progress = 0.4
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            func findPicker(in view: NSView) -> NSSegmentedControl? {
                if let picker = view as? NSSegmentedControl { return picker }
                return view.subviews.lazy.compactMap { findPicker(in: $0) }.first
            }
            let picker = try XCTUnwrap(findPicker(in: host))
            let action = try XCTUnwrap(picker.action)
            XCTAssertTrue(picker.sendAction(action, to: picker.target))
            XCTAssertTrue(submitted.isEmpty,
                          "Rendering or echoing the current \(mode) selection must not save settings: \(submitted)")
            let otherMode: FocusTimerMode = mode == .simple ? .pomodoro : .simple
            picker.selectedSegment = otherMode == .simple ? 0 : 1
            XCTAssertTrue(picker.sendAction(action, to: picker.target))
            XCTAssertEqual(submitted.map(\.mode), [otherMode],
                           "A real mode change must still be submitted exactly once")
            window.close()
        }
    }

    func testUnchangedTimerSettingsDoNotSavePublishOrCheckpointTheSession() throws {
        try withController { controller, _ in
            XCTAssertTrue(controller.show(title: "Same settings", id: "same-settings", progress: 0.2,
                                          estimatedMinutes: 30, type: .task))
            var settings = FocusTimerSettings()
            settings.mode = .pomodoro
            settings.workMinutes = 5
            XCTAssertTrue(controller.configureTimer(id: "same-settings", settings: settings))
            let model = try XCTUnwrap(controller.viewModelForTesting(id: "same-settings"))
            let before = try XCTUnwrap(controller.activeItem(for: "same-settings"))
            var published = 0
            let observation = controller.$activeItems.dropFirst().sink { _ in published += 1 }
            defer { observation.cancel() }
            var saves = 0
            controller.onItemUpdated = { _, _ in saves += 1; return true }
            XCTAssertTrue(controller.configureTimer(id: "same-settings", settings: settings,
                                                   at: Date().addingTimeInterval(60)))
            XCTAssertTrue(controller.configureTimer(id: "same-settings", settings: model.timerSettings))
            XCTAssertEqual(saves, 0)
            XCTAssertEqual(published, 0)
            XCTAssertEqual(controller.activeItem(for: "same-settings")?.elapsedTime, before.elapsedTime)
            XCTAssertEqual(controller.activeItem(for: "same-settings")?.focusTimer, before.focusTimer)
            settings.workMinutes = 10
            XCTAssertTrue(controller.configureTimer(id: "same-settings", settings: settings))
            XCTAssertEqual(saves, 1, "An actual setting change must still be durably accepted")
            XCTAssertGreaterThan(published, 0)
            XCTAssertEqual(model.timerSettings, settings)
            XCTAssertEqual(controller.activeItem(for: "same-settings")?.focusTimer?.phaseDuration,
                           before.focusTimer?.phaseDuration, "The current phase keeps its duration")
        }
    }

    func testExpandedTimerFitsItsPanel() {
        let item = MiniProgressItem(id: "layout", title: "Focus layout", progress: 0.3, elapsedTime: 0,
                                    isPaused: false, estimatedMinutes: 30, notes: "", sessions: [], type: .task,
                                    focusTimer: FocusTimerState(settings: FocusTimerSettings(mode: .pomodoro)))
        let view = MiniProgressView(model: MiniProgressViewModel(item: item), onUpdateProgress: { _ in true },
            onPauseResume: { true }, onFinishSession: { _ in true }, onForceEnd: { _,_ in true },
            onAddNote: { _,_ in true }, onCollapseRequested: {}, onExpandRequested: {}, onTimerSettings: { _ in true },
            onTimerAction: { _ in true }, nextTasks: { [] }, onNextTask: { _ in true })
        let host = NSHostingView(rootView: view)
        XCTAssertEqual(host.fittingSize.width, 340, accuracy: 1)
        XCTAssertEqual(host.fittingSize.height, MiniProgressLayout.expandedSize.height, accuracy: 1)
    }

    func testAlertOnceSettingsPreserveCurrentPhaseAndRestoreWaitsForResume() throws {
        try withController { controller, defaults in
            let now = Date()
            XCTAssertTrue(controller.show(title: "Focus", id: "current", progress: 0.2, estimatedMinutes: 10, type: .task))
            // Native window setup is real work time, independent of the synthetic timer phase.
            let initialElapsed = controller.activeItem(for: "current")?.elapsedTime ?? 0
            var settings = FocusTimerSettings(); settings.mode = .pomodoro; settings.workMinutes = 1
            XCTAssertTrue(controller.configureTimer(id: "current", settings: settings, at: now))
            controller.updateTimer(id: "current", at: now.addingTimeInterval(20))
            settings.workMinutes = 2
            XCTAssertTrue(controller.configureTimer(id: "current", settings: settings, at: now.addingTimeInterval(20)))
            XCTAssertEqual(controller.activeItem(for: "current")?.focusTimer?.phaseDuration, 60)
            var alerts = 0; controller.onTimerAlert = { alerts += 1 }
            controller.updateTimer(id: "current", at: now.addingTimeInterval(61))
            controller.updateTimer(id: "current", at: now.addingTimeInterval(500))
            XCTAssertEqual(alerts, 1)
            XCTAssertEqual(controller.activeItem(for: "current")?.elapsedTime ?? -1, initialElapsed + 60, accuracy: 0.2)
            XCTAssertTrue(controller.performTimerAction(id: "current", action: .continueTask, at: now.addingTimeInterval(500)))
            XCTAssertEqual(controller.activeItem(for: "current")?.focusTimer?.remaining, 120)
            controller.saveAllState()
            let restored = MiniProgressController(defaults: defaults)
            restored.onTimerAlert = {}
            defer { restored.closeAll() }
            restored.restoreAllState()
            let item = try XCTUnwrap(restored.activeItem(for: "current"))
            XCTAssertTrue(item.isPaused)
            XCTAssertEqual(item.focusTimer?.settings.workMinutes, 2)
            XCTAssertEqual(item.elapsedTime, initialElapsed + 60, accuracy: 0.2)
        }
    }
}
