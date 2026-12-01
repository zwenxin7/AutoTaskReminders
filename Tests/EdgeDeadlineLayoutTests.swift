import XCTest
import SwiftUI
@testable import TaskReminder

@MainActor
final class EdgeDeadlineLayoutTests: XCTestCase {
    func testTodayCenteredListRendersLateFinishedDenseAndLongTitleRowsAtBothPanelWidths() throws {
        let state = EdgeDeadlinePresentation()
        state.isPresented = true
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: state.now)
        func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: start)! }
        func finished(_ id: String, _ title: String, _ offset: Int) -> TaskItem {
            var task = TaskItem(id: id, title: title, isCompleted: true)
            task.completedAt = day(offset).addingTimeInterval(60)
            return task
        }
        let longTitle = String(repeating: "Review the project and record next steps ", count: 5)
        var tasks = [TaskItem(id: "late-today", title: "Lab report", dueDate: day(-3), progress: 0.5),
                     TaskItem(id: "late-week", title: longTitle, dueDate: day(-12)),
                     TaskItem(id: "late-none", title: "Return library books", dueDate: day(-1))]
        tasks += (0..<3).map { index in
            TaskItem(id: "today-\(index)", title: ["Read course notes", "Check assignment", "Prepare group materials"][index],
                     dueDate: start.addingTimeInterval(Double(index + 9) * 3600), dueDateHasTime: true,
                     progress: Double(index) / 2)
        }
        tasks += (0..<5).map { TaskItem(id: "dense-\($0)", title: "Weekly exercise \($0 + 1)", dueDate: day(2)) }
        tasks.append(TaskItem(id: "long-title", title: longTitle, dueDate: day(1), progress: 0.3))
        let completed = [finished("done-1", "Book dentist", 0), finished("done-2", longTitle, 0),
                         finished("done-3", "Email advisor", -2), finished("done-4", "Problem set 6", -2),
                         finished("done-5", "Read chapter 4", -3)]
        func session(_ start: Date) -> EdgeSession { EdgeSession(start: start, end: start.addingTimeInterval(1800), blockID: "block") }
        let sessions = ["late-today": session(start.addingTimeInterval(16.25 * 3600)), "late-week": session(day(2)),
                        "today-1": session(start.addingTimeInterval(18 * 3600)), "long-title": session(day(1))]
        let days = EdgeDeadlineRules.days(tasks: tasks, completed: completed,
                                           todayPicks: ["late-today", "late-week", "late-none"], now: state.now)
        XCTAssertEqual(days[3].rowCount, 8)
        XCTAssertEqual(days[1].completed.count, 2)
        XCTAssertTrue(days[2].completed.isEmpty)
        let viewport: CGFloat = 896
        for width: CGFloat in [248, 320] {
            for scheme in [ColorScheme.light, .dark] {
                let view = EdgeDeadlineDaysView(days: days, presentation: state, colors: [:], sessions: sessions, onStart: { _ in })
                    .frame(width: width, height: viewport)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .preferredColorScheme(scheme)
                let host = NSHostingView(rootView: view)
                let size = host.fittingSize
                XCTAssertEqual(size.width, width, accuracy: 1)
                XCTAssertEqual(size.height, viewport, accuracy: 1)
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = host
                host.frame = NSRect(origin: .zero, size: size)
                host.layoutSubtreeIfNeeded(); window.displayIfNeeded()
                defer { window.close() }
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                let scroll = try XCTUnwrap(scrollView(in: host))
                XCTAssertEqual(scroll.contentView.bounds.minY, 0, accuracy: 1, "Today is already centered when the first seven days fit")
                let layout = EdgeDeadlineLayout.overview(viewportHeight: viewport, unfinishedToday: 6, finishedToday: 2)
                XCTAssertEqual(try XCTUnwrap(scroll.documentView).frame.height, viewport + 3 * layout.dayHeight, accuracy: 1,
                               "Days four to six must be reachable by scrolling down")
                if let output = ProcessInfo.processInfo.environment["TASKREMINDER_UI_OUTPUT"] {
                    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    try data.write(to: URL(fileURLWithPath: output).appendingPathComponent("edge-calendar-\(Int(width))-\(scheme == .dark ? "dark" : "light").png"))
                    if width == 248 {
                        let handle = NSHostingView(rootView: EdgeDeadlineHandleView(onOpen: {})
                            .preferredColorScheme(scheme))
                        let handleWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 22, height: 88),
                            styleMask: [.borderless], backing: .buffered, defer: false)
                        handleWindow.isReleasedWhenClosed = false
                        handleWindow.contentView = handle
                        handle.frame = NSRect(x: 0, y: 0, width: 22, height: 88)
                        handle.layoutSubtreeIfNeeded(); handleWindow.displayIfNeeded()
                        defer { handleWindow.close() }
                        let image = try XCTUnwrap(handle.bitmapImageRepForCachingDisplay(in: handle.bounds))
                        handle.cacheDisplay(in: handle.bounds, to: image)
                        let png = try XCTUnwrap(image.representation(using: .png, properties: [:]))
                        try png.write(to: URL(fileURLWithPath: output).appendingPathComponent("edge-handle-\(scheme == .dark ? "dark" : "light").png"))
                    }
                }
            }
        }
    }

    private func scrollView(in view: NSView) -> NSScrollView? {
        (view as? NSScrollView) ?? view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
    }

    func testShortPanelsOpenOnTodayAndOverflowingTodayOpensAtItsFirstTask() throws {
        let state = EdgeDeadlinePresentation()
        state.isPresented = true
        for count in [2, 20] {
            let tasks = (0..<count).map { TaskItem(id: "\($0)", title: "Task", dueDate: state.now) }
            let days = EdgeDeadlineRules.days(tasks: tasks, now: state.now)
            let host = NSHostingView(rootView: EdgeDeadlineDaysView(days: days, presentation: state, colors: [:], onStart: { _ in })
                .frame(width: 248, height: 300))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 248, height: 300),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }
            host.layoutSubtreeIfNeeded(); window.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let offset = try XCTUnwrap(scrollView(in: host)).contentView.bounds.minY
            // Three 85 pt past days sit above Today. A short Today is centered in the 300 pt panel.
            XCTAssertEqual(offset, count == 2 ? 255 - (300 - 85) / 2 : 255, accuracy: 2)
        }
    }
}
