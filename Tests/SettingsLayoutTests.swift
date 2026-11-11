import XCTest
import SwiftUI
@testable import TaskReminder

@MainActor
final class SettingsLayoutTests: XCTestCase {
    private func nodes(_ root: Any) -> [AnyObject] {
        let object = root as AnyObject
        return [object] + (object.accessibilityChildren?() ?? []).flatMap { nodes($0) }
    }

    private func settle() async { try? await Task.sleep(nanoseconds: 150_000_000) }

    private func host(width: CGFloat = 740, scheme: ColorScheme = .light) async -> NSWindow {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        for attribute in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: true), with: attribute)
        }
        let window = NSWindow(contentRect: NSRect(x: 50, y: 50, width: width, height: 560),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: SettingsView().preferredColorScheme(scheme))
        hosting.sizingOptions = []
        window.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: 560)
        window.makeKeyAndOrderFront(nil)
        await settle()
        return window
    }

    private func find(_ identifier: String, in window: NSWindow) throws -> AnyObject {
        let disclosures = ["settings-task-filters": "Task filters", "settings-dnd": "Do Not Disturb",
            "settings-feedback": "Sound & feedback", "settings-habits": "Habits", "settings-history": "History & app info"]
        if let label = disclosures[identifier] {
            return try XCTUnwrap(nodes(window).first {
                $0.accessibilityRole?() == .disclosureTriangle && ($0.accessibilityLabel?() ?? "").hasPrefix(label)
            }, label)
        }
        return try XCTUnwrap(nodes(window).first { $0.accessibilityIdentifier?() == identifier }, identifier)
    }

    private func press(_ identifier: String, in window: NSWindow) async throws {
        let element = try find(identifier, in: window)
        XCTAssertTrue(element.accessibilityPerformPress?() ?? false, identifier)
        await settle()
    }

    private func capture(_ window: NSWindow, name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["TASKREMINDER_UI_OUTPUT"] else { return }
        let view = try XCTUnwrap(window.contentView)
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
    }

    func testCommonSettingsStayVisibleAtNarrowAndWideWidths() async throws {
        for width: CGFloat in [560, 740] {
            for scheme in [ColorScheme.light, .dark] {
                let window = await host(width: width, scheme: scheme)
                defer { window.close() }
                for label in ["Days before deadline", "Reminder interval", "Snooze delay", "Automatic reminders start", "Automatic reminders end"] {
                    let control = try XCTUnwrap(nodes(window).first { $0.accessibilityLabel?() == label }, label)
                    let frame = control.accessibilityFrame?() ?? .zero
                    XCTAssertGreaterThan(frame.width, 20)
                    XCTAssertLessThanOrEqual(frame.maxX, window.frame.maxX)
                }
                XCTAssertFalse(nodes(window).contains { $0.accessibilityIdentifier?() == "settings-habit-add" })
                XCTAssertFalse(nodes(window).contains { $0.accessibilityIdentifier?() == "settings-clear-history" })
                try capture(window, name: "settings-\(Int(width))-\(scheme == .dark ? "dark" : "light")")
            }
        }
    }

    func testSecondaryControlsAndQuietTimeEditingRemainReachable() async throws {
        let settings = SettingsManager.shared.settings
        let oldDays = settings.daysBeforeDeadline, oldSlots = settings.dndSlots
        defer { settings.daysBeforeDeadline = oldDays; settings.dndSlots = oldSlots }
        let window = await host()
        defer { window.attachedSheet?.close(); window.close() }
        let before = settings.daysBeforeDeadline
        let days = try XCTUnwrap(nodes(window).first { $0.accessibilityLabel?() == "Days before deadline" })
        if before < 30 { XCTAssertTrue(days.accessibilityPerformIncrement?() ?? false) }
        else { XCTAssertTrue(days.accessibilityPerformDecrement?() ?? false) }
        await settle()
        XCTAssertNotEqual(settings.daysBeforeDeadline, before)

        try await press("settings-task-filters", in: window)
        _ = try find("settings-only-must-do", in: window)
        try await press("settings-task-filters", in: window)
        try await press("settings-dnd", in: window)
        try await press("settings-dnd-add", in: window)
        try await press("settings-dnd-save", in: window)
        XCTAssertEqual(settings.dndSlots.count, oldSlots.count + 1)
        let added = try XCTUnwrap(settings.dndSlots.last)
        try await press("settings-dnd-remove-\(added.id.uuidString)", in: window)
        XCTAssertEqual(settings.dndSlots, oldSlots)
        try await press("settings-dnd", in: window)
        try await press("settings-feedback", in: window)
        _ = try find("settings-sound-enabled", in: window)
        try await press("settings-feedback", in: window)
        try await press("settings-habits", in: window)
        _ = try find("settings-habit-add", in: window)
        try await press("settings-habits", in: window)
        try await press("settings-history", in: window)
        _ = try find("settings-clear-history", in: window)
        // The destructive action itself is never invoked by this presentation test.
        try capture(window, name: "settings-history")
    }
}
