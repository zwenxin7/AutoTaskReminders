import XCTest
import SwiftUI
@testable import TaskReminder

@MainActor
final class WorkspaceAppearanceTests: XCTestCase {
    private func settle() async {
        try? await Task.sleep(nanoseconds: 250_000_000)
    }

    private func elements(_ root: Any) -> [AnyObject] {
        let node = root as AnyObject
        return [node] + (node.accessibilityChildren?() ?? []).flatMap { elements($0) }
    }

    private func find(_ identifier: String, in window: NSWindow) throws -> AnyObject {
        try XCTUnwrap(elements(window).first { $0.accessibilityIdentifier?() == identifier }, identifier)
    }

    private func host<V: View>(_ view: V, size: CGSize, scheme: ColorScheme) async -> NSWindow {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        for attribute in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: true), with: attribute)
        }
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: 50, y: 50), size: size),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view.preferredColorScheme(scheme))
        host.sizingOptions = []
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        window.makeKeyAndOrderFront(nil)
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        return window
    }

    private func capture(_ window: NSWindow, name: String) async throws {
        guard let output = ProcessInfo.processInfo.environment["TASKREMINDER_UI_OUTPUT"] else { return }
        // Capture settled surfaces rather than the existing staggered entrance.
        try? await Task.sleep(nanoseconds: 1_100_000_000)
        let view = try XCTUnwrap(window.contentView)
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: output).appendingPathComponent(name + ".png"))
    }

    private func fixtureTasks() -> [TaskItem] {
        let start = Calendar.current.startOfDay(for: Date())
        return [
            TaskItem(id: "style-read", title: "Read course notes and prepare discussion questions", dueDate: start.addingTimeInterval(18 * 3600), dueDateHasTime: true, progress: 0.5,
                     reminderListIdentifier: "style-study", reminderListName: "Study"),
            TaskItem(id: "style-project", title: "Review the project outline", dueDate: start.addingTimeInterval(20 * 3600), dueDateHasTime: true, progress: 0.25,
                     reminderListIdentifier: "style-projects", reminderListName: "Projects"),
            TaskItem(id: "style-long", title: "Prepare the next statistics practice session and record questions for office hours", dueDate: start.addingTimeInterval(86400),
                     reminderListIdentifier: "style-study", reminderListName: "Study")
        ]
    }

    func testDashboardDetailsAndNavigationRemainReachableInBothAppearances() async throws {
        let sync = ReminderSyncEngine.shared, health = AppHealthState.shared
        let tasks = sync.allTasks, storage = health.storage, reminders = health.reminders
        defer { sync.allTasks = tasks; health.setStorage(storage); health.setReminders(reminders) }
        sync.allTasks = fixtureTasks()
        health.setStorage(.ready(lastSuccess: Date())); health.setReminders(.ready(lastSuccess: Date()))
        for scheme in [ColorScheme.light, .dark] {
            let window = await host(DashboardView(), size: CGSize(width: 1491, height: 760), scheme: scheme)
            defer { window.close() }
            let suffix = scheme == .dark ? "dark" : "light"
            try await capture(window, name: "dashboard-" + suffix)
            let detail = try find("dashboard-task-details-style-read", in: window)
            XCTAssertTrue(detail.accessibilityPerformPress?() ?? false)
            await settle()
            _ = try find("task-add-steps-style-read", in: window)
            try await capture(window, name: "dashboard-details-" + suffix)
            let settings = try find("dashboard-navigation-settings", in: window)
            XCTAssertTrue(settings.accessibilityPerformPress?() ?? false)
            await settle()
            try await capture(window, name: "dashboard-settings-" + suffix)
            let achievements = try find("dashboard-navigation-achievements", in: window)
            XCTAssertTrue(achievements.accessibilityPerformPress?() ?? false)
            await settle()
            try await capture(window, name: "dashboard-achievements-" + suffix)
            let main = try find("dashboard-navigation-dashboard", in: window)
            XCTAssertTrue(main.accessibilityPerformPress?() ?? false)
            await settle()
            _ = try find("dashboard-task-details-style-read", in: window)
        }
    }

    func testSmallTodoNativeControlsStillAddCompleteAndDelete() async throws {
        let stack = CoreDataStack(configuration: .inMemory())
        try await stack.prepare()
        let store = QuickTodoStore(coreDataStack: stack, calendarMode: .legacy,
            calendarUpsert: { _, _ in "fixture" }, calendarDelete: { _, _ in },
            completionRecorder: { _, _, _ in }, operationRecorded: {}, reminderOperationRecorded: {})
        _ = store.add(title: "Send the reading notes")
        _ = store.add(title: "Bring the notebook to class")
        for scheme in [ColorScheme.light, .dark] {
            let window = await host(QuickTodoListView(store: store, onClose: {}), size: CGSize(width: 440, height: 390), scheme: scheme)
            defer { window.close() }
            _ = try find(TextInputIdentifier.quickTodoAdd.rawValue, in: window)
            func fields(_ view: NSView) -> [NSTextField] {
                (view as? NSTextField).map { [$0] } ?? [] + view.subviews.flatMap(fields)
            }
            let native = try XCTUnwrap(fields(try XCTUnwrap(window.contentView)).first { $0.placeholderString == "Add a quick task..." })
            XCTAssertTrue(window.makeFirstResponder(native))
            let editor = try XCTUnwrap(native.currentEditor())
            editor.selectAll(nil)
            editor.insertText("Check office hours")
            window.makeFirstResponder(nil)
            await settle()
            let add = try XCTUnwrap(elements(window).first { $0.accessibilityLabel?() == "Add Small To-Do" })
            XCTAssertTrue(add.accessibilityPerformPress?() ?? false)
            await settle()
            XCTAssertTrue(store.items.contains { $0.title == "Check office hours" })
            try await capture(window, name: "small-todos-" + (scheme == .dark ? "dark" : "light"))
            let complete = try XCTUnwrap(elements(window).first { $0.accessibilityLabel?() == "Mark Check office hours as done" })
            XCTAssertTrue(complete.accessibilityPerformPress?() ?? false)
            await settle()
            XCTAssertTrue(store.completedTodayItems.contains { $0.title == "Check office hours" })
            let delete = try XCTUnwrap(elements(window).first { $0.accessibilityLabel?() == "Delete Check office hours" })
            XCTAssertTrue(delete.accessibilityPerformPress?() ?? false)
            await settle()
            XCTAssertFalse(store.items.contains { $0.title == "Check office hours" })
        }
    }

    func testCalendarDayAndWeekRetainTaskSchedulingControls() async throws {
        let sync = ReminderSyncEngine.shared, health = AppHealthState.shared
        let tasks = sync.allTasks, storage = health.storage, reminders = health.reminders
        defer { sync.allTasks = tasks; health.setStorage(storage); health.setReminders(reminders) }
        sync.allTasks = fixtureTasks()
        health.setStorage(.ready(lastSuccess: Date())); health.setReminders(.ready(lastSuccess: Date()))
        let suite = "WorkspaceAppearance.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = DailyPlanManager(defaults: defaults)
        let date = Calendar.current.startOfDay(for: Calendar.current.date(byAdding: .day, value: 1, to: Date())!)
        let block = DailyPlanBlock(task: sync.allTasks[0], startDate: date.addingTimeInterval(10 * 3600), durationMinutes: 60)
        XCTAssertNil(manager.saveCalendarPlan([block], on: date, tasks: sync.allTasks))
        for mode in [CalendarDisplayMode.day, .week] {
            for scheme in [ColorScheme.light, .dark] {
                let navigation = CalendarNavigation(date: date, mode: mode)
                navigation.showsTasks = true
                let window = await host(WeeklyCalendarView(navigation: navigation, usesLiveData: false, dailyPlan: manager),
                                        size: CGSize(width: 1320, height: 820), scheme: scheme)
                defer { window.close() }
                _ = try find("calendar-schedule-style-read", in: window)
                let name = "calendar-" + mode.rawValue.lowercased() + "-" + (scheme == .dark ? "dark" : "light")
                try await capture(window, name: name)
                let button = try find("calendar-schedule-style-project", in: window)
                XCTAssertTrue(button.accessibilityPerformPress?() ?? false)
                await settle()
                XCTAssertNotNil(window.attachedSheet, "The existing precise planning editor must remain reachable")
                window.attachedSheet?.close()
            }
        }
    }
}
