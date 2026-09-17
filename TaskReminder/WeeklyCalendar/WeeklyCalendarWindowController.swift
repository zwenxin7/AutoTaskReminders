import SwiftUI
import AppKit

private final class WeeklyCalendarWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class WeeklyCalendarWindowController: NSObject, NSWindowDelegate {
    static let shared = WeeklyCalendarWindowController()
    private var window: NSWindow?

    func showWindow() {
        if window == nil {
            let size = NSSize(width: 1320, height: 820)
            let hosting = NSHostingView(rootView: WeeklyCalendarView())
            hosting.frame = NSRect(origin: .zero, size: size)
            let window = WeeklyCalendarWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.contentView = hosting
            window.title = "TaskReminder Weekly Calendar"
            window.minSize = NSSize(width: 1050, height: 680)
            window.tabbingMode = .disallowed
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            window.delegate = self
            window.center()
            self.window = window
        }
        if let window {
            WindowPresenter.bringToFront(window, level: .modalPanel, makeMain: true)
        }
        Task { @MainActor in await LongTermCoordinator.shared.refreshCalendar() }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === self.window else { return }
        window.level = .normal
    }
}
