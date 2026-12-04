import AppKit

extension NSWindow {
    /// Keeps the hosting view inside a plain content view. As the content view itself, it would
    /// replace the window's `minSize`, letting the window shrink past what its layout supports.
    func setHostedContent(_ hosting: NSView) {
        let container = NSView(frame: NSRect(origin: .zero, size: contentLayoutRect.size))
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        contentView = container
    }
}

enum WindowPresenter {
    static func bringToFront(
        _ window: NSWindow,
        level: NSWindow.Level,
        makeMain: Bool = false
    ) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async {
                bringToFront(window, level: level, makeMain: makeMain)
            }
            return
        }

        // Nonactivating panels take keyboard focus without raising the dashboard.
        let activatesApplication = !(window is NSPanel && window.styleMask.contains(.nonactivatingPanel))
        if activatesApplication {
            NSApp.activate(ignoringOtherApps: true)
        }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        // Popups such as planned reminders must never hide behind focus mode's full-screen timer.
        window.level = FocusModeController.shared.isOpen && level.rawValue >= NSWindow.Level.modalPanel.rawValue
            ? max(level, FocusModeController.popupLevel) : level
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        if makeMain && window.canBecomeMain {
            window.makeMain()
        }

        DispatchQueue.main.async {
            // A collapse/close after this request owns the latest visibility decision.
            guard window.isVisible else { return }
            if activatesApplication {
                NSApp.activate(ignoringOtherApps: true)
            }
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
            if makeMain && window.canBecomeMain {
                window.makeMain()
            }
        }
    }
}
