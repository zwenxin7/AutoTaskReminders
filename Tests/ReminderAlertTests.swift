import XCTest
import SwiftUI
@testable import TaskReminder

@MainActor
final class ReminderAlertTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }
    private func date(_ day: Int, hour: Int = 0, minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: minute))!
    }

    func testDeadlineEditsPreserveAllDayTimeAndReminderIntent() {
        let missing = TaskItem(id: "missing")
        XCTAssertNil(ReminderDeadlineRules.minutes(for: missing, calendar: calendar))
        XCTAssertNil(ReminderDeadlineRules.settingTime(nil, on: missing, calendar: calendar).dueDate)
        let allDay = TaskItem(id: "all-day", dueDate: date(24))
        let changedDay = ReminderDeadlineRules.settingDay(date(28), on: allDay, calendar: calendar)
        XCTAssertEqual(changedDay.dueDate, date(28))
        XCTAssertFalse(changedDay.dueDateHasTime)
        XCTAssertNil(changedDay.reminderMinutesPrior)
        var timed = ReminderDeadlineRules.settingTime(18 * 60, on: changedDay, calendar: calendar)
        XCTAssertEqual(timed.dueDate, date(28, hour: 18))
        XCTAssertTrue(timed.dueDateHasTime)
        XCTAssertEqual(timed.reminderMinutesPrior, DueDateEditorRules.defaultMinutesPrior)
        timed.reminderMinutesPrior = nil
        timed = ReminderDeadlineRules.settingTime(23 * 60 + 59, on: timed, calendar: calendar)
        XCTAssertNil(timed.reminderMinutesPrior, "An existing timed task may deliberately have no reminder lead time")
        timed = ReminderDeadlineRules.settingDay(date(30), on: timed, calendar: calendar)
        XCTAssertEqual(timed.dueDate, date(30, hour: 23, minute: 59))
        timed = ReminderDeadlineRules.settingTime(1440, on: timed, calendar: calendar)
        XCTAssertEqual(timed.dueDate, date(30), "Clock wrap must stay on the chosen deadline day")
        timed = ReminderDeadlineRules.settingTime(nil, on: timed, calendar: calendar)
        XCTAssertFalse(timed.dueDateHasTime)
        XCTAssertNil(timed.reminderMinutesPrior)
        let added = ReminderDeadlineRules.settingTime(18 * 60, on: missing, now: date(25), calendar: calendar)
        XCTAssertEqual(added.dueDate, date(25, hour: 18))
        XCTAssertEqual(ReminderDeadlineRules.status(for: allDay, now: date(24, hour: 23), calendar: calendar), "Due today")
    }

    func testPanelGrowsAndShrinksFromItsTopAndStaysOnScreen() {
        let screen = CGRect(x: 100, y: 60, width: 1280, height: 760)
        let original = CGRect(x: 300, y: 300, width: 620, height: 330)
        let grown = ReminderAlertSizing.frame(for: original, contentHeight: 440, in: screen)
        XCTAssertEqual(grown.maxY, original.maxY)
        XCTAssertEqual(grown.height, 440)
        let shrunk = ReminderAlertSizing.frame(for: grown, contentHeight: 310, in: screen)
        XCTAssertEqual(shrunk.maxY, grown.maxY)
        XCTAssertEqual(shrunk.height, 310)
        let bounded = ReminderAlertSizing.frame(for: original, contentHeight: 2000, in: screen)
        XCTAssertTrue(screen.contains(bounded))
        XCTAssertEqual(bounded.height, screen.height - 48)
        XCTAssertEqual(ReminderAlertSizing.width(in: screen), 620)
        XCTAssertEqual(ReminderAlertSizing.width(in: CGRect(x: 0, y: 0, width: 600, height: 800)), 552)
    }

    func testNativeReminderContentFitsAndDoesNotMutateDeadlinesOnRender() throws {
        let previous = ReminderSyncEngine.shared.allTasks
        defer { ReminderSyncEngine.shared.allTasks = previous }
        for width: CGFloat in [540, 620] {
            for hasTime in [false, true] {
                for populated in [false, true] {
                    let task = TaskItem(id: "native-layout", title: populated
                        ? "Complete ECON 400 practice test and explain each question that I answered incorrectly"
                        : "econ practice test", dueDate: date(24, hour: hasTime ? 18 : 0), dueDateHasTime: hasTime,
                        priority: .high, priorityAssessment: .init(importance: 0.8, urgency: 0.75),
                        timeSegments: populated ? [.init(timestamp: date(24), progress: 0.2,
                            note: String(repeating: "Reviewed questions and noted the next step. ", count: 15))] : [])
                    let model = AlertFixture(task: task)
                    let view = AlertFixtureView(model: model)
                    let size = try render(view, width: width, name: "reminder-\(Int(width))-\(hasTime)-\(populated)")
                    XCTAssertEqual(size.width, width, accuracy: 1)
                    XCTAssertLessThanOrEqual(size.height, populated ? 460 : 360)
                    XCTAssertGreaterThan(size.height, 220)
                    XCTAssertEqual(model.task, task, "Rendering, layout and hovering must not choose or change a deadline")
                }
            }
        }
    }

    func testMeasuredHeightTracksErrorsAndReturnsToCompactSize() async throws {
        let model = AlertFixture(task: TaskItem(id: "resize", title: "Short title"))
        var heights: [CGFloat] = []
        let host = NSHostingView(rootView: FittingReminderAlert(width: 620, onHeightChange: { heights.append($0) }) {
            AlertFixtureView(model: model)
        })
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 620, height: 330),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        defer { window.close() }
        func settle() async {
            for _ in 0..<8 { host.layoutSubtreeIfNeeded(); try? await Task.sleep(nanoseconds: 10_000_000) }
        }
        await settle()
        let initial = try XCTUnwrap(heights.last)
        model.message = String(repeating: "The plan changed. Replan or retry. ", count: 5)
        await settle()
        XCTAssertGreaterThan(try XCTUnwrap(heights.last), initial)
        model.message = nil
        await settle()
        XCTAssertEqual(try XCTUnwrap(heights.last), initial, accuracy: 1, "Errors must not leave reserved blank space")
    }

    func testStandaloneAndStepBranchesUseCompactNaturalHeight() throws {
        let sync = ReminderSyncEngine.shared
        let previous = sync.allTasks
        defer { sync.allTasks = previous }
        let identity = UUID()
        let parent = TaskItem(id: "layout-parent", title: "ECON 400 review", dueDate: date(30), priorityAssessment: .init(importance: 0.8, urgency: 0.75),
                              hierarchy: .init(id: identity))
        let step = TaskItem(id: "layout-step", title: "Practice elasticity questions", hierarchy: .init(parentID: identity))
        sync.allTasks = [parent, step]
        for width: CGFloat in [540, 620] {
            let block = DailyPlanBlock(task: step, startDate: date(25, hour: 15), durationMinutes: 30)
            let grouped = TaskAlertView(task: step, onStart: { _ in false }, onUpdate: { _ in false },
                onSnooze: { _, _ in false }, onComplete: { _ in false }, plannedBlock: block, onReplan: {})
            let size = try render(grouped, width: width, name: "reminder-step-\(Int(width))")
            XCTAssertLessThanOrEqual(size.height, 440)
            XCTAssertNil(sync.task(withID: step.id)?.dueDate)
            let standalone = TaskAlertView(task: TaskItem(id: "standalone", title: "econ practice test", dueDate: date(24, hour: 18), dueDateHasTime: true, priority: .high, priorityAssessment: .init(importance: 0.8, urgency: 0.75)),
                onStart: { _ in false }, onUpdate: { _ in false }, onSnooze: { _, _ in false }, onComplete: { _ in false }, onShuffle: { _ in nil })
            XCTAssertLessThanOrEqual(try render(standalone, width: width, name: "reminder-task-\(Int(width))").height, 360)
        }
    }

    private func render<V: View>(_ view: V, width: CGFloat, name: String) throws -> CGSize {
        let host = NSHostingView(rootView: view.frame(width: width).fixedSize(horizontal: false, vertical: true).preferredColorScheme(.dark))
        let size = host.fittingSize
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        host.frame = CGRect(origin: .zero, size: size); host.layoutSubtreeIfNeeded(); window.displayIfNeeded()
        defer { window.close() }
        func hasScrollView(_ view: NSView) -> Bool {
            view is NSScrollView || view.subviews.contains(where: hasScrollView)
        }
        XCTAssertFalse(hasScrollView(host), "The default reminder must not require a scrolling body")
        if let path = ProcessInfo.processInfo.environment["TASKREMINDER_UI_OUTPUT"] {
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
        }
        return size
    }
}

@MainActor
private final class AlertFixture: ObservableObject {
    @Published var task: TaskItem
    @Published var message: String?
    init(task: TaskItem) { self.task = task }
}

private struct AlertFixtureView: View {
    @ObservedObject var model: AlertFixture
    var body: some View {
        ReminderAlertContent(task: $model.task, message: model.message) {
            ReminderAlertActions {
                HStack { Button("Shuffle") {}; Button("Snooze") {}; Text("15 min") }
            } primary: {
                HStack {
                    Button("Save progress") {}.buttonStyle(ReminderAlertButtonStyle())
                    Button("Start") {}.buttonStyle(ReminderAlertButtonStyle(primary: true))
                }
            }
        }
    }
}
