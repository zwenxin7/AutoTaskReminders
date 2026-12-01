import AppKit

/// Some app windows activate TaskReminder when the user opens them. Closing one in a test doesn't
/// make another app active again. `NSApp.deactivate()` doesn't either, and `NSApp.hide(_:)` needs
/// AppKit's event loop, which XCTest doesn't run.
@MainActor
enum ForegroundApplication {
    /// Makes another app active again and leaves the test process with the app's own activation policy.
    /// Call it after closing a window that activates the app, and before checking that a panel doesn't.
    static func handBack() {
        _ = NSApplication.shared
        // macOS makes another app active when this one can't be. `.accessory` alone wouldn't do that
        // if it's already the policy.
        NSApp.setActivationPolicy(.prohibited)
        settle(0.15)
        // Checks need `.accessory`, like the app: under `.prohibited`, a wrong activation could go unnoticed.
        NSApp.setActivationPolicy(.accessory)
        settle(0.3)
    }

    /// Policy changes are asynchronous, and the frontmost app only updates while the run loop runs.
    private static func settle(_ seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }
}
