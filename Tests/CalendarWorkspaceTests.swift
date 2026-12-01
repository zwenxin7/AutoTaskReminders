import XCTest
import SwiftUI
@testable import TaskReminder

@MainActor
final class CalendarWorkspaceTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/New_York")!; return c
    }
    private func date(_ day: Int = 22, month: Int = 10, hour: Int = 10) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
    }
    func testDayWeekNavigationPreservesDateAndUsesCalendarDaysAcrossDST() {
        let navigation = CalendarNavigation(date: date(31), mode: .day, calendar: calendar)
        let selected = navigation.selectedDate
        navigation.mode = .week
        XCTAssertEqual(navigation.selectedDate, selected)
        XCTAssertEqual(navigation.visibleDates.count, 7)
        navigation.move(1)
        XCTAssertEqual(calendar.component(.day, from: navigation.selectedDate), 7)
        XCTAssertEqual(calendar.component(.hour, from: navigation.selectedDate), 10)
        navigation.mode = .day
        navigation.move(-1)
        XCTAssertEqual(calendar.component(.day, from: navigation.selectedDate), 6)
        XCTAssertEqual(navigation.visibleDates.count, 1)
        navigation.open(on: selected, mode: .day, showTasks: false)
        XCTAssertFalse(navigation.showsTasks)
        XCTAssertEqual(navigation.selectedDate, selected)
    }
    func testPlanningDropAcceptsPlanTaskAndStepPayloads() {
        XCTAssertEqual(CalendarTaskDragPayload.taskID(from: "taskreminder-plan:task-1"), "task-1")
        XCTAssertEqual(CalendarTaskDragPayload.taskID(from: "taskreminder-step:step-1"), "step-1")
        XCTAssertEqual(CalendarTaskDragPayload.taskID(from: "taskreminder-task:root-1"), "root-1")
        XCTAssertNil(CalendarTaskDragPayload.taskID(from: "taskreminder-plan:"))
        XCTAssertNil(CalendarTaskDragPayload.taskID(from: "Task 1"))
    }
    func testMixedEventTaskAndAnchorOverlapsUseSharedColumns() {
        let start = date()
        let columns = CalendarGridRules.columns([
            ("event", DateInterval(start: start, duration: 3600)),
            ("task", DateInterval(start: start.addingTimeInterval(900), duration: 1800)),
            ("anchor", DateInterval(start: start.addingTimeInterval(1800), duration: 2700)),
            ("later", DateInterval(start: start.addingTimeInterval(7200), duration: 900))
        ])
        XCTAssertEqual(columns["event"]?.1, 3)
        XCTAssertNotEqual(columns["event"]?.0, columns["task"]?.0)
        XCTAssertEqual(columns["later"]?.1, 1)
    }
    func testMoveAndBothResizeEdgesSnapOnlyTheirCommittedValues() {
        let original = DateInterval(start: date(), duration: 3600)
        let moved = CalendarGridRules.moved(original, days: 1, minutes: 23, calendar: calendar)
        XCTAssertEqual(calendar.component(.day, from: moved.start), 23)
        XCTAssertEqual(calendar.component(.minute, from: moved.start), 30)
        XCTAssertEqual(moved.duration, 3600)
        let bottom = CalendarGridRules.resized(original, top: false, minutes: 23, calendar: calendar)
        XCTAssertEqual(bottom.duration, 5400)
        let top = CalendarGridRules.resized(original, top: true, minutes: 23, calendar: calendar)
        XCTAssertEqual(top.end, original.end)
        XCTAssertEqual(top.duration, 1800)
    }
    func testTaskUndoRedoIsAtomicAndRefusesStaleNotificationOrFocusState() throws {
        let name = "CalendarUndo.\(UUID().uuidString)"
        let isolated = UserDefaults(suiteName: name)!
        defer { isolated.removePersistentDomain(forName: name) }
        let manager = DailyPlanManager(defaults: isolated, nowProvider: { self.date(hour: 9) }, calendar: calendar)
        let t = TaskItem(id: "task", title: "Task"), initial = DailyPlanBlock(task: TaskItem(id: "task", title: "Task"), startDate: date(), durationMinutes: 45)
        let history = CalendarEditHistory(), undo = UndoManager(); undo.groupsByEvent = false
        XCTAssertNil(manager.editCalendarBlock(initial, replacing: nil, tasks: [t]))
        var moved = initial; moved.startDate = date(23)
        undo.beginUndoGrouping()
        XCTAssertTrue(history.editTask(moved, replacing: initial, manager: manager, tasks: { [t] }, undoManager: undo))
        undo.endUndoGrouping()
        undo.undo()
        XCTAssertEqual(manager.calendarBlocks(on: initial.startDate), [initial])
        XCTAssertTrue(manager.calendarBlocks(on: moved.startDate).isEmpty)
        undo.redo()
        XCTAssertEqual(manager.calendarBlocks(on: moved.startDate), [moved])
        undo.undo()
        manager.markScheduledState(taskID: t.id, state: .started)
        undo.redo()
        XCTAssertNotNil(history.error)
        XCTAssertEqual(manager.scheduledBlock(for: t.id)?.state, .started)
    }
    func testFutureRangeBrowseIgnoresLateResponse() async {
        let state = CalendarBrowseState(), older = expectation(description: "older started"), newer = expectation(description: "newer started")
        var first: CheckedContinuation<[CalendarEventSnapshot], Error>?
        var second: CheckedContinuation<[CalendarEventSnapshot], Error>?
        let early = Task { await state.load(week: date()) { _ in try await withCheckedThrowingContinuation { first = $0; older.fulfill() } } }
        await fulfillment(of: [older], timeout: 2)
        let late = Task { await state.load(week: date(29)) { _ in try await withCheckedThrowingContinuation { second = $0; newer.fulfill() } } }
        await fulfillment(of: [newer], timeout: 2)
        second?.resume(returning: [snapshot("new")]); await late.value
        XCTAssertEqual(state.events.map(\.id), ["new"])
        first?.resume(returning: [snapshot("old")]); await early.value
        XCTAssertEqual(state.events.map(\.id), ["new"])
    }
    func testSharedCalendarWindowReusesHostAndNeverBlocksReminders() throws {
        let snapshots = ProcessInfo.processInfo.environment["TASKREMINDER_CALENDAR_SNAPSHOTS"]
        let sync = ReminderSyncEngine.shared
        let oldTasks = sync.allTasks
        if snapshots != nil {
            sync.allTasks = [TaskItem(id: "calendar-preview-essay", title: "PHIL essay · first draft", dueDate: date(23)),
                             TaskItem(id: "calendar-preview-python", title: "Python OOP practice", dueDate: date(24)),
                             TaskItem(id: "calendar-preview-overdue", title: "Email transfer advisor", dueDate: date(20))]
        }
        defer { sync.allTasks = oldTasks }
        let navigation = CalendarNavigation(date: date(), calendar: calendar)
        let controller = WeeklyCalendarWindowController(navigation: navigation, usesLiveData: false)
        defer { controller.closeWindow(); ForegroundApplication.handBack() }
        let alerts = AlertWindowController()
        XCTAssertFalse(alerts.hasBlockingPopup())
        controller.showWindow(on: date(), view: .day, showTasks: true)
        let window = try XCTUnwrap(controller.window)
        XCTAssertFalse(window.isMovableByWindowBackground)
        try capture(window, name: "day", directory: snapshots)
        controller.showWindow(on: date(29), view: .week)
        XCTAssertTrue(controller.window === window)
        XCTAssertEqual(navigation.selectedDate, date(29))
        XCTAssertEqual(navigation.mode, .week)
        XCTAssertFalse(alerts.hasBlockingPopup())
        try capture(window, name: "week", directory: snapshots)
    }
    func testRecurringMoveAppearsOnlyOnDestinationAndFutureSeriesUsesRelativeDates() {
        let thursday = date(), friday = date(23)
        let event = ScheduleEvent(title: "Class", startDate: thursday, endDate: thursday.addingTimeInterval(3600), recurrence: .weekly, weekdays: [.thursday])
        var exception = ScheduleEventException(id: UUID(), scheduleEventID: event.id, originalStartDate: thursday,
            kind: .override, replacementStartDate: friday, replacementEndDate: friday.addingTimeInterval(3600), createdAt: thursday)
        XCTAssertTrue(CalendarScheduleRules.occurrences(events: [event], exceptions: [exception], on: thursday, calendar: calendar).isEmpty)
        XCTAssertEqual(CalendarScheduleRules.occurrences(events: [event], exceptions: [exception], on: friday, calendar: calendar).first?.startDate, friday)
        exception.kind = .futureSeriesSplit
        let nextFriday = calendar.date(byAdding: .day, value: 7, to: friday)!
        XCTAssertEqual(CalendarScheduleRules.occurrences(events: [event], exceptions: [exception], on: nextFriday, calendar: calendar).first?.startDate, nextFriday)
    }
    private func capture(_ window: NSWindow, name: String, directory: String?) throws {
        guard let directory else { return }
        let folder = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let view = try XCTUnwrap(window.contentView)
        view.layoutSubtreeIfNeeded(); window.displayIfNeeded()
        let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        let data = try XCTUnwrap(image.representation(using: .png, properties: [:]))
        try data.write(to: folder.appendingPathComponent(name + ".png"))
    }
    private func snapshot(_ id: String) -> CalendarEventSnapshot {
        CalendarEventSnapshot(eventID: id, calendarID: "test", calendarTitle: "Test", calendarColorHex: "#123456", title: id, location: nil, notes: nil,
            startDate: date(), endDate: date().addingTimeInterval(3600), isAllDay: false, isFree: false, isOwnedSchedule: false, isOwnedAnchor: false, stableIdentity: nil)
    }
}
