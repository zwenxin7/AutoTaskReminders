import Foundation

class SettingsWindowController: NSObject {
    static let shared = SettingsWindowController()

    func showWindow() {
        DashboardWindowController.shared.showWindow()
    }
}
