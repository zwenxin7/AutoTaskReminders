import AppKit
import os

/// Keeps the desktop companion, its + window, timer panels and the sidebar on every Space,
/// including other apps' full-screen ones.
///
/// After a long run with sleep or display changes, macOS can leave a long-lived panel showing
/// on desktops but missing from full-screen Spaces. Ordering it in again doesn't bring it back;
/// a new window does, which is why relaunching the app used to be the only fix.
/// Call it on the main thread, like the panels it handles.
enum FloatingPanelPresence {
    static let logger = Logger(subsystem: "com.taskreminder.mac", category: "FloatingPanels")

    /// Replaceable in tests, which can't move a window off a real full-screen Space.
    static var isOnActiveSpace: (NSWindow) -> Bool = { $0.isOnActiveSpace }

    /// Re-applies what macOS may have dropped and orders the panel in without taking focus.
    /// Returns false when the panel still isn't on the Space being shown, so it needs `replacement(for:)`.
    @discardableResult
    static func reassert(_ panel: NSWindow, level: NSWindow.Level = .floating) -> Bool {
        panel.collectionBehavior = MiniProgressWindowPolicy.collectionBehavior
        panel.level = level
        panel.orderFrontRegardless()
        return isOnActiveSpace(panel)
    }

    /// A new panel with the same settings, frame and contents. The contents move across, so every
    /// draft, hover state and timer they hold stays as it was. The old panel is left hidden and empty.
    static func replacement(for old: NSPanel) -> NSPanel {
        let panel = InteractivePanel(contentRect: old.frame, styleMask: old.styleMask,
                                     backing: .buffered, defer: false)
        panel.isFloatingPanel = old.isFloatingPanel
        panel.level = old.level
        panel.hidesOnDeactivate = old.hidesOnDeactivate
        panel.collectionBehavior = MiniProgressWindowPolicy.collectionBehavior
        panel.becomesKeyOnlyIfNeeded = old.becomesKeyOnlyIfNeeded
        panel.isReleasedWhenClosed = false
        panel.isMovable = old.isMovable
        panel.isMovableByWindowBackground = old.isMovableByWindowBackground
        panel.titlebarAppearsTransparent = old.titlebarAppearsTransparent
        panel.titleVisibility = old.titleVisibility
        panel.isOpaque = old.isOpaque
        panel.backgroundColor = old.backgroundColor
        panel.hasShadow = old.hasShadow
        panel.animationBehavior = old.animationBehavior
        panel.alphaValue = old.alphaValue
        panel.delegate = old.delegate
        if let old = old as? InteractivePanel {
            panel.pillDragBandHeight = old.pillDragBandHeight
            panel.pillDragHandler = old.pillDragHandler
        }
        let wasVisible = old.isVisible
        let content = old.contentView
        old.delegate = nil
        old.orderOut(nil)
        old.contentView = NSView()
        panel.contentView = content
        panel.setFrame(old.frame, display: false)
        if wasVisible { panel.orderFrontRegardless() }
        return panel
    }

    /// One line per panel, so `log show` can tell a panel macOS dropped from a full-screen Space
    /// from one TaskReminder hid on purpose. Only names and flags are logged, never task text.
    static func record(_ event: String, _ panel: NSWindow?, name: String, rebuilt: Bool = false) {
        guard let panel else {
            logger.notice("\(event, privacy: .public) \(name, privacy: .public): no window")
            return
        }
        logger.notice("""
            \(event, privacy: .public) \(name, privacy: .public): visible=\(panel.isVisible) \
            onActiveSpace=\(isOnActiveSpace(panel)) joinsAllSpaces=\(panel.collectionBehavior.contains(.canJoinAllSpaces)) \
            fullScreenAuxiliary=\(panel.collectionBehavior.contains(.fullScreenAuxiliary)) \
            level=\(panel.level.rawValue) alpha=\(panel.alphaValue) rebuilt=\(rebuilt)
            """)
    }

    static func note(_ message: String) {
        logger.notice("\(message, privacy: .public)")
    }
}
