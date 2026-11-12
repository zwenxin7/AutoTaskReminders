import XCTest
import AppKit
@testable import TaskReminder

@MainActor
final class EdgeDeadlineHoverRecoveryTests: XCTestCase {
    private let outside = NSPoint(x: 10_000_000, y: 10_000_000)
    private func wait(_ seconds: Double) async throws { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

    private func fixture() throws -> (EdgeDeadlinesWindowController, NSPanel, AppHealthState, Pointer) {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let pointer = Pointer(location: outside)
        let health = AppHealthState(storage: .ready(lastSuccess: Date()), reminders: .ready(lastSuccess: Date()), lifecycle: .running)
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        let controller = EdgeDeadlinesWindowController(health: health, lookupTask: { TaskItem(id: $0) }, performStart: { _ in true },
            screens: { [screen] }, pointerState: { .init(location: pointer.location, buttons: pointer.buttons) })
        controller.start()
        let handle = try XCTUnwrap(NSApp.windows.first { !before.contains(ObjectIdentifier($0)) } as? NSPanel)
        // Emulate the reported state: the native handle remains visible, but AppKit delivers no boundary events.
        handle.ignoresMouseEvents = true
        return (controller, handle, health, pointer)
    }
    private func hoverPoint(_ handle: NSPanel) -> NSPoint { NSPoint(x: handle.frame.minX + 2, y: handle.frame.midY) }
    private func drawer(excluding handle: NSPanel, before: Set<ObjectIdentifier>) -> NSWindow? {
        NSApp.windows.first { $0 !== handle && !before.contains(ObjectIdentifier($0)) }
    }
    final class Pointer {
        var location: NSPoint
        var buttons = 0
        init(location: NSPoint) { self.location = location }
    }

    func testVisibleHandleRecoversWithoutMouseEnteredOrExitedAndPreservesFocus() async throws {
        let (controller, handle, _, pointer) = try fixture()
        defer { controller.stop() }
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        let key = NSApp.keyWindow
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        pointer.location = hoverPoint(handle)
        try await wait(0.45)
        XCTAssertTrue(controller.presentation.isPresented, "A lost mouseEntered must not permanently disable a visible handle")
        let panel = try XCTUnwrap(drawer(excluding: handle, before: before))
        panel.ignoresMouseEvents = true
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(NSApp.keyWindow === key)
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.processIdentifier, foreground)
        pointer.location = outside
        try await wait(0.8)
        XCTAssertFalse(controller.presentation.isPresented, "A lost mouseExited must not leave the drawer stuck open")
        XCTAssertFalse(panel.isVisible)
        pointer.location = hoverPoint(handle)
        try await wait(0.45)
        XCTAssertTrue(controller.presentation.isPresented)
    }

    func testExplicitDismissalWaitsForPointerExitBeforeAnotherHoverOpen() async throws {
        let (controller, handle, _, pointer) = try fixture()
        defer { controller.stop() }
        pointer.location = hoverPoint(handle)
        try await wait(0.45)
        XCTAssertTrue(controller.presentation.isPresented)
        XCTAssertTrue(controller.startTask(id: "current"))
        try await wait(0.5)
        XCTAssertFalse(controller.presentation.isPresented, "A fallback must not undo explicit close/start while the pointer stays on the handle")
        pointer.location = outside
        try await wait(0.2)
        pointer.location = hoverPoint(handle)
        try await wait(0.45)
        XCTAssertTrue(controller.presentation.isPresented)
    }

    func testDraggingSleepAndStopCannotTriggerDelayedHover() async throws {
        let (controller, handle, health, pointer) = try fixture()
        defer { controller.stop() }
        pointer.buttons = 1
        pointer.location = hoverPoint(handle)
        try await wait(0.4)
        XCTAssertFalse(controller.presentation.isPresented)
        pointer.buttons = 0
        try await wait(0.05)
        health.setLifecycle(.sleeping)
        try await wait(0.4)
        XCTAssertFalse(controller.presentation.isPresented)
        XCTAssertFalse(handle.isVisible)
        pointer.location = outside
        health.setLifecycle(.running)
        try await wait(0.2)
        pointer.location = hoverPoint(handle)
        try await wait(0.45)
        XCTAssertTrue(controller.presentation.isPresented)
        controller.stop()
        try await wait(0.5)
        XCTAssertFalse(controller.presentation.isPresented)
        XCTAssertFalse(handle.isVisible)
    }

    func testForegroundApplicationChangeRestoresHandleWithoutOpeningDrawer() async throws {
        let (controller, handle, _, _) = try fixture()
        defer { controller.stop() }
        let key = NSApp.keyWindow
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        handle.orderOut(nil)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        try await wait(0.2)
        XCTAssertTrue(handle.isVisible, "App-switch recovery must not depend on a Space transition or app relaunch")
        XCTAssertFalse(controller.presentation.isPresented)
        XCTAssertTrue(NSApp.keyWindow === key)
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.processIdentifier, foreground)
    }

    func testRepeatedAppChangesAndLayoutEventsStayInteractiveWithoutRelaunch() async throws {
        let (controller, handle, _, pointer) = try fixture()
        defer { controller.stop() }
        let view = try XCTUnwrap(handle.contentView)
        let exit = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseExited, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: handle.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        for cycle in 0..<3 {
            pointer.location = outside
            try await wait(0.2)
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
            view.updateTrackingAreas()
            pointer.location = hoverPoint(handle)
            try await wait(0.1)
            view.mouseExited(with: exit) // AppKit can rebuild/exit tracking even though the sampled cursor stayed inside.
            try await wait(0.3)
            XCTAssertTrue(controller.presentation.isPresented, "Hover must still work after foreground/layout cycle \(cycle)")
            XCTAssertTrue(controller.startTask(id: "cycle-\(cycle)"))
            try await wait(0.25)
            XCTAssertFalse(controller.presentation.isPresented)
        }
        controller.stop()
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        try await wait(0.2)
        XCTAssertFalse(handle.isVisible, "A stopped controller must remove its app-switch observer")
    }

    func testLayoutDoesNotReplaceAnAlwaysActiveTrackingArea() throws {
        let (controller, handle, _, _) = try fixture()
        defer { controller.stop() }
        let view = try XCTUnwrap(handle.contentView)
        view.updateTrackingAreas()
        let original = try XCTUnwrap(view.trackingAreas.last { ($0.owner as? NSView) === view && $0.options.contains(.activeAlways) && $0.options.contains(.inVisibleRect) })
        for _ in 0..<4 { view.updateTrackingAreas() }
        XCTAssertTrue(view.trackingAreas.contains { $0 === original }, "Rebuilding a live tracking area loses boundary state while the pointer is already inside")
    }
}
