import SwiftUI
import AppKit

private final class DashboardWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Widths that let Dashboard narrow with its window while text and controls keep their size.
enum DashboardWindowLayout {
    static let minimumSize = NSSize(width: 760, height: 640)
    private static let deadlineColumnWidths: ClosedRange<CGFloat> = 260...310

    /// The Deadlines column keeps about the same share of the window until it reaches a readable minimum.
    static func deadlineColumnWidth(in windowWidth: CGFloat) -> CGFloat {
        min(max((windowWidth * 0.24).rounded(), deadlineColumnWidths.lowerBound), deadlineColumnWidths.upperBound)
    }

    /// Below these widths, task rows wrap their details instead of shortening them past recognition.
    static func usesCompactRows(deadlineColumnWidth width: CGFloat) -> Bool { width < 300 }
    static func usesCompactRows(contentWidth width: CGFloat) -> Bool { width < 700 }

    /// The title bar already names the app, so a narrow toolbar leaves its name out.
    static func showsToolbarTitle(in windowWidth: CGFloat) -> Bool { windowWidth >= 900 }
}

final class DashboardWindowController: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = DashboardWindowController()

    @Published private(set) var presentationID = UUID()
    @Published private(set) var isDeadlineColumnVisible = true
    @Published private(set) var homePresentationID = UUID()
    private var window: NSWindow?
    /// How much the window narrowed when the Deadlines column closed, so reopening it restores the width.
    private var closedColumnWidth: CGFloat = 0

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
            let fullWidth: CGFloat = isDeadlineColumnVisible ? 1491 : 1180
            let size = NSSize(
                width: min(fullWidth, max(DashboardWindowLayout.minimumSize.width,
                                          (screen ?? NSScreen.main)?.visibleFrame.width ?? fullWidth)),
                height: 760
            )
            let hosting = NSHostingView(rootView: DashboardView())
            hosting.sizingOptions = []
            let newWindow = DashboardWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            newWindow.setHostedContent(hosting)
            newWindow.isOpaque = false
            newWindow.backgroundColor = .clear
            newWindow.titlebarAppearsTransparent = true
            newWindow.title = "TaskReminder"
            newWindow.tabbingMode = .disallowed
            newWindow.minSize = DashboardWindowLayout.minimumSize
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
        if let window, !window.styleMask.contains(.fullScreen) {
            var frame = window.frame
            let minimumWidth = window.minSize.width
            if visible {
                frame.size.width += closedColumnWidth
            } else {
                let columnWidth = DashboardWindowLayout.deadlineColumnWidth(in: frame.width) + 1
                frame.size.width = max(minimumWidth, frame.width - columnWidth)
                closedColumnWidth = window.frame.width - frame.width
            }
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
