import SwiftUI
import AppKit

extension Notification.Name {
    static let dashboardShowReports = Notification.Name("TaskReminder.dashboardShowReports")
}

private final class DashboardWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class DashboardWindowController: NSObject, NSWindowDelegate {
    static let shared = DashboardWindowController()

    private var window: NSWindow?

    func showWindow(focusReports: Bool = false) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.showWindow(focusReports: focusReports) }
            return
        }
        if window == nil {
            let size = NSSize(width: 1180, height: 760)
            let hosting = NSHostingView(rootView: DashboardView())
            hosting.frame = NSRect(origin: .zero, size: size)
            let newWindow = DashboardWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            newWindow.contentView = hosting
            newWindow.title = "TaskReminder"
            newWindow.tabbingMode = .disallowed
            newWindow.minSize = NSSize(width: 980, height: 640)
            newWindow.isReleasedWhenClosed = false
            newWindow.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            newWindow.delegate = self
            newWindow.center()
            window = newWindow
        }
        if let window {
            WindowPresenter.bringToFront(window, level: .modalPanel, makeMain: true)
        }
        if focusReports {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .dashboardShowReports, object: nil)
            }
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let dashboardWindow = notification.object as? NSWindow,
              dashboardWindow === window else { return }
        dashboardWindow.level = .normal
    }
}
