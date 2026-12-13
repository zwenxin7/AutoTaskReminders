import SwiftUI
import ServiceManagement
import EventKit

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.setActivationPolicy(.accessory)
        registerLoginItem()
        observeSystemEvents()
        EdgeDeadlinesWindowController.shared.start()
        MiniProgressController.shared.startDesktopCompanion { _ in
            // The pill's "open" goes to the home window: Plan.
            PlanWindowController.shared.showWindow(page: .plan)
        }

        Task { @MainActor in
            await AppLifecycleCoordinator.shared.launch { [weak self] in
                PhoneMacPlanSync.shared.start()
                self?.presentRequestedDebugPanel()
            }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        Task { @MainActor in
            await AppLifecycleCoordinator.shared.applicationDidBecomeActive()
        }
    }

    func applicationDidResignActive(_ notification: Notification) {
        MiniProgressController.shared.collapseAllToPet()
    }

    private func presentRequestedDebugPanel() {
#if DEBUG
        guard let panel = ProcessInfo.processInfo.environment["TASKREMINDER_UI_TEST_PANEL"] else {
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            switch panel {
            case "quick-todos":
                QuickTodoScheduler.shared.showList()
            case "daily-plan":
                TaskScheduler.shared.showDailyPlan()
            default:
                break
            }
        }
#endif
    }
    
    func applicationWillTerminate(_ notification: Notification) {
        MiniProgressController.shared.stopDesktopCompanion()
        EdgeDeadlinesWindowController.shared.stop()
        AppLifecycleCoordinator.shared.terminate()
    }
    
    private func registerLoginItem() {
        do {
            try SMAppService.mainApp.register()
        } catch {
            print("Failed to register login item: \(error)")
        }
    }
    
    private func observeSystemEvents() {
        // Screen lock/unlock notifications are also used by Chromium's macOS idle monitor.
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(userSessionLocked),
            name: Notification.Name("com.apple.screenIsLocked"), object: nil
        )
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(userSessionUnlocked),
            name: Notification.Name("com.apple.screenIsUnlocked"), object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(userSessionLocked),
            name: NSWorkspace.sessionDidResignActiveNotification, object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(userSessionUnlocked),
            name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in
                AppLifecycleCoordinator.shared.prepareForSleep()
            }
        }
        
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in
                await AppLifecycleCoordinator.shared.resumeAfterWake()
            }
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { _ in
            MiniProgressController.shared.handleActiveSpaceChange()
            EdgeDeadlinesWindowController.shared.handleActiveSpaceChange()
        }

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { _ in
            MiniProgressController.shared.handleScreenChange()
        }
        
        NotificationCenter.default.addObserver(
            forName: NSNotification.Name.NSCalendarDayChanged,
            object: nil, queue: .main
        ) { _ in
            Task { @MainActor in
                AppLifecycleCoordinator.shared.handleDayChanged()
            }
        }

        NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                await LongTermCoordinator.shared.refreshCalendar()
                LongTermCoordinator.shared.evaluateNow()
            }
        }
    }

    @objc private func userSessionLocked(_ notification: Notification) {
        Task { @MainActor in
            AppLifecycleCoordinator.shared.userSessionDidResignActive()
        }
    }

    @objc private func userSessionUnlocked(_ notification: Notification) {
        Task { @MainActor in
            await AppLifecycleCoordinator.shared.userSessionDidBecomeActive()
        }
    }
}

@main
struct TaskReminderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @ObservedObject private var appHealth = AppHealthState.shared
    @ObservedObject private var sessions = MiniProgressController.shared
    @ObservedObject private var phoneSync = PhoneMacPlanSync.shared
    
    var body: some Scene {
        MenuBarExtra("TaskReminder", systemImage: "bell.badge.fill") {
            Button(action: {
                presentAfterMenuCloses {
                    PlanWindowController.shared.showWindow(page: .plan)
                }
            }) {
                Label("Open TaskReminder", systemImage: "flag.checkered")
            }

            // The old Dashboard stays reachable for one release.
            Button(action: {
                presentAfterMenuCloses {
                    DashboardWindowController.shared.showWindow()
                }
            }) {
                Label("Classic Dashboard", systemImage: "rectangle.split.2x1")
            }

            Button(action: {
                presentAfterMenuCloses {
                    QuickTodoScheduler.shared.showList()
                }
            }) {
                Label("Small To-Dos", systemImage: "basket")
            }
            .disabled(!appHealth.canUseLocalData)

            Button(action: {
                presentAfterMenuCloses {
                    WeeklyCalendarWindowController.shared.showWindow()
                }
            }) {
                Label("Calendar", systemImage: "calendar")
            }
            .disabled(!appHealth.canUseLocalData)

            if sessions.pillMove != .zero {
                Button(action: sessions.resetPillPosition) {
                    Label("Reset Pill Position", systemImage: "arrow.down.right")
                }
            }
            
            if phoneSync.available {
                Menu("iPhone Plan Sync") {
                    Toggle("Sync plans with iCloud", isOn: Binding(get: { phoneSync.enabled }, set: phoneSync.setEnabled))
                    if phoneSync.enabled {
                        Button("Sync Now", action: phoneSync.requestSync)
                        if let status = phoneSync.status { Text(status) }
                        ForEach(phoneSync.conflicts) { conflict in
                            Menu("Resolve plan conflict") {
                                Button("Keep Mac · " + phoneSync.describe(conflict.local)) { phoneSync.resolve(conflict, keepLocal: true) }
                                Button("Keep iCloud · " + phoneSync.describe(conflict.cloud)) { phoneSync.resolve(conflict, keepLocal: false) }
                            }
                        }
                    }
                }
            }

            if !sessions.activeItems.isEmpty {
                Menu("Force End Session") {
                    ForEach(sessions.activeItems, id: \.id) { item in
                        Button(item.title) {
                            presentAfterMenuCloses {
                                _ = sessions.confirmForceEnd(id: item.id)
                            }
                        }
                    }
                }
            }
            if !sessions.recoveryRecords.isEmpty {
                Menu("Session Recovery Records") {
                    ForEach(sessions.recoveryRecords) { record in
                        Button("\(record.item.title) — \(record.endedAt.formatted())") {
                            presentAfterMenuCloses {
                                sessions.reviewRecoveryRecord(id: record.id)
                            }
                        }
                    }
                }
            }
            Divider()

            Button(action: { NSApplication.shared.terminate(nil) }) {
                Label("Quit", systemImage: "xmark.circle")
            }
        }
        .menuBarExtraStyle(.menu)
    }

    private func presentAfterMenuCloses(_ action: @escaping () -> Void) {
        DispatchQueue.main.async(execute: action)
    }
}
