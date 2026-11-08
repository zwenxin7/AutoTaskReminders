import Foundation
import SwiftUI
import WatchKit
import UserNotifications
import TaskReminderShared

@MainActor
final class LocalWatchNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let startAction = "local.start"
    static let snoozeAction = "local.snooze"
    static let completeAction = "local.complete"
    var onDelivery: ((UUID, UUID?, Bool) -> Bool)?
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
        let complete = UNNotificationAction(identifier: Self.completeAction, title: "完成整个任务", options: .foreground)
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "local.task", actions: [start, snooze, complete], intentIdentifiers: []),
            UNNotificationCategory(identifier: "local.session", actions: [], intentIdentifiers: [])
        ])
    }

    func requestPermission() async throws -> Bool {
        try await center.requestAuthorization(options: [.alert, .sound])
    }

    func permissionStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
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
                        guard let content = LocalReminderContent(state: state, taskID: request.taskID,
                                                                 blockID: request.blockID, isSessionEnd: request.isSessionEnd) else { continue }
                        try await add(id: request.id, reminder: content, date: request.date)
                    } catch { onError?("提醒未能登记：\(error.localizedDescription)") }
                }
            }
            reconciling = false
        }
    }

    func test(state: LocalWatchState, taskID: UUID, blockID: UUID?) async throws {
        guard let reminder = LocalReminderContent(state: state, taskID: taskID, blockID: blockID) else {
            throw LocalWatchError.missingTask
        }
        try await add(id: "local.test.\(UUID())", reminder: reminder, date: Date().addingTimeInterval(5))
    }

    private func add(id: String, reminder: LocalReminderContent, date: Date) async throws {
        let content = UNMutableNotificationContent()
        content.title = reminder.title
        content.subtitle = reminder.isSessionEnd ? "本次专注已结束" : "计划提醒"
        content.body = reminder.isSessionEnd ? "点开记录进度，或继续 5 分钟。" : "\(reminder.durationMinutes) 分钟 · 已完成 \(Int(reminder.progress * 100))%\n点开可开始、稍后或调整进度。"
        content.categoryIdentifier = reminder.isSessionEnd ? "local.session" : "local.task"
        content.threadIdentifier = reminder.taskID.uuidString
        content.sound = .default
        content.userInfo = ["taskID": reminder.taskID.uuidString, "sessionEnd": reminder.isSessionEnd,
                            LocalReminderContent.payloadKey: try reminder.encoded()]
        if let blockID = reminder.blockID { content.userInfo["blockID"] = blockID.uuidString }
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)
        try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let info = notification.request.content.userInfo
        guard let raw = info["taskID"] as? String, let taskID = UUID(uuidString: raw) else {
            completionHandler([.banner, .sound]); return
        }
        let blockID = (info["blockID"] as? String).flatMap(UUID.init(uuidString:))
        let ended = info["sessionEnd"] as? Bool ?? false
        Task { @MainActor in
            let shown = onDelivery?(taskID, blockID, ended) ?? false
            completionHandler(shown ? [.sound] : [.banner, .sound])
        }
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


/// watchOS keeps its system short look; this scene supplies our rich long-look content.
final class WatchReminderNotificationController: WKUserNotificationHostingController<WatchNotificationContentView> {
    private var reminder: LocalReminderContent?
    private var fallbackTitle = "TaskReminder"
    private var fallbackBody = ""
    override class var sashColor: Color? { .green }
    override var body: WatchNotificationContentView {
        WatchNotificationContentView(reminder: reminder, fallbackTitle: fallbackTitle, fallbackBody: fallbackBody)
    }
    override func didReceive(_ notification: UNNotification) {
        let content = notification.request.content
        reminder = (content.userInfo[LocalReminderContent.payloadKey] as? Data).flatMap { try? LocalReminderContent.decode($0) }
        fallbackTitle = content.title
        fallbackBody = content.body
    }
}

struct WatchNotificationContentView: View {
    let reminder: LocalReminderContent?
    let fallbackTitle: String
    let fallbackBody: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let reminder {
                if reminder.isSessionEnd {
                    Text("本次专注已结束").font(.caption2).foregroundStyle(.green)
                    Text(reminder.title).font(.headline).lineLimit(3)
                    if let spent = reminder.spentMinutes { Text("已投入 \(spent) 分钟").font(.title3.bold()) }
                    Text("点开记录进度，或再做 5 分钟").font(.caption2).foregroundStyle(.secondary)
                } else { WatchReminderSummary(content: reminder) }
            } else {
                Text(fallbackTitle).font(.headline)
                Text(fallbackBody).font(.caption2)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
    }
}
