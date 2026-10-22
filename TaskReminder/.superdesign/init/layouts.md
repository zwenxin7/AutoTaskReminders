# Native macOS window layouts

Dashboard uses a top segmented navigation, list cards in two columns, and a right deadline column. Popups are independent windows. No web router.

## Dashboard/DashboardWindowController.swift
```swift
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
            let columnWidth = isDeadlineColumnVisible ? Self.deadlineColumnWidth + 1 : 0
            let minimumWidth = 980 + columnWidth
            let size = NSSize(
                width: min(1180 + columnWidth, max(minimumWidth, NSScreen.main?.visibleFrame.width ?? 1491)),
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

```

## Popup/InteractivePanel.swift
```swift
import AppKit
import SwiftUI

final class InteractivePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

enum TextInputIdentifier: String, CaseIterable {
    case habitName = "text-input.habit-name"
    case miniProgressNote = "text-input.mini-progress-note"
    case quickTodoAdd = "text-input.quick-todo-add"
    case quickTodoTitle = "text-input.quick-todo-title"
    case reminderDaysBeforeDeadline = "text-input.reminder-days-before-deadline"
}

struct WindowFocusActivator: NSViewRepresentable {
    let onWindowReady: (NSWindow) -> Void

    func makeNSView(context: Context) -> WindowFocusView {
        let view = WindowFocusView()
        view.onWindowReady = onWindowReady
        return view
    }

    func updateNSView(_ nsView: WindowFocusView, context: Context) {
        nsView.onWindowReady = onWindowReady
    }
}

final class WindowFocusView: NSView {
    var onWindowReady: ((NSWindow) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window else { return }
            self.onWindowReady?(window)
        }
    }
}

```