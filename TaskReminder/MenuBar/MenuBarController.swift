import SwiftUI
import AppKit

@MainActor
class MenuBarController: NSObject {
    static let shared = MenuBarController()
    private var updateTimer: Timer?
    private var statusItem: NSStatusItem?
    
    func configure(statusItem: NSStatusItem) {
        self.statusItem = statusItem
        updateIcon()
        updateTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateIcon() }
        }
    }
    
    func updateIcon() {
        let pendingCount = ReminderSyncEngine.shared.allTasks.filter { !$0.isCompleted }.count
        let iconName = pendingCount > 0 ? "bell.badge.fill" : "bell.fill"
        statusItem?.button?.image = NSImage(systemSymbolName: iconName, accessibilityDescription: "TaskReminder")
    }
}
