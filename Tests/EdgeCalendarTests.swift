import XCTest
import AppKit
import SwiftUI
@testable import TaskReminder

final class EdgeCalendarRulesTests: XCTestCase {
    var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }
    func date(_ day: Int = 11, hour: Int = 0, month: Int = 11) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
    }
    func event(id: String = "event", start: Date, end: Date, owned: Bool = false) -> CalendarEventSnapshot {
        .init(eventID: id, calendarID: "selected", calendarTitle: "Work", calendarColorHex: "#5B8DEF", title: "Meeting",
              startDate: start, endDate: end, isAllDay: false, isFree: false, isOwnedSchedule: owned, isOwnedAnchor: false)
    }
    func testSharedSourcesKeepIndependentBlocksAndPointDeadlinesWithoutOwnedDuplicates() throws {
        let task = TaskItem(id: "task", title: "Latest title", dueDate: date(hour: 17), dueDateHasTime: true)
        let first = DailyPlanBlock(task: task, startDate: date(hour: 9), durationMinutes: 45)
        let second = DailyPlanBlock(task: task, startDate: date(hour: 14), durationMinutes: 90)
        let remote = event(start: date(hour: 9), end: date(hour: 10))
        let entries = EdgeCalendarRules.entries(on: date(), tasks: [task, task, .init(id: "done", dueDate: date(), isCompleted: true), .init(id: "undated")],
            blocks: [first, second], events: [], exceptions: [], external: [remote, remote, event(id: "owned", start: date(hour: 9), end: date(hour: 10), owned: true)], calendar: calendar)
        XCTAssertEqual(entries.count, 4)
        XCTAssertEqual(Set(entries.map(\.id)).count, 4)
        let deadline = try XCTUnwrap(entries.first { $0.isDeadline })
        XCTAssertEqual(deadline.start, deadline.end)
        XCTAssertFalse(deadline.allDay)
        XCTAssertEqual(entries.filter { if case .planned = $0.source { return true }; return false }.map(\.title), ["Latest title", "Latest title"])
        XCTAssertEqual(entries.first { $0.id == "block:\(second.id)" }?.end, date(hour: 15).addingTimeInterval(1800))
        let columns = EdgeCalendarRules.layout(entries, on: date(), calendar: calendar)
        XCTAssertEqual(columns["block:\(first.id)"]?.1, 2)
        XCTAssertEqual(columns["block:\(second.id)"]?.1, 1)
    }
    func testOvernightRecurringAndAllDayMembershipUseCalendarBoundaries() throws {
        let overnight = ScheduleEvent(title: "Night class", startDate: date(10, hour: 23), endDate: date(11, hour: 1), recurrence: .weekly)
        let dateOnly = TaskItem(id: "all-day", dueDate: date())
        let external = event(start: date(10, hour: 23), end: date(11, hour: 2))
        let nextBoundary = event(id: "next", start: date(12), end: date(12, hour: 1))
        let result = EdgeCalendarRules.entries(on: date(), tasks: [dateOnly], blocks: [], events: [overnight], exceptions: [], external: [external, nextBoundary], calendar: calendar)
        XCTAssertEqual(result.count, 3)
        XCTAssertEqual(result.filter(\.allDay).map(\.id), ["deadline:all-day"])
        XCTAssertEqual(result.filter { !$0.allDay }.count, 2)
        XCTAssertEqual(EdgeCalendarRules.hours(on: date(8, month: 3), calendar: calendar), 23)
        XCTAssertEqual(EdgeCalendarRules.hours(on: date(1), calendar: calendar), 25)
        let recurring = [event(start: date(hour: 9), end: date(hour: 10)), event(start: date(hour: 14), end: date(hour: 15))]
        XCTAssertEqual(EdgeCalendarRules.entries(on: date(), tasks: [], blocks: [], events: [], exceptions: [], external: recurring, calendar: calendar).count, 2)
    }
    func testDenseMilestonesAndLateDeadlineHaveDistinctColumns() {
        let due = date(12).addingTimeInterval(-60)
        let entries = EdgeCalendarRules.entries(on: date(), tasks: (0..<40).map { .init(id: "\($0)", dueDate: due, dueDateHasTime: true) }, blocks: [], events: [], exceptions: [], external: [], calendar: calendar)
        let layout = EdgeCalendarRules.layout(entries, on: date(), calendar: calendar)
        XCTAssertEqual(layout.count, 40)
        XCTAssertEqual(Set(layout.values.map { $0.0 }).count, 40)
        XCTAssertTrue(layout.values.allSatisfy { $0.1 == 40 })
    }
}

@MainActor
final class EdgeCalendarIntegrationTests: XCTestCase {
    func testExactPlannedBlockIsRevalidatedAndHandedToExistingSessionOwner() {
        let task = TaskItem(id: "same-task", title: "Fresh task")
        let first = DailyPlanBlock(task: task, startDate: Date(), durationMinutes: 30)
        var second = DailyPlanBlock(task: task, startDate: Date().addingTimeInterval(3600), durationMinutes: 90)
        var selected: [String] = []
        let health = AppHealthState(storage: .ready(lastSuccess: Date()), reminders: .ready(lastSuccess: Date()), lifecycle: .running)
        var openSession = false
        let controller = EdgeDeadlinesWindowController(health: health, lookupTask: { _ in task },
            performStart: { _ in XCTFail("Must not use the unqualified task start"); return false },
            lookupBlock: { $0 == second.id ? second : $0 == first.id ? first : nil },
            performCalendarStart: { value, blockID, anchorID in
                XCTAssertEqual(value.title, "Fresh task"); XCTAssertNil(anchorID)
                selected.append(blockID!); return true
            }, isSessionOpen: { _ in openSession }, screens: { [] })
        let entry = EdgeCalendarEntry(id: second.id, title: "Stale title", start: second.startDate, end: second.endDate,
            allDay: false, colorHex: "#5B8DEF", source: .planned(taskID: task.id, blockID: second.id), canStart: true)
        controller.presentation.isPresented = true
        XCTAssertTrue(controller.startCalendarEntry(entry))
        XCTAssertEqual(selected, [second.id])
        XCTAssertFalse(controller.presentation.isPresented)
        openSession = true
        controller.presentation.isPresented = true
        XCTAssertFalse(controller.startCalendarEntry(entry))
        XCTAssertEqual(selected.count, 1, "An existing timer must not silently mark another block started")
        openSession = false
        second.state = .completed
        controller.presentation.isPresented = true
        XCTAssertFalse(controller.startCalendarEntry(entry))
        XCTAssertTrue(controller.presentation.isPresented)
        XCTAssertEqual(selected.count, 1)
        XCTAssertNotNil(controller.presentation.actionError)
        second.state = .pending
        health.setLifecycle(.sleeping)
        XCTAssertFalse(controller.startCalendarEntry(entry))
        XCTAssertEqual(selected.count, 1)
    }
    func testBrowseFeedRejectsLateRequestsAndPermissionLossWithoutChangingSchedulerContext() async throws {
        let feed = EdgeCalendarFeed()
        let rules = EdgeCalendarRulesTests()
        let day = rules.date()
        let original = rules.event(id: "old", start: day, end: day.addingTimeInterval(3600))
        var continuation: CheckedContinuation<[CalendarEventSnapshot], Error>?
        // The rules' own calendar, so the expected range doesn't depend on the Mac's time zone.
        let pending = Task { await feed.load(on: day, selectedIDs: ["selected"], calendar: rules.calendar) { _, _ in
            try await withCheckedThrowingContinuation { continuation = $0 }
        } }
        while continuation == nil { await Task.yield() }
        await feed.load(on: day, selectedIDs: ["new"], calendar: rules.calendar) { range, ids in
            XCTAssertEqual(ids, ["new"])
            XCTAssertEqual(range.start, rules.calendar.date(byAdding: .day, value: -1, to: rules.calendar.startOfDay(for: day)))
            return []
        }
        continuation?.resume(returning: [original])
        await pending.value
        XCTAssertTrue(feed.events.isEmpty)
        XCTAssertFalse(feed.loading)
        await feed.load(on: day, selectedIDs: ["selected"]) { _, _ in [original] }
        XCTAssertEqual(feed.events.count, 1)
        feed.suspend()
        XCTAssertTrue(feed.events.isEmpty)
        await feed.load(on: day, selectedIDs: []) { _, _ in XCTFail("Empty selection must not request all calendars"); return [] }
    }
    func testPassiveCalendarHoverDoesNotTakeKeyboardFocusAndStopCancelsRecovery() async throws {
        _ = NSApplication.shared
        guard !NSScreen.screens.isEmpty else { throw XCTSkip("Requires a WindowServer display") }
        let health = AppHealthState(storage: .ready(lastSuccess: Date()), reminders: .ready(lastSuccess: Date()), lifecycle: .running)
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        var pointer = NSPoint(x: 10_000_000, y: 10_000_000)
        let controller = EdgeDeadlinesWindowController(health: health, lookupTask: { _ in nil }, performStart: { _ in false },
            pointerState: { .init(location: pointer) })
        controller.presentation.tab = .calendar
        controller.start()
        defer { controller.stop() }
        let handles = NSApp.windows.filter { !before.contains(ObjectIdentifier($0)) }
        let handle = try XCTUnwrap(handles.first)
        pointer = NSPoint(x: handle.frame.minX + 2, y: handle.frame.midY)
        let keyWindow = NSApp.keyWindow
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let event = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: handle.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        handle.contentView?.mouseEntered(with: event)
        try await Task.sleep(nanoseconds: 350_000_000)
        let drawer = try XCTUnwrap(NSApp.windows.first { !before.contains(ObjectIdentifier($0)) && !handles.contains($0) })
        XCTAssertTrue(drawer.isVisible)
        XCTAssertTrue(controller.presentation.isPresented)
        XCTAssertTrue(drawer.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(NSApp.keyWindow === keyWindow, "A focusable Calendar must not make its passive window key on hover")
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.processIdentifier, foreground)
        controller.handleActiveSpaceChange()
        XCTAssertFalse(controller.presentation.isPresented)
        XCTAssertFalse(drawer.isVisible)
        controller.stop()
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertFalse(drawer.isVisible)
    }
    func testPresentationFollowsTodayAcrossMidnightButPreservesExplicitBrowsing() {
        let state = EdgeDeadlinePresentation()
        let calendar = Calendar.autoupdatingCurrent
        let today = calendar.startOfDay(for: Date())
        state.now = today; state.calendarDay = today
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
        state.refreshClock(tomorrow)
        XCTAssertEqual(state.calendarDay, tomorrow)
        state.moveCalendarDay(3)
        let browsed = state.calendarDay
        state.refreshClock(calendar.date(byAdding: .day, value: 1, to: tomorrow)!)
        XCTAssertEqual(state.calendarDay, browsed)
        XCTAssertEqual(state.tab, .deadlines)
    }
}

@MainActor
final class EdgeCalendarNativeGestureTests: XCTestCase {
    func wheel(dx: Int32, dy: Int32 = 0, phase: NSEvent.Phase = [], momentum: NSEvent.Phase = []) throws -> NSEvent {
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0))
        let quartzPhase: Int64 = phase == .began ? 1 : phase == .changed ? 2 : phase == .ended ? 4 : phase == .cancelled ? 8 : 0
        let quartzMomentum: Int64 = momentum == .began ? 1 : momentum == .changed ? 2 : momentum == .ended ? 3 : 0
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: quartzPhase)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: quartzMomentum)
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        let native = try XCTUnwrap(NSEvent(cgEvent: event))
        XCTAssertEqual(native.phase, phase, "Quartz phase must survive NSEvent conversion")
        XCTAssertEqual(native.momentumPhase, momentum)
        return native
    }
    func testNativeWheelOwnsAxisAndMomentumButLeavesVerticalScrollingUsable() throws {
        let scroll = EdgeCalendarNativeScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 400))
        let host = NSHostingView(rootView: Color.clear.frame(width: 320, height: 1600))
        host.sizingOptions = []
        scroll.documentView = host; scroll.contentHeight = 1600; scroll.layoutSubtreeIfNeeded()
        let window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = scroll
        window.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        defer { window.close() }
        scroll.setPosition(300, reset: true)
        var days: [Int] = []
        var preview: CGFloat = 0
        scroll.onDay = { days.append($0) }; scroll.onPreview = { preview = $0 }
        scroll.scrollWheel(with: try wheel(dx: -20, phase: .began))
        XCTAssertLessThan(preview, 0)
        scroll.scrollWheel(with: try wheel(dx: -80, phase: .changed))
        scroll.scrollWheel(with: try wheel(dx: -100, phase: .ended))
        scroll.scrollWheel(with: try wheel(dx: -400, momentum: .began))
        scroll.scrollWheel(with: try wheel(dx: -400, momentum: .changed))
        scroll.scrollWheel(with: try wheel(dx: 0, momentum: .ended))
        XCTAssertEqual(days, [1], "Momentum belongs to the same physical swipe")
        scroll.scrollWheel(with: try wheel(dx: 90, phase: .began))
        XCTAssertEqual(days, [1, -1])
        let initial = scroll.contentView.bounds.minY
        scroll.scrollWheel(with: try wheel(dx: 2, dy: -70, phase: .began))
        scroll.scrollWheel(with: try wheel(dx: -200, dy: -10, phase: .changed))
        XCTAssertEqual(days.count, 2, "Vertical axis must stay locked despite diagonal noise")
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertGreaterThan(scroll.contentView.bounds.minY, initial)
        scroll.scrollWheel(with: try wheel(dx: -15, phase: .began))
        scroll.scrollWheel(with: try wheel(dx: 0, phase: .ended))
        scroll.scrollWheel(with: try wheel(dx: -100, momentum: .began))
        XCTAssertEqual(days.count, 2, "A short finger gesture settles back, not a delayed momentum navigation")
        scroll.scrollWheel(with: try wheel(dx: -20, phase: .began))
        scroll.scrollWheel(with: try wheel(dx: 0, phase: .cancelled))
        XCTAssertEqual(preview, 0)
    }
}
