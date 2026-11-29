import SwiftUI
import XCTest
@testable import TaskReminder

/// Set TASKREMINDER_UI_OUTPUT to a folder to save screenshots.
@MainActor
final class SmartLaterLayoutTests: XCTestCase {
    private var calendar: Calendar { .current }
    private var events: [CalendarEventSnapshot] = []
    private var fails = false
    private lazy var now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 14, minute: 40))!
    private lazy var later = SmartLaterCoordinator(plan: DailyPlanManager(defaults: UserDefaults(suiteName: "SmartLaterLayoutTests")!),
        loadEvents: { [unowned self] _ in if fails { throw CocoaError(.fileReadUnknown) }; return events },
        nowProvider: { [unowned self] in now })

    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 1) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }
    private func event(_ start: Date, _ end: Date) -> CalendarEventSnapshot {
        CalendarEventSnapshot(eventID: UUID().uuidString, calendarID: "c", calendarTitle: "Work", calendarColorHex: "#000000",
            title: "Team sync", location: nil, notes: nil, startDate: start, endDate: end, isAllDay: false, isFree: false,
            isOwnedSchedule: false, isOwnedAnchor: false, stableIdentity: nil)
    }
    private func context(_ block: DailyPlanBlock? = nil, missed: Bool = false) -> ReminderLater {
        ReminderLater(movingBlock: block, isMissed: missed, coordinator: later) { _, _, _, _ in nil }
    }
    private func popup(_ task: TaskItem, _ later: ReminderLater?, planned: DailyPlanBlock? = nil) -> some View {
        TaskAlertView(task: task, onStart: { _ in false }, onUpdate: { _ in false }, onSnooze: { _, _ in false },
                      onComplete: { _ in false }, onShuffle: planned == nil ? { _ in nil } : nil, plannedBlock: planned, later: later)
    }

    private func render<V: View>(_ view: V, width: CGFloat, name: String, scheme: ColorScheme = .light) async throws -> CGSize {
        let host = NSHostingView(rootView: view.frame(width: width).fixedSize(horizontal: false, vertical: true)
            .background(scheme == .dark ? Color(white: 0.12) : Color(white: 0.96)).preferredColorScheme(scheme))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 500), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        for _ in 0..<12 { host.layoutSubtreeIfNeeded(); try await Task.sleep(nanoseconds: 20_000_000) }
        let size = host.fittingSize
        window.setContentSize(size)
        host.layoutSubtreeIfNeeded(); window.displayIfNeeded()
        if let path = ProcessInfo.processInfo.environment["TASKREMINDER_UI_OUTPUT"] {
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: path).appendingPathComponent("later-\(name).png"))
        }
        return size
    }

    func testEveryLaterStateFitsWithoutScrolling() async throws {
        let engine = ReminderSyncEngine.shared, previous = engine.allTasks
        defer { MiniProgressController.shared.closeAll(); engine.allTasks = previous; UserDefaults.standard.removePersistentDomain(forName: "SmartLaterLayoutTests") }
        let identity = UUID()
        func item(_ id: String, _ title: String, due: Date, minutes: Int = 45) -> TaskItem {
            TaskItem(id: id, title: title, dueDate: due, dueDateHasTime: true,
                     priorityAssessment: .init(importance: 0.8, urgency: 0.75), durationMinutes: minutes, progress: 0.3)
        }
        let report = item("l-report", "Finish lab report", due: at(23, day: 2))
        let tight = item("l-tight", "Submit project proposal and check that every required section is included", due: at(17), minutes: 90)
        let none = item("l-none", "Send signed form", due: at(15, 30), minutes: 30)
        var parent = item("l-parent", "ECON 400 review", due: at(23, day: 3))
        parent.hierarchy = .init(id: identity)
        let step = TaskItem(id: "l-step", title: "Practice elasticity questions", durationMinutes: 30,
                            hierarchy: .init(parentID: identity, parentTitle: "ECON 400 review"))
        engine.allTasks = [report, tight, none, parent, step]
        events = [event(at(15), at(16)), event(at(17, 15), at(18)), event(at(9, day: 2), at(10, 30, day: 2))]
        let planned = DailyPlanBlock(task: report, startDate: at(14, 30), durationMinutes: 30)
        let missed = DailyPlanBlock(task: report, startDate: at(13), durationMinutes: 45)

        for (width, scheme) in [(CGFloat(540), ColorScheme.light), (620, .dark)] {
            let suffix = "\(Int(width))"
            let states: [(String, AnyView)] = [
                ("regular", AnyView(popup(report, context()))),
                ("planned", AnyView(popup(report, context(planned), planned: planned))),
                ("missed", AnyView(popup(report, context(missed, missed: true)))),
                ("tight", AnyView(popup(tight, context()))),
                ("none", AnyView(popup(none, context()))),
                ("step", AnyView(popup(step, context()))),
                ("long-term", AnyView(popup(report, nil)))
            ]
            for (name, view) in states {
                let size = try await render(view, width: width, name: "\(name)-\(suffix)", scheme: scheme)
                XCTAssertEqual(size.width, width, accuracy: 1, name)
                // A squeezed footer wraps button text letter by letter and makes the popup taller.
                XCTAssertLessThanOrEqual(size.height, 402, name)
            }
            let sessions = MiniProgressController.shared
            XCTAssertTrue(sessions.show(title: "Submit project proposal and check that every required section is included",
                                        id: tight.id, progress: 0.3, estimatedMinutes: 90, type: .task))
            let plannedStep = DailyPlanBlock(task: step, startDate: at(14, 30), durationMinutes: 30)
            for (name, task, block) in [("planned-running", report, planned), ("step-running", step, plannedStep)] {
                let size = try await render(popup(task, context(block), planned: block), width: width,
                                            name: "\(name)-\(suffix)", scheme: scheme)
                XCTAssertEqual(size.width, width, accuracy: 1, name)
                XCTAssertLessThanOrEqual(size.height, 402, name)
            }
            sessions.closeAll()
            fails = true
            _ = try await render(popup(report, context()), width: width, name: "calendar-failed-\(suffix)", scheme: scheme)
            fails = false

            let request = later.request(for: report, moving: nil)
            let slots = later.suggestions(for: request, events: events).slots
            let options = LaterOptionsView(request: request, slots: Array(slots.dropFirst()),
                review: { [self] in later.review($0, for: request, events: events) }, now: now, onSelect: { _, _ in }, onRemind: { _ in nil })
            let optionsSize = try await render(options.padding(14), width: 340, name: "options-\(suffix)", scheme: scheme)
            XCTAssertLessThanOrEqual(optionsSize.height, 340)

            var saved = DailyPlanBlock(task: report, startDate: slots[0].start, durationMinutes: 45)
            saved.state = .pending
            let model = LaterConfirmationModel(change: LaterChange(request: request, original: nil, saved: saved), coordinator: later)
            let compact = try await render(LaterConfirmationView(model: model) {}, width: 350, name: "confirmation-\(suffix)", scheme: scheme)
            XCTAssertLessThanOrEqual(compact.height, 130)
            model.showsOptions = true
            let expanded = try await render(LaterConfirmationView(model: model) {}, width: 350, name: "change-\(suffix)", scheme: scheme)
            XCTAssertLessThanOrEqual(expanded.height, 400)
        }
    }

    func testButtonTextShowsTheExactTimeBeforeTheClick() {
        func text(_ start: Date, partial: Bool = false) -> String {
            LaterText.button(LaterSuggestions(slots: [DateInterval(start: start, duration: 2_700)], isPartial: partial), now: now)
        }
        let time = LaterText.time(at(16, 15)), morning = LaterText.time(at(8))
        XCTAssertEqual(text(at(16, 15)), "Later · \(time)")
        XCTAssertEqual(text(at(16, 15), partial: true), "Later · 45 min at \(time)")
        XCTAssertEqual(text(at(8, day: 2)), "Later · Tomorrow \(morning)")
        XCTAssertEqual(text(at(8, day: 2), partial: true), "Later · 45 min, Tomorrow \(morning)")
        XCTAssertEqual(LaterText.button(LaterSuggestions(), now: now), "Later…")
    }
}
