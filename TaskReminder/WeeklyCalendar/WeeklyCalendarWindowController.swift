import SwiftUI
import AppKit

private final class WeeklyCalendarWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class WeeklyCalendarWindowController: NSObject, NSWindowDelegate {
    static let shared = WeeklyCalendarWindowController()
    private(set) var window: NSWindow?
    private let navigation: CalendarNavigation
    private let usesLiveData: Bool
    init(navigation: CalendarNavigation? = nil, usesLiveData: Bool = true) {
        self.navigation = navigation ?? .shared; self.usesLiveData = usesLiveData
        super.init()
    }
    var isVisible: Bool { window?.isVisible == true }

    func closeWindow() { window?.close() }

    func showWindow(on date: Date? = nil, view: CalendarDisplayMode? = nil, showTasks: Bool? = nil) {
        navigation.open(on: date, mode: view, showTasks: showTasks)
        if window == nil {
            let size = NSSize(width: 1320, height: 820)
            let hosting = NSHostingView(rootView: WeeklyCalendarView(navigation: navigation, usesLiveData: usesLiveData))
            hosting.frame = NSRect(origin: .zero, size: size)
            let window = WeeklyCalendarWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.contentView = hosting
            window.isOpaque = false
            window.backgroundColor = .clear
            window.titlebarAppearsTransparent = true
            window.title = "TaskReminder Calendar"
            window.minSize = NSSize(width: 900, height: 620)
            window.isMovableByWindowBackground = false
            window.tabbingMode = .disallowed
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            window.delegate = self
            window.center()
            self.window = window
        }
        if let window {
            WindowPresenter.bringToFront(window, level: .normal, makeMain: true)
        }

    }

    func windowDidResignKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === self.window else { return }
        window.level = .normal
    }
}
