import AppKit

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

        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.level = level
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        if makeMain && window.canBecomeMain {
            window.makeMain()
        }

        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
            if makeMain && window.canBecomeMain {
                window.makeMain()
            }
        }
    }
}
