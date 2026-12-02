import XCTest
import AppKit
import SwiftUI
@testable import TaskReminder

/// macOS can leave a long-lived floating panel off other apps' full-screen Spaces after sleep or
/// display changes. Tests can't create that state, so they make AppKit's answer say a given window
/// is off the current Space, and check that a new window takes its place with everything kept.
@MainActor
final class FloatingPanelPresenceTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        MiniProgressController.addGlobalClickMonitor = { _, _ in nil }
    }

    override func tearDown() {
        FloatingPanelPresence.isOnActiveSpace = { $0.isOnActiveSpace }
        super.tearDown()
    }

    private func wait(_ seconds: Double) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// Windows in `dropped` report that they aren't on the Space being shown.
    private func drop(_ windows: [NSWindow]) {
        let dropped = Set(windows.map(ObjectIdentifier.init))
        FloatingPanelPresence.isOnActiveSpace = { !dropped.contains(ObjectIdentifier($0)) && $0.isOnActiveSpace }
    }

    private func petPanel() throws -> NSPanel {
        try XCTUnwrap(NSApp.windows.compactMap { $0 as? NSPanel }.first {
            $0.isVisible && $0.contentView is NSHostingView<MiniProgressPetView>
        })
    }

    func testReplacementKeepsContentsSettingsAndVisibility() throws {
        _ = NSApplication.shared
        let old = InteractivePanel(contentRect: NSRect(x: 40, y: 40, width: 120, height: 60),
                                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        old.isReleasedWhenClosed = false
        old.isFloatingPanel = true
        old.level = .floating
        old.hidesOnDeactivate = false
        old.hasShadow = false
        old.isOpaque = false
        old.backgroundColor = .clear
        old.becomesKeyOnlyIfNeeded = true
        let content = NSView()
        old.contentView = content
        old.orderFrontRegardless()
        let frame = old.frame
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier

        let panel = FloatingPanelPresence.replacement(for: old)
        defer { panel.orderOut(nil) }

        XCTAssertFalse(panel === old)
        XCTAssertTrue(panel.contentView === content, "The contents, with their drafts, move to the new window")
        XCTAssertFalse(old.contentView === content)
        XCTAssertFalse(old.isVisible)
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertEqual(panel.frame, frame)
        XCTAssertEqual(panel.level, .floating)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertFalse(panel.hidesOnDeactivate)
        XCTAssertFalse(panel.hasShadow)
        XCTAssertTrue(panel.becomesKeyOnlyIfNeeded)
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.processIdentifier, foreground)
    }

    func testPillOffTheFullScreenSpaceIsReplacedKeepingTheSession() async throws {
        _ = NSApplication.shared
        let suite = "FloatingPanelPresence.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let controller = MiniProgressController(defaults: defaults)
        defer { controller.stopDesktopCompanion(); controller.closeAll(); defaults.removePersistentDomain(forName: suite) }
        controller.startDesktopCompanion { _ in }
        _ = controller.show(title: "Full screen", id: "full", progress: 0.3, estimatedMinutes: 25, type: .task)
        let model = try XCTUnwrap(controller.viewModelForTesting(id: "full"))
        model.draftNote = "Keep this note"
        controller.collapseAllToPet(animated: false)
        let stale = try petPanel()
        let content = stale.contentView
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        drop([stale])

        controller.handleActiveSpaceChange()
        try await wait(1.4)

        let pill = try petPanel()
        XCTAssertFalse(pill === stale, "A pill macOS left off the Space is replaced, like a relaunch would")
        XCTAssertTrue(pill.contentView === content)
        XCTAssertFalse(stale.isVisible)
        XCTAssertFalse(pill.isKeyWindow)
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.processIdentifier, foreground)
        XCTAssertEqual(controller.activeTimerCountForTesting, 1)
        XCTAssertEqual(controller.activeItem(for: "full")?.progress, 0.3)
        XCTAssertEqual(model.draftNote, "Keep this note")
    }

    func testPillOnTheSpaceIsKeptAndWakeGivesANewOne() async throws {
        _ = NSApplication.shared
        let suite = "FloatingPanelPresence.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let controller = MiniProgressController(defaults: defaults)
        defer { controller.stopDesktopCompanion(); controller.closeAll(); defaults.removePersistentDomain(forName: suite) }
        controller.startDesktopCompanion { _ in }
        let pill = try petPanel()

        controller.handleActiveSpaceChange()
        try await wait(1.4)
        XCTAssertTrue(try petPanel() === pill, "A pill that is on the Space keeps its window")

        controller.prepareForSleep()
        controller.resumeAfterWake()
        try await wait(0.2)
        let woken = try petPanel()
        XCTAssertFalse(woken === pill, "Wake starts from a new window, which joins every Space")
        XCTAssertTrue(woken.isVisible)
        XCTAssertFalse(pill.isVisible)
    }

    func testTimerOffTheFullScreenSpaceOpensInANewWindowWithItsDraft() async throws {
        _ = NSApplication.shared
        let suite = "FloatingPanelPresence.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let controller = MiniProgressController(defaults: defaults)
        defer { controller.closeAll(); defaults.removePersistentDomain(forName: suite) }
        _ = controller.show(title: "Timer", id: "timer", progress: 0.4, estimatedMinutes: 25, type: .task)
        let model = try XCTUnwrap(controller.viewModelForTesting(id: "timer"))
        model.draftNote = "Unsaved"
        controller.collapseAllToPet(animated: false)
        try await wait(0.3)
        let stale = try XCTUnwrap(NSApp.windows.first {
            ($0.contentView as? NSHostingView<MiniProgressView>)?.rootView.model === model
        })
        drop([stale])

        controller.restoreTask(id: "timer")
        try await wait(0.4)

        let window = try XCTUnwrap(NSApp.windows.first {
            ($0.contentView as? NSHostingView<MiniProgressView>)?.rootView.model === model
        })
        XCTAssertFalse(window === stale)
        XCTAssertTrue(window.isVisible)
        XCTAssertFalse(stale.isVisible)
        XCTAssertEqual(controller.visibleTaskIDForTesting, "timer")
        XCTAssertEqual(model.draftNote, "Unsaved")
        controller.collapseAllToPet(animated: false)
        XCTAssertFalse(window.isVisible, "The new window is the one the controller folds")
    }

    func testAddWindowOffTheFullScreenSpaceOpensInANewWindowWithItsDraft() async throws {
        _ = NSApplication.shared
        let suite = "FloatingPanelPresence.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let controller = MiniProgressController(defaults: defaults)
        let add = AddTaskController.shared
        let original = (add.companion, add.loadLists)
        add.companion = controller
        add.loadLists = { ([ReminderListSnapshot(calendarIdentifier: "inbox", title: "Inbox")], "inbox") }
        defer {
            add.close(); add.clear()
            (add.companion, add.loadLists) = original
            controller.stopDesktopCompanion(); controller.closeAll()
            defaults.removePersistentDomain(forName: suite)
        }
        controller.startDesktopCompanion { _ in }
        add.open()
        add.draft.title = "Typed before sleep"
        add.close()
        let stale = try XCTUnwrap(add.panel)
        drop([stale])

        add.open()
        try await wait(0.2)

        let window = try XCTUnwrap(add.panel)
        XCTAssertFalse(window === stale)
        XCTAssertTrue(window.isVisible)
        XCTAssertFalse(stale.isVisible)
        XCTAssertTrue(add.owns(window))
        XCTAssertEqual(add.draft.title, "Typed before sleep")
        add.close()
        XCTAssertFalse(window.isVisible)
    }

    func testSidebarHandleOffTheFullScreenSpaceIsReplacedAndWakeGivesNewHandles() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let health = AppHealthState(storage: .ready(lastSuccess: Date()), reminders: .ready(lastSuccess: Date()),
                                    lifecycle: .running)
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        let controller = EdgeDeadlinesWindowController(health: health, lookupTask: { _ in nil }, performStart: { _ in false },
            screens: { [screen] }, pointerState: { .init(location: NSPoint(x: 10_000_000, y: 10_000_000)) })
        controller.start()
        defer { controller.stop() }
        func handle() throws -> NSWindow {
            try XCTUnwrap(NSApp.windows.first { !before.contains(ObjectIdentifier($0)) && $0.isVisible })
        }
        let stale = try handle()
        let frame = stale.frame
        drop([stale])

        controller.handleActiveSpaceChange()
        try await wait(1.4)

        let replaced = try handle()
        XCTAssertFalse(replaced === stale)
        XCTAssertFalse(stale.isVisible)
        XCTAssertEqual(replaced.frame, frame)
        XCTAssertTrue(replaced.collectionBehavior.contains(.fullScreenAuxiliary))

        health.setLifecycle(.sleeping)
        try await wait(0.05)
        XCTAssertFalse(replaced.isVisible)
        health.setLifecycle(.running)
        try await wait(0.05)
        let woken = try handle()
        XCTAssertFalse(woken === replaced, "Returning from sleep starts from a new handle")
        XCTAssertEqual(woken.frame, frame)
    }
}
