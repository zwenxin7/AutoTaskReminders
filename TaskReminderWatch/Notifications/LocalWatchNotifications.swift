import Foundation
import UserNotifications
import TaskReminderShared

@MainActor
final class LocalWatchNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let startAction = "local.start"
    static let snoozeAction = "local.snooze"
    static let completeAction = "local.complete"
    var onResponse: ((UUID, UUID?, String, Bool) -> Void)?
    var onError: ((String) -> Void)?
    private let center = UNUserNotificationCenter.current()
    private var pending: LocalWatchState?
    private var reconciling = false

    override init() {
        super.init()
        center.delegate = self
        let start = UNNotificationAction(identifier: Self.startAction, title: "开始", options: .foreground)
        let snooze = UNNotificationAction(identifier: Self.snoozeAction, title: "稍后…", options: .foreground)
        let complete = UNNotificationAction(identifier: Self.completeAction, title: "完成整个任务")
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "local.task", actions: [start, snooze, complete], intentIdentifiers: []),
            UNNotificationCategory(identifier: "local.session", actions: [], intentIdentifiers: [])
        ])
    }

    func requestPermission() async throws -> Bool {
        try await center.requestAuthorization(options: [.alert, .sound])
    }

    /// Serialize reconciliation; a change arriving during an await is processed next.
    func reconcile(_ state: LocalWatchState) {
        pending = state
        guard !reconciling else { return }
        reconciling = true
        Task {
            while let state = pending {
                pending = nil
                let old = await center.pendingNotificationRequests()
                center.removePendingNotificationRequests(withIdentifiers: old.map(\.identifier).filter {
                    $0.hasPrefix("local.plan.") || $0.hasPrefix("local.session.")
                } + old.filter { request in
                    guard request.identifier.hasPrefix("local.test."),
                          let raw = request.content.userInfo["taskID"] as? String,
                          let taskID = UUID(uuidString: raw) else { return false }
                    return state.task(taskID)?.completed != false
                }.map(\.identifier))
                for request in state.notificationRequests(at: Date()).prefix(40) {
                    do {
                        try await add(id: request.id, taskID: request.taskID, blockID: request.blockID,
                                      title: request.title, date: request.date, ended: request.isSessionEnd)
                    } catch { onError?("提醒未能登记：\(error.localizedDescription)") }
                }
            }
            reconciling = false
        }
    }

    func test(task: LocalWatchTask, blockID: UUID?) async throws {
        try await add(id: "local.test.\(UUID())", taskID: task.id, blockID: blockID,
                      title: task.title, date: Date().addingTimeInterval(5), ended: false)
    }

    private func add(id: String, taskID: UUID, blockID: UUID?, title: String, date: Date, ended: Bool) async throws {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = ended ? "本次专注结束，点此记录。" : "本地样例计划已到时间。"
        content.categoryIdentifier = ended ? "local.session" : "local.task"
        content.sound = .default
        content.userInfo = ["taskID": taskID.uuidString, "sessionEnd": ended]
        if let blockID { content.userInfo["blockID"] = blockID.uuidString }
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)
        try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        guard let raw = info["taskID"] as? String, let task = UUID(uuidString: raw) else {
            completionHandler(); return
        }
        let block = (info["blockID"] as? String).flatMap(UUID.init(uuidString:))
        let ended = info["sessionEnd"] as? Bool ?? false
        let action = response.actionIdentifier
        guard action != UNNotificationDismissActionIdentifier else { completionHandler(); return }
        Task { @MainActor in
            onResponse?(task, block, action, ended)
            completionHandler()
        }
    }
}
