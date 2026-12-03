import XCTest
import SwiftUI
@testable import TaskReminder

/// Drawing a box on empty time in the sidebar Calendar, then saving it as a task or an event.
@MainActor
final class EdgeCalendarCreateTests: XCTestCase {
    private typealias Fixture = SmartLaterCoordinatorTests.Fixture
    private let calendar = Calendar.current
    private var today: Date { calendar.startOfDay(for: Date()) }
    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 0) -> Date {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: calendar.date(byAdding: .day, value: day, to: today)!)!
    }
    private func settle(_ time: TimeInterval = 0.24) { RunLoop.main.run(until: Date().addingTimeInterval(time)) }

    // MARK: Time rules

    func testABoxSnapsToFiveMinutesInEitherDirectionAndStaysInTheFuture() {
        let now = at(9, 2)
        func box(_ from: Date, _ to: Date, day: Date? = nil) -> DateInterval? {
            EdgeCalendarEditRules.created(from: from, to: to, on: day ?? from, now: now, calendar: calendar)
        }
        XCTAssertEqual(box(at(14, 1), at(15, 28)), DateInterval(start: at(14), end: at(15, 30)))
        XCTAssertEqual(box(at(15, 29), at(14, 2)), DateInterval(start: at(14), end: at(15, 30)), "Dragging up works too")
        XCTAssertEqual(box(at(14), at(14, 3)), DateInterval(start: at(14), end: at(14, 10)), "At least 10 minutes")
        XCTAssertEqual(box(at(14), at(13, 56)), DateInterval(start: at(13, 50), end: at(14)), "Upward, the minimum grows up")
        XCTAssertEqual(box(at(8), at(10)), DateInterval(start: at(9, 5), end: at(10)), "Never in the past")
        XCTAssertEqual(box(at(23, 50), at(23, 59, day: 0)), DateInterval(start: at(23, 50), end: at(0, day: 1)), "Ends at midnight")
        XCTAssertEqual(box(at(23, 55), at(23, 58))?.duration, 600, "Moves earlier to keep 10 minutes")
        XCTAssertNil(box(at(14, day: -1), at(15, day: -1)), "Not on a past day")
        XCTAssertEqual(box(at(1, day: 1), at(2, day: 1)), DateInterval(start: at(1, day: 1), end: at(2, day: 1)))
        XCTAssertNil(EdgeCalendarEditRules.created(from: at(23, 55), to: at(23, 58), on: today, now: at(23, 53), calendar: calendar),
                     "No room left today")
    }

    func testSessionsCanBeTenMinutesToTheRestOfTheDayEverywhere() throws {
        let task = TaskItem(id: "a", title: "a")
        func valid(_ start: Date, _ minutes: Int) -> Bool {
            DailyPlanRules.validation(DailyPlanBlock(task: task, startDate: start, durationMinutes: minutes), task: task, on: start, calendar: calendar) == nil
        }
        XCTAssertTrue(valid(at(9), 10))
        XCTAssertFalse(valid(at(9), 5))
        XCTAssertTrue(valid(at(9), 600), "No four-hour limit")
        XCTAssertFalse(valid(at(20), 300), "It still ends the same day")
        let resized = EdgeCalendarEditRules.resized(DateInterval(start: at(14), end: at(15)), top: false, minutes: 13,
                                                    minimum: 10, maximum: 1_440, now: at(9), calendar: calendar)
        XCTAssertEqual(resized.end, at(15, 15), "Resizing uses 5-minute steps")
        let shortest = EdgeCalendarEditRules.resized(DateInterval(start: at(14), end: at(15)), top: false, minutes: -200,
                                                     minimum: 10, maximum: 1_440, now: at(9), calendar: calendar)
        XCTAssertEqual(shortest.duration, 600)
        XCTAssertEqual(ScheduleEvent(title: "x", startDate: at(9), endDate: at(9, 10)).endDate, at(9, 10), "Events can be 10 minutes")
        XCTAssertEqual(EdgeCalendarEditRules.lengthOptions(minimum: 10, maximum: 1_440, including: 25).prefix(4), [10, 15, 25, 30])
        XCTAssertTrue(PhonePlanTime(start: at(9), minutes: 10).isValid(calendar: calendar))
        XCTAssertTrue(PhonePlanTime(start: at(9), minutes: 300).isValid(calendar: calendar))
        XCTAssertFalse(PhonePlanTime.olderAppMinutes.contains(10), "Older iPhone apps get only what they accept")
        XCTAssertFalse(PhonePlanTime.olderAppMinutes.contains(300))
        XCTAssertTrue(PhonePlanTime.olderAppMinutes.contains(60))
    }

    func testTheFieldSuggestsTodayThenThisWeekAndFindsAnyTask() {
        var done = TaskItem(id: "done", title: "Econ done"); done.isCompleted = true
        let tasks = [TaskItem(id: "w", title: "Week task"), TaskItem(id: "t", title: "Today task"),
                     TaskItem(id: "e1", title: "Read econ notes"), TaskItem(id: "e2", title: "Econ practice test"),
                     TaskItem(id: "zh", title: "学维吾尔语"), done]
        XCTAssertEqual(EdgeCalendarNewItemRules.matches("", tasks: tasks, suggested: ["t", "w", "t", "gone"]).map(\.id), ["t", "w"])
        XCTAssertEqual(EdgeCalendarNewItemRules.matches("econ", tasks: tasks, suggested: []).map(\.id), ["e2", "e1"],
                       "Titles starting with the text come first; finished tasks never show")
        XCTAssertEqual(EdgeCalendarNewItemRules.matches("维吾尔", tasks: tasks, suggested: []).map(\.id), ["zh"])
        let many = (0..<9).map { TaskItem(id: "\($0)", title: "Task \($0)") }
        XCTAssertEqual(EdgeCalendarNewItemRules.matches("task", tasks: many, suggested: []).count, 5)
    }

    // MARK: Event popups

    func testOnlyEventsMadeHerePopUpOnceAndFollowMovesDelaysAndDeletes() {
        let suite = "EventReminderTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = EventReminderStore(defaults: defaults)
        var event = ScheduleEvent(title: "Dentist", startDate: at(15), endDate: at(16))
        let other = ScheduleEvent(title: "Not made here", startDate: at(15), endDate: at(16))
        store.add(event.id)
        XCTAssertNil(store.due(at: at(14, 59), events: [event, other]))
        XCTAssertEqual(store.nextTime(after: at(14), events: [event, other]), at(15))
        XCTAssertEqual(store.due(at: at(15), events: [event, other])?.id, event.id)
        store.didShow(event)
        XCTAssertNil(store.due(at: at(15, 1), events: [event, other]), "Only once")
        XCTAssertNil(store.nextTime(after: at(15, 1), events: [event]))

        store.delay(event, from: at(15, 1))
        XCTAssertNil(store.due(at: at(15, 5), events: [event]))
        XCTAssertEqual(store.nextTime(after: at(15, 2), events: [event]), at(15, 6))
        XCTAssertEqual(store.due(at: at(15, 6), events: [event])?.id, event.id, "Remind in 5 min")
        store.didShow(event)

        event.startDate = at(17); event.endDate = at(18)
        XCTAssertEqual(store.nextTime(after: at(15, 10), events: [event]), at(17), "A moved event shows again")
        XCTAssertEqual(store.due(at: at(17), events: [event])?.id, event.id)
        XCTAssertEqual(EventReminderStore(defaults: defaults).records, store.records, "Saved across restarts")
        store.remove(event.id)
        XCTAssertNil(store.due(at: at(17), events: [event]), "A deleted event never pops up")
        XCTAssertFalse(store.includes(other.id))

        store.add(other.id)
        store.prune(events: [other], now: at(18, day: 2))
        XCTAssertFalse(store.includes(other.id), "Ended events are forgotten")
        XCTAssertEqual(TaskSchedulerTickPolicy.action(hasPendingClassification: false, hasBlockingPopup: false,
                                                      isWithinActiveTime: true, isInDND: true, hasPlannedReminder: true),
                       .stopForSchedule, "Do Not Disturb holds it, like a planned task")
    }

    // MARK: Saving

    final class EventBox: ObservableObject { @Published var list: [ScheduleEvent] = [] }

    private func withModel(_ tasks: [TaskItem], now: Date,
                           _ body: @MainActor (Fixture, EdgePlanningModel, EventBox, EventReminderStore, (Set<String>) -> Void) async throws -> Void) async throws {
        let fixture = try await Fixture(now: now, calendar: calendar)
        defer { fixture.close() }
        fixture.sync.allTasks = tasks
        let suite = "EdgeCalendarCreateTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let reminders = EventReminderStore(defaults: defaults)
        let box = EventBox()
        var kept = Set<String>()
        var count = 0
        let model = EdgePlanningModel(coordinator: fixture.later, calendarHealth: { .ready(lastSuccess: Date()) },
                                      isReady: { true }, planDidChange: {})
        model.creation.events = { box.list }
        model.creation.saveEvent = { event in box.list.removeAll { $0.id == event.id }; box.list.append(event); return nil }
        model.creation.deleteEvent = { id in box.list.removeAll { $0.id == id }; return nil }
        model.creation.reminders = { reminders }
        model.creation.defaultListID = { "list" }
        model.creation.addTask = { draft in
            count += 1
            let task = TaskItem(id: "new-\(count)", title: draft.title, reminderID: "new-\(count)", durationMinutes: draft.durationMinutes)
            fixture.sync.allTasks.append(task)
            return NewTaskResult(task: task, detailsSaved: true)
        }
        model.creation.removeTask = { task in fixture.sync.allTasks.removeAll { $0.id == task.id } }
        model.creation.queueReview = { _ in }
        model.creation.dropReview = { _ in }
        model.creation.keepsTask = { kept.contains($0.id) ? "This task has started, so it was kept." : nil }
        try await body(fixture, model, box, reminders) { kept = $0 }
    }

    private func waitForUndo(_ model: EdgePlanningModel) async throws {
        for _ in 0..<40 where model.checkingTaskID != nil { try await Task.sleep(nanoseconds: 25_000_000) }
    }

    func testATaskOrEventSavesWithOneUndo() async throws {
        let existing = TaskItem(id: "a", title: "Read chapter 6", reminderID: "a", durationMinutes: 30)
        try await withModel([existing], now: at(9)) { f, model, box, reminders, keep in
            let slot = DateInterval(start: at(14), end: at(19))
            let result1 = await model.scheduleTask("a", at: slot)
            XCTAssertTrue(result1)
            XCTAssertEqual(f.plan.plannedCalendarBlocks.first?.durationMinutes, 300, "Longer than four hours")
            XCTAssertEqual(f.sync.allTasks.first?.dueDate, nil, "The deadline doesn't change")
            model.undo()
            XCTAssertTrue(f.plan.plannedCalendarBlocks.isEmpty)

            let short = DateInterval(start: at(10), end: at(10, 10))
            let result2 = await model.addTaskAndSchedule("  Call the bank ", at: short)
            XCTAssertTrue(result2)
            XCTAssertEqual(f.sync.allTasks.last?.title, "Call the bank")
            XCTAssertEqual(f.sync.allTasks.last?.durationMinutes, 10)
            XCTAssertEqual(f.plan.plannedCalendarBlocks.map(\.durationMinutes), [10])
            guard case .addedTask? = model.lastChange?.action else { return XCTFail("One Undo for both") }
            model.undo(); try await waitForUndo(model)
            XCTAssertTrue(f.plan.plannedCalendarBlocks.isEmpty)
            XCTAssertEqual(f.sync.allTasks.map(\.id), ["a"], "Undo removes the new task too")

            let result3 = await model.addTaskAndSchedule("Started task", at: short)
            XCTAssertTrue(result3)
            let started = try XCTUnwrap(f.sync.allTasks.last)
            keep([started.id])
            model.undo(); try await waitForUndo(model)
            XCTAssertTrue(f.plan.plannedCalendarBlocks.isEmpty)
            XCTAssertTrue(f.sync.allTasks.contains { $0.id == started.id }, "A started task stays")
            XCTAssertEqual(model.message, .notice("Removed its time. This task has started, so it was kept."))

            XCTAssertTrue(model.createEvent("Dentist", at: DateInterval(start: at(15), end: at(15, 40))))
            let event = try XCTUnwrap(box.list.first)
            XCTAssertTrue(reminders.includes(event.id), "Events made here pop up")
            XCTAssertTrue(model.editEvent(event.id, from: DateInterval(start: at(15), end: at(15, 40)),
                                          to: DateInterval(start: at(16), end: at(16, 10))))
            XCTAssertEqual(box.list.first?.startDate, at(16))
            model.undo()
            XCTAssertEqual(box.list.first?.startDate, at(15))
            XCTAssertTrue(model.deleteEvent(event.id))
            XCTAssertTrue(box.list.isEmpty)
            XCTAssertFalse(reminders.includes(event.id))
            model.undo()
            XCTAssertEqual(box.list.map(\.id), [event.id])
            XCTAssertTrue(reminders.includes(event.id), "Undo keeps its popup")
            XCTAssertTrue(model.deleteEvent(event.id))
            model.undo()
            XCTAssertTrue(model.createEvent("Gym", at: DateInterval(start: at(18), end: at(19))))
            model.undo()
            XCTAssertEqual(box.list.map(\.title), ["Dentist"], "Undo deletes a new event")

            var weekly = ScheduleEvent(title: "Lecture", startDate: at(11), endDate: at(12)); weekly.recurrence = .weekly
            box.list.append(weekly)
            XCTAssertFalse(model.deleteEvent(weekly.id), "Repeating events aren't deleted here")
            XCTAssertTrue(box.list.contains { $0.id == weekly.id })
            XCTAssertFalse(model.createEvent("   ", at: short), "An event needs a title")
        }
    }

    func testNothingIsSavedWhileTasksAreLoadingOrInThePast() async throws {
        try await withModel([TaskItem(id: "a", title: "a", reminderID: "a")], now: at(12)) { f, model, _, _, _ in
            let result4 = await model.scheduleTask("a", at: DateInterval(start: at(10), end: at(11)))
            XCTAssertFalse(result4)
            guard case .error? = model.message else { return XCTFail("The past is refused") }
            let result5 = await model.scheduleTask("missing", at: DateInterval(start: at(14), end: at(15)))
            XCTAssertFalse(result5)
            let loading = EdgePlanningModel(coordinator: f.later, calendarHealth: { .ready(lastSuccess: Date()) },
                                            isReady: { false }, planDidChange: {})
            let result6 = await loading.addTaskAndSchedule("New", at: DateInterval(start: at(14), end: at(15)))
            XCTAssertFalse(result6)
            XCTAssertTrue(f.plan.plannedCalendarBlocks.isEmpty)
        }
    }

    // MARK: The real sidebar

    private func elements(_ root: Any) -> [AnyObject] {
        let object = root as AnyObject
        return [object] + (object.accessibilityChildren?() ?? []).flatMap { elements($0) }
    }
    private func find(_ id: String, in window: NSWindow) -> AnyObject? { elements(window).first { $0.accessibilityIdentifier?() == id } }

    func testDrawTypeAndSaveThenSelectAndDelete() async throws {
        let existing = TaskItem(id: "a", title: "Read chapter 6", reminderID: "a", durationMinutes: 30)
        for (width, scheme) in [(CGFloat(248), ColorScheme.light), (284, .dark)] {
            try await withModel([existing], now: at(9)) { f, model, box, _, _ in
                let state = EdgeDeadlinePresentation()
                state.now = f.now; state.calendarDay = today; state.isPresented = true; state.calendarPosition = 12 * 56
                _ = NSApplication.shared
                NSApp.setActivationPolicy(.regular)
                for attribute in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
                    NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: true), with: attribute)
                }
                let window = NSWindow(contentRect: NSRect(x: 80, y: 60, width: width, height: 700), styleMask: [.titled, .closable],
                                      backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                let host = NSHostingView(rootView: CreateFixture(state: state, plan: f.plan, planning: model, sync: f.sync, events: box)
                    .preferredColorScheme(scheme))
                host.sizingOptions = []
                window.contentView = host
                window.makeKeyAndOrderFront(nil)
                defer { window.close(); settle() }
                settle()
                @MainActor func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
                let scroll = try XCTUnwrap(views(host).compactMap { $0 as? EdgeCalendarNativeScrollView }.first)
                let document = try XCTUnwrap(scroll.documentView)
                scroll.contentView.scroll(to: NSPoint(x: 0, y: 13 * 56)); scroll.reflectScrolledClipView(scroll.contentView)
                settle()
                @MainActor func point(_ hour: Double) -> NSPoint {
                    let y = CGFloat(hour) * 56 + 5
                    return document.convert(NSPoint(x: 150, y: document.isFlipped ? y : document.frame.height - y), to: nil)
                }
                @MainActor func send(_ event: NSEvent) throws {
                    // Through the app's queue, like real input, so event monitors and NSApp.currentEvent see it.
                    NSApp.postEvent(event, atStart: true)
                    // Take exactly this kind of event, so another queued event can't be sent in its place.
                    let next = try XCTUnwrap(NSApp.nextEvent(matching: NSEvent.EventTypeMask(rawValue: 1 << event.type.rawValue),
                                                             until: Date().addingTimeInterval(1), inMode: .default, dequeue: true))
                    NSApp.sendEvent(next); settle(0.03)
                }
                @MainActor func mouse(_ type: NSEvent.EventType, _ at: NSPoint, clicks: Int = 1) throws {
                    try send(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1)))
                }
                @MainActor func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) throws {
                    try send(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                        windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
                        isARepeat: false, keyCode: code)))
                }
                @MainActor func draw(_ from: Double, _ to: Double) throws {
                    try mouse(.leftMouseDown, point(from))
                    for step in 1...6 { try mouse(.leftMouseDragged, point(from + (to - from) * Double(step) / 6)) }
                    XCTAssertTrue(state.holdsCalendar, "The panel stays open while drawing")
                    try mouse(.leftMouseUp, point(to)); settle()
                }
                @MainActor func type(_ text: String) throws {
                    let editor = try XCTUnwrap(window.firstResponder as? NSTextView, "The field must have keyboard focus")
                    editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0)); settle(0.1)
                }
                @MainActor func waitForSave() async throws {
                    for _ in 0..<60 where model.lastChange == nil && model.message == nil {
                        try await Task.sleep(nanoseconds: 25_000_000); settle(0.02)
                    }
                }
                let name = "\(Int(width))-\(scheme == .dark ? "dark" : "light")"

                // A press right on an hour line works too. Close that box, then drag from 2:00 to 3:30.
                try draw(16, 16.5)
                XCTAssertNotNil(find("edge-new-item", in: window), "The hour labels don't block a press")
                try XCTUnwrap(find("edge-new-close", in: window)).accessibilityPerformPress?(); settle()
                try draw(14.02, 15.48)
                XCTAssertNotNil(find("edge-new-item", in: window))
                XCTAssertEqual((find("edge-new-time", in: window) as? NSObject)?.value(forKey: "accessibilityValue") as? String, LaterText.range(DateInterval(start: at(14), end: at(15, 30))))
                XCTAssertTrue(state.isComposing, "The panel takes keyboard focus")
                XCTAssertNotNil(find("edge-new-match-0", in: window), "Suggestions without typing")
                try capture(window, "editor-\(name)")
                try type("Call the bank")
                try key(36, "\r")
                try await waitForSave()
                XCTAssertNil(model.message)
                let block = try XCTUnwrap(f.plan.plannedCalendarBlocks.first)
                XCTAssertEqual(block.startDate, at(14)); XCTAssertEqual(block.durationMinutes, 90)
                XCTAssertEqual(f.sync.allTasks.last?.title, "Call the bank")
                XCTAssertNil(find("edge-new-item", in: window), "Saving closes the editor")
                XCTAssertFalse(state.isComposing)

                // A second box becomes an event with ⌘Return.
                model.clearMessage()
                try draw(17, 17.17)
                try type("Dentist")
                try key(36, "\r", .command)
                settle()
                XCTAssertEqual(box.list.map(\.title), ["Dentist"])
                XCTAssertEqual(box.list.first.map { $0.endDate.timeIntervalSince($0.startDate) }, 600, "10 minutes")

                // Click selects; Delete removes; Undo brings it back.
                let id = try XCTUnwrap(box.list.first?.id)
                let item = try XCTUnwrap(elements(window).first { ($0.accessibilityIdentifier?() ?? "").hasPrefix("schedule:\(id.uuidString)") || ($0.accessibilityIdentifier?() ?? "") == "edge-calendar-item-schedule:\(id.uuidString)" })
                XCTAssertTrue(item.accessibilityPerformPress?() ?? false); settle()
                XCTAssertEqual((item as? NSObject)?.value(forKey: "accessibilityValue") as? String, "Selected")
                XCTAssertNotNil(find("edge-calendar-delete-event", in: window))
                try capture(window, "selected-\(name)")
                try key(51, "\u{7F}")
                XCTAssertTrue(box.list.isEmpty, "Delete removes the selected event")
                model.undo(); settle()
                XCTAssertEqual(box.list.map(\.id), [id])

                // Pressing a block moves it instead of drawing a new box.
                let start = try XCTUnwrap(find("edge-calendar-item-block:\(block.id)", in: window)?.accessibilityFrame?())
                let from = window.convertPoint(fromScreen: NSPoint(x: start.midX, y: start.midY))
                try mouse(.leftMouseDown, from)
                for step in 1...4 { try mouse(.leftMouseDragged, NSPoint(x: from.x, y: from.y - CGFloat(step) * 14)) }
                try mouse(.leftMouseUp, NSPoint(x: from.x, y: from.y - 56)); settle()
                XCTAssertNil(find("edge-new-item", in: window))
                XCTAssertEqual(f.plan.scheduledBlock(id: block.id)?.startDate, at(15))

                // Escape discards; double-click opens 30 minutes; the VoiceOver action opens one too.
                try draw(20, 21)
                try key(53, "\u{1B}"); settle()
                XCTAssertNil(find("edge-new-item", in: window))
                try mouse(.leftMouseDown, point(19)); try mouse(.leftMouseUp, point(19))
                try mouse(.leftMouseDown, point(19), clicks: 2); try mouse(.leftMouseUp, point(19), clicks: 2); settle()
                XCTAssertEqual((find("edge-new-time", in: window) as? NSObject)?.value(forKey: "accessibilityValue") as? String, LaterText.range(DateInterval(start: at(19), end: at(19, 30))))
                try XCTUnwrap(find("edge-new-close", in: window)).accessibilityPerformPress?(); settle()
                XCTAssertNil(find("edge-new-item", in: window))
                let timeline = try XCTUnwrap(elements(window).first { ($0.accessibilityCustomActions?() ?? []).contains { $0.name == "New task or event" } })
                let action = try XCTUnwrap(timeline.accessibilityCustomActions?()?.first { $0.name == "New task or event" })
                XCTAssertTrue(action.handler?() ?? false); settle()
                XCTAssertNotNil(find("edge-new-item", in: window))
                XCTAssertEqual(box.list.count, 1)
                XCTAssertEqual(f.plan.plannedCalendarBlocks.count, 1, "Nothing else was saved")
            }
        }
    }

    private func capture(_ window: NSWindow, _ name: String) throws {
        guard let output = ProcessInfo.processInfo.environment["TASKREMINDER_UI_OUTPUT"] else { return }
        let host = try XCTUnwrap(window.contentView)
        host.layoutSubtreeIfNeeded(); window.displayIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            .write(to: URL(fileURLWithPath: output).appendingPathComponent("calendar-create-\(name).png"))
    }
}

@MainActor
private struct CreateFixture: View {
    @ObservedObject var state: EdgeDeadlinePresentation
    @ObservedObject var plan: DailyPlanManager
    @ObservedObject var planning: EdgePlanningModel
    @ObservedObject var sync: ReminderSyncEngine
    @ObservedObject var events: EdgeCalendarCreateTests.EventBox
    var body: some View {
        VStack(spacing: 0) {
            EdgeCalendarDayView(presentation: state, pages: (-1...1).map { offset in
                let day = Calendar.current.date(byAdding: .day, value: offset, to: state.calendarDay)!
                return .init(day: day, entries: EdgeCalendarRules.entries(on: day, tasks: sync.planningTasks, blocks: plan.plannedCalendarBlocks,
                    events: events.list, exceptions: [], external: [], work: .init(now: state.now)))
            }, planning: planning, tasks: sync.planningTasks, suggested: ["a"], onStart: { _ in }, onClose: {})
            if EdgePlanningFooter.isNeeded(planning, showsCalendarStatus: false) {
                EdgePlanningFooter(planning: planning, now: state.now, onRetry: {}, showsCalendarStatus: false, usesUndoKey: true)
            }
        }
    }
}
