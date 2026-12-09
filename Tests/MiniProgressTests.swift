import Foundation
@testable import TaskReminder

struct MiniProgressTests {
    @MainActor
    static func runAll() -> (passed: Int, failed: Int) {
        var passed = 0
        var failed = 0

        func assert(_ condition: Bool, _ name: String) {
            if condition {
                passed += 1
            } else {
                failed += 1
                print("FAIL: \(name)")
            }
        }

        let session = ProgressSession(
            startTime: Date(timeIntervalSince1970: 100),
            endTime: nil,
            startProgress: 0.2,
            endProgress: nil,
            note: ""
        )
        let item = MiniProgressItem(
            id: "mini-task",
            title: "Mini task",
            progress: 0.2,
            elapsedTime: 120,
            isPaused: false,
            estimatedMinutes: 30,
            notes: "",
            sessions: [session],
            type: .task
        )

        let updated = MiniProgressController.itemByUpdatingProgress(item, progress: 0.65)
        assert(updated.progress == 0.65, "Mini progress should update to the selected value")
        assert(updated.sessions.last?.endProgress == 0.65, "Mini progress should update its active session")

        let clampedLow = MiniProgressController.itemByUpdatingProgress(item, progress: -1)
        let clampedHigh = MiniProgressController.itemByUpdatingProgress(item, progress: 2)
        assert(clampedLow.progress == 0, "Mini progress should clamp values below zero")
        assert(clampedHigh.progress == 1, "Mini progress should clamp values above 100 percent")

        let noteDate = Date(timeIntervalSince1970: 200)
        let withNote = MiniProgressController.itemByAddingNote(
            updated,
            note: "  Draft completed  ",
            progress: 0.7,
            at: noteDate
        )
        assert(withNote.noteHistory?.count == 1, "Mini progress should append progress notes")
        assert(withNote.noteHistory?.first?.note == "Draft completed", "Progress notes should be trimmed")
        assert(withNote.noteHistory?.first?.progress == 0.7, "Progress notes should capture the current slider percentage")
        assert(withNote.noteHistory?.first?.timestamp == noteDate, "Progress notes should capture their timestamp")

        let finished = MiniProgressController.itemByFinishingSession(
            withNote,
            progress: 0.7,
            at: Date(timeIntervalSince1970: 300)
        )
        assert(finished.progress == 0.7, "That's It for Now should save unfinished progress")
        assert(finished.sessions.last?.endProgress == 0.7, "That's It for Now should close the current session")
        assert(finished.sessions.last?.endTime == Date(timeIntervalSince1970: 300), "Ending a session should save its end time")
        let finishedAtOneHundred = MiniProgressController.itemByFinishingSession(item, progress: 1.0)
        assert(finishedAtOneHundred.progress < 1.0, "That's It for Now should never complete a task")

        var acceptanceCalls = 0
        let rejected = MiniProgressController.isDurablyAccepted(
            id: item.id,
            item: updated,
            by: { _, _ in
                acceptanceCalls += 1
                return false
            }
        )
        assert(!rejected, "Mini progress must retain its prior UI state when persistence rejects an update")
        assert(acceptanceCalls == 1, "Mini progress should cross the durable acceptance boundary exactly once")

        var pausedItem = updated
        pausedItem.id = "paused-task"
        pausedItem.title = "Paused task"
        pausedItem.isPaused = true
        var overtimeItem = updated
        overtimeItem.id = "overtime-habit"
        overtimeItem.title = "Overtime habit"
        overtimeItem.elapsedTime = 4_000
        overtimeItem.estimatedMinutes = 30
        overtimeItem.type = .habit
        let petState = MiniProgressPetState(items: [updated, pausedItem, overtimeItem])
        assert(petState.taskCount == 3, "The shared companion should represent every active item")
        assert(petState.hasRunningTask, "The companion should report when at least one item is running")
        assert(!petState.allTasksPaused, "A mixed companion state should not report every item as paused")
        assert(petState.hasOvertimeTask, "The companion should expose overtime state")
        assert(
            petState.tasks.map(\.id) == [updated.id, pausedItem.id, overtimeItem.id],
            "Companion progress segments should preserve stable task order"
        )
        assert(
            MiniProgressPetState(items: [pausedItem]).allTasksPaused,
            "A paused-only companion should expose its paused state"
        )
        assert(
            MiniProgressPetState.formatTime(3_661) == "1:01:01",
            "Companion elapsed time should use the full hour format"
        )
        assert(
            MiniProgressLayout.petIconSize.width == 56 && MiniProgressLayout.petIconSize.height == 56,
            "The passive companion should remain a 56 point icon"
        )
        let screenFrame = NSRect(x: 100, y: 50, width: 1_000, height: 700)
        let petFrame = MiniProgressLayout.bottomRightFrame(
            in: screenFrame,
            size: MiniProgressLayout.petIconSize
        )
        assert(
            petFrame.maxX == screenFrame.maxX - MiniProgressLayout.screenMargin &&
                petFrame.minY == screenFrame.minY + MiniProgressLayout.screenMargin,
            "The companion should remain inside the current screen's bottom-right margin"
        )

        // The Dock: a hidden Dock (auto-hide, full-screen Space) still slides over the bottom edge.
        let screen = NSRect(x: 0, y: 0, width: 1_710, height: 1_107)
        let noDockReserved = NSRect(x: 0, y: 0, width: 1_710, height: 1_073)
        let plainDock = DockSettings(edge: .bottom, tileSize: 59)
        assert(
            plainDock.clearArea(screenFrame: screen, visibleFrame: noDockReserved).minY == 71,
            "A hidden bottom Dock should still keep panels above its full height"
        )
        let shownDock = NSRect(x: 0, y: 80, width: 1_710, height: 993)
        assert(
            plainDock.clearArea(screenFrame: screen, visibleFrame: shownDock).minY == 80,
            "A shown Dock's reserved space should win when it is larger than the estimate"
        )
        let magnified = DockSettings(edge: .bottom, tileSize: 59, magnifiedSize: 76)
        assert(
            magnified.clearArea(screenFrame: screen, visibleFrame: noDockReserved).minY == 71 + 17,
            "Magnified Dock icons should not reach the panels"
        )
        let rightDock = DockSettings(edge: .right, tileSize: 48)
        let rightArea = rightDock.clearArea(screenFrame: screen, visibleFrame: noDockReserved)
        assert(
            rightArea.maxX == 1_710 - 60 && rightArea.minY == 0,
            "A right-side Dock should move panels left, not up"
        )

        // Moving the pill: a tenth of the width left, a quarter of the height above the Dock up.
        let clear16 = magnified.clearArea(screenFrame: screen, visibleFrame: noDockReserved)
        let limit16 = MiniProgressLayout.pillMoveLimit(clearArea: clear16, screenFrame: screen)
        assert(limit16 == CGSize(width: 171, height: 254), "A 16-inch screen should allow 171 points left and 254 up")
        let screen13 = NSRect(x: 0, y: 0, width: 1_470, height: 956)
        let clear13 = magnified.clearArea(screenFrame: screen13, visibleFrame: NSRect(x: 0, y: 0, width: 1_470, height: 922))
        assert(
            MiniProgressLayout.pillMoveLimit(clearArea: clear13, screenFrame: screen13) == CGSize(width: 147, height: 217),
            "A 13-inch screen should allow less room"
        )
        let shortScreen = NSRect(x: 0, y: 0, width: 1_280, height: 560)
        let shortClear = magnified.clearArea(screenFrame: shortScreen, visibleFrame: NSRect(x: 0, y: 0, width: 1_280, height: 526))
        let shortLimit = MiniProgressLayout.pillMoveLimit(clearArea: shortClear, screenFrame: shortScreen)
        assert(
            shortLimit.height == shortClear.height - MiniProgressLayout.screenMargin - MiniProgressLayout.tallestCompanionHeight,
            "On a short screen, session details above the pill should still fit below the menu bar"
        )
        assert(
            MiniProgressLayout.clampedPillMove(CGPoint(x: 900, y: -40), limit: limit16) == CGPoint(x: 171, y: 0),
            "A drag past the area's edge should stop at it"
        )
        let moved = MiniProgressLayout.movedArea(clear16, by: CGPoint(x: 100, y: 50))
        let movedPill = MiniProgressLayout.bottomRightFrame(in: moved, size: MiniProgressLayout.petIconSize)
        let homePill = MiniProgressLayout.bottomRightFrame(in: clear16, size: MiniProgressLayout.petIconSize)
        assert(
            movedPill.origin == CGPoint(x: homePill.minX - 100, y: homePill.minY + 50) && moved.maxY == clear16.maxY,
            "Everything placed from the moved area should follow the pill, keeping the top"
        )
        let lowPill = MiniProgressLayout.bottomRightFrame(in: MiniProgressLayout.pillArea(clear16, move: .zero), size: MiniProgressLayout.petIconSize)
        assert(
            lowPill.minY == clear16.minY && lowPill.minX == homePill.minX,
            "The pill's window should rest on the Dock's highest point, its inset the only gap"
        )
        assert(
            !MiniProgressLayout.isPillDrag(from: .zero, to: CGPoint(x: 2, y: 3))
                && MiniProgressLayout.isPillDrag(from: .zero, to: CGPoint(x: 0, y: 4)),
            "A press that moves less than 4 points should stay a click"
        )
        let moveDefaults = UserDefaults(suiteName: "MiniProgressTests.pillMove")!
        moveDefaults.removePersistentDomain(forName: "MiniProgressTests.pillMove")
        MiniProgressLayout.savePillMove(CGPoint(x: 120, y: 80), moveDefaults)
        assert(MiniProgressController(defaults: moveDefaults).pillMove == CGPoint(x: 120, y: 80),
               "The pill's move should be saved and restored")
        MiniProgressLayout.savePillMove(.zero, moveDefaults)
        assert(moveDefaults.object(forKey: MiniProgressLayout.pillMoveKey) == nil, "Resetting should forget the move")
        moveDefaults.removePersistentDomain(forName: "MiniProgressTests.pillMove")

        var mainTask = TaskItem(
            id: item.id,
            title: item.title,
            reminderID: item.id,
            progress: item.progress
        )
        mainTask.progress = updated.progress
        mainTask.mergeProgressNotes(withNote.noteHistory ?? [])
        let engine = ReminderSyncEngine()
        engine.allTasks = [TaskItem(id: item.id, title: item.title, reminderID: item.id, progress: item.progress)]
        _ = engine.applyTaskToInMemoryStore(mainTask, status: .inProgress, isCompleted: false)
        assert(
            engine.allTasks.first(where: { $0.id == item.id })?.progress == 0.65,
            "Mini progress updates should immediately refresh the main task record"
        )
        assert(
            engine.allTasks.first(where: { $0.id == item.id })?.progressNotes.first?.note == "Draft completed",
            "Mini progress notes should immediately refresh the main task record"
        )

        var deduplicatedTask = mainTask
        deduplicatedTask.mergeProgressNotes(withNote.noteHistory ?? [])
        assert(deduplicatedTask.progressNotes.count == 1, "Repeated mini callbacks should not duplicate progress notes")

        let originalTask = TaskItem(id: "same-id", progress: 0.2)
        let changedTask = TaskItem(id: "same-id", progress: 0.6)
        assert(originalTask != changedTask, "Task changes with the same ID should still refresh SwiftUI")

        print("MiniProgressTests: \(passed)/\(passed + failed) passed")
        return (passed, failed)
    }
}
