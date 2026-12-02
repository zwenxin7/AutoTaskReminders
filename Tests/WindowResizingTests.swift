import XCTest
import SwiftUI
@testable import TaskReminder

@MainActor
final class WindowResizingTests: XCTestCase {
    private func settle() async { try? await Task.sleep(nanoseconds: 1_300_000_000) }

    private func elements(_ root: Any) -> [AnyObject] {
        let node = root as AnyObject
        return [node] + (node.accessibilityChildren?() ?? []).flatMap { elements($0) }
    }

    private func find(_ identifier: String, in window: NSWindow) throws -> AnyObject {
        try XCTUnwrap(elements(window).first { $0.accessibilityIdentifier?() == identifier }, identifier)
    }

    private func press(_ identifier: String, in window: NSWindow) async throws {
        XCTAssertTrue(try find(identifier, in: window).accessibilityPerformPress?() ?? false, identifier)
        await settle()
    }

    private func capture(_ window: NSWindow, _ name: String) throws {
        guard let output = ProcessInfo.processInfo.environment["TASKREMINDER_UI_OUTPUT"] else { return }
        let view = try XCTUnwrap(window.contentView)
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            .write(to: URL(fileURLWithPath: output).appendingPathComponent(name + ".png"))
    }

    /// Anything past the window's left or right edge is cut off.
    private func assertFits(_ window: NSWindow, _ context: String) {
        let bounds = window.frame
        for element in elements(window) where (element as? NSWindow) == nil {
            guard let frame = element.accessibilityFrame?(), frame.width > 1, frame.height > 1 else { continue }
            let name = element.accessibilityIdentifier?() ?? element.accessibilityLabel?() ?? ""
            XCTAssertTrue(frame.minX >= bounds.minX - 1 && frame.maxX <= bounds.maxX + 1,
                          "\(context): \(name) \(element.accessibilityLabel?() ?? "") is cut off at \(frame) in \(bounds)")
        }
    }

    private func visibleWindow(titled title: String) throws -> NSWindow {
        try XCTUnwrap(NSApp.windows.first { $0.title == title && $0.isVisible })
    }

    private func prepareAccessibility() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        for attribute in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: true), with: attribute)
        }
    }

    func testDashboardFitsItsWindowFromTheMinimumWidth() async throws {
        prepareAccessibility()
        let sync = ReminderSyncEngine.shared, health = AppHealthState.shared
        let tasks = sync.allTasks, storage = health.storage, reminders = health.reminders
        defer { ForegroundApplication.handBack() }
        defer { sync.allTasks = tasks; health.setStorage(storage); health.setReminders(reminders) }
        let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(86_400)
        sync.allTasks = (0..<6).map { index in
            TaskItem(id: "resize-\(index)", title: "Prepare the next statistics practice session and record questions \(index)",
                     dueDate: start.addingTimeInterval(18 * 3600), dueDateHasTime: true, progress: 0.25,
                     reminderListIdentifier: "resize-list-\(index % 3)", reminderListName: ["Study", "ClassWork This Week", "Projects"][index % 3])
        }
        health.setStorage(.ready(lastSuccess: Date())); health.setReminders(.ready(lastSuccess: Date()))

        let controller = DashboardWindowController.shared
        controller.showWindow(showHome: true)
        let window = try visibleWindow(titled: "TaskReminder")
        defer { window.close() }
        await settle()
        XCTAssertEqual(window.minSize, DashboardWindowLayout.minimumSize, "SwiftUI must not replace the window's minimum size.")

        for width: CGFloat in [DashboardWindowLayout.minimumSize.width, 818, 900, 1100, 1491] {
            window.setContentSize(NSSize(width: width, height: 900))
            for section in ["dashboard", "achievements", "settings"] {
                try await press("dashboard-navigation-\(section)", in: window)
                XCTAssertEqual(try XCTUnwrap(window.contentView?.subviews.first).frame.width, width)
                try capture(window, "resize-\(section)-\(Int(width))")
                assertFits(window, "\(section) at \(Int(width))")
            }
            // Focus and the priority map share a row when both have room.
            try await press("dashboard-navigation-dashboard", in: window)
            let focus = try XCTUnwrap(try find("dashboard-focus", in: window).accessibilityFrame?())
            let map = try XCTUnwrap(try find("dashboard-priority-map", in: window).accessibilityFrame?())
            let content = width - (DashboardWindowLayout.deadlineColumnWidth(in: width) + 1) - 2 * Spacing.lg
            if DashboardPairLayout.isSideBySide(width: content, spacing: Spacing.md) {
                XCTAssertEqual(focus.minY, map.minY, accuracy: 1, "\(width)")
                XCTAssertEqual(focus.height, map.height, accuracy: 1, "\(width)")
                XCTAssertEqual(map.minX - focus.maxX, Spacing.md, accuracy: 1, "\(width)")
            } else {
                XCTAssertEqual(focus.minX, map.minX, accuracy: 1, "\(width)")
                XCTAssertGreaterThan(focus.minY, map.maxY, "Focus must stay above the map at \(width).")
            }
        }

        // Open details on the board and in the Deadlines column at their narrowest.
        window.setContentSize(NSSize(width: DashboardWindowLayout.minimumSize.width, height: 1600))
        try await press("dashboard-navigation-dashboard", in: window)
        let details = elements(window).filter { $0.accessibilityIdentifier?() == "dashboard-task-details-resize-1" }
        XCTAssertEqual(details.count, 2)
        for button in details { XCTAssertTrue(button.accessibilityPerformPress?() ?? false) }
        await settle()
        XCTAssertEqual(elements(window).filter { $0.accessibilityIdentifier?() == "task-save-resize-1" }.count, 2)
        try capture(window, "resize-details-760")
        assertFits(window, "open task details")
    }

    func testClosingAndReopeningDeadlinesRestoresTheWindowWidth() async throws {
        let controller = DashboardWindowController.shared
        controller.showWindow()
        let window = try visibleWindow(titled: "TaskReminder")
        defer { controller.setDeadlineColumnVisible(true); window.close(); ForegroundApplication.handBack() }
        for width: CGFloat in [760, 900, 1200] {
            window.setFrame(NSRect(x: 0, y: 60, width: width, height: 700), display: true)
            controller.setDeadlineColumnVisible(false)
            XCTAssertGreaterThanOrEqual(window.frame.width, DashboardWindowLayout.minimumSize.width)
            controller.setDeadlineColumnVisible(true)
            XCTAssertEqual(window.frame.width, width)
        }
    }

    func testDeadlinesColumnNarrowsWithTheWindow() {
        XCTAssertEqual(DashboardWindowLayout.deadlineColumnWidth(in: 1491), 310)
        XCTAssertEqual(DashboardWindowLayout.deadlineColumnWidth(in: 1200), 288)
        XCTAssertEqual(DashboardWindowLayout.deadlineColumnWidth(in: 760), 260)
    }

    func testCalendarFitsItsWindowFromTheMinimumWidth() async throws {
        prepareAccessibility()
        let controller = WeeklyCalendarWindowController(navigation: CalendarNavigation(), usesLiveData: false)
        defer { controller.closeWindow(); ForegroundApplication.handBack() }
        for mode in CalendarDisplayMode.allCases {
            controller.showWindow(view: mode, showTasks: true)
            let window = try visibleWindow(titled: "TaskReminder Calendar")
            await settle()
            XCTAssertEqual(window.minSize, NSSize(width: 900, height: 620))
            window.setFrame(NSRect(x: 0, y: 60, width: 900, height: 620), display: true)
            await settle()
            XCTAssertEqual(window.frame.width, 900)
            try capture(window, "resize-calendar-\(mode.rawValue)")
            assertFits(window, "\(mode.rawValue) calendar")
        }
    }
}
