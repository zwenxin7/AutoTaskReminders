import SwiftUI

@main
@MainActor
struct TaskReminderWatchApp: App {
    @StateObject private var store = WatchLocalStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            WatchRootView().environmentObject(store)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        store.refresh()
                        Task { await store.refreshNotificationPermission() }
                    }
                }
        }
        WKNotificationScene(controller: WatchReminderNotificationController.self, category: "local.task")
        WKNotificationScene(controller: WatchReminderNotificationController.self, category: "local.session")
    }
}
