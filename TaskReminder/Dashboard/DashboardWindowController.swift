import SwiftUI
import AppKit

private final class DashboardWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class DashboardWindowController: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = DashboardWindowController()
    static let deadlineColumnWidth: CGFloat = 310

    @Published private(set) var presentationID = UUID()
    @Published private(set) var isDeadlineColumnVisible = true
    @Published private(set) var homePresentationID = UUID()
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

    func showWindow(on screen: NSScreen? = nil, showHome: Bool = false) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.showWindow(on: screen, showHome: showHome) }
            return
        }
        if showHome { homePresentationID = UUID() }
        let isNewWindow = window == nil
        if window == nil {
            let columnWidth = isDeadlineColumnVisible ? Self.deadlineColumnWidth + 1 : 0
            let minimumWidth = 980 + columnWidth
            let size = NSSize(
                width: min(1180 + columnWidth, max(minimumWidth, (screen ?? NSScreen.main)?.visibleFrame.width ?? 1491)),
                height: 760
            )
            let hosting = NSHostingView(rootView: DashboardView())
            // Explicit window bounds let closing the column shrink past the previous SwiftUI minimum.
            hosting.sizingOptions = []
            hosting.frame = NSRect(origin: .zero, size: size)
            let newWindow = DashboardWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            newWindow.contentView = hosting
            newWindow.isOpaque = false
            newWindow.backgroundColor = .clear
            newWindow.titlebarAppearsTransparent = true
            newWindow.title = "TaskReminder"
            newWindow.tabbingMode = .disallowed
            newWindow.minSize = NSSize(width: minimumWidth, height: 640)
            newWindow.isReleasedWhenClosed = false
            newWindow.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            newWindow.delegate = self
            newWindow.center()
            window = newWindow
        }
        if let window {
            if let screen, !window.styleMask.contains(.fullScreen) {
                window.collectionBehavior.insert(.canJoinAllApplications)
                if isNewWindow || window.screen != screen {
                    let bounds = screen.visibleFrame
                    let size = NSSize(width: min(window.frame.width, max(bounds.width, window.minSize.width)),
                                      height: min(window.frame.height, max(bounds.height, window.minSize.height)))
                    let frame = NSRect(x: max(bounds.minX, bounds.midX - size.width / 2),
                                       y: max(bounds.minY, bounds.midY - size.height / 2),
                                       width: size.width, height: size.height)
                    window.setFrame(frame, display: false)
                }
            }
            WindowPresenter.bringToFront(window, level: .modalPanel, makeMain: true)
            presentationID = UUID()
        }
    }

    func setDeadlineColumnVisible(_ visible: Bool) {
        guard visible != isDeadlineColumnVisible else { return }
        let columnWidth = Self.deadlineColumnWidth + 1
        let minimumWidth = 980 + (visible ? columnWidth : 0)
        window?.minSize = NSSize(width: minimumWidth, height: 640)
        if let window, !window.styleMask.contains(.fullScreen) {
            var frame = window.frame
            frame.size.width = max(minimumWidth, frame.width + (visible ? columnWidth : -columnWidth))
            if let screen = window.screen?.visibleFrame {
                frame.size.width = min(frame.width, max(minimumWidth, screen.width))
                frame.origin.x = max(screen.minX, min(frame.minX, screen.maxX - frame.width))
            }
            window.setFrame(frame, display: true)
        }
        isDeadlineColumnVisible = visible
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
