import AppKit
import SwiftUI
import XCTest
@testable import TaskReminder

@MainActor
final class EdgePlanningTests: XCTestCase {
    private typealias Fixture = SmartLaterCoordinatorTests.Fixture

    private var calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }()
    private var health = CapabilityHealth.ready(lastSuccess: Date())
    private var isReady = true
    private var planChanges = 0

    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 1) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }
    private func task(_ id: String, minutes: Int = 30, due: Date? = nil) -> TaskItem {
        TaskItem(id: id, title: id, reminderID: id, dueDate: due, dueDateHasTime: due != nil, durationMinutes: minutes)
    }
    private func event(_ start: Date, _ end: Date) -> CalendarEventSnapshot {
        CalendarEventSnapshot(eventID: UUID().uuidString, calendarID: "c", calendarTitle: "Work", calendarColorHex: "#000000",
            title: "Team sync", location: nil, notes: nil, startDate: start, endDate: end, isAllDay: false, isFree: false,
            isOwnedSchedule: false, isOwnedAnchor: false, stableIdentity: nil)
    }
    private func withFixture(_ tasks: [TaskItem], _ body: @MainActor (Fixture, EdgePlanningModel) async throws -> Void) async throws {
        let fixture = try await Fixture(now: at(14, 40), calendar: calendar)
        defer { fixture.close() }
        fixture.sync.allTasks = tasks
        fixture.events = [event(at(15), at(16))]
        let model = EdgePlanningModel(coordinator: fixture.later, calendarHealth: { [unowned self] in health },
                                      isReady: { [unowned self] in isReady },
                                      planDidChange: { [unowned self] in planChanges += 1 })
        await model.refresh()
        try await body(fixture, model)
    }
    private func slot(_ model: EdgePlanningModel, _ id: String, file: StaticString = #filePath, line: UInt = #line) throws -> DateInterval {
        guard case .time(let slot, _, _) = model.suggestion(for: id) else {
            XCTFail("No time for \(id): \(model.suggestion(for: id))", file: file, line: line)
            throw CocoaError(.coderValueNotFound)
        }
        return slot
    }

    func testPlanningSeveralTasksNeverReusesATimeAndUndoRemovesOnlyTheLast() async throws {
        try await withFixture([task("a"), task("b")]) { f, model in
            let first = try slot(model, "a")
            XCTAssertEqual(first, DateInterval(start: at(16, 15), end: at(16, 45)))
            XCTAssertEqual(try slot(model, "b"), first, "Both start with the same free time")
            let planned = await model.plan(first, for: "a")
            XCTAssertTrue(planned)
            let second = try slot(model, "b")
            XCTAssertGreaterThanOrEqual(second.start, first.end.addingTimeInterval(SmartLaterRules.buffer))
            _ = await model.plan(second, for: "b")
            XCTAssertEqual(f.plan.plannedCalendarBlocks.map(\.taskID), ["a", "b"])
            XCTAssertEqual(planChanges, 2, "Each change must update the reminder timer")
            model.undo()
            XCTAssertEqual(f.plan.plannedCalendarBlocks.map(\.taskID), ["a"])
            XCTAssertEqual(model.message, .notice("Undone."))
            XCTAssertNil(model.lastChange)
            XCTAssertEqual(planChanges, 3)
        }
    }

    func testATakenTimeOrFailedCheckSavesNothing() async throws {
        try await withFixture([task("a")]) { f, model in
            let shown = try slot(model, "a")
            f.events.append(event(at(16), at(17)))
            var planned = await model.plan(shown, for: "a")
            XCTAssertFalse(planned)
            guard case .error? = model.message else { return XCTFail("The failure must be shown") }
            XCTAssertNotEqual(try slot(model, "a"), shown)
            f.loadError = CocoaError(.fileReadUnknown)
            planned = await model.plan(try slot(model, "a"), for: "a")
            XCTAssertFalse(planned)
            XCTAssertTrue(model.calendarFailed)
            XCTAssertEqual(f.plan.plannedCalendarBlocks, [])
            XCTAssertEqual(planChanges, 0)
            XCTAssertNil(model.checkingTaskID)
        }
    }

    func testMissingCalendarAccessNeverLoadsOrSuggestsButAllowsAChosenTime() async throws {
        health = .blocked(message: "No access")
        try await withFixture([task("a")]) { f, model in
            XCTAssertEqual(f.loads, 0, "Opening the panel must not ask for Calendar access")
            guard case .unavailable = model.suggestion(for: "a") else { return XCTFail("Unknown time must not look free") }
            let request = try XCTUnwrap(f.later.request(forTaskID: "a"))
            XCTAssertTrue(model.suggestions(for: request).slots.isEmpty)
            let planned = await model.schedule(DateInterval(start: at(15), end: at(15, 30)), for: request, isSuggested: false)
            XCTAssertTrue(planned)
            XCTAssertEqual(f.plan.plannedCalendarBlocks.map(\.startDate), [at(15)])
            XCTAssertEqual(f.loads, 0)
            health = .starting
            XCTAssertEqual(model.suggestion(for: "a"), .checking)
            XCTAssertFalse(model.calendarFailed)
        }
    }

    func testNothingIsSavedWhileTasksAreUnavailable() async throws {
        try await withFixture([task("a")]) { f, model in
            let shown = try slot(model, "a")
            isReady = false
            var planned = await model.plan(shown, for: "a")
            XCTAssertFalse(planned)
            XCTAssertEqual(f.plan.plannedCalendarBlocks, [])
            isReady = true
            f.sync.allTasks = []
            planned = await model.plan(shown, for: "a")
            XCTAssertFalse(planned)
            XCTAssertEqual(model.message, .error("This task is no longer available."))
            XCTAssertEqual(planChanges, 0)
        }
    }

    func testMoveRepeatAndRemoveAffectOnlyTheChosenSession() async throws {
        let item = task("a")
        try await withFixture([item]) { f, model in
            let block = DailyPlanBlock(task: item, startDate: at(17), durationMinutes: 60)
            let other = DailyPlanBlock(task: item, startDate: at(20), durationMinutes: 30)
            XCTAssertNil(f.plan.saveCalendarPlan([block, other], on: f.now, tasks: [item]))
            let original = try XCTUnwrap(f.plan.scheduledBlock(id: block.id))

            model.showChoices(for: "a", blockID: block.id)
            let request = try XCTUnwrap(f.later.request(forTaskID: "a", moving: model.choices?.block))
            XCTAssertEqual(request.minutes, 60, "Moving keeps the session's length")
            _ = await model.schedule(DateInterval(start: at(18, 15), end: at(19, 15)), for: request, isSuggested: true)
            XCTAssertNil(model.choices)
            XCTAssertEqual(f.plan.plannedCalendarBlocks.map(\.startDate), [at(18, 15), at(20)])
            model.changeLast()
            XCTAssertEqual(model.choices?.block?.id, block.id)
            model.closeChoices()
            XCTAssertNotNil(model.lastChange, "Closing the choices must keep Undo")
            model.undo()
            XCTAssertEqual(f.plan.scheduledBlock(id: block.id), original)

            let another = try XCTUnwrap(f.later.request(forTaskID: "a"))
            _ = await model.schedule(try XCTUnwrap(model.suggestions(for: another).slots.first), for: another, isSuggested: true)
            XCTAssertEqual(f.plan.plannedCalendarBlocks.count, 3)
            XCTAssertEqual(f.plan.scheduledBlock(id: block.id), original)

            model.remove(other)
            XCTAssertNil(f.plan.scheduledBlock(id: other.id))
            XCTAssertEqual(f.plan.plannedCalendarBlocks.count, 2)
            model.undo()
            XCTAssertEqual(f.plan.scheduledBlock(id: other.id), other)
        }
    }

    func testUndoingRemoveRestoresASessionThatHasStartedAndAlreadyReminded() async throws {
        let item = task("a")
        try await withFixture([item]) { f, model in
            f.now = at(14)
            let block = DailyPlanBlock(task: item, startDate: at(14, 30), durationMinutes: 60)
            XCTAssertNil(f.plan.saveCalendarPlan([block], on: f.now, tasks: [item]))
            f.now = at(14, 40)
            f.plan.markScheduledNotification(block, at: f.now)
            let original = try XCTUnwrap(f.plan.scheduledBlock(id: block.id))
            model.remove(original)
            XCTAssertEqual(f.plan.plannedCalendarBlocks, [])
            model.undo()
            XCTAssertEqual(f.plan.plannedCalendarBlocks, [original], "Undo must not send the reminder again")

            model.remove(original)
            f.sync.allTasks = []
            model.undo()
            XCTAssertEqual(f.plan.plannedCalendarBlocks, [])
            XCTAssertEqual(model.message, .error("This task is no longer available."))
        }
    }

    func testPlanningAMissedTaskMovesItsSessionAndUndoBringsTheFollowUpBack() async throws {
        let item = task("a", minutes: 45)
        try await withFixture([item]) { f, model in
            f.now = at(12)
            let block = DailyPlanBlock(task: item, startDate: at(13), durationMinutes: 30)
            XCTAssertNil(f.plan.saveCalendarPlan([block], on: f.now, tasks: [item]))
            f.now = at(14, 40)
            f.plan.reconcileCalendarPlan(tasks: [item], at: f.now)
            let missed = try XCTUnwrap(f.plan.missedBlocks(at: f.now).first)
            _ = await model.plan(try slot(model, "a"), for: "a")
            XCTAssertEqual(f.plan.plannedCalendarBlocks.map(\.id), [block.id])
            XCTAssertEqual(f.plan.plannedCalendarBlocks.map(\.durationMinutes), [30])
            XCTAssertTrue(f.plan.missedBlocks(at: f.now).isEmpty, "The app must not ask about it again")
            model.undo()
            XCTAssertEqual(f.plan.missedBlocks(at: f.now), [missed])
        }
    }

    func testUndoRefusesToOverwriteANewerChange() async throws {
        try await withFixture([task("a")]) { f, model in
            _ = await model.plan(try slot(model, "a"), for: "a")
            let saved = try XCTUnwrap(f.plan.plannedCalendarBlocks.first)
            var moved = saved; moved.startDate = at(19)
            XCTAssertNil(f.plan.editCalendarBlock(moved, replacing: saved, tasks: f.sync.allTasks))
            model.undo()
            XCTAssertEqual(f.plan.plannedCalendarBlocks.map(\.startDate), [at(19)])
            guard case .error? = model.message else { return XCTFail("The failure must be shown") }
        }
    }

    func testPartialTimesAndStepsRespectTheEarlierDeadline() async throws {
        let identity = UUID()
        var parent = task("parent", due: at(17))
        parent.hierarchy = .init(id: identity)
        var step = task("step", minutes: 90)
        step.hierarchy = .init(parentID: identity, parentTitle: "parent")
        try await withFixture([parent, step, task("none", due: at(15, 30))]) { f, model in
            guard case .time(let slot, let isPartial, let detail) = model.suggestion(for: "step") else {
                return XCTFail("A shorter session fits")
            }
            XCTAssertEqual(slot, DateInterval(start: at(16, 15), end: at(17)))
            XCTAssertTrue(isPartial)
            XCTAssertNotNil(detail)
            XCTAssertEqual(model.suggestion(for: "none"), .unavailable("No free time before the deadline."))
            _ = await model.plan(slot, for: "step")
            let sessions = EdgeDeadlineRules.nextSessions(blocks: f.plan.plannedCalendarBlocks, anchors: [], now: f.now)
            let shown = try XCTUnwrap(f.sync.planningTasks.first { $0.id == "parent" })
            XCTAssertEqual(EdgeDeadlineRules.nextSession(for: shown, in: sessions)?.blockID,
                           f.plan.plannedCalendarBlocks.first?.id, "The big task shows its step's session")
        }
    }

    func testOtherTasksListsWhatTheDaysLeaveOut() {
        let now = at(12)
        var step = task("step"); step.hierarchy = .init(parentID: UUID(), parentTitle: "Big task")
        let done = TaskItem(id: "done", isCompleted: true)
        let tasks = [task("today", due: at(17)), task("late", due: at(9, day: 1).addingTimeInterval(-3 * 86_400)),
                     task("day-six", due: at(9, day: 7)), task("day-seven", due: at(9, day: 8)),
                     task("undated"), task("undated"), step, done]
        let days = EdgeDeadlineRules.days(tasks: tasks, now: now, calendar: calendar)
        XCTAssertEqual(EdgeDeadlineRules.lateTasks(tasks, days: days, now: now, calendar: calendar).map(\.id), ["late"])
        XCTAssertEqual(Set(EdgeDeadlineRules.otherTasks(tasks, days: days, now: now).map(\.id)), ["day-seven", "undated"])
        XCTAssertEqual(EdgeDeadlineRules.otherTasks(tasks, days: days, now: now).count, 2)
        let tomorrow = EdgeDeadlineRules.sessionTime(at(16, 15, day: 2), now: now, calendar: calendar)
        XCTAssertTrue(tomorrow.hasPrefix(EdgeDeadlineRules.sessionLabel(at(16, 15, day: 2), now: now, calendar: calendar)))
        XCTAssertTrue(tomorrow.contains("15"), "A session on another day also shows its time")
    }

    func testDeadlineLabelsKeepTheDateOfADateOnlyTask() throws {
        let dateOnly = try XCTUnwrap(DeadlineColumnRules.deadline(for: TaskItem(id: "a", dueDate: at(0, day: 2)), calendar: calendar))
        let label = EdgeDeadlineRules.deadlineLabel(dateOnly, calendar: calendar)
        XCTAssertTrue(label.contains("2") && !label.contains("3"), label)
        XCTAssertFalse(label.contains(":"), label)
        XCTAssertTrue(EdgeDeadlineRules.deadlineLabel(at(17, day: 2), calendar: calendar).contains(":00"))
    }

    // MARK: The panel window

    private final class Pointer { var location = NSPoint(x: 10_000_000, y: 10_000_000) }
    private func wait(_ seconds: Double) async throws { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

    func testChoosingATimeHoldsThePanelOpenAndLeavingAfterwardClosesIt() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        try await withFixture([task("a")]) { _, model in
            let pointer = Pointer(), outside = pointer.location
            let before = Set(NSApp.windows.map(ObjectIdentifier.init))
            let ready = AppHealthState(storage: .ready(lastSuccess: Date()), reminders: .ready(lastSuccess: Date()), lifecycle: .running)
            let controller = EdgeDeadlinesWindowController(health: ready, planning: model, screens: { [screen] },
                                                           pointerState: { .init(location: pointer.location) })
            controller.start()
            defer { controller.stop() }
            let handle = try XCTUnwrap(NSApp.windows.first { !before.contains(ObjectIdentifier($0)) } as? NSPanel)
            handle.ignoresMouseEvents = true
            pointer.location = NSPoint(x: handle.frame.minX + 2, y: handle.frame.midY)
            try await wait(0.5)
            XCTAssertTrue(controller.presentation.isPresented)
            let drawer = try XCTUnwrap(NSApp.windows.first { $0 !== handle && !before.contains(ObjectIdentifier($0)) && $0 is InteractivePanel } as? NSPanel)
            XCTAssertTrue(drawer.becomesKeyOnlyIfNeeded, "Planning must not take focus from another app")
            XCTAssertTrue(drawer.contentView?.acceptsFirstMouse(for: nil) ?? false, "The first click must plan")
            controller.presentation.tab = .calendar
            XCTAssertFalse(drawer.becomesKeyOnlyIfNeeded, "Calendar still needs arrow keys")
            controller.presentation.tab = .deadlines
            try await wait(0.1)

            model.showChoices(for: "a")
            pointer.location = outside
            try await wait(0.9)
            XCTAssertTrue(controller.presentation.isPresented, "Leaving must not discard the choices")
            model.closeChoices()
            try await wait(0.9)
            XCTAssertFalse(controller.presentation.isPresented, "The panel must not stay stuck open")

            pointer.location = NSPoint(x: handle.frame.minX + 2, y: handle.frame.midY)
            try await wait(0.5)
            let request = try XCTUnwrap(model.coordinator.request(forTaskID: "a"))
            _ = await model.schedule(DateInterval(start: at(18), end: at(18, 30)), for: request, isSuggested: false)
            XCTAssertNotNil(model.lastChange)
            pointer.location = outside
            try await wait(0.9)
            XCTAssertFalse(controller.presentation.isPresented)
            XCTAssertNil(model.lastChange, "Undo ends when the panel closes")
        }
    }

    // MARK: Native controls

    private func elements(_ root: Any) -> [AnyObject] {
        let object = root as AnyObject
        return [object] + (object.accessibilityChildren?() ?? []).flatMap { elements($0) }
    }
    private func find(_ id: String, in window: NSWindow) -> AnyObject? {
        elements(window).first { $0.accessibilityIdentifier?() == id }
    }
    private func press(_ id: String, in window: NSWindow, file: StaticString = #filePath, line: UInt = #line) async throws {
        let control = try XCTUnwrap(find(id, in: window), "Missing \(id)", file: file, line: line)
        XCTAssertTrue(control.accessibilityPerformPress?() ?? false, id, file: file, line: line)
        try await wait(0.3)
    }
    private func capture(_ window: NSWindow, _ name: String) throws {
        guard let output = ProcessInfo.processInfo.environment["TASKREMINDER_UI_OUTPUT"] else { return }
        let host = try XCTUnwrap(window.contentView)
        host.layoutSubtreeIfNeeded(); window.displayIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            .write(to: URL(fileURLWithPath: output).appendingPathComponent("edge-planning-\(name).png"))
    }

    func testNativeControlsPlanChangeRemoveAndUndoWithoutMovingRows() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        for attribute in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: true), with: attribute)
        }
        calendar = .current
        for (width, scheme) in [(CGFloat(248), ColorScheme.light), (280, .dark)] {
            let name = "\(Int(width))-\(scheme == .dark ? "dark" : "light")"
            var late = task("late", minutes: 15); late.title = "Email Professor Lin about the extension"; late.dueDate = at(0).addingTimeInterval(-3 * 86_400)
            var partial = task("partial", minutes: 90, due: at(17)); partial.title = "Submit project proposal"
            var full = task("full", minutes: 45, due: at(23, day: 2)); full.title = "Finish lab report"
            var other = task("other"); other.title = "Plan winter trip"
            try await withFixture([late, partial, full, other]) { f, model in
                f.events.append(event(at(17, 15), at(18)))
                await model.refresh()
                let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: width, height: 760),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                let host = NSHostingView(rootView: EdgePlanningTestPanel(fixture: f, plan: f.plan, planning: model)
                    .frame(width: width, height: 760).preferredColorScheme(scheme))
                host.sizingOptions = []
                window.contentView = host
                window.orderFrontRegardless()
                defer { window.close() }
                try await wait(0.4)
                let top = try XCTUnwrap(find("edge-deadline-start-full", in: window)?.accessibilityFrame?().minY)

                // Without hover or focus, the control opens the times and never saves an unseen one.
                try await press("edge-plan-late", in: window)
                XCTAssertEqual(f.plan.plannedCalendarBlocks, [])
                XCTAssertEqual(model.choices?.taskID, "late")
                try capture(window, "choices-\(name)")
                let use = try XCTUnwrap(find("edge-use-time", in: window)?.accessibilityFrame?())
                XCTAssertLessThanOrEqual(use.maxX, window.frame.maxX - 8, "Use time must fit at \(width)")
                try await press("edge-choice-0", in: window)
                XCTAssertEqual(f.plan.plannedCalendarBlocks.map(\.startDate), [at(16, 15)])
                XCTAssertNotNil(find("edge-planned-late", in: window))
                XCTAssertEqual(try XCTUnwrap(find("edge-deadline-start-full", in: window)?.accessibilityFrame?().minY), top, accuracy: 0.5,
                               "Planning must not move the rows")
                let change = try XCTUnwrap(find("edge-plan-change", in: window)?.accessibilityFrame?())
                XCTAssertLessThanOrEqual(change.maxX, window.frame.maxX - 4)
                let result = try XCTUnwrap(find("edge-plan-result", in: window)?.accessibilityFrame?())
                XCTAssertLessThanOrEqual(result.maxX, change.minX)
                XCTAssertGreaterThan(result.width, 90, "The result must be readable")
                XCTAssertGreaterThan(change.width, 40, "Change must show its label")
                try capture(window, "planned-\(name)")

                try await press("edge-planned-late", in: window)
                XCTAssertNotNil(find("edge-add-another", in: window))
                try capture(window, "change-\(name)")
                try await press("edge-remove", in: window)
                XCTAssertEqual(f.plan.plannedCalendarBlocks, [])
                try await press("edge-plan-undo", in: window)
                XCTAssertEqual(f.plan.plannedCalendarBlocks.map(\.startDate), [at(16, 15)])

                try await press("edge-other-toggle", in: window)
                XCTAssertNotNil(find("edge-plan-other", in: window))
                XCTAssertEqual(try XCTUnwrap(find("edge-deadline-start-full", in: window)?.accessibilityFrame?().minY), top, accuracy: 0.5)
                try capture(window, "other-\(name)")

                f.loadError = CocoaError(.fileReadUnknown)
                _ = await model.plan(DateInterval(start: at(18, 15), end: at(19)), for: "full")
                try await wait(0.2)
                let message = try XCTUnwrap(find("edge-plan-message", in: window)?.accessibilityFrame?())
                XCTAssertGreaterThan(message.width, width * 0.7, "Errors must use the panel's width")
                XCTAssertLessThan(message.height, 60)
                try capture(window, "error-\(name)")
            }
        }
    }

    func testALongBacklogStaysOutOfTodayAndCanBePlannedWithoutMovingRows() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        for attribute in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: true), with: attribute)
        }
        calendar = .current
        for (width, scheme) in [(CGFloat(248), ColorScheme.light), (280, .dark)] {
            var tasks = (1...24).map { index -> TaskItem in
                var item = task("late-\(index)"); item.title = "Late task \(index)"
                item.dueDate = at(0).addingTimeInterval(-Double(index) * 86_400)
                return item
            }
            var evening = task("evening", due: at(17, day: 3)); evening.title = "Apply to computer science"
            tasks += [evening, task("due", due: at(23)), task("someday")]
            try await withFixture(tasks) { f, model in
                let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: width, height: 760),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                let host = NSHostingView(rootView: EdgePlanningTestPanel(
                    fixture: f, plan: f.plan, planning: model, todayPicks: ["evening", "late-2"])
                    .frame(width: width, height: 760).preferredColorScheme(scheme))
                host.sizingOptions = []
                window.contentView = host
                window.orderFrontRegardless()
                defer { window.close() }
                try await wait(0.4)
                XCTAssertNotNil(find("edge-deadline-start-late-2", in: window), "A picked late task is in Today")
                XCTAssertNil(find("edge-deadline-start-late-1", in: window), "The rest of the backlog isn't")
                XCTAssertEqual(find("edge-late-toggle", in: window)?.accessibilityLabel?(), "Late, 23")
                let name = "\(Int(width))-\(scheme == .dark ? "dark" : "light")"
                try capture(window, "backlog-\(name)")
                var edge = window.frame.minX
                for id in ["edge-late-toggle", "edge-other-toggle", "edge-ideas-toggle"] {
                    let frame = try XCTUnwrap(find(id, in: window)?.accessibilityFrame?(), id)
                    XCTAssertGreaterThanOrEqual(frame.minX, edge - 0.5, "\(id) overlaps at \(width)")
                    edge = frame.maxX
                }
                XCTAssertLessThanOrEqual(edge, window.frame.maxX + 0.5, "All three buttons fit")

                let top = try XCTUnwrap(find("edge-deadline-start-due", in: window)?.accessibilityFrame?().minY)
                let days = EdgeDeadlineRules.days(tasks: f.sync.planningTasks, todayPicks: ["evening", "late-2"], now: f.now)
                let first = try XCTUnwrap(EdgeDeadlineRules.lateTasks(f.sync.planningTasks, days: days, now: f.now).first?.id)
                try await press("edge-late-toggle", in: window)
                let row = try XCTUnwrap(find("edge-deadline-start-\(first)", in: window)?.accessibilityFrame?().minY)
                try await press("edge-plan-\(first)", in: window)
                try await press("edge-choice-0", in: window)
                XCTAssertEqual(f.plan.plannedCalendarBlocks.map(\.taskID), [first])
                XCTAssertNotNil(find("edge-planned-\(first)", in: window))
                XCTAssertEqual(try XCTUnwrap(find("edge-deadline-start-\(first)", in: window)?.accessibilityFrame?().minY), row, accuracy: 0.5)
                XCTAssertEqual(try XCTUnwrap(find("edge-deadline-start-due", in: window)?.accessibilityFrame?().minY), top, accuracy: 0.5)
                try capture(window, "late-\(name)")
                XCTAssertTrue(EdgeDeadlineRules.todayPicks(focus: [], blocks: f.plan.plannedCalendarBlocks, anchors: [],
                                                           now: f.now).contains(first), "Next time, it opens in Today")
            }
        }
    }

    func testPointerHoverShowsTheTimeAndADoubleClickPlansOnce() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        for attribute in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: true), with: attribute)
        }
        calendar = .current
        var item = task("a", due: at(23)); item.title = "Email Professor Lin about the extension"
        try await withFixture([item]) { f, model in
            let panel = InteractivePanel(contentRect: NSRect(x: 60, y: 60, width: 248, height: 760),
                                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.becomesKeyOnlyIfNeeded = true
            panel.acceptsMouseMovedEvents = true
            // The same view as the real panel, because it also handles pointer events.
            let host = EdgeDeadlineHostingView(rootView: EdgePlanningTestPanel(fixture: f, plan: f.plan, planning: model)
                .frame(width: 248, height: 760))
            host.sizingOptions = []
            panel.contentView = host
            panel.orderFrontRegardless()
            defer { panel.close() }
            try await wait(0.4)
            func send(_ type: NSEvent.EventType, _ point: NSPoint, clicks: Int = 0) throws {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                    eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseDown ? 1 : 0))
                guard type == .mouseMoved else {
                    // Use the app's event queue so NSApp.currentEvent matches a real click.
                    NSApp.postEvent(event, atStart: true)
                    let next = NSApp.nextEvent(matching: [.leftMouseDown, .leftMouseUp], until: Date().addingTimeInterval(1),
                                               inMode: .default, dequeue: true)
                    return panel.sendEvent(try XCTUnwrap(next))
                }
                for area in host.trackingAreas
                where (area.owner as? NSView) === host && area.options.contains(.mouseMoved) {
                    host.mouseMoved(with: event)
                }
            }
            // Like AppKit, send this once for each tracking area: SwiftUI's and the panel's own.
            func cross(_ type: NSEvent.EventType, _ point: NSPoint) throws {
                let areas = host.trackingAreas.filter {
                    ($0.owner as? NSView) === host && $0.options.contains(.mouseEnteredAndExited)
                }
                XCTAssertEqual(areas.count, 2)
                for area in areas {
                    let event = try XCTUnwrap(NSEvent.enterExitEvent(with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                        eventNumber: 0, trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()), userData: nil))
                    XCTAssertTrue(event.trackingArea === area)
                    if type == .mouseEntered { host.mouseEntered(with: event) } else { host.mouseExited(with: event) }
                }
            }
            let start = try XCTUnwrap(find("edge-deadline-start-a", in: panel)?.accessibilityFrame?())
            let onRow = NSPoint(x: 100, y: start.midY - panel.frame.minY)
            @MainActor func label() -> String { find("edge-plan-a", in: panel)?.accessibilityLabel?() ?? "" }
            try cross(.mouseEntered, onRow)
            try send(.mouseMoved, onRow)
            try await wait(0.4)
            XCTAssertTrue(label().contains("Plan Today"), "Hovering must show the time: \(label())")
            try send(.mouseMoved, NSPoint(x: 100, y: 700))
            try await wait(0.4)
            XCTAssertTrue(label().hasPrefix("Choose a time"), "Moving off the row must hide it: \(label())")
            try send(.mouseMoved, onRow)
            try await wait(0.4)
            try cross(.mouseExited, NSPoint(x: 400, y: 400))
            try await wait(0.4)
            XCTAssertTrue(label().hasPrefix("Choose a time"), "Leaving the panel must hide it: \(label())")
            try cross(.mouseEntered, onRow)
            try send(.mouseMoved, onRow)
            try await wait(0.4)
            let control = try XCTUnwrap(find("edge-plan-a", in: panel))
            let pill = try XCTUnwrap(control.accessibilityFrame?())
            XCTAssertTrue((control.accessibilityLabel?() ?? "").contains("Plan Today"),
                          "Hovering must show the exact time: \(control.accessibilityLabel?() ?? "")")
            try capture(panel, "hover")
            let point = NSPoint(x: pill.midX - panel.frame.minX, y: pill.midY - panel.frame.minY)
            try send(.leftMouseDown, point, clicks: 1)
            try send(.leftMouseUp, point, clicks: 1)
            try await wait(0.2)
            XCTAssertEqual(f.plan.plannedCalendarBlocks.map(\.startDate), [at(16, 15)], "One real click must plan")
            XCTAssertFalse(panel.isKeyWindow, "Planning must not take keyboard focus")
            try send(.leftMouseDown, point, clicks: 2)
            try send(.leftMouseUp, point, clicks: 2)
            try await wait(0.3)
            XCTAssertEqual(f.plan.plannedCalendarBlocks.count, 1)
            XCTAssertNil(model.choices, "The second click must not open Change")
            try capture(panel, "double-click")
            try send(.leftMouseDown, point, clicks: 1)
            try send(.leftMouseUp, point, clicks: 1)
            try await wait(0.3)
            XCTAssertNotNil(model.choices, "A later single click in the same place opens Change")
        }
    }

    func testActiveRowsShowTheExactTimeAtTheNarrowestWidth() async throws {
        calendar = .current
        var partial = task("partial", minutes: 90, due: at(17)); partial.title = "Submit project proposal"
        try await withFixture([partial, task("full"), task("none", due: at(15, 30))]) { f, model in
            let view = VStack(alignment: .trailing, spacing: 4) {
                ForEach(["partial", "full", "none"], id: \.self) { id in
                    EdgePlanControl(task: f.sync.task(withID: id)!, session: nil, now: f.now, isActive: true,
                                    showsFullTime: true, planning: model)
                }
            }.padding(8)
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.borderless],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }
            try await wait(0.2)
            // 248 minus the date column, Start and spacing leaves 168. The title needs about 50.
            XCTAssertLessThanOrEqual(host.fittingSize.width - 16, 118)
            try capture(window, "active")
        }
    }
}

/// The real rows, choices, footer and Other tasks, using isolated tasks and plans.
@MainActor
private struct EdgePlanningTestPanel: View {
    let fixture: SmartLaterCoordinatorTests.Fixture
    let todayPicks: [String]
    @ObservedObject var plan: DailyPlanManager
    @ObservedObject var planning: EdgePlanningModel
    @StateObject private var presentation: EdgeDeadlinePresentation

    init(fixture: SmartLaterCoordinatorTests.Fixture, plan: DailyPlanManager, planning: EdgePlanningModel,
         todayPicks: [String] = ["late"]) {
        self.todayPicks = todayPicks
        self.fixture = fixture; self.plan = plan; self.planning = planning
        let state = EdgeDeadlinePresentation()
        state.now = fixture.now; state.isPresented = true
        _presentation = StateObject(wrappedValue: state)
    }

    var body: some View {
        EdgeDeadlinesContent(
            days: EdgeDeadlineRules.days(tasks: fixture.sync.planningTasks, todayPicks: todayPicks, now: fixture.now),
            presentation: presentation, planning: planning, tasks: fixture.sync.planningTasks,
            sessions: EdgeDeadlineRules.nextSessions(blocks: plan.plannedCalendarBlocks, anchors: [], now: fixture.now),
            colors: [:], onStart: { _ in }
        ) {
            Text("1 late · 2 due")
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
