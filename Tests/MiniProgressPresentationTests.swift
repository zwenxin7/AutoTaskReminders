import XCTest
import SwiftUI
@testable import TaskReminder

@MainActor
final class MiniProgressPresentationTests: XCTestCase {
    private func panel(_ controller: MiniProgressController, id: String) throws -> NSPanel {
        try XCTUnwrap(NSApp.windows.compactMap { $0 as? NSPanel }.first {
            ($0.contentView as? NSHostingView<MiniProgressView>)?.rootView.model === controller.viewModelForTesting(id: id)
        })
    }

    func testReopeningBeforeCollapseCompletesKeepsExpandedWindowVisible() async throws {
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
        XCTAssertEqual(window.frame.size, MiniProgressLayout.expandedSize)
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
        XCTAssertEqual(window.frame.size, MiniProgressLayout.expandedSize)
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
        controller.showPetSelector()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(window.alphaValue, 1, accuracy: 0.01)
        XCTAssertEqual(window.frame.size, MiniProgressLayout.expandedSize)
    }

    func testOpeningTimerAndTaskSelectorPreservesForegroundApplication() async throws {
        _ = NSApplication.shared
        NSApp.deactivate()
        try await Task.sleep(nanoseconds: 50_000_000)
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
