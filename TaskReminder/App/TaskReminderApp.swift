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

        Task { @MainActor in
            await AppLifecycleCoordinator.shared.launch { [weak self] in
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
}

@main
struct TaskReminderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @ObservedObject private var appHealth = AppHealthState.shared
    
    var body: some Scene {
        MenuBarExtra("TaskReminder", systemImage: "bell.badge.fill") {
            Button(action: {
                presentAfterMenuCloses {
                    DashboardWindowController.shared.showWindow()
                }
            }) {
                Label("Open Dashboard", systemImage: "rectangle.split.2x1")
            }

            Button(action: {
                presentAfterMenuCloses {
                    TaskScheduler.shared.showDailyPlan()
                }
            }) {
                Label("Plan Today", systemImage: "calendar.badge.clock")
            }
            .disabled(!appHealth.canUseLocalData)

            Button(action: {
                presentAfterMenuCloses {
                    QuickTodoScheduler.shared.showList()
                }
            }) {
                Label("Small To-Dos", systemImage: "checklist")
            }
            .disabled(!appHealth.canUseLocalData)

            Button(action: {
                presentAfterMenuCloses {
                    WeeklyCalendarWindowController.shared.showWindow()
                }
            }) {
                Label("Weekly Calendar", systemImage: "calendar")
            }
            .disabled(!appHealth.canUseLocalData)
            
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
