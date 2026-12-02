import XCTest
import SwiftUI
@testable import TaskReminder

/// Editing plans in the sidebar Calendar, through its real controls and saved data.
@MainActor
final class EdgeCalendarEditJourneyTests: XCTestCase {
    private typealias Fixture = SmartLaterCoordinatorTests.Fixture
    private let calendar = Calendar.current
    private var today: Date { calendar.startOfDay(for: Date()) }
    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 0) -> Date {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: calendar.date(byAdding: .day, value: day, to: today)!)!
    }
    private func settle(_ time: TimeInterval = 0.24) { RunLoop.main.run(until: Date().addingTimeInterval(time)) }
    private func elements(_ root: Any) -> [AnyObject] {
        let object = root as AnyObject
        return [object] + (object.accessibilityChildren?() ?? []).flatMap { elements($0) }
    }
    private func find(_ id: String, in window: NSWindow) throws -> AnyObject {
        try XCTUnwrap(elements(window).first { $0.accessibilityIdentifier?() == id }, "Missing native control: \(id)")
    }
    private func exists(_ id: String, in window: NSWindow) -> Bool { elements(window).contains { $0.accessibilityIdentifier?() == id } }
    private func press(_ id: String, in window: NSWindow) throws {
        XCTAssertTrue(try find(id, in: window).accessibilityPerformPress?() ?? false, id)
        settle()
    }

    private func withSidebar(_ tasks: [TaskItem], now: Date, width: CGFloat = 284,
                             _ body: @MainActor (Fixture, EdgePlanningModel, EdgeDeadlinePresentation, NSWindow) async throws -> Void) async throws {
        let fixture = try await Fixture(now: now, calendar: calendar)
        defer { fixture.close() }
        fixture.sync.allTasks = tasks
        let planning = EdgePlanningModel(coordinator: fixture.later, calendarHealth: { .ready(lastSuccess: Date()) },
                                         isReady: { true }, planDidChange: {})
        await planning.refresh()
        let state = EdgeDeadlinePresentation()
        state.now = now; state.calendarDay = calendar.startOfDay(for: now); state.isPresented = true
        state.calendarPosition = 12 * 56
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        for attribute in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: true), with: attribute)
        }
        let window = NSWindow(contentRect: NSRect(x: 80, y: 60, width: width, height: 700), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: EdgeCalendarEditFixture(state: state, plan: fixture.plan, planning: planning, tasks: tasks))
        host.sizingOptions = []
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { host.rootView = EdgeCalendarEditFixture(state: state, plan: fixture.plan, planning: planning, tasks: [], isEmpty: true); window.close(); settle() }
        settle()
        try await body(fixture, planning, state, window)
    }

    private func task(_ id: String, minutes: Int = 30, due: Date? = nil) -> TaskItem {
        TaskItem(id: id, title: "Problem set \(id)", reminderID: id, dueDate: due, durationMinutes: minutes)
    }

    func testDetailsChangeOnlyOnSaveAndShareThePanelsUndo() async throws {
        let item = task("9", minutes: 90, due: at(23, 59))
        try await withSidebar([item], now: at(14, 40)) { f, planning, state, window in
            let block = DailyPlanBlock(task: item, startDate: at(17), durationMinutes: 30)
            XCTAssertNil(f.plan.saveCalendarPlan([block], on: f.now, tasks: [item]))
            settle()
            try press("edge-calendar-item-block:\(block.id)", in: window)
            XCTAssertTrue(exists("edge-calendar-remove", in: window))
            XCTAssertFalse(exists("edge-calendar-save-edit", in: window), "Nothing to save before a change")
            let length = try XCTUnwrap(elements(window).first { $0.accessibilityLabel?() == "Length" })
            XCTAssertTrue(length.accessibilityPerformIncrement?() ?? false); settle()
            XCTAssertEqual(f.plan.scheduledBlock(id: block.id), block, "A change waits for Save")
            XCTAssertTrue(state.holdsCalendar, "The panel stays open while a change is unsaved")
            try press("edge-calendar-save-edit", in: window)
            let saved = try XCTUnwrap(f.plan.scheduledBlock(id: block.id))
            XCTAssertEqual(saved.startDate, at(17))
            XCTAssertEqual(saved.durationMinutes, 45)
            XCTAssertFalse(state.holdsCalendar)
            guard case .edited? = planning.lastChange?.action else { return XCTFail("The change must use the panel's Undo") }
            try press("edge-plan-undo", in: window)
            XCTAssertEqual(f.plan.scheduledBlock(id: block.id)?.durationMinutes, 30)

            // Cancel puts everything back.
            try press("edge-calendar-item-block:\(block.id)", in: window)
            let start = try XCTUnwrap(elements(window).first { $0.accessibilityLabel?() == "Start" })
            XCTAssertTrue(start.accessibilityPerformDecrement?() ?? false); settle()
            try press("edge-calendar-cancel-edit", in: window)
            XCTAssertEqual(f.plan.scheduledBlock(id: block.id)?.startDate, at(17))
        }
    }

    func testAMissedSessionMovesToItsNextFreeTimeInOneClick() async throws {
        let item = task("9", minutes: 90)
        try await withSidebar([item], now: at(10)) { f, planning, state, window in
            let block = DailyPlanBlock(task: item, startDate: at(12, 30), durationMinutes: 90)
            XCTAssertNil(f.plan.saveCalendarPlan([block], on: f.now, tasks: [item]))
            f.now = at(14, 20); state.now = f.now
            f.plan.reconcileCalendarPlan(tasks: [item], at: f.now)
            f.events = [CalendarEventSnapshot(eventID: "ethics", calendarID: "c", calendarTitle: "School", calendarColorHex: "#000000",
                title: "Ethics seminar", location: nil, notes: nil, startDate: at(15, 30), endDate: at(16, 30), isAllDay: false,
                isFree: false, isOwnedSchedule: false, isOwnedAnchor: false, stableIdentity: nil)]
            await planning.refresh(); settle()
            XCTAssertEqual(f.plan.scheduledBlock(id: block.id)?.state, .needsReplan)
            try press("edge-calendar-item-block:\(block.id)", in: window)
            let button = try find("edge-calendar-move-free", in: window)
            let expected = EdgeDeadlineRules.sessionTime(at(16, 45), now: f.now)
            XCTAssertEqual(button.accessibilityLabel?() ?? "", "Move to \(expected)", "At least 30 minutes away, 5 minutes after the seminar")
            XCTAssertTrue(button.accessibilityPerformPress?() ?? false)
            for _ in 0..<40 where planning.lastChange == nil && planning.message == nil {
                try await Task.sleep(nanoseconds: 50_000_000); settle(0.02)
            }
            XCTAssertNil(planning.message)
            let moved = try XCTUnwrap(f.plan.scheduledBlock(id: block.id))
            XCTAssertEqual(f.plan.plannedCalendarBlocks.count, 1, "It moves the session instead of adding another")
            XCTAssertEqual(moved.startDate, at(16, 45))
            XCTAssertEqual(moved.durationMinutes, 90)
            XCTAssertEqual(moved.state, .pending)
            planning.undo(); settle()
            XCTAssertEqual(f.plan.scheduledBlock(id: block.id)?.startDate, at(12, 30))
            XCTAssertEqual(f.plan.scheduledBlock(id: block.id)?.state, .needsReplan)
        }
    }

    func testDraggingMovesSnapsAndChangesDayWhenHeldOnTheArrow() async throws {
        let item = task("9", minutes: 60)
        try await withSidebar([item], now: at(9)) { f, planning, state, window in
            let block = DailyPlanBlock(task: item, startDate: at(13), durationMinutes: 60)
            XCTAssertNil(f.plan.saveCalendarPlan([block], on: f.now, tasks: [item]))
            settle()
            @MainActor func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
            let scroll = try XCTUnwrap(views(window.contentView!).compactMap { $0 as? EdgeCalendarNativeScrollView }.first)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 11 * 56)); scroll.reflectScrolledClipView(scroll.contentView)
            settle()
            let node = try find("edge-calendar-item-block:\(block.id)", in: window)
            let frame = try XCTUnwrap(node.accessibilityFrame?())
            let start = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
            @MainActor func mouse(_ type: NSEvent.EventType, _ point: NSPoint) throws {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
                // Through the app's queue, like a real drag, so NSApp.currentEvent and event monitors see it.
                NSApp.postEvent(event, atStart: true)
                let next = try XCTUnwrap(NSApp.nextEvent(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp],
                                                         until: Date().addingTimeInterval(1), inMode: .default, dequeue: true))
                NSApp.sendEvent(next); settle(0.03)
            }
            // Down by 1 hour and 10 minutes: the block follows, then snaps to 14:15 when dropped.
            try mouse(.leftMouseDown, start)
            for step in 1...6 { try mouse(.leftMouseDragged, NSPoint(x: start.x, y: start.y - CGFloat(step) * 56 * 70 / 60 / 6)) }
            XCTAssertTrue(state.holdsCalendar, "The panel stays open during a drag")
            try mouse(.leftMouseUp, NSPoint(x: start.x, y: start.y - 56 * 70 / 60))
            settle()
            XCTAssertEqual(f.plan.scheduledBlock(id: block.id)?.startDate, at(14, 15))
            XCTAssertEqual(f.plan.scheduledBlock(id: block.id)?.durationMinutes, 60)
            guard case .edited? = planning.lastChange?.action else { return XCTFail("A drop saves through the panel's Undo") }
            XCTAssertFalse(exists("edge-calendar-remove", in: window), "Dropping doesn't open details")

            // Hold on the next-day arrow. Dropping there keeps the time of day.
            let moved = try find("edge-calendar-item-block:\(block.id)", in: window)
            let movedFrame = try XCTUnwrap(moved.accessibilityFrame?())
            let from = window.convertPoint(fromScreen: NSPoint(x: movedFrame.midX, y: movedFrame.midY))
            let arrowFrame = try XCTUnwrap(try find("edge-calendar-next", in: window).accessibilityFrame?())
            let arrow = window.convertPoint(fromScreen: NSPoint(x: arrowFrame.midX, y: arrowFrame.midY))
            try mouse(.leftMouseDown, from)
            for step in 1...8 {
                let t = CGFloat(step) / 8
                try mouse(.leftMouseDragged, NSPoint(x: from.x + (arrow.x - from.x) * t, y: from.y + (arrow.y - from.y) * t))
            }
            settle(0.7)
            XCTAssertEqual(state.calendarDay, calendar.startOfDay(for: at(0, day: 1)))
            try mouse(.leftMouseUp, arrow)
            settle()
            XCTAssertEqual(f.plan.scheduledBlock(id: block.id)?.startDate, at(14, 15, day: 1))
            planning.undo(); settle()
            XCTAssertEqual(f.plan.scheduledBlock(id: block.id)?.startDate, at(14, 15))
        }
    }

    func testFinishedWorkShowsItsTimesAndAMissingStartCanBeAdded() throws {
        let state = EdgeDeadlinePresentation(); state.isPresented = true
        let day = state.calendarDay
        state.now = day.addingTimeInterval(16 * 3600)
        var finished = TaskItem(id: "done", title: "Lab write-up", isCompleted: true)
        finished.completedAt = day.addingTimeInterval(13.5 * 3600)
        var untimed = TaskItem(id: "untimed", title: "Reading response", isCompleted: true)
        untimed.completedAt = day.addingTimeInterval(15 * 3600)
        let work = EdgeCalendarWork(runs: [WorkRun(taskID: "done", title: "Lab write-up", listID: nil,
            start: day.addingTimeInterval(12.7 * 3600), end: day.addingTimeInterval(13.5 * 3600), lastSeen: day)],
            completed: [finished, untimed], now: state.now)
        let entries = (-1...1).map { offset -> EdgeCalendarPage in
            let page = Calendar.current.date(byAdding: .day, value: offset, to: day)!
            return .init(day: page, entries: EdgeCalendarRules.entries(on: page, tasks: [], blocks: [], events: [], exceptions: [], external: [], work: work))
        }
        _ = NSApplication.shared
        for attribute in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: true), with: attribute)
        }
        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 248, height: 660), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: EdgeCalendarDayView(presentation: state, pages: entries,
            summary: EdgeCalendarRules.summary(on: day, work: work), onStart: { _ in }, onClose: {}))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        settle()
        let summary = try find("edge-calendar-summary", in: window)
        XCTAssertTrue((summary.accessibilityLabel?() ?? "").contains("2 done · 48 min focus"), summary.accessibilityLabel?() ?? "")
        let doneID = try XCTUnwrap(entries[1].entries.first { $0.status == .done }?.id)
        XCTAssertTrue((try find("edge-calendar-item-\(doneID)", in: window).accessibilityLabel?() ?? "").hasPrefix("Done, Lab write-up"))
        try press("edge-calendar-item-work:untimed:finished", in: window)
        try press("edge-calendar-add-start", in: window)
        XCTAssertTrue(exists("edge-calendar-save-start", in: window))
        try press("edge-calendar-detail-close", in: window)
    }
}

@MainActor
final class EdgeCalendarWorkRenderingTests: XCTestCase {
    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.3)) }

    /// Every kind of item at the narrowest and widest panel, in light and dark. Set TASKREMINDER_UI_OUTPUT for screenshots.
    func testWorkPlansAndFinishesRenderAtEveryWidthAndAppearance() throws {
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: Date())
        func at(_ hour: Double) -> Date { day.addingTimeInterval(hour * 3600) }
        var outline = TaskItem(id: "outline", title: "Essay outline", isCompleted: true, reminderListIdentifier: "blue")
        outline.completedAt = at(10.52)
        var reading = TaskItem(id: "reading", title: "Reading response", dueDate: day, isCompleted: true, reminderListIdentifier: "red")
        reading.completedAt = at(15.33)
        let ps9 = TaskItem(id: "ps9", title: "Problem set 9", dueDate: at(23.99), reminderListIdentifier: "red")
        let chapter = TaskItem(id: "ch6", title: "Read chapter 6", reminderListIdentifier: "blue")
        var missed = DailyPlanBlock(task: ps9, startDate: at(12.5), durationMinutes: 90); missed.state = .needsReplan
        var started = DailyPlanBlock(task: chapter, startDate: at(15), durationMinutes: 60); started.state = .started
        let later = DailyPlanBlock(task: ps9, startDate: at(17), durationMinutes: 75)
        let lecture = CalendarEventSnapshot(eventID: "lecture", calendarID: "c", calendarTitle: "School", calendarColorHex: "#E8605F",
            title: "Ethics seminar", location: nil, notes: nil, startDate: at(17), endDate: at(18.25), isAllDay: false, isFree: false,
            isOwnedSchedule: false, isOwnedAnchor: false, stableIdentity: nil)
        let work = EdgeCalendarWork(runs: [
            WorkRun(taskID: "outline", title: "Essay outline", listID: "blue", start: at(9.8), end: at(10.52), lastSeen: at(10.52)),
            WorkRun(taskID: "ch6", title: "Read chapter 6", listID: "blue", start: at(15.1), end: nil, lastSeen: at(16.1))],
            completed: [outline, reading], sessions: ["ch6": true], now: at(16.1))
        let colors = ["blue": "#4F8FE0", "red": "#E8605F"]
        let pages = (-1...1).map { offset -> EdgeCalendarPage in
            let page = calendar.date(byAdding: .day, value: offset, to: day)!
            return .init(day: page, entries: EdgeCalendarRules.entries(on: page, tasks: [ps9, chapter], blocks: [missed, started, later],
                events: [], exceptions: [], external: [lecture], colors: colors, work: work))
        }
        let kinds = Set(pages[1].entries.map(\.kind))
        XCTAssertTrue(kinds.isSuperset(of: ["Done", "Needs replan", "In progress", "Scheduled task", "Event", "Deadline, done"]), "\(kinds)")
        for width: CGFloat in [248, 360] {
            for scheme in [ColorScheme.light, .dark] {
                let state = EdgeDeadlinePresentation(); state.isPresented = true; state.now = at(16.1)
                state.calendarPosition = 9.5 * 56
                let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: width, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                window.contentView = NSHostingView(rootView: EdgeCalendarDayView(presentation: state, pages: pages,
                    summary: EdgeCalendarRules.summary(on: day, work: work), onStart: { _ in }, onClose: {})
                    .background(.ultraThinMaterial).preferredColorScheme(scheme))
                window.makeKeyAndOrderFront(nil)
                settle()
                if let output = ProcessInfo.processInfo.environment["TASKREMINDER_UI_OUTPUT"], let host = window.contentView {
                    host.layoutSubtreeIfNeeded(); window.displayIfNeeded()
                    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                        .write(to: URL(fileURLWithPath: output).appendingPathComponent("edge-work-\(Int(width))-\(scheme == .dark ? "dark" : "light").png"))
                }
                window.close()
            }
        }
    }
}

@MainActor
private struct EdgeCalendarEditFixture: View {
    @ObservedObject var state: EdgeDeadlinePresentation
    @ObservedObject var plan: DailyPlanManager
    @ObservedObject var planning: EdgePlanningModel
    let tasks: [TaskItem]
    var isEmpty = false
    var body: some View {
        if isEmpty { Color.clear } else { content }
    }
    private var content: some View {
        VStack(spacing: 0) {
            EdgeCalendarDayView(presentation: state, pages: (-1...1).map { offset in
                let day = Calendar.current.date(byAdding: .day, value: offset, to: state.calendarDay)!
                return .init(day: day, entries: EdgeCalendarRules.entries(on: day, tasks: tasks, blocks: plan.plannedCalendarBlocks,
                    events: [], exceptions: [], external: [], work: .init(now: state.now)))
            }, planning: planning, onStart: { _ in }, onClose: {})
            if EdgePlanningFooter.isNeeded(planning, showsCalendarStatus: false) {
                EdgePlanningFooter(planning: planning, now: state.now, onRetry: {}, showsCalendarStatus: false, usesUndoKey: true)
            }
        }
    }
}
