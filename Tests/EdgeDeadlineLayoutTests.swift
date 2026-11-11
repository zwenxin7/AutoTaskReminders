import XCTest
import SwiftUI
@testable import TaskReminder

@MainActor
final class EdgeDeadlineLayoutTests: XCTestCase {
    func testNativeCalendarRendersDenseEmptyAndLongTitleDaysAtBothPanelWidths() throws {
        let state = EdgeDeadlinePresentation()
        state.isPresented = true
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: state.now)
        var tasks = (0..<12).map { index in
            TaskItem(id: "layout-\(index)", title: ["Read course notes", "Check assignment", "Prepare group materials"][index % 3],
                     dueDate: start.addingTimeInterval(Double(index + 1) * 3600), dueDateHasTime: true,
                     progress: Double(index % 3) / 2)
        }
        tasks.append(TaskItem(id: "long-title", title: String(repeating: "Review the project and record next steps ", count: 5),
                              dueDate: calendar.date(byAdding: .day, value: 1, to: start), progress: 0.3))
        let days = EdgeDeadlineRules.days(tasks: tasks, now: state.now)
        XCTAssertEqual(days[0].tasks.count, 12)
        XCTAssertTrue(days[2].tasks.isEmpty)
        for width: CGFloat in [248, 320] {
            for scheme in [ColorScheme.light, .dark] {
                let view = VStack(spacing: 0) {
                    ForEach(days) { day in
                        EdgeDeadlineDayView(day: day, presentation: state, viewportHeight: 637, colors: [:], onStart: { _ in })
                    }
                }
                .frame(width: width)
                .background(Color(nsColor: .windowBackgroundColor))
                .preferredColorScheme(scheme)
                .fixedSize(horizontal: false, vertical: true)
                let host = NSHostingView(rootView: view)
                let size = host.fittingSize
                XCTAssertEqual(size.width, width, accuracy: 1)
                XCTAssertEqual(size.height, 637, accuracy: 1, "Dense and empty days must retain the same overview height")
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = host
                host.frame = NSRect(origin: .zero, size: size)
                host.layoutSubtreeIfNeeded(); window.displayIfNeeded()
                defer { window.close() }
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
}
