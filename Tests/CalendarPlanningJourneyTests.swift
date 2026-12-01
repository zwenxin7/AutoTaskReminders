import XCTest
import SwiftUI
@testable import TaskReminder

/// Exercise native controls, rather than calling the same rules the implementation uses.
@MainActor
final class CalendarPlanningJourneyTests: XCTestCase {
    private func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    }

    private func elements(_ root: Any) -> [AnyObject] {
        let node = root as AnyObject
        return [node] + (node.accessibilityChildren?() ?? []).flatMap { elements($0) }
    }

    private func host<V: View>(_ view: V, width: CGFloat = 300) -> NSWindow {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        // SwiftUI only builds its native accessibility tree when an accessibility client is enabled.
        for attribute in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: true), with: attribute)
        }
        let window = JourneyWindow(contentRect: NSRect(x: 80, y: 80, width: width, height: 700),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.makeKeyAndOrderFront(nil)
        settle()
        return window
    }

    func testCollapsedCalendarCardHasWorkingVisibleScheduleButton() throws {
        let task = TaskItem(id: "journey-task", title: "Schedule this task", dueDate: Date())
        var chosen: String?
        let window = host(DashboardTaskRow(task: task, presentation: .deadlines, onChooseTime: { chosen = $0.id }))
        defer { window.close() }
        let button = try XCTUnwrap(elements(window).first { $0.accessibilityIdentifier?() == "calendar-schedule-journey-task" },
            "A collapsed Calendar card must expose scheduling directly, without a context menu or detail expansion")
        XCTAssertTrue(button.accessibilityPerformPress?() ?? false)
        settle()
        XCTAssertEqual(chosen, task.id)
    }
    func testVisibleAddStepsButtonAndLiveTotalAcrossTaskCardPlacements() throws {
        let sync = ReminderSyncEngine.shared
        let previous = sync.allTasks
        defer { sync.allTasks = previous }
        for placement in 0...3 {
            let identity = UUID()
            let parent = TaskItem(id: "visible-steps-parent", title: "Phil test", dueDate: Date(),
                durationMinutes: 30, hierarchy: .init(id: identity))
            sync.allTasks = [parent]
            let width: CGFloat = placement == 0 ? 620 : placement == 3 ? 236 : 270
            let window = host(StepDurationJourneyCard(sync: sync, placement: placement), width: width)
            defer { window.close() }
            let add = try find("task-add-steps-\(parent.id)", in: window)
            XCTAssertGreaterThan(add.accessibilityFrame?().width ?? 0, 60, "Use a labeled, directly visible button")
            try press("task-add-steps-\(parent.id)", in: window)
            _ = try find("task-new-step-\(parent.id)", in: window)
            XCTAssertEqual(sync.allTasks.count, 1, "Opening the input must not create a reminder")
            var children = [20, 20, 20, 15, 15].enumerated().map {
                TaskItem(id: "visible-step-\($0.offset)", title: "Step \($0.offset + 1)",
                    durationMinutes: $0.element, hierarchy: .init(parentID: identity, order: Double($0.offset)))
            }
            sync.allTasks = [parent] + children
            let total = try find("task-total-duration-\(parent.id)", in: window)
            XCTAssertEqual((total as? NSObject)?.perform(NSSelectorFromString("accessibilityValue"))?.takeUnretainedValue() as? String, "90 minutes")
            XCTAssertFalse(elements(window).contains { $0.accessibilityLabel?() == "Task duration" }, "Derived totals must not expose a manual duration picker")
            children[0].durationMinutes = 40
            sync.allTasks = [parent] + children
            let changed = try find("task-total-duration-\(parent.id)", in: window)
            XCTAssertEqual((changed as? NSObject)?.perform(NSSelectorFromString("accessibilityValue"))?.takeUnretainedValue() as? String, "110 minutes")
            if let directory = ProcessInfo.processInfo.environment["TASKREMINDER_UI_OUTPUT"],
               let view = window.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to:
                    URL(fileURLWithPath: directory).appendingPathComponent("step-duration-\(placement).png"))
            }
        }
    }

    private func find(_ identifier: String, in window: NSWindow) throws -> AnyObject {
        settle()
        let roots = [window] + (window.attachedSheet.map { [$0] } ?? [])
        return try XCTUnwrap(roots.flatMap { elements($0) }.first { $0.accessibilityIdentifier?() == identifier }, identifier)
    }

    private func press(_ identifier: String, in window: NSWindow) throws {
        let button = try find(identifier, in: window)
        let undo = window.undoManager
        let needsGroup = undo?.groupingLevel == 0
        if needsGroup { undo?.beginUndoGrouping() }
        XCTAssertTrue(button.accessibilityPerformPress?() ?? false, identifier)
        settle()
        if needsGroup { undo?.endUndoGrouping() }
    }

    private func withCalendar(_ tasks: [TaskItem], run: (NSWindow, DailyPlanManager, CalendarNavigation, UndoManager) throws -> Void) throws {
        let sync = ReminderSyncEngine.shared, health = AppHealthState.shared
        let oldTasks = sync.allTasks, oldStorage = health.storage, oldReminders = health.reminders
        sync.allTasks = tasks
        health.setStorage(.ready(lastSuccess: Date()))
        health.setReminders(.ready(lastSuccess: Date()))
        let suite = "CalendarPlanningJourney.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let manager = DailyPlanManager(defaults: defaults)
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        let navigation = CalendarNavigation(date: tomorrow, mode: .day)
        let window = host(WeeklyCalendarView(navigation: navigation, usesLiveData: false, dailyPlan: manager)
            , width: 1300)
        let undo = window.undoManager!; undo.groupsByEvent = false
        defer {
            window.attachedSheet?.close(); window.close()
            sync.allTasks = oldTasks
            health.setStorage(oldStorage); health.setReminders(oldReminders)
            defaults.removePersistentDomain(forName: suite)
        }
        try run(window, manager, navigation, undo)
    }

    private func editBlock(_ block: DailyPlanBlock, in window: NSWindow) throws {
        let node = try find("calendar-block-\(block.id)", in: window)
        let action = try XCTUnwrap((node.accessibilityCustomActions?() ?? []).first { $0.name == "Edit time" })
        XCTAssertTrue(action.handler?() ?? false)
        settle()
    }

    func testCalendarNativeCreateCancelSaveReopenUndoRedoAndRemove() throws {
        let task = TaskItem(id: "journey-root", title: "Plan through the real Calendar", dueDate: Date(), durationMinutes: 45)
        try withCalendar([task]) { window, manager, navigation, undo in
            try press("calendar-schedule-\(task.id)", in: window)
            try press("calendar-plan-cancel", in: window)
            XCTAssertTrue(manager.plannedCalendarBlocks.isEmpty)
            try press("calendar-schedule-\(task.id)", in: window)
            let sheet = try XCTUnwrap(window.attachedSheet)
            for label in ["Planned start time", "Planned duration"] {
                let field = try XCTUnwrap(elements(sheet).first { $0.accessibilityLabel?() == label }, label)
                XCTAssertTrue(field.accessibilityPerformIncrement?() ?? false, label)
            }
            undo.beginUndoGrouping()
            try press("calendar-plan-save", in: window)
            undo.endUndoGrouping()
            let saved = try XCTUnwrap(manager.plannedCalendarBlocks.first)
            XCTAssertEqual(saved.taskID, task.id)
            XCTAssertTrue(Calendar.current.isDate(saved.startDate, inSameDayAs: navigation.selectedDate))
            XCTAssertEqual(Calendar.current.component(.hour, from: saved.startDate), 9)
            XCTAssertEqual(Calendar.current.component(.minute, from: saved.startDate), 15)
            XCTAssertEqual(saved.durationMinutes, 60)
            _ = try find("calendar-planned-\(task.id)", in: window)
            undo.undo(); settle()
            XCTAssertTrue(manager.plannedCalendarBlocks.isEmpty)
            undo.redo(); settle()
            XCTAssertEqual(manager.plannedCalendarBlocks, [saved])
            try editBlock(saved, in: window)
            try press("calendar-plan-save", in: window)
            XCTAssertEqual(manager.plannedCalendarBlocks, [saved], "Editing a block preserves its identity")
            try editBlock(saved, in: window)
            try press("calendar-plan-remove", in: window)
            XCTAssertTrue(manager.plannedCalendarBlocks.isEmpty)
            XCTAssertEqual(ReminderSyncEngine.shared.task(withID: task.id)?.dueDate, task.dueDate)
        }
    }

    func testNativeScheduleSameTaskTwiceAndEditRemoveOnlySecondSession() throws {
        let task = TaskItem(id: "repeat-session", title: "Study twice", dueDate: Date(), durationMinutes: 45)
        try withCalendar([task]) { window, manager, navigation, undo in
            for mode in [CalendarDisplayMode.day, .week] {
                navigation.mode = mode; settle()
                try press("calendar-schedule-\(task.id)", in: window)
                try press("calendar-plan-save", in: window)
            }
            let blocks = manager.plannedCalendarBlocks
            XCTAssertEqual(blocks.count, 2)
            XCTAssertEqual(Set(blocks.map(\.id)).count, 2)
            let first = try XCTUnwrap(blocks.first), second = try XCTUnwrap(blocks.last)
            try editBlock(second, in: window)
            let field = try XCTUnwrap(elements(try XCTUnwrap(window.attachedSheet)).first { $0.accessibilityLabel?() == "Planned start time" })
            XCTAssertTrue(field.accessibilityPerformIncrement?() ?? false); settle()
            try press("calendar-plan-save", in: window)
            XCTAssertEqual(manager.scheduledBlock(id: first.id), first)
            let moved = try XCTUnwrap(manager.scheduledBlock(id: second.id))
            XCTAssertNotEqual(moved.startDate, second.startDate)
            try editBlock(moved, in: window)
            try press("calendar-plan-remove", in: window)
            XCTAssertEqual(manager.plannedCalendarBlocks, [first])
            undo.undo(); settle()
            XCTAssertEqual(manager.plannedCalendarBlocks.count, 2)
            XCTAssertEqual(manager.scheduledBlock(id: first.id), first)
            XCTAssertEqual(ReminderSyncEngine.shared.task(withID: task.id)?.dueDate, task.dueDate)
        }
    }

    func testChildHasItsOwnVisiblePlanningActionAndDoesNotScheduleItsParent() throws {
        let identity = UUID()
        let parent = TaskItem(id: "journey-parent", title: "Undated parent", hierarchy: TaskHierarchyMetadata(id: identity))
        let child = TaskItem(id: "journey-child", title: "Dated child", dueDate: Date(),
            durationMinutes: 30, hierarchy: TaskHierarchyMetadata(parentID: identity))
        try withCalendar([parent, child]) { window, manager, _, _ in
            try press("dashboard-task-details-\(parent.id)", in: window)
            try press("calendar-schedule-\(child.id)", in: window)
            try press("calendar-plan-save", in: window)
            XCTAssertEqual(manager.plannedCalendarBlocks.map(\.taskID), [child.id])
            XCTAssertEqual(manager.plannedCalendarBlocks.first?.durationMinutes, 30)
            _ = try find("calendar-planned-\(child.id)", in: window)
            XCTAssertNil(ReminderSyncEngine.shared.task(withID: parent.id)?.dueDate)
            XCTAssertEqual(ReminderSyncEngine.shared.task(withID: child.id)?.dueDate, child.dueDate)
        }
    }

    func testUpcomingListShowsEveryTaskBeforeAndAfterSearching() throws {
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
        let tasks = [TaskItem(id: "search-overdue", title: "Needle overdue", dueDate: yesterday),
                     TaskItem(id: "search-undated", title: "Needle undated")]
            + (0..<7).map { TaskItem(id: "search-\($0)", title: "Needle \($0)", dueDate: Date()) }
        let health = AppHealthState.shared, oldStorage = AppHealthState.shared.storage, oldReminders = AppHealthState.shared.reminders
        health.setStorage(.ready(lastSuccess: Date())); health.setReminders(.ready(lastSuccess: Date()))
        defer { health.setStorage(oldStorage); health.setReminders(oldReminders) }
        let window = host(SearchHarness(tasks: tasks))
        defer { window.close() }
        let search = try find("deadline-task-search", in: window)
        let upcoming = tasks.dropFirst(2)
        for task in upcoming { _ = try find("calendar-schedule-\(task.id)", in: window) }
        XCTAssertFalse(elements(window).contains {
            let label = $0.accessibilityLabel?() ?? ""
            return label.hasPrefix("Show all") || label == "Show fewer"
        })
        func fields(_ view: NSView) -> [NSTextField] {
            (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields)
        }
        let field = try XCTUnwrap(fields(window.contentView!).first { $0.placeholderString == "Search tasks" })
        window.makeFirstResponder(field)
        let editor = try XCTUnwrap(window.fieldEditor(true, for: field) as? NSTextView)
        editor.insertText("Needle", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        settle()
        XCTAssertEqual((search as? NSObject)?.perform(NSSelectorFromString("accessibilityValue"))?.takeUnretainedValue() as? String, "Needle", "Drive the actual native search field")
        for task in tasks { _ = try find("calendar-schedule-\(task.id)", in: window) }
        editor.insertText("", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        settle()
        XCTAssertEqual(elements(window).filter { ($0.accessibilityIdentifier?() ?? "").hasPrefix("calendar-schedule-search-") }.count,
            upcoming.count, "Clearing search restores every upcoming task")
    }

    func testLaterTasksRemainSchedulableWhenBrowsingAFutureWeek() throws {
        let distant = Calendar.current.date(byAdding: .day, value: 60, to: Date())!
        let tasks = [TaskItem(id: "later-undated", title: "Undated task"),
                     TaskItem(id: "later-distant", title: "Distant deadline", dueDate: distant)]
        try withCalendar(tasks) { window, manager, navigation, _ in
            navigation.move(14)
            settle()
            let later = try XCTUnwrap(elements(window).first { ($0.accessibilityLabel?() ?? "").hasPrefix("Later · No deadline") })
            XCTAssertTrue(later.accessibilityPerformPress?() ?? false)
            for task in tasks {
                try press("calendar-schedule-\(task.id)", in: window)
                try press("calendar-plan-save", in: window)
                let block = try XCTUnwrap(manager.nextPlannedBlock(for: task.id))
                XCTAssertTrue(Calendar.current.isDate(block.startDate, inSameDayAs: navigation.selectedDate))
                XCTAssertEqual(ReminderSyncEngine.shared.task(withID: task.id)?.dueDate, task.dueDate)
            }
            XCTAssertEqual(Set(manager.plannedCalendarBlocks.map(\.taskID)), Set(tasks.map(\.id)))
        }
    }

    /// Opt in when controlling the isolated test window with native mouse input.
    func testNativeDragScheduleMoveAndAdjustDurationInCalendar() throws {
        guard ProcessInfo.processInfo.environment["TASKREMINDER_NATIVE_DRAG_CHECK"] == "1" else {
            throw XCTSkip("Opt in to the isolated Calendar mouse-journey check")
        }
        let task = TaskItem(id: "native-drag", title: "Drag this planning card", dueDate: Date(), durationMinutes: 45)
        try withCalendar([task]) { window, manager, navigation, undo in
            window.title = "TaskReminder isolated Calendar drag check"
            window.setContentSize(NSSize(width: 1300, height: 850))
            NSApp.activate(ignoringOtherApps: true)
            defer { window.orderOut(nil); ForegroundApplication.handBack() }
            // Native events use the same automatic undo grouping as a normal app window.
            undo.groupsByEvent = true
            print("CALENDAR_MOUSE_READY pid=\(ProcessInfo.processInfo.processIdentifier)")
            let monitor = MouseJourneyMonitor(manager: manager)
            NSApp.finishLaunching()
            let timer = Timer.scheduledTimer(timeInterval: 0.05, target: monitor,
                selector: #selector(MouseJourneyMonitor.tick), userInfo: nil, repeats: true)
            NSApp.run()
            timer.invalidate()
            let block = try XCTUnwrap(manager.plannedCalendarBlocks.first)
            XCTAssertEqual(block.taskID, task.id)
            XCTAssertTrue(Calendar.current.isDate(block.startDate, inSameDayAs: navigation.selectedDate))
            XCTAssertGreaterThanOrEqual(manager.calendarRevision, 3, "Schedule, move and duration adjustment must each persist")
            XCTAssertNotEqual(block.startDate, monitor.firstStart)
            XCTAssertNotEqual(block.durationMinutes, 45)
            XCTAssertEqual(ReminderSyncEngine.shared.task(withID: task.id)?.dueDate, task.dueDate)
            print("CALENDAR_MOUSE_SAVED start=\(block.startDate) minutes=\(block.durationMinutes) revisions=\(manager.calendarRevision)")
        }
    }

    @MainActor
    private final class MouseJourneyMonitor: NSObject {
        let manager: DailyPlanManager
        let timeout = Date().addingTimeInterval(180)
        var firstStart: Date?

        init(manager: DailyPlanManager) { self.manager = manager }

        @objc func tick() {
            let block = manager.plannedCalendarBlocks.first
            if firstStart == nil { firstStart = block?.startDate }
            let changed = block.map { $0.startDate != firstStart && $0.durationMinutes != 45 } ?? false
            if changed || Date() >= timeout {
                NSApp.stop(nil)
                NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                    subtype: 0, data1: 0, data2: 0)!, atStart: false)
            }
        }
    }

    private struct SearchHarness: View {
        let tasks: [TaskItem]
        @State private var query = ""
        var body: some View {
            DeadlinePanel(search: $query, tasks: tasks, showsLater: true, onChooseTime: { _ in }) { EmptyView() }
        }
    }

    private final class JourneyWindow: NSWindow {
        private let historyUndo = UndoManager()
        override var undoManager: UndoManager? { historyUndo }
    }

}

@MainActor
private struct StepDurationJourneyCard: View {
    @ObservedObject var sync: ReminderSyncEngine
    let placement: Int

    var body: some View {
        if let task = sync.task(withID: "visible-steps-parent") {
            DashboardTaskRow(task: task, initiallyExpanded: true,
                presentation: placement == 0 ? .dashboard : .deadlines,
                onChooseTime: placement == 2 ? { _ in } : nil)
        }
    }
}
