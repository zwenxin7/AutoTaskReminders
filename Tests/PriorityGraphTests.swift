import XCTest
import SwiftUI
@testable import TaskReminder

/// Takes clicks while the test window isn't active, so the test doesn't take focus from another app.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class PriorityGraphTests: XCTestCase {
    private let size = CGSize(width: 440, height: PriorityGraphRules.height)

    private func task(_ id: String, _ x: Double? = nil, _ y: Double = 0, title: String? = nil, list: Int = 0) -> TaskItem {
        TaskItem(id: id, title: title ?? id, reminderID: id,
                 priorityAssessment: x.map { PriorityAssessment(importance: $0, urgency: y) },
                 reminderListIdentifier: "graph-list-\(list)", reminderListName: ["School", "Work", "Home"][list])
    }

    /// The same spread of made-up tasks as the prototype: 45 tasks, 6 of them not rated.
    private var sample: [TaskItem] {
        func random(_ seed: Int) -> Double { let v = sin(Double(seed) * 127.1) * 43758.5453; return v - v.rounded(.down) }
        return (0..<45).map { task("graph-\($0)", $0 < 39 ? random($0 + 1) : nil, random($0 + 101),
                                   title: "Sample task \($0) with a longer name that needs to wrap", list: $0 % 3) }
    }

    // MARK: Rules

    func testAxesMatchThePriorityMapAndStayVisibleAtTheEdges() {
        let top = PriorityGraphRules.point(for: PriorityAssessment(importance: 1, urgency: 1), in: size)
        XCTAssertEqual(top, CGPoint(x: size.width - 11, y: 11))
        let low = PriorityGraphRules.point(for: PriorityAssessment(importance: 0, urgency: 0), in: size)
        XCTAssertEqual(low, CGPoint(x: 11, y: size.height - 11))
        let dropped = PriorityGraphRules.assessment(at: CGPoint(x: size.width * 0.75, y: size.height * 0.25), in: size)
        XCTAssertEqual(dropped.importance, 0.75, accuracy: 0.0001)
        XCTAssertEqual(dropped.urgency, 0.75, accuracy: 0.0001)
        let outside = PriorityGraphRules.assessment(at: CGPoint(x: -50, y: 900), in: size)
        XCTAssertEqual([outside.importance, outside.urgency], [0, 0])
        XCTAssertEqual([(0.5, 0.5), (0.5, 0.49), (0.49, 0.5), (0.49, 0.49)].map {
            PriorityGraphQuadrant(PriorityAssessment(importance: $0.0, urgency: $0.1)).rawValue
        }, ["Prioritize", "Make time", "Handle soon", "Can wait"])
    }

    func testEveryRatedTaskIsInOneMarkerAndMarkersNeverCoverEachOther() {
        for width: CGFloat in [420, 800] {
            let markers = PriorityGraphRules.markers(for: sample, drafts: [:], in: CGSize(width: width, height: 270))
            XCTAssertEqual(markers.flatMap(\.tasks).map(\.id).sorted(),
                           sample.filter { $0.priorityAssessment != nil }.map(\.id).sorted())
            for (index, marker) in markers.enumerated() {
                for other in markers[(index + 1)...] {
                    XCTAssertGreaterThanOrEqual(PriorityGraphRules.distance(marker.point, other.point), 22)
                }
            }
        }
        let same = PriorityGraphRules.markers(for: [task("a", 0.5, 0.5), task("b", 0.5, 0.5), task("c")], drafts: [:], in: size)
        XCTAssertEqual(same.map { $0.tasks.map(\.id) }, [["a", "b"]])
        let drafted = PriorityGraphRules.markers(for: [task("a", 0.5, 0.5), task("c")],
            drafts: ["c": PriorityAssessment(importance: 0.1, urgency: 0.1)], in: size)
        XCTAssertEqual(drafted.map(\.id), ["a", "c"], "A Not rated task gets a point only from its own draft.")
        XCTAssertTrue(PriorityGraphRules.markers(for: sample, drafts: [:], in: .zero).isEmpty)
    }

    func testPointerUsesTheClosestMarkerAndKeyboardReachesEveryMarker() {
        let markers = PriorityGraphRules.markers(for: sample, drafts: [:], in: size)
        for marker in markers {
            XCTAssertEqual(PriorityGraphRules.nearest(to: marker.point, in: markers, current: nil)?.id, marker.id)
        }
        let pair = [PriorityGraphMarker(point: CGPoint(x: 100, y: 100), tasks: [task("a")]),
                    PriorityGraphMarker(point: CGPoint(x: 130, y: 100), tasks: [task("b")])]
        let middle = CGPoint(x: 115.5, y: 100)
        XCTAssertEqual(PriorityGraphRules.nearest(to: middle, in: pair, current: nil)?.id, "b")
        XCTAssertEqual(PriorityGraphRules.nearest(to: middle, in: pair, current: "a")?.id, "a")
        XCTAssertNil(PriorityGraphRules.nearest(to: CGPoint(x: 100, y: 130), in: pair, current: "a"))
        for direction in [MoveCommandDirection.left, .right, .up, .down] {
            var id: String?, seen: Set<String> = []
            for _ in markers { id = PriorityGraphRules.next(from: id, direction, in: markers); seen.insert(id!) }
            XCTAssertEqual(seen.count, markers.count)
        }
        XCTAssertNil(PriorityGraphRules.next(from: nil, .right, in: []))
    }

    func testCardStaysInsideTheMapWithoutCoveringItsMarker() {
        let bounds = CGRect(x: 0, y: -30, width: 440, height: 350)
        for card in [CGSize(width: 250, height: 80), CGSize(width: 250, height: 230)] {
            for x in stride(from: CGFloat(11), through: 429, by: 22) {
                for y in stride(from: CGFloat(11), through: 259, by: 31) where card.height < 100 {
                    let frame = CGRect(origin: PriorityGraphRules.cardOrigin(for: card, marker: CGPoint(x: x, y: y), in: bounds), size: card)
                    XCTAssertTrue(bounds.contains(frame))
                    XCTAssertFalse(frame.insetBy(dx: -11, dy: -11).contains(CGPoint(x: x, y: y)))
                }
                let frame = CGRect(origin: PriorityGraphRules.cardOrigin(for: card, marker: CGPoint(x: x, y: 135), in: bounds), size: card)
                XCTAssertTrue(bounds.contains(frame))
            }
        }
    }

    func testMovedPositionIsADraftThatCanBeResetOrSavedWithoutChangingTheDeadline() {
        var original = task("draft", 0.8, 0.2)
        original.dueDate = Date(timeIntervalSince1970: 1_900_000_000)
        var editor = DashboardTaskEdit(task: original, initiallyExpanded: true)
        XCTAssertNil(editor.unsavedAssessment)
        let moved = PriorityAssessment(importance: 0.1, urgency: 0.9)
        editor.task.priorityAssessment = moved
        XCTAssertEqual(editor.unsavedAssessment, moved)
        var synced = original
        synced.title = "Renamed in Reminders"
        editor.receive(synced)
        XCTAssertEqual(editor.unsavedAssessment, moved, "Syncing must keep the unsaved position.")
        editor.resetAssessment()
        XCTAssertNil(editor.unsavedAssessment)
        XCTAssertFalse(editor.hasChanges)

        editor.task.priorityAssessment = moved
        var saved: TaskItem?
        XCTAssertTrue(editor.saveChanges { saved = $0; return true })
        XCTAssertEqual(saved?.priorityAssessment, moved)
        XCTAssertEqual(saved?.priority, .low)
        XCTAssertEqual(saved?.dueDate, original.dueDate)
        XCTAssertNil(editor.unsavedAssessment)
    }

    // MARK: Native map

    private func elements(_ root: Any) -> [AnyObject] {
        let node = root as AnyObject
        return [node] + (node.accessibilityChildren?() ?? []).flatMap { elements($0) }
    }

    private func find(_ identifier: String, in window: NSWindow) -> AnyObject? {
        elements(window).first { $0.accessibilityIdentifier?() == identifier }
    }

    private func settle(_ seconds: Double = 0.5) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

    private func pixels(_ window: NSWindow, _ name: String? = nil) throws -> Data {
        let view = try XCTUnwrap(window.contentView)
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        if let name, let output = ProcessInfo.processInfo.environment["TASKREMINDER_UI_OUTPUT"] {
            try png.write(to: URL(fileURLWithPath: output).appendingPathComponent(name + ".png"))
        }
        return png
    }

    private func send(_ type: NSEvent.EventType, _ point: NSPoint, to window: NSWindow) throws {
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
        guard type == .mouseMoved else { return window.sendEvent(event) }
        try cross(.mouseEntered, point, in: window)
        try XCTUnwrap(window.contentView).mouseMoved(with: event)
    }

    /// SwiftUI ignores movement until the pointer enters, so send the same sequence AppKit does.
    /// Otherwise the result depends on where the real pointer is.
    private func cross(_ type: NSEvent.EventType, _ point: NSPoint, in window: NSWindow) throws {
        let view = try XCTUnwrap(window.contentView)
        let areas = view.trackingAreas.filter {
            ($0.owner as? NSView) === view && $0.options.contains(.mouseEnteredAndExited)
        }
        XCTAssertFalse(areas.isEmpty)
        for area in areas {
            let event = try XCTUnwrap(NSEvent.enterExitEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()), userData: nil))
            if type == .mouseEntered { view.mouseEntered(with: event) } else { view.mouseExited(with: event) }
        }
    }

    private func center(_ identifier: String, in window: NSWindow) throws -> NSPoint {
        let frame = try XCTUnwrap(find(identifier, in: window)?.accessibilityFrame?(), identifier)
        return window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
    }

    private func drag(_ from: NSPoint, _ to: NSPoint, in window: NSWindow, release: Bool = true) async throws {
        try send(.leftMouseDown, from, to: window)
        for step in 1...5 {
            let amount = CGFloat(step) / 5
            try send(.leftMouseDragged, NSPoint(x: from.x + (to.x - from.x) * amount, y: from.y + (to.y - from.y) * amount), to: window)
            await settle(0.03)
        }
        if release { try send(.leftMouseUp, to, to: window) }
        await settle()
    }

    /// Shows the real section with made-up tasks. Nothing here saves a task.
    private func withMap(_ tasks: [TaskItem], width: CGFloat = 760, dark: Bool = false,
                         _ body: (NSWindow) async throws -> Void) async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        for attribute in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: true), with: attribute)
        }
        let sync = ReminderSyncEngine.shared, saved = sync.allTasks
        let defaults = UserDefaults.standard, colorKey = "appleReminderListColors"
        let savedColors = defaults.object(forKey: colorKey), savedLists = Array(ListThemeStore.shared.lists.values)
        ListThemeStore.shared.receive([("School", "#007AFF"), ("Work", "#FF9500"), ("Home", "#34C759")].enumerated().map {
            ReminderListSnapshot(calendarIdentifier: "graph-list-\($0)", title: $1.0, colorHex: $1.1)
        })
        sync.allTasks = tasks
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 900),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.acceptsMouseMovedEvents = true
        window.contentView = FirstClickHostingView(rootView: PriorityGraphSection(now: Date(), isAwaitingReview: { $0 == "review" }, reveal: { _ in })
            .padding(16).frame(maxHeight: .infinity, alignment: .top)
            .background(Color.appBackground).workspaceAppearance())
        window.orderFront(nil)
        defer {
            window.close()
            sync.allTasks = saved
            ListThemeStore.shared.receive(savedLists)
            if let savedColors { defaults.set(savedColors, forKey: colorKey) } else { defaults.removeObject(forKey: colorKey) }
        }
        await settle(0.8)
        try await body(window)
    }

    func testEveryTaskIsReachableWithoutNamesOnTheMap() async throws {
        for (name, width, dark) in [("wide-light", CGFloat(1000), false), ("narrow-dark", 500, true)] {
            try await withMap(sample, width: width, dark: dark) { window in
                let before = try self.pixels(window, "priority-map-\(name)")
                let shown = self.elements(window)
                let markers = shown.filter { $0.accessibilityIdentifier?().hasPrefix("priority-graph-marker-") == true }
                XCTAssertEqual(shown.filter { $0.accessibilityIdentifier?().hasPrefix("priority-graph-unrated-") == true }.count, 6)
                for task in self.sample.prefix(39) {
                    XCTAssertEqual(markers.filter { $0.accessibilityLabel?()?.contains("\(task.title)") == true }.count, 1, task.title)
                }
                let plot = try XCTUnwrap(self.find("priority-graph-plot", in: window)?.accessibilityFrame?())
                for marker in markers {
                    XCTAssertTrue(plot.contains(try XCTUnwrap(marker.accessibilityFrame?())))
                }
                XCTAssertTrue(self.find("priority-graph-toggle", in: window)?.accessibilityPerformPress?() ?? false)
                await self.settle()
                XCTAssertNotEqual(try self.pixels(window, "priority-map-list-\(name)"), before)
                let rows = self.elements(window).filter { $0.accessibilityIdentifier?().hasPrefix("priority-graph-row-") == true }
                XCTAssertEqual(rows.count, 45)
            }
        }
        try await withMap([]) { XCTAssertNil(self.find("dashboard-priority-map", in: $0)) }
    }

    func testHoverClickAndDragOnTheRealMap() async throws {
        let tasks = [task("one", 0.2, 0.8), task("two", 0.8, 0.3, title: "A task with a long name that the card shows in full", list: 1),
                     task("same-1", 0.5, 0.6), task("same-2", 0.5, 0.6, list: 2), task("new", list: 2)]
        try await withMap(tasks) { window in
            let one = try self.center("priority-graph-marker-one", in: window)
            let two = try self.center("priority-graph-marker-two", in: window)
            try self.cross(.mouseExited, NSPoint(x: -20, y: -20), in: window)
            await self.settle()
            let before = try self.pixels(window)
            for (name, point) in [("one", one), ("two", two)] {
                try self.send(.mouseMoved, NSPoint(x: point.x + 12, y: point.y), to: window)
                await self.settle()
                XCTAssertNotEqual(try self.pixels(window, "priority-map-hover-\(name)"), before)
            }
            try self.cross(.mouseExited, NSPoint(x: -20, y: -20), in: window)
            await self.settle()
            XCTAssertEqual(try self.pixels(window), before, "Leaving the map must hide the card.")

            // Click beside a point, then open another task. Unchanged details are replaced.
            try self.send(.leftMouseDown, NSPoint(x: one.x + 12, y: one.y), to: window)
            try self.send(.leftMouseUp, NSPoint(x: one.x + 12, y: one.y), to: window)
            await self.settle()
            XCTAssertNotNil(self.find("task-save-one", in: window))
            try await self.drag(two, NSPoint(x: two.x - 150, y: two.y + 40), in: window)
            XCTAssertNil(self.find("task-save-one", in: window))
            XCTAssertNotNil(self.find("priority-graph-reset-two", in: window))
            let moved = try self.center("priority-graph-marker-two", in: window)
            XCTAssertEqual(moved.x, two.x - 150, accuracy: 2)
            XCTAssertEqual(moved.y, two.y + 40, accuracy: 2)
            XCTAssertEqual(ReminderSyncEngine.shared.task(withID: "two")?.priorityAssessment, tasks[1].priorityAssessment,
                           "Dragging must not save.")
            _ = try self.pixels(window, "priority-map-draft")

            // Rating another task keeps the unsaved details open.
            let ring = try self.center("priority-graph-unrated-new", in: window)
            try await self.drag(ring, NSPoint(x: one.x + 60, y: one.y - 90), in: window)
            XCTAssertNotNil(self.find("priority-graph-marker-new", in: window))
            XCTAssertNil(self.find("priority-graph-unrated-new", in: window))
            XCTAssertNotNil(self.find("priority-graph-reset-two", in: window))
            _ = try self.pixels(window, "priority-map-two-drafts")

            // Reset returns each task to its saved place.
            for id in ["new", "two"] {
                XCTAssertTrue(self.find("priority-graph-reset-\(id)", in: window)?.accessibilityPerformPress?() ?? false)
                await self.settle()
            }
            XCTAssertNotNil(self.find("priority-graph-unrated-new", in: window))
            XCTAssertEqual(try self.center("priority-graph-marker-two", in: window).x, two.x, accuracy: 2)

            // Dropping a Not rated task outside the map changes nothing.
            let outside = try self.center("priority-graph-unrated-new", in: window)
            try await self.drag(outside, NSPoint(x: outside.x + 60, y: outside.y), in: window)
            XCTAssertNotNil(self.find("priority-graph-unrated-new", in: window))

            // Escape cancels a drag, and letting go afterwards changes nothing.
            let start = try self.center("priority-graph-marker-one", in: window), end = NSPoint(x: start.x + 100, y: start.y)
            try await self.drag(start, end, in: window, release: false)
            let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
            NSApp.sendEvent(escape)
            try self.send(.leftMouseUp, end, to: window)
            await self.settle()
            XCTAssertEqual(try self.center("priority-graph-marker-one", in: window).x, start.x, accuracy: 2)
            XCTAssertNil(self.find("priority-graph-reset-one", in: window))

            // A numbered marker lists its tasks.
            let group = try XCTUnwrap(self.elements(window).first {
                $0.accessibilityIdentifier?().hasPrefix("priority-graph-marker-same") == true
            })
            XCTAssertTrue(group.accessibilityLabel?()?.hasPrefix("2 tasks") == true)
            XCTAssertTrue(group.accessibilityPerformPress?() ?? false)
            await self.settle(0.8)
            let row = try XCTUnwrap(NSApp.windows.compactMap { self.find("priority-graph-row-same-2", in: $0) }.first)
            XCTAssertTrue(row.accessibilityPerformPress?() ?? false)
            await self.settle(0.8)
            XCTAssertNotNil(self.find("task-save-same-2", in: window))
        }
    }

    func testTaskWaitingForReviewOpensButCannotBeDragged() async throws {
        try await withMap([task("one", 0.2, 0.8), task("review")]) { window in
            let ring = try self.center("priority-graph-unrated-review", in: window)
            let one = try self.center("priority-graph-marker-one", in: window)
            try await self.drag(ring, NSPoint(x: one.x + 100, y: one.y), in: window)
            XCTAssertNotNil(self.find("priority-graph-unrated-review", in: window))
            XCTAssertNil(self.find("task-save-review", in: window))
            try self.send(.leftMouseDown, ring, to: window)
            try self.send(.leftMouseUp, ring, to: window)
            await self.settle()
            XCTAssertNotNil(self.find("task-save-review", in: window))
        }
    }

    func testArrowKeysAndReturnOpenATask() async throws {
        defer { ForegroundApplication.handBack() }
        try await withMap([task("left", 0.2, 0.8), task("right", 0.8, 0.3)]) { window in
            @MainActor func key(_ code: UInt16, _ text: String) async throws {
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    let event = try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero,
                        modifierFlags: code >= 123 ? [.numericPad, .function] : [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                        characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
                    // Use the app's event queue so NSApp.currentEvent matches a real key press.
                    NSApp.postEvent(event, atStart: true)
                    let next = try XCTUnwrap(NSApp.nextEvent(matching: [.keyDown, .keyUp], until: Date().addingTimeInterval(1),
                                                             inMode: .default, dequeue: true))
                    if type == .keyUp || !window.performKeyEquivalent(with: next) { window.sendEvent(next) }
                }
                await self.settle()
            }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            await self.settle()
            let before = try self.pixels(window)
            for _ in 0..<4 where self.find("task-save-right", in: window) == nil {
                try await key(48, "\t")
                try await key(124, "\u{F703}")
                _ = try self.pixels(window, "priority-map-keyboard")
                try await key(36, "\r")
            }
            XCTAssertNotEqual(try self.pixels(window), before)
            XCTAssertNotNil(self.find("task-save-left", in: window) ?? self.find("task-save-right", in: window))
        }
    }

    func testSchedulerReportsTasksWaitingForReview() {
        let scheduler = TaskScheduler(stateStore: UserDefaultsSchedulerStateStore(), stateMode: .memoryOnly)
        XCTAssertFalse(scheduler.isAwaitingReview("new"))
        scheduler.enqueueNewTask(task("new"))
        XCTAssertTrue(scheduler.isAwaitingReview("new"))
    }
}
