import SwiftUI
import AppKit

private final class DashboardWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class DashboardWindowController: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = DashboardWindowController()

    @Published private(set) var presentationID = UUID()
    private var window: NSWindow?

    override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(applicationDidUnhide),
            name: NSApplication.didUnhideNotification, object: nil
        )
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func applicationDidUnhide(_ notification: Notification) {
        guard window?.isVisible == true, window?.isMiniaturized == false else { return }
        presentationID = UUID()
    }

    func showWindow() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.showWindow() }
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
            presentationID = UUID()
        }
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        guard let restoredWindow = notification.object as? NSWindow,
              restoredWindow === window else { return }
        presentationID = UUID()
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let dashboardWindow = notification.object as? NSWindow,
              dashboardWindow === window else { return }
        dashboardWindow.level = .normal
    }
}
