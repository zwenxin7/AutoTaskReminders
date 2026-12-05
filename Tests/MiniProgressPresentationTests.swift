import XCTest
import SwiftUI
@testable import TaskReminder

@MainActor
final class MiniProgressPresentationTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        MiniProgressController.addGlobalClickMonitor = { _, _ in nil }
    }

    func testDesktopCompanionPillLeavesItsWindowMarginTransparent() throws {
        for scheme in [ColorScheme.light, .dark] {
            for showsTimer in [false, true] {
                let view = DesktopCompanionPill(showsTimer: showsTimer, onOpenDashboard: {}) {
                    Color.clear.frame(width: MiniProgressLayout.petIconSize.width,
                                      height: MiniProgressLayout.petIconSize.height)
                }
                .padding(MiniProgressLayout.companionInset)
                .environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let image = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
                let points = [
                    (2, image.pixelsHigh / 2),
                    (image.pixelsWide / 2, 2),
                    (image.pixelsWide / 2, image.pixelsHigh - 3),
                    (image.pixelsWide - 3, image.pixelsHigh / 2)
                ]
                for (x, y) in points {
                    let color = try XCTUnwrap(image.colorAt(x: x, y: y))
                    XCTAssertEqual(color.alphaComponent, 0, accuracy: 1 / 255,
                                   "Nontransparent window margin at (\(x), \(y)) in \(scheme), timer: \(showsTimer)")
                }
                let center = try XCTUnwrap(image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2))
                XCTAssertGreaterThan(center.alphaComponent, 0.5)
            }
        }
    }

    func testDesktopCompanionOpensDashboardWhileIdleAndKeepsSessionDrafts() async throws {
        _ = NSApplication.shared
        for attribute in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: true), with: attribute)
        }
        let suite = "DesktopCompanion.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let controller = MiniProgressController(defaults: defaults)
        defer {
            controller.stopDesktopCompanion()
            controller.closeAll()
            defaults.removePersistentDomain(forName: suite)
        }
        var launches = 0
        controller.startDesktopCompanion { _ in launches += 1 }
        let companion = try petPanel()
        let idleFrame = companion.frame
        XCTAssertFalse(companion.hasShadow)
        let dashboardID = "focus-open-dashboard"
        let dashboardFrame = try XCTUnwrap(nativeControl(dashboardID, in: companion).accessibilityFrame?())
        XCTAssertGreaterThan(dashboardFrame.width, 0)
        XCTAssertFalse(companion.isKeyWindow)
        XCTAssertEqual(controller.activeTimerCountForTesting, 0)
        try await press(dashboardID, in: companion)
        XCTAssertEqual(launches, 1)

        XCTAssertTrue(controller.show(title: "Focus", id: "desktop-companion", progress: 0.2,
                                      estimatedMinutes: 25, type: .task))
        let details = try panel(controller, id: "desktop-companion")
        XCTAssertFalse(details.hasShadow)
        let model = try XCTUnwrap(controller.viewModelForTesting(id: "desktop-companion"))
        model.draftNote = "Keep the draft"
        model.draftProgress = 0.6
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(details.frame.maxX, idleFrame.maxX, accuracy: 1)
        XCTAssertEqual(details.frame.minY, idleFrame.minY, accuracy: 1)
        XCTAssertEqual(try nativeControl(dashboardID, in: details).accessibilityFrame?(), dashboardFrame)
        try await press("focus-collapse-strip", in: details)
        XCTAssertEqual(details.frame.maxX, idleFrame.maxX, accuracy: 1)
        XCTAssertEqual(details.frame.minY, idleFrame.minY, accuracy: 1)
        XCTAssertEqual(try nativeControl(dashboardID, in: details).accessibilityFrame?(), dashboardFrame)
        try await press("focus-compact-pause", in: details)
        try await press(dashboardID, in: details)
        XCTAssertEqual(launches, 2)
        XCTAssertTrue(companion.isVisible)
        XCTAssertEqual(companion.frame.maxX, idleFrame.maxX, accuracy: 1)
        XCTAssertEqual(companion.frame.minY, idleFrame.minY, accuracy: 1)
        XCTAssertEqual(try nativeControl(dashboardID, in: companion).accessibilityFrame?(), dashboardFrame)
        XCTAssertEqual(controller.activeTimerCountForTesting, 1)
        XCTAssertTrue(model.item.isPaused)
        XCTAssertEqual(model.draftNote, "Keep the draft")
        XCTAssertEqual(model.draftProgress, 0.6)
        try await press("focus-open-ring", in: companion)
        XCTAssertEqual(controller.visibleTaskIDForTesting, "desktop-companion")
        controller.closeWindow(id: "desktop-companion")
        XCTAssertEqual(companion.frame, idleFrame)
        XCTAssertTrue(companion.isVisible)
        XCTAssertEqual(controller.activeTimerCountForTesting, 0)
    }

    func testPlusOpensTheAddWindowAboveThePillAndKeepsEveryDraft() async throws {
        _ = NSApplication.shared
        for attribute in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: true), with: attribute)
        }
        let suite = "AddTaskJourney.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let controller = MiniProgressController(defaults: defaults)
        let add = AddTaskController.shared
        let original = (add.companion, add.loadLists, add.addTask, add.removeTask, add.queueReview, add.dropReview, add.startTimer)
        var reviews: [String] = [], removed: [String] = [], started: [String] = [], dashboards = 0
        var timerStarts = true
        add.companion = controller
        add.loadLists = { ([ReminderListSnapshot(calendarIdentifier: "inbox", title: "Inbox")], "inbox") }
        add.addTask = { draft in
            NewTaskResult(task: TaskItem(id: "new", title: draft.title, reminderID: "new", reminderListIdentifier: draft.listID,
                                         reminderListName: "Inbox"), detailsSaved: true)
        }
        add.removeTask = { removed.append($0.id) }
        add.queueReview = { reviews.append($0.id) }
        add.dropReview = { reviews.removeAll(where: { $0 == "new" }) ; _ = $0 }
        add.startTimer = { started.append($0.id); return timerStarts }
        defer {
            add.close(); add.clear()
            (add.companion, add.loadLists, add.addTask, add.removeTask, add.queueReview, add.dropReview, add.startTimer) = original
            controller.stopDesktopCompanion(); controller.closeAll()
            defaults.removePersistentDomain(forName: suite)
        }
        controller.startDesktopCompanion { _ in dashboards += 1 }
        let companion = try petPanel()
        let idleFrame = companion.frame

        // + opens the window just above the pill, ready to type, without changing the pill.
        try await press("focus-add-task", in: companion)
        XCTAssertTrue(add.isOpen)
        let window = try XCTUnwrap(add.panel)
        XCTAssertTrue(window.isVisible)
        XCTAssertTrue(window.styleMask.contains(.nonactivatingPanel))
        XCTAssertEqual(window.frame.maxX, companion.frame.maxX, accuracy: 0.5)
        XCTAssertEqual(window.frame.minY + MiniProgressLayout.companionInset,
                       companion.frame.minY + MiniProgressLayout.companionInset + MiniProgressLayout.companionHeight
                           + MiniProgressLayout.companionPanelSpacing, accuracy: 0.5)
        XCTAssertEqual(companion.frame, idleFrame)
        XCTAssertEqual(add.draft.listID, "inbox")

        // Pressing + again, Escape-style closing and clicks elsewhere all keep the draft.
        add.draft.title = "Call home"
        try await press("focus-add-task", in: companion)
        XCTAssertFalse(add.isOpen)
        XCTAssertFalse(window.isVisible)
        XCTAssertTrue(add.hasWaitingDraft)
        try await press("focus-add-task", in: companion)
        add.handleClick(in: window)
        add.handleClick(in: companion)
        XCTAssertTrue(add.isOpen, "Clicks in the window or the pill don't close it")
        add.handleClick(in: nil)
        XCTAssertFalse(add.isOpen)
        XCTAssertEqual(add.draft.title, "Call home")

        // With session details open, + folds them to the strip, and typing above doesn't fold the strip.
        XCTAssertTrue(controller.show(title: "Focus", id: "journey", progress: 0.2, estimatedMinutes: 25, type: .task))
        let details = try panel(controller, id: "journey")
        let model = try XCTUnwrap(controller.viewModelForTesting(id: "journey"))
        model.draftNote = "Keep the note"
        XCTAssertFalse(model.isCompact)
        try await press("focus-add-task", in: details)
        XCTAssertTrue(add.isOpen)
        XCTAssertTrue(model.isCompact)
        controller.handleClick(in: window)
        XCTAssertEqual(controller.visibleTaskIDForTesting, "journey")
        // Opening the timer closes the window, keeping both drafts.
        controller.restoreTask(id: "journey")
        XCTAssertFalse(add.isOpen)
        XCTAssertEqual(model.draftNote, "Keep the note")
        XCTAssertEqual(add.draft.title, "Call home")

        // Adding an unrated task doesn't queue a review, shows Undo, and Undo brings the draft back.
        add.open()
        add.save()
        await add.saveTask?.value
        XCTAssertEqual(reviews, [], "Tasks added from + are never reviewed")
        XCTAssertEqual(add.lastAdded?.title, "Call home")
        XCTAssertFalse(add.isOpen)
        XCTAssertTrue(window.isVisible, "The message with Undo shows in the same place")
        XCTAssertTrue(add.draft.isEmpty)
        add.undo()
        await add.saveTask?.value
        XCTAssertEqual(removed, ["new"])
        XCTAssertEqual(reviews, [])
        XCTAssertEqual(add.draft.title, "Call home")
        XCTAssertTrue(add.isOpen)

        // Start adds the task and starts its timer in one click, with no message or review.
        add.start()
        await add.saveTask?.value
        XCTAssertEqual(started, ["new"])
        XCTAssertEqual(reviews, [])
        XCTAssertNil(add.lastAdded, "The running timer is the confirmation")
        XCTAssertFalse(add.isOpen)
        XCTAssertFalse(window.isVisible)
        XCTAssertTrue(add.draft.isEmpty)

        // If the timer can't start, the task is still added and the message offers Undo.
        timerStarts = false
        add.open()
        add.draft.title = "Read chapter"
        add.start()
        await add.saveTask?.value
        XCTAssertEqual(started, ["new", "new"])
        XCTAssertEqual(add.lastAdded?.title, "Read chapter")
        XCTAssertEqual(add.errorMessage, "Added, but its timer couldn't start.")
        XCTAssertTrue(window.isVisible, "The message with Undo shows")
        add.undo()
        await add.saveTask?.value
        XCTAssertEqual(add.draft.title, "Read chapter")
        XCTAssertTrue(add.isOpen)

        // Dashboard closes it and keeps the draft.
        try await press("focus-open-dashboard", in: details)
        XCTAssertEqual(dashboards, 1)
        XCTAssertFalse(add.isOpen)
        XCTAssertTrue(add.hasWaitingDraft)
    }

    private func panel(_ controller: MiniProgressController, id: String) throws -> NSPanel {
        try XCTUnwrap(NSApp.windows.compactMap { $0 as? NSPanel }.first {
            ($0.contentView as? NSHostingView<MiniProgressView>)?.rootView.model === controller.viewModelForTesting(id: id)
        })
    }

    func testReopeningBeforeCollapseCompletesKeepsTimerStripVisible() async throws {
        let suite = "MiniProgressPresentationTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let controller = MiniProgressController(defaults: defaults)
        defer { controller.closeAll(); defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(controller.show(title: "Focus", id: "focus", progress: 0.2, estimatedMinutes: 25, type: .task))
        let window = try panel(controller, id: "focus")

        controller.collapseAllToPet()
        controller.showPetSelector()
        try await Task.sleep(nanoseconds: 500_000_000)

        XCTAssertEqual(controller.visibleTaskIDForTesting, "focus")
        XCTAssertFalse(controller.isPetVisibleForTesting)
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(window.alphaValue, 1, accuracy: 0.01)
        XCTAssertEqual(window.frame.size, MiniProgressLayout.compactSize)
    }

    func testNativeTimerControlsFoldInBothDirectionsWithoutSavingDrafts() async throws {
        _ = NSApplication.shared
        for attribute in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: true), with: attribute)
        }
        let suite = "MiniProgressFolding.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let controller = MiniProgressController(defaults: defaults)
        defer { controller.closeAll(); defaults.removePersistentDomain(forName: suite) }
        var writes = 0
        controller.onItemUpdated = { _, _ in writes += 1; return true }
        XCTAssertTrue(controller.show(title: "A long task title that should fit or truncate without hiding the timer controls",
                                      id: "fold", progress: 0.2, estimatedMinutes: 25, type: .task))
        let taskWindow = try panel(controller, id: "fold")
        let model = try XCTUnwrap(controller.viewModelForTesting(id: "fold"))
        model.draftNote = "Keep this unsaved note"
        model.draftProgress = 0.65
        try await Task.sleep(nanoseconds: 300_000_000)
        let initialFrame = taskWindow.frame
        try await press("focus-collapse-strip", in: taskWindow)
        XCTAssertEqual(taskWindow.frame.size, MiniProgressLayout.compactSize)
        XCTAssertEqual(taskWindow.frame.maxX, initialFrame.maxX, accuracy: 1)
        XCTAssertEqual(taskWindow.frame.minY, initialFrame.minY, accuracy: 1)
        XCTAssertEqual(writes, 0)
        try await press("focus-compact-pause", in: taskWindow)
        XCTAssertTrue(model.item.isPaused)
        let pausedAt = model.item.elapsedTime
        try await press("focus-collapse-ring", in: taskWindow)
        XCTAssertFalse(taskWindow.isVisible)
        try await press("focus-open-ring", in: petPanel())
        XCTAssertTrue(taskWindow.isVisible)
        XCTAssertEqual(taskWindow.frame.size, MiniProgressLayout.compactSize)
        XCTAssertFalse(controller.isPetVisibleForTesting)
        try await press("focus-expand-panel", in: taskWindow)
        XCTAssertEqual(taskWindow.frame.size, MiniProgressLayout.expandedSize)
        XCTAssertTrue(model.item.isPaused)
        XCTAssertEqual(model.item.elapsedTime, pausedAt)
        XCTAssertEqual(model.item.progress, 0.2)
        XCTAssertEqual(model.draftNote, "Keep this unsaved note")
        XCTAssertEqual(model.draftProgress, 0.65)
        XCTAssertEqual(controller.activeTimerCountForTesting, 1)
        XCTAssertEqual(writes, 1, "Only pause should write to the session")
    }

    func testClickingOutsideFoldsStripAndDetailsWithoutLosingDrafts() async throws {
        let suite = "MiniProgressOutsideClick.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let controller = MiniProgressController(defaults: defaults)
        defer { controller.closeAll(); defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(controller.isWatchingOutsideClicksForTesting)
        XCTAssertTrue(controller.show(title: "Focus", id: "focus", progress: 0.2, estimatedMinutes: 25, type: .task))
        let window = try panel(controller, id: "focus")
        let model = try XCTUnwrap(controller.viewModelForTesting(id: "focus"))
        model.draftNote = "Keep the draft"
        model.draftProgress = 0.6
        let otherWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 50, height: 50),
                                   styleMask: .borderless, backing: .buffered, defer: false)
        otherWindow.isReleasedWhenClosed = false
        let popover = NSWindow(contentRect: otherWindow.frame, styleMask: .borderless, backing: .buffered, defer: false)
        popover.isReleasedWhenClosed = false
        window.addChildWindow(popover, ordered: .above)
        defer { window.removeChildWindow(popover); popover.close(); otherWindow.close() }

        // Full details, then the strip; clicks in another app, then in another TaskReminder window.
        for (compact, outside) in [(false, nil), (true, nil), (false, otherWindow), (true, otherWindow)] as [(Bool, NSWindow?)] {
            if compact { controller.showPetSelector() } else { controller.restoreTask(id: "focus") }
            XCTAssertEqual(model.isCompact, compact)
            XCTAssertTrue(controller.isWatchingOutsideClicksForTesting)
            controller.handleClick(in: window)
            controller.handleClick(in: popover)
            controller.handleClick(in: outside, clickCount: 2)
            XCTAssertEqual(controller.visibleTaskIDForTesting, "focus")

            controller.handleClick(in: outside)
            XCTAssertNil(controller.visibleTaskIDForTesting)
            XCTAssertFalse(controller.isWatchingOutsideClicksForTesting)
            try await Task.sleep(nanoseconds: 500_000_000)
            XCTAssertFalse(window.isVisible)
            XCTAssertTrue(controller.isPetVisibleForTesting)
        }
        XCTAssertFalse(model.item.isPaused)
        XCTAssertEqual(controller.activeTimerCountForTesting, 1)
        XCTAssertEqual(model.draftNote, "Keep the draft")
        XCTAssertEqual(model.draftProgress, 0.6)
    }

    func testClickingOutsideWaitsForInputMethodComposition() throws {
        let suite = "MiniProgressComposition.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let controller = MiniProgressController(defaults: defaults)
        defer { controller.closeAll(); defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(controller.show(title: "Focus", id: "focus", progress: 0.2, estimatedMinutes: 25, type: .task))
        let window = try panel(controller, id: "focus")
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        window.contentView?.addSubview(editor)
        XCTAssertTrue(window.makeFirstResponder(editor))
        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        controller.handleClick(in: nil)
        XCTAssertEqual(controller.visibleTaskIDForTesting, "focus")
        editor.unmarkText()
        controller.handleClick(in: nil)
        XCTAssertNil(controller.visibleTaskIDForTesting)
    }

    func testClickingOutsideClosesSessionPicker() throws {
        let suite = "MiniProgressPickerClick.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let controller = MiniProgressController(defaults: defaults)
        defer { controller.closeAll(); defaults.removePersistentDomain(forName: suite) }
        for id in ["first", "second"] {
            _ = controller.show(title: id, id: id, progress: 0, estimatedMinutes: 25, type: .task)
        }
        controller.collapseAllToPet(animated: false)
        controller.showPetSelector()
        controller.handleClick(in: try petPanel())
        XCTAssertTrue(controller.isPetSelectorVisibleForTesting)
        controller.handleClick(in: nil)
        XCTAssertFalse(controller.isPetSelectorVisibleForTesting)
        XCTAssertTrue(controller.isPetVisibleForTesting)
        XCTAssertEqual(controller.activeTimerCountForTesting, 2)
    }

    func testClickMonitorsFoldTimerAndPassTheClickOn() async throws {
        _ = NSApplication.shared
        let original = MiniProgressController.addGlobalClickMonitor
        var otherAppClick: ((NSEvent) -> Void)?
        MiniProgressController.addGlobalClickMonitor = { mask, handler in
            XCTAssertTrue(mask.isSuperset(of: [.leftMouseDown, .rightMouseDown, .otherMouseDown]))
            otherAppClick = handler
            return nil
        }
        defer { MiniProgressController.addGlobalClickMonitor = original }
        let suite = "MiniProgressMonitor.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let controller = MiniProgressController(defaults: defaults)
        defer { controller.closeAll(); defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(controller.show(title: "Focus", id: "focus", progress: 0.2, estimatedMinutes: 25, type: .task))
        let timer = try panel(controller, id: "focus")
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 50, height: 50),
                             styleMask: .borderless, backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        let button = ClickCountingView(frame: NSRect(x: 0, y: 0, width: 50, height: 50))
        other.contentView = button
        other.orderFrontRegardless()
        defer { other.close() }

        func click(_ window: NSWindow) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(
                with: .leftMouseDown, location: NSPoint(x: 5, y: 5), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        // AppKit runs local monitors from sendEvent. The margin of the timer has no control to track.
        NSApp.sendEvent(try click(timer))
        XCTAssertEqual(controller.visibleTaskIDForTesting, "focus")
        NSApp.sendEvent(try click(other))
        XCTAssertNil(controller.visibleTaskIDForTesting)
        XCTAssertEqual(button.clicks, 1, "The click must still reach its target")

        otherAppClick = nil
        controller.showPetSelector()
        XCTAssertEqual(controller.visibleTaskIDForTesting, "focus")
        try XCTUnwrap(otherAppClick)(click(other))
        XCTAssertNil(controller.visibleTaskIDForTesting)
    }

    private final class ClickCountingView: NSView {
        var clicks = 0
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { clicks += 1 }
    }

    private func nativeControl(_ id: String, in window: NSWindow) throws -> AnyObject {
        func find(_ element: Any) -> AnyObject? {
            let object = element as AnyObject
            if object.accessibilityIdentifier?() == id { return object }
            return (object.accessibilityChildren?() ?? []).lazy.compactMap { find($0) }.first
        }
        return try XCTUnwrap(find(window), "Missing native control: \(id)")
    }

    private func press(_ id: String, in window: NSWindow) async throws {
        let control = try nativeControl(id, in: window)
        XCTAssertTrue(control.accessibilityPerformPress?() ?? false, id)
        try await Task.sleep(nanoseconds: 300_000_000)
    }

    func testSleepDuringCollapseDoesNotAllowDeferredPresentationToReappear() async throws {
        let suite = "MiniProgressPresentationTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let controller = MiniProgressController(defaults: defaults)
        defer { controller.closeAll(); defaults.removePersistentDomain(forName: suite) }
        _ = controller.show(title: "Focus", id: "focus", progress: 0.2, estimatedMinutes: 25, type: .task)
        let window = try panel(controller, id: "focus")
        controller.collapseAllToPet()
        controller.prepareForSleep()
        try await Task.sleep(nanoseconds: 500_000_000)

        XCTAssertNil(controller.visibleTaskIDForTesting)
        XCTAssertTrue(controller.isPetVisibleForTesting)
        XCTAssertFalse(window.isVisible, "A deferred focus retry must not raise a panel after sleep collapsed it")
        controller.resumeAfterWake()
        controller.showPetSelector()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(window.alphaValue, 1, accuracy: 0.01)
        XCTAssertEqual(window.frame.size, MiniProgressLayout.compactSize)
    }

    func testClickRepairsAnAlreadyVisibleTransparentWindow() async throws {
        let suite = "MiniProgressPresentationTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let controller = MiniProgressController(defaults: defaults)
        defer { controller.closeAll(); defaults.removePersistentDomain(forName: suite) }
        _ = controller.show(title: "Focus", id: "focus", progress: 0.2, estimatedMinutes: 25, type: .task)
        let window = try panel(controller, id: "focus")
        try await Task.sleep(nanoseconds: 300_000_000)
        window.alphaValue = 0
        window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 76, height: 76)), display: false)
        controller.restoreTask(id: "focus")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(window.alphaValue, 1, accuracy: 0.01)
        XCTAssertEqual(window.frame.size, MiniProgressLayout.expandedSize)
    }

    func testOpeningTimerAndTaskSelectorPreservesForegroundApplication() async throws {
        ForegroundApplication.handBack()
        let foregroundPID = try XCTUnwrap(NSWorkspace.shared.frontmostApplication?.processIdentifier)
        XCTAssertNotEqual(foregroundPID, ProcessInfo.processInfo.processIdentifier)
        let suite = "MiniProgressPresentationTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let controller = MiniProgressController(defaults: defaults)
        defer { controller.closeAll(); defaults.removePersistentDomain(forName: suite) }
        for id in ["first", "second"] {
            _ = controller.show(title: id, id: id, progress: 0, estimatedMinutes: 25, type: .task)
            let window = try panel(controller, id: id)
            XCTAssertTrue(window.styleMask.contains(.nonactivatingPanel))
            XCTAssertTrue(window.canBecomeKey)
            try await Task.sleep(nanoseconds: 50_000_000)
            XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.processIdentifier, foregroundPID)
        }
        controller.collapseAllToPet(animated: false)
        controller.showPetSelector()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(controller.isPetSelectorVisibleForTesting)
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.processIdentifier, foregroundPID,
                       "Selector must not activate the test process \(ProcessInfo.processInfo.processIdentifier)")
    }

    func testSecondBreakFinishingDuringSleepCanReopenAndStartNextCycle() async throws {
        let suite = "MiniProgressPresentationTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let controller = MiniProgressController(defaults: defaults)
        controller.onItemUpdated = { _, _ in true }
        controller.onTimerAlert = {}
        defer { controller.closeAll(); defaults.removePersistentDomain(forName: suite) }
        _ = controller.show(title: "Focus", id: "focus", progress: 0.2, estimatedMinutes: 25, type: .task)
        let window = try panel(controller, id: "focus")
        let start = Date().addingTimeInterval(-200)
        let settings = FocusTimerSettings(mode: .pomodoro, workMinutes: 1, breakMinutes: 1, cyclesBeforeSwitch: 2)
        XCTAssertTrue(controller.configureTimer(id: "focus", settings: settings, at: start))
        controller.updateTimer(id: "focus", at: start.addingTimeInterval(60))
        XCTAssertTrue(controller.performTimerAction(id: "focus", action: .startBreak, at: start.addingTimeInterval(60)))
        controller.updateTimer(id: "focus", at: start.addingTimeInterval(120))
        XCTAssertTrue(controller.performTimerAction(id: "focus", action: .continueTask, at: start.addingTimeInterval(120)))
        controller.updateTimer(id: "focus", at: start.addingTimeInterval(180))
        XCTAssertTrue(controller.performTimerAction(id: "focus", action: .startBreak, at: start.addingTimeInterval(180)))
        let model = try XCTUnwrap(controller.viewModelForTesting(id: "focus"))
        model.draftNote = "Keep through sleep"
        model.draftProgress = 0.4

        controller.collapseAllToPet()
        controller.prepareForSleep()
        controller.resumeAfterWake(at: start.addingTimeInterval(300))
        XCTAssertEqual(controller.activeItem(for: "focus")?.focusTimer?.phase, .restComplete)
        XCTAssertEqual(controller.activeItem(for: "focus")?.focusTimer?.completedCycles, 2)
        XCTAssertTrue(controller.activeItem(for: "focus")?.focusTimer?.shouldChooseNextTask == true)
        let elapsedBeforeSpaceChange = controller.activeItem(for: "focus")?.elapsedTime ?? -1
        controller.showPetSelector()
        controller.handleActiveSpaceChange()
        controller.showPetSelector()
        try await Task.sleep(nanoseconds: 1_200_000_000)

        XCTAssertEqual(controller.visibleTaskIDForTesting, "focus")
        XCTAssertFalse(controller.isPetVisibleForTesting)
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(window.alphaValue, 1, accuracy: 0.01)
        XCTAssertEqual(window.frame.size, MiniProgressLayout.expandedSize)
        XCTAssertEqual(model.draftNote, "Keep through sleep")
        XCTAssertEqual(model.draftProgress, 0.4)
        XCTAssertTrue(controller.performTimerAction(id: "focus", action: .continueTask, at: start.addingTimeInterval(301)))
        XCTAssertEqual(controller.activeItem(for: "focus")?.focusTimer?.phase, .work)
        XCTAssertEqual(controller.activeItem(for: "focus")?.focusTimer?.remaining, 60)
        XCTAssertEqual(controller.activeItem(for: "focus")?.elapsedTime ?? -1, elapsedBeforeSpaceChange, accuracy: 0.1)
    }

    private func petPanel() throws -> NSPanel {
        try XCTUnwrap(NSApp.windows.compactMap { $0 as? NSPanel }.first {
            $0.isVisible && $0.contentView is NSHostingView<MiniProgressPetView>
        })
    }

    func testFocusPanelsExplicitlyJoinOtherAppsAndAllSpaces() throws {
        let suite = "MiniProgressSpaces.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let controller = MiniProgressController(defaults: defaults)
        defer { controller.closeAll(); defaults.removePersistentDomain(forName: suite) }
        _ = controller.show(title: "Space test", id: "spaces", progress: 0.2, estimatedMinutes: 25, type: .task)
        let expanded = try panel(controller, id: "spaces")
        controller.collapseAllToPet(animated: false)
        for window in [expanded, try petPanel()] {
            XCTAssertTrue(window.collectionBehavior.contains(.canJoinAllSpaces))
            XCTAssertTrue(window.collectionBehavior.contains(.canJoinAllApplications))
            XCTAssertTrue(window.collectionBehavior.contains(.fullScreenAuxiliary))
            XCTAssertTrue(window.styleMask.contains(.nonactivatingPanel))
            XCTAssertFalse(window.hidesOnDeactivate)
        }
    }

    func testSpaceTransitionRecoversLateHiddenBellWithoutTakingFocus() async throws {
        let suite = "MiniProgressSpaces.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let controller = MiniProgressController(defaults: defaults)
        defer { controller.closeAll(); defaults.removePersistentDomain(forName: suite) }
        _ = controller.show(title: "Space test", id: "spaces", progress: 0.2, estimatedMinutes: 25, type: .task)
        controller.collapseAllToPet(animated: false)
        let bell = try petPanel()
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        controller.handleActiveSpaceChange()
        try await Task.sleep(nanoseconds: 250_000_000)
        bell.orderOut(nil) // A later transition ordering can supersede the notification's first show.
        XCTAssertFalse(bell.isVisible)
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertTrue(bell.isVisible)
        XCTAssertEqual(bell.alphaValue, 1)
        XCTAssertTrue(bell.isOnActiveSpace)
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.processIdentifier, foreground)
        XCTAssertFalse(bell.isKeyWindow)
        XCTAssertEqual(controller.activeTimerCountForTesting, 1)
        XCTAssertEqual(controller.activeItem(for: "spaces")?.progress, 0.2)
    }

    func testSpaceRecoverySurvivesLaterApplicationDeactivationCollapse() async throws {
        let suite = "MiniProgressSpaces.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let controller = MiniProgressController(defaults: defaults)
        defer { controller.closeAll(); defaults.removePersistentDomain(forName: suite) }
        _ = controller.show(title: "Full screen", id: "spaces", progress: 0.2, estimatedMinutes: 25, type: .task)
        let model = try XCTUnwrap(controller.viewModelForTesting(id: "spaces"))
        model.draftNote = "Preserve across Spaces"
        controller.handleActiveSpaceChange()
        // AppDelegate.applicationDidResignActive can collapse again during the transition.
        controller.collapseAllToPet()
        let bell = try petPanel()
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        try await Task.sleep(nanoseconds: 250_000_000)
        bell.orderOut(nil) // Emulate final ordering in the destination full-screen Space.
        try await Task.sleep(nanoseconds: 1_000_000_000)

        XCTAssertTrue(bell.isVisible, "A later app-deactivation collapse must not discard every pending Space recovery")
        XCTAssertTrue(bell.isOnActiveSpace)
        XCTAssertFalse(bell.isKeyWindow)
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.processIdentifier, foreground)
        XCTAssertEqual(controller.activeTimerCountForTesting, 1)
        XCTAssertEqual(model.draftNote, "Preserve across Spaces")
    }

    func testAppSwitchRecoversHiddenBellWithoutSpaceChangeOrTakingFocus() async throws {
        let suite = "MiniProgressAppSwitch.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let controller = MiniProgressController(defaults: defaults)
        defer { controller.closeAll(); defaults.removePersistentDomain(forName: suite) }
        _ = controller.show(title: "App switch", id: "switch", progress: 0.2, estimatedMinutes: 25, type: .task)
        let model = try XCTUnwrap(controller.viewModelForTesting(id: "switch"))
        model.draftNote = "Keep this draft"
        controller.collapseAllToPet(animated: false)
        let bell = try petPanel()
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let key = NSApp.keyWindow
        bell.orderOut(nil)

        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertTrue(bell.isVisible, "Switching apps must recover the bell even when the desktop Space stays the same")
        bell.orderOut(nil) // The new app can finish ordering windows after activation.
        try await Task.sleep(nanoseconds: 1_000_000_000)

        XCTAssertTrue(bell.isVisible)
        XCTAssertEqual(bell.alphaValue, 1)
        XCTAssertTrue(bell.isOnActiveSpace)
        XCTAssertFalse(bell.isKeyWindow)
        XCTAssertTrue(NSApp.keyWindow === key)
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.processIdentifier, foreground)
        XCTAssertEqual(controller.activeTimerCountForTesting, 1)
        XCTAssertEqual(controller.activeItem(for: "switch")?.progress, 0.2)
        XCTAssertEqual(model.draftNote, "Keep this draft")
    }

    func testAppSwitchRecoveryRespectsNewerSelectorAndExpandedDrafts() async throws {
        let suite = "MiniProgressAppSwitch.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let controller = MiniProgressController(defaults: defaults)
        defer { controller.closeAll(); defaults.removePersistentDomain(forName: suite) }
        for id in ["first", "second"] {
            _ = controller.show(title: id, id: id, progress: 0.2, estimatedMinutes: 25, type: .task)
        }
        controller.collapseAllToPet(animated: false)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        controller.showPetSelector()
        let bell = try petPanel()
        try await Task.sleep(nanoseconds: 1_200_000_000)
        XCTAssertTrue(controller.isPetSelectorVisibleForTesting)
        XCTAssertEqual(bell.frame.size, MiniProgressLayout.petSelectorSize(taskCount: 2))

        controller.collapseAllToPet(animated: false)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        controller.restoreTask(id: "first")
        let expanded = try panel(controller, id: "first")
        let model = try XCTUnwrap(controller.viewModelForTesting(id: "first"))
        model.draftNote = "Still editing"
        model.draftProgress = 0.45
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        try await Task.sleep(nanoseconds: 1_200_000_000)
        XCTAssertEqual(controller.visibleTaskIDForTesting, "first")
        XCTAssertTrue(expanded.isVisible)
        XCTAssertEqual(expanded.alphaValue, 1)
        XCTAssertEqual(expanded.frame.size, MiniProgressLayout.expandedSize)
        XCTAssertFalse(bell.isVisible)
        XCTAssertEqual(model.draftNote, "Still editing")
        XCTAssertEqual(model.draftProgress, 0.45)
        XCTAssertEqual(controller.activeTimerCountForTesting, 2)
    }

    func testAppSwitchRecoveryCannotReopenClosedSession() async throws {
        let suite = "MiniProgressAppSwitch.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let controller = MiniProgressController(defaults: defaults)
        defer { controller.closeAll(); defaults.removePersistentDomain(forName: suite) }
        _ = controller.show(title: "Close", id: "close", progress: 0.2, estimatedMinutes: 25, type: .task)
        controller.collapseAllToPet(animated: false)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        controller.closeAll()
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        try await Task.sleep(nanoseconds: 1_200_000_000)
        XCTAssertFalse(controller.isPetVisibleForTesting)
        XCTAssertNil(controller.visibleTaskIDForTesting)
        XCTAssertEqual(controller.activeTimerCountForTesting, 0)
    }

    func testAppSwitchRecoveryWaitsForWakeBeforeRestoringHiddenBell() async throws {
        let suite = "MiniProgressAppSwitch.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let controller = MiniProgressController(defaults: defaults)
        defer { controller.closeAll(); defaults.removePersistentDomain(forName: suite) }
        _ = controller.show(title: "Sleep", id: "sleep", progress: 0.2, estimatedMinutes: 25, type: .task)
        controller.collapseAllToPet(animated: false)
        let bell = try petPanel()
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        controller.prepareForSleep()
        bell.orderOut(nil)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        try await Task.sleep(nanoseconds: 1_200_000_000)
        XCTAssertFalse(bell.isVisible)
        XCTAssertEqual(controller.activeTimerCountForTesting, 0)

        controller.resumeAfterWake()
        // Wake moves the bell to a new window, so it joins every Space again.
        let wokenBell = try petPanel()
        XCTAssertFalse(wokenBell === bell)
        wokenBell.orderOut(nil)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertTrue(wokenBell.isVisible)
        XCTAssertEqual(controller.activeTimerCountForTesting, 1)
    }

    func testSpaceRecoveryCannotReopenClosedSessions() async throws {
        let suite = "MiniProgressSpaces.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let controller = MiniProgressController(defaults: defaults)
        defer { controller.closeAll(); defaults.removePersistentDomain(forName: suite) }
        _ = controller.show(title: "Space test", id: "spaces", progress: 0.2, estimatedMinutes: 25, type: .task)
        controller.handleActiveSpaceChange()
        controller.closeAll()
        try await Task.sleep(nanoseconds: 1_200_000_000)
        XCTAssertFalse(controller.isPetVisibleForTesting)
        XCTAssertEqual(controller.activeTimerCountForTesting, 0)
    }

    func testDeferredFocusRetryRespectsHiddenWindow() async throws {
        _ = NSApplication.shared
        let window = InteractivePanel(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        WindowPresenter.bringToFront(window, level: .floating)
        window.orderOut(nil)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(window.isVisible)
    }
}
