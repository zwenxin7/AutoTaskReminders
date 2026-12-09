import XCTest
import CoreData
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

    /// Finds a task's details button on Dashboard's main board once its entrance animation finishes.
    /// The Deadlines column stays open on every screen and can show the same task, so its rows don't count.
    private func boardDetails(_ taskID: String, in window: NSWindow) async throws -> AnyObject {
        func search(_ root: Any) -> AnyObject? {
            let node = root as AnyObject
            let identifier = node.accessibilityIdentifier?() ?? ""
            if identifier == "dashboard-task-details-\(taskID)" { return node }
            if identifier.hasPrefix("deadline-task-") { return nil }
            return (node.accessibilityChildren?() ?? []).lazy.compactMap { search($0) }.first
        }
        let deadline = Date().addingTimeInterval(3)
        while search(window) == nil, Date() < deadline { await settle() }
        return try XCTUnwrap(search(window), "Dashboard must show \(taskID) outside the Deadlines column")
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
        // Today's deadlines would pass during the day and move into the collapsed Overdue section.
        let start = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))!
        return [
            TaskItem(id: "style-read", title: "Read course notes and prepare discussion questions", dueDate: start.addingTimeInterval(18 * 3600), dueDateHasTime: true, progress: 0.5,
                     reminderListIdentifier: "style-study", reminderListName: "Study"),
            TaskItem(id: "style-project", title: "Review the project outline", dueDate: start.addingTimeInterval(20 * 3600), dueDateHasTime: true, progress: 0.25,
                     reminderListIdentifier: "style-projects", reminderListName: "Projects"),
            TaskItem(id: "style-long", title: "Prepare the next statistics practice session and record questions for office hours", dueDate: start,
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
            let detail = try await boardDetails("style-read", in: window)
            XCTAssertTrue(detail.accessibilityPerformPress?() ?? false)
            await settle()
            _ = try find("task-add-steps-style-read", in: window)
            try await capture(window, name: "dashboard-details-" + suffix)
            let settings = try find("dashboard-navigation-settings", in: window)
            XCTAssertTrue(settings.accessibilityPerformPress?() ?? false)
            await settle()
            try await capture(window, name: "dashboard-settings-" + suffix)
            let achievements = try find("dashboard-navigation-data", in: window)
            XCTAssertTrue(achievements.accessibilityPerformPress?() ?? false)
            await settle()
            try await capture(window, name: "dashboard-data-" + suffix)
            let main = try find("dashboard-navigation-dashboard", in: window)
            XCTAssertTrue(main.accessibilityPerformPress?() ?? false)
            await settle()
            _ = try await boardDetails("style-read", in: window)
        }
    }

    func testDashboardAndAchievementsShowFocusTotalsAndSwitchHistoryIntervals() async throws {
        let health = AppHealthState.shared
        let storage = health.storage
        let reminders = health.reminders
        defer { health.setStorage(storage); health.setReminders(reminders) }
        health.setStorage(.ready(lastSuccess: Date()))
        health.setReminders(.ready(lastSuccess: Date()))

        let stack = CoreDataStack.shared
        try await stack.prepare()
        let context = stack.viewContext
        let now = Date()
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: now)
        let weekStart = LongTermPlanningRules.mondayStart(for: now, calendar: calendar)
        let existing = AchievementMetrics.make(
            events: BehaviorAnalyticsStore.shared.fetchAllEvents(), completedLongTermTasks: 0, now: now
        )
        let fixtures: [(Date, TimeInterval)] = [
            (dayStart, 4_500), (dayStart.addingTimeInterval(-1), 1_800),
            (weekStart.addingTimeInterval(-1), 2_700)
        ]
        let records = fixtures.map { date, seconds in
            let object = NSEntityDescription.insertNewObject(forEntityName: "BehaviorEventEntity", into: context)
            object.setValue(UUID(), forKey: "id")
            object.setValue("progress", forKey: "typeRaw")
            object.setValue(date, forKey: "occurredAt")
            object.setValue("focus-ui-test", forKey: "itemID")
            object.setValue("task", forKey: "itemKindRaw")
            object.setValue("Read course notes", forKey: "title")
            object.setValue("app", forKey: "sourceRaw")
            object.setValue(seconds, forKey: "activeSeconds")
            object.setValue("Study", forKey: "reminderListName")
            return object
        }
        defer {
            records.forEach(context.delete)
            try? context.save()
            AchievementStore.shared.refreshMetrics()
        }
        try context.save()

        let window = await host(DashboardView(), size: CGSize(width: 1291, height: 760), scheme: .light)
        defer { window.close() }

        func element(labeled label: String) throws -> AnyObject {
            try XCTUnwrap(elements(window).first { $0.accessibilityLabel?() == label }, label)
        }

        let todayLabel = "Focus today, " + ListFocusReport.duration(existing.todayFocusSeconds + 4_500)
        let currentWeekSeconds = fixtures.filter { $0.0 >= weekStart }.reduce(existing.weekFocusSeconds) { $0 + $1.1 }
        let weekLabel = "Focus this week, " + ListFocusReport.duration(currentWeekSeconds)
        let totalLabel = "Total focus, " + ListFocusReport.duration(existing.focusedSeconds + 9_000)
        let today = try element(labeled: todayLabel)
        let week = try element(labeled: weekLabel)
        XCTAssertLessThan(try XCTUnwrap(today.accessibilityFrame?()).minX,
                          try XCTUnwrap(week.accessibilityFrame?()).minX)
        XCTAssertFalse(elements(window).contains { $0.accessibilityLabel?() == totalLabel })

        let achievements = try find("dashboard-navigation-data", in: window)
        XCTAssertTrue(achievements.accessibilityPerformPress?() ?? false)
        await settle()
        _ = try element(labeled: todayLabel)
        _ = try element(labeled: weekLabel)
        _ = try element(labeled: totalLabel)
        _ = try element(labeled: "Daily recorded focus by List, in hours")
        _ = try find("achievement-focus-history-interval", in: window)

        let weeks = try element(labeled: "Weeks")
        _ = weeks.accessibilityPerformPress?()
        await settle()
        _ = try element(labeled: "Weekly recorded focus by List, in hours")
        try await capture(window, name: "achievement-focus-weekly")

        let days = try element(labeled: "Days")
        _ = days.accessibilityPerformPress?()
        await settle()
        _ = try element(labeled: "Daily recorded focus by List, in hours")
    }

    func testFocusChartShowsAveragesUntilABarIsSelectedAndReachesEarlierPeriods() async throws {
        let stack = CoreDataStack.shared
        try await stack.prepare()
        let context = stack.viewContext
        let defaults = UserDefaults.standard, colorKey = "appleReminderListColors"
        let savedColors = defaults.object(forKey: colorKey), savedLists = Array(ListThemeStore.shared.lists.values)
        XCTAssertTrue(BehaviorAnalyticsStore.shared.fetchAllEvents().allSatisfy { $0.recordedFocusSeconds == nil },
                      "This check needs an empty focus history.")
        ListThemeStore.shared.receive([("focus-class", "ClassWork This Week", "#FF3B3F"), ("focus-app", "TaskReminders", "#AD8263"),
                                       ("focus-school", "School", "#007AFF")].map {
            ReminderListSnapshot(calendarIdentifier: $0.0, title: $0.1, colorHex: $0.2)
        })
        let today = Calendar.current.startOfDay(for: Date())
        func add(_ daysAgo: Int, _ minutes: Double, _ list: String, _ name: String) throws {
            let object = NSEntityDescription.insertNewObject(forEntityName: "BehaviorEventEntity", into: context)
            let day = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -daysAgo, to: today))
            let values: [String: Any] = [
                // Different lists at different hours, so their timers never overlap.
                "id": UUID(), "typeRaw": "progress",
                "occurredAt": day.addingTimeInterval(Double(["focus-app": 15, "focus-school": 18][list] ?? 12) * 3600),
                "itemID": list + "-task", "itemKindRaw": "task", "title": name + " task", "sourceRaw": "app",
                "activeSeconds": minutes * 60, "reminderListIdentifier": list, "reminderListName": name
            ]
            object.setValuesForKeys(values)
            records.append(object)
        }
        var records: [NSManagedObject] = []
        defer {
            records.forEach(context.delete)
            try? context.save()
            ListThemeStore.shared.receive(savedLists)
            defaults.set(savedColors, forKey: colorKey)
        }
        try add(7, 100, "focus-class", "ClassWork This Week")
        try add(7, 8.5, "focus-app", "TaskReminders")
        try add(6, 134.9, "focus-class", "ClassWork This Week")
        try add(6, 13.6, "focus-app", "TaskReminders")
        try add(5, 0.3, "focus-school", "School")
        try add(1, 65.2, "focus-app", "TaskReminders")
        try add(1, 50.4, "focus-school", "School")
        for (daysAgo, minutes) in [(8, 115.0), (10, 95), (11, 131), (13, 110), (14, 125), (30, 140), (31, 90)] {
            try add(daysAgo, minutes, "focus-class", "ClassWork This Week")
        }
        try context.save()

        for scheme in [ColorScheme.light, .dark] {
            let suffix = scheme == .dark ? "dark" : "light"
            let window = await host(ScrollView { ListFocusReviewView().padding(20) }.background(Color(nsColor: .windowBackgroundColor)),
                                    size: CGSize(width: 690, height: 470), scheme: scheme)
            defer { window.close() }
            func text(_ identifier: String) throws -> String {
                try XCTUnwrap(try find(identifier, in: window).accessibilityLabel?(), identifier)
            }
            func press(_ identifier: String) async throws {
                XCTAssertTrue(try find(identifier, in: window).accessibilityPerformPress?() ?? false, identifier)
                await settle()
            }
            func pressLabel(_ label: String) async throws {
                let button = try XCTUnwrap(elements(window).first { $0.accessibilityLabel?() == label }, label)
                XCTAssertTrue(button.accessibilityPerformPress?() ?? false, label)
                await settle()
            }
            func has(_ prefix: String) -> Bool {
                elements(window).contains { ($0.accessibilityLabel?() ?? "").hasPrefix(prefix) }
            }
            func barFrame() throws -> CGRect {
                try XCTUnwrap(try find("achievement-focus-period-1", in: window).accessibilityFrame?())
            }

            XCTAssertTrue(try text("achievement-focus-summary").contains("2h 4m"))
            XCTAssertTrue(try text("achievement-focus-summary").contains("3 days with focus"))
            XCTAssertTrue(has("Up 8 percent from previous 7 days"))
            XCTAssertTrue(try text("achievement-focus-period-2").contains("Less than 1 minute · Not in average"))
            XCTAssertTrue(try text("achievement-focus-period-3").contains("0m focus, Not in average"))
            try await capture(window, name: "focus-average-days-" + suffix)

            // Highlight a type that isn't in the next bar. The highlight clears so it can't get stuck.
            let frame = try barFrame()
            try await pressLabel("School, 51m, 14 percent of all focus")
            try await press("achievement-focus-period-1")
            XCTAssertTrue(try text("achievement-focus-summary").contains("2h 29m"))
            XCTAssertFalse(has("School, "))
            XCTAssertTrue(elements(window).contains { ($0.accessibilityLabel?() ?? "").hasSuffix("2h 29m, 2 tasks") })
            XCTAssertEqual(try barFrame(), frame, "Selecting a bar must not move the chart.")
            try await capture(window, name: "focus-average-selected-" + suffix)

            // Escape works after a mouse click, without keyboard focus on the chart.
            let escape = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
            XCTAssertTrue(window.performKeyEquivalent(with: escape))
            await settle()
            XCTAssertTrue(try text("achievement-focus-summary").contains("2h 4m"))
            try await press("achievement-focus-period-1")
            try await press("achievement-focus-period-1")
            XCTAssertTrue(try text("achievement-focus-summary").contains("2h 4m"), "Clicking the bar again returns to the average.")

            try await pressLabel("Previous 7 days")
            XCTAssertTrue(try text("achievement-focus-summary").contains("5 days with focus"))
            try await pressLabel("Previous 7 days")
            XCTAssertTrue(try text("achievement-focus-summary").contains("No focus"))
            try await capture(window, name: "focus-average-empty-" + suffix)

            let weeks = try XCTUnwrap(elements(window).first { $0.accessibilityLabel?() == "Weeks" })
            _ = weeks.accessibilityPerformPress?()
            await settle()
            XCTAssertTrue(try text("achievement-focus-summary").contains("Weekly average"), "Weeks opens on the latest weeks.")
            XCTAssertTrue(has("Weekly recorded focus by List, in hours"))
            try await capture(window, name: "focus-average-weeks-" + suffix)
        }

        // Hovering shows a bar's details and highlights it without selecting it.
        let hoverWindow = await host(ListFocusReviewView().padding(20).frame(maxHeight: .infinity, alignment: .top)
                                        .background(Color(nsColor: .windowBackgroundColor)),
                                     size: CGSize(width: 690, height: 470), scheme: .dark)
        defer { hoverWindow.close() }
        let hoverView = try XCTUnwrap(hoverWindow.contentView)
        // SwiftUI ignores movement until the pointer enters, so send the same sequence AppKit does.
        // Otherwise the result depends on where the real pointer is.
        func cross(_ type: NSEvent.EventType, _ point: NSPoint) throws {
            let areas = hoverView.trackingAreas.filter {
                ($0.owner as? NSView) === hoverView && $0.options.contains(.mouseEnteredAndExited)
            }
            XCTAssertFalse(areas.isEmpty)
            for area in areas {
                let event = try XCTUnwrap(NSEvent.enterExitEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: hoverWindow.windowNumber, context: nil, eventNumber: 0,
                    trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()), userData: nil))
                if type == .mouseEntered { hoverView.mouseEntered(with: event) } else { hoverView.mouseExited(with: event) }
            }
        }
        func leave() async throws {
            try cross(.mouseExited, NSPoint(x: -20, y: -20))
            await settle()
        }
        func hover(_ index: Int) async throws {
            let frame = try XCTUnwrap(try find("achievement-focus-period-\(index)", in: hoverWindow).accessibilityFrame?())
            let point = hoverWindow.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: hoverWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
            try cross(.mouseEntered, point)
            hoverView.mouseMoved(with: event)
            await settle()
        }
        func pixels() throws -> Data {
            let bitmap = try XCTUnwrap(hoverView.bitmapImageRepForCachingDisplay(in: hoverView.bounds))
            hoverView.cacheDisplay(in: hoverView.bounds, to: bitmap)
            return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        }
        try await leave()
        let before = try pixels()
        for index in [1, 2, 6] {
            try await hover(index)
            XCTAssertNotEqual(try pixels(), before, "Bar \(index) must show its details.")
            XCTAssertTrue(try XCTUnwrap(try find("achievement-focus-summary", in: hoverWindow).accessibilityLabel?()).contains("2h 4m"))
            try await capture(hoverWindow, name: "focus-average-hover-\(index)")
            try await leave()
            XCTAssertEqual(try pixels(), before, "Leaving bar \(index) must hide its details.")
        }

        for (width, interval) in [(440, "Days"), (440, "Weeks"), (580, "Weeks"), (600, "Weeks"), (640, "Weeks"), (690, "Weeks")] as [(CGFloat, String)] {
            let window = await host(ScrollView { ListFocusReviewView().padding(20) }.background(Color(nsColor: .windowBackgroundColor)),
                                    size: CGSize(width: width, height: 720), scheme: .dark)
            defer { window.close() }
            if interval == "Weeks" {
                let weeks = try XCTUnwrap(elements(window).first { $0.accessibilityLabel?() == "Weeks" })
                _ = weeks.accessibilityPerformPress?()
                await settle()
            }
            let chart = try XCTUnwrap(elements(window).first { ($0.accessibilityLabel?() ?? "").contains("recorded focus by List") })
            let type = try XCTUnwrap(elements(window).first { ($0.accessibilityLabel?() ?? "").hasPrefix("ClassWork This Week, ") })
            let chartFrame = try XCTUnwrap(chart.accessibilityFrame?()), typeFrame = try XCTUnwrap(type.accessibilityFrame?())
            XCTAssertGreaterThanOrEqual(chartFrame.minX, window.frame.minX + 37, "\(interval) at \(width)")
            XCTAssertLessThanOrEqual(max(chartFrame.maxX, typeFrame.maxX), window.frame.maxX - 37, "\(interval) at \(width)")
            try await capture(window, name: "focus-average-\(interval.lowercased())-\(Int(width))")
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
        let basket = SmallTodoBasketController()
        basket.store = store
        basket.didClose = {}
        basket.reduceMotion = { true }
        basket.open()
        basket.panel?.orderOut(nil)
        defer { basket.close() }
        await settle()
        for scheme in [ColorScheme.light, .dark] {
            let window = await host(SmallTodoBasketView(controller: basket, store: store), size: CGSize(width: 380, height: 360), scheme: scheme)
            defer { window.close() }
            _ = try find(TextInputIdentifier.quickTodoAdd.rawValue, in: window)
            func fields(_ view: NSView) -> [NSTextField] {
                (view as? NSTextField).map { [$0] } ?? [] + view.subviews.flatMap(fields)
            }
            let native = try XCTUnwrap(fields(try XCTUnwrap(window.contentView)).first { $0.placeholderString == "Add a small to-do" })
            XCTAssertTrue(window.makeFirstResponder(native))
            let editor = try XCTUnwrap(native.currentEditor())
            editor.selectAll(nil)
            editor.insertText("Check office hours")
            // Return adds, and the field stays ready for the next one.
            editor.insertNewline(nil)
            await settle()
            XCTAssertTrue(store.items.contains { $0.title == "Check office hours" })
            try await capture(window, name: "small-todos-" + (scheme == .dark ? "dark" : "light"))
            let complete = try XCTUnwrap(elements(window).first { $0.accessibilityLabel?() == "Mark Check office hours as done" })
            XCTAssertTrue(complete.accessibilityPerformPress?() ?? false)
            await settle()
            XCTAssertTrue(store.completedTodayItems.contains { $0.title == "Check office hours" })
            // Finished to-dos wait in Done today, folded under the list.
            let done = try XCTUnwrap(elements(window).first { ($0.accessibilityLabel?() ?? "").hasPrefix("Done today") })
            XCTAssertTrue(done.accessibilityPerformPress?() ?? false)
            await settle()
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

    func testFocusDayFoldReadsTimesUnfoldsAndFillsTheSpaceBesideTheChart() async throws {
        let stack = CoreDataStack.shared
        try await stack.prepare()
        let context = stack.viewContext
        let defaults = UserDefaults.standard, colorKey = "appleReminderListColors"
        let savedColors = defaults.object(forKey: colorKey), savedLists = Array(ListThemeStore.shared.lists.values)
        XCTAssertTrue(BehaviorAnalyticsStore.shared.fetchAllEvents().allSatisfy { $0.recordedFocusSeconds == nil },
                      "This check needs an empty focus history.")
        ListThemeStore.shared.receive([("fold-class", "ClassWork This Week", "#FF3B3F"), ("fold-school", "School", "#007AFF")].map {
            ReminderListSnapshot(calendarIdentifier: $0.0, title: $0.1, colorHex: $0.2)
        })
        let calendar = Calendar.current, today = calendar.startOfDay(for: Date())
        var records: [NSManagedObject] = []
        defer {
            records.forEach(context.delete)
            try? context.save()
            ListThemeStore.shared.receive(savedLists)
            defaults.set(savedColors, forKey: colorKey)
            AchievementStore.shared.refreshMetrics()
        }
        // Saved at the hour and minute given, with that much focus before it. Times are estimated from these.
        for (daysAgo, hour, minute, focus, list) in [
            (1, 10, 50, 100.0, "fold-school"), (1, 15, 5, 85, "fold-class"), (2, 10, 30, 40, "fold-school"),
            (3, 11, 45, 65, "fold-class"), (3, 16, 0, 50, "fold-school"), (8, 10, 40, 60, "fold-school"),
            (9, 11, 0, 75, "fold-class"), (9, 21, 30, 45, "fold-class"), (10, 10, 20, 50, "fold-school")
        ] {
            let day = try XCTUnwrap(calendar.date(byAdding: .day, value: -daysAgo, to: today))
            let saved = try XCTUnwrap(calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day))
            let object = NSEntityDescription.insertNewObject(forEntityName: "BehaviorEventEntity", into: context)
            object.setValuesForKeys([
                "id": UUID(), "typeRaw": "progress", "occurredAt": saved, "itemID": list + "-task", "itemKindRaw": "task",
                "title": "Fold task", "sourceRaw": "app", "activeSeconds": focus * 60,
                "reminderListIdentifier": list, "reminderListName": list == "fold-class" ? "ClassWork This Week" : "School"
            ])
            records.append(object)
        }
        try context.save()
        // Timed work of its own, so runs saved by other checks don't show.
        let suite = "focus-day-fold-\(UUID().uuidString)"
        let work = WorkHistoryStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        defer { UserDefaults().removePersistentDomain(forName: suite) }

        for scheme in [ColorScheme.light, .dark] {
            let suffix = scheme == .dark ? "dark" : "light"
            let window = await host(FocusDayFoldView(work: work).padding(16).background(Color(nsColor: .windowBackgroundColor)),
                                    size: CGSize(width: 380, height: 640), scheme: scheme)
            defer { window.close() }
            let graph = try find("focus-day-graph", in: window)
            let summary = try XCTUnwrap(graph.accessibilityLabel?())
            XCTAssertTrue(summary.contains("6 days folded into one day"), summary)
            XCTAssertTrue(summary.contains("Prime time"), summary)
            XCTAssertTrue(elements(window).contains { ($0.accessibilityLabel?() ?? "").hasPrefix("Usual start") })
            try await capture(window, name: "focus-day-folded-" + suffix)

            // VoiceOver and the keyboard read any time of day.
            XCTAssertTrue(graph.accessibilityPerformIncrement?() ?? false)
            await settle()
            let value = try XCTUnwrap(try find("focus-day-graph", in: window).accessibilityLabel?())
            XCTAssertTrue(value.contains("focusing on") && value.contains("of 6 days"), value)
            try await capture(window, name: "focus-day-reading-" + suffix)

            let unfold = try XCTUnwrap(elements(window).first { $0.accessibilityLabel?() == "Unfold" })
            _ = unfold.accessibilityPerformPress?()
            await settle()
            XCTAssertTrue(elements(window).contains { $0.accessibilityLabel?() == "Estimated" })
            try await capture(window, name: "focus-day-unfolded-" + suffix)

            let week = try XCTUnwrap(elements(window).first { $0.accessibilityLabel?() == "7 days" })
            _ = week.accessibilityPerformPress?()
            await settle()
            XCTAssertTrue(try XCTUnwrap(try find("focus-day-graph", in: window).accessibilityLabel?()).contains("3 days folded"))
        }

        // On the Data page it sits beside the chart.
        let health = AppHealthState.shared, storage = health.storage, reminders = health.reminders
        defer { health.setStorage(storage); health.setReminders(reminders) }
        health.setStorage(.ready(lastSuccess: Date())); health.setReminders(.ready(lastSuccess: Date()))
        let page = await host(DashboardView(), size: CGSize(width: 1491, height: 900), scheme: .dark)
        defer { page.close() }
        XCTAssertTrue(try find("dashboard-navigation-data", in: page).accessibilityPerformPress?() ?? false)
        await settle()
        try await capture(page, name: "data-page-dark")
        let fold = try XCTUnwrap(try find("focus-day-graph", in: page).accessibilityFrame?())
        let chart = try XCTUnwrap(try find("achievement-focus-history-interval", in: page).accessibilityFrame?())
        XCTAssertGreaterThan(fold.minX, chart.maxX)
    }
}
