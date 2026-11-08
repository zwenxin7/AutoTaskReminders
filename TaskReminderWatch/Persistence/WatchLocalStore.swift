import Foundation
import SwiftUI
import TaskReminderShared

enum WatchRoute: Hashable {
    case today, detail(UUID, UUID?), reminder(UUID, UUID?), focus, summary, editor, result, localInfo
}

@MainActor
final class WatchLocalStore: ObservableObject {
    @Published private(set) var document = LocalWatchDocument()
    @Published var path: [WatchRoute] = []
    @Published var error: String?
    @Published private(set) var storageFailure: String?
    @Published private(set) var resultTitle = "已保存"
    @Published private(set) var resultDetail = ""
    @Published private(set) var testReminderDate: Date?
    @Published private(set) var notificationDenied = false
    @Published private(set) var notificationPermission = "尚未授权"
    private var undoPath: [WatchRoute] = []
    private var fileURL: URL?
    private let notifications = LocalWatchNotifications()
    var state: LocalWatchState { document.state }
    var draft: LocalWatchDraft? { document.draft }

    init() {
        reload()
        notifications.onError = { [weak self] message in self?.error = message }
        notifications.onDelivery = { [weak self] task, block, ended in
            self?.showReminder(taskID: task, blockID: block, isSessionEnd: ended) ?? false
        }
        notifications.onResponse = { [weak self] task, block, action, ended in
            self?.receiveNotification(taskID: task, blockID: block, action: action, isSessionEnd: ended)
        }
        notifications.reconcile(state)
    }

    func reload() {
        do {
            let directory = try FileManager.default.url(for: .applicationSupportDirectory,
                                                       in: .userDomainMask, appropriateFor: nil, create: true)
            let url = directory.appendingPathComponent("TaskReminderLocal/local-state.json")
            document = try LocalWatchDocument.load(from: url)
            fileURL = url; storageFailure = nil
            refresh()
        } catch { storageFailure = "本地文件无法读取，原文件已保留。\n\(error.localizedDescription)" }
    }

    private func persist(_ next: LocalWatchDocument) throws {
        guard storageFailure == nil, let fileURL else { throw LocalWatchError.invalidValue }
        try next.save(to: fileURL)
        let stateChanged = next.state != document.state
        document = next
        if stateChanged { notifications.reconcile(next.state) }
    }

    private func update(undoable: Bool = false, _ body: (inout LocalWatchState) throws -> Void) -> Bool {
        do {
            var next = document
            try body(&next.state)
            if undoable { next.undo = document.state }
            try persist(next)
            if undoable { undoPath = path }
            return true
        } catch { self.error = message(error); return false }
    }

    private func message(_ error: Error) -> String {
        switch error as? LocalWatchError {
        case .reminderOutsideBlock: return "提醒需在现在之后、本次计划结束之前。"
        case .sessionAlreadyRunning: return "已有专注在进行，请先继续或结束本次。"
        case .invalidValue: return "数值无效，或总时长短于已投入时间。"
        case .missingBlock: return "本次计划已结束或不存在。"
        case .missingTask: return "任务或步骤已不存在。"
        case .missingSession: return "当前没有可操作的专注。"
        default: return "未能保存：\(error.localizedDescription)"
        }
    }

    func loadExamples() async {
        var next = LocalWatchDocument(state: .examples(), undo: document.state)
        next.draft = nil
        do { try persist(next) } catch { self.error = message(error); return }
        await enableNotifications()
    }

    func enableNotifications() async {
        do {
            let allowed = try await notifications.requestPermission()
            notificationPermission = allowed ? "已允许" : "未允许，请到系统设置开启"
            notificationDenied = !allowed
            if allowed { notifications.reconcile(state) }
        } catch { self.error = "通知授权失败：\(error.localizedDescription)" }
    }

    func testNotification(taskID: UUID, blockID: UUID?) async {
        guard state.task(taskID) != nil else { return }
        do {
            guard try await notifications.requestPermission() else {
                error = "请先在系统设置允许 TaskReminder 的通知。"; return
            }
            try await notifications.test(state: state, taskID: taskID, blockID: blockID)
            notificationPermission = "已允许"
            testReminderDate = Date().addingTimeInterval(5)
        } catch { self.error = "提醒登记失败：\(error.localizedDescription)" }
    }

    func start(taskID: UUID, blockID: UUID?) {
        refresh()
        if let session = state.session {
            if !session.ended { path.append(.focus); return }
            if !session.reviewed { path.append(.summary); return }
        }
        if update({ try $0.start(taskID: taskID, blockID: blockID, at: Date()) }) { path.append(.focus) }
    }

    func pauseOrResume() {
        _ = update { state in
            if state.session?.paused == true { try state.resume(at: Date()) }
            else { try state.pause(at: Date()) }
        }
    }

    func end() {
        if update({ try $0.end(at: Date()) }) { path.append(.summary) }
    }

    func refresh() {
        var next = document
        guard next.state.recover(at: Date()) else { return }
        do {
            try persist(next)
            if path.last == .focus { path.append(.summary) }
        } catch { self.error = message(error) }
    }

    func continueFive() {
        if update({ try $0.continueFiveMinutes(at: Date()) }) { path.append(.focus) }
    }

    func reviewWithoutProgress() {
        if update(undoable: true, { $0.reviewSession() }) { path = [] }
    }

    func complete(taskID: UUID, stepOnly: Bool) {
        guard update(undoable: true, { state in
            if stepOnly {
                try state.completeStep(taskID: taskID)
                if state.session?.taskID == taskID {
                    if state.session?.ended == false { try state.end(at: Date()) }
                    state.reviewSession()
                }
            } else { try state.completeTask(taskID: taskID, at: Date()) }
        }) else { return }
        resultTitle = stepOnly ? "这一步已完成" : "任务已完成"
        resultDetail = stepOnly ? "任务保留，可继续下一步" : "该任务的后续提醒已取消"
        path = [.result]
    }

    func undo() {
        guard let old = document.undo else { return }
        var next = document; next.state = old; next.undo = nil
        do {
            try persist(next)
            path = undoPath; undoPath = []
            refresh()
        } catch { self.error = message(error) }
    }

    func beginDraft(taskID: UUID, blockID: UUID?, kind: LocalWatchDraft.Kind) {
        guard let task = state.task(taskID) else { return }
        if draft == nil {
            let value: Double
            switch kind {
            case .progress: value = task.progress * 100
            case .duration:
                if let session = state.session, session.taskID == taskID, !session.ended { value = session.totalSeconds / 60 }
                else { value = Double(task.durationMinutes) }
            default: value = 10
            }
            let date = kind == .deadline ? task.deadline : (state.block(blockID)?.reminderDate ?? Date().addingTimeInterval(600))
            var next = document
            next.draft = .init(taskID: taskID, blockID: blockID, kind: kind, value: value, date: date)
            do { try persist(next) } catch { self.error = message(error); return }
        }
        path.append(.editor)
    }

    func updateDraft(value: Double? = nil, date: Date? = nil) {
        guard var draft else { return }
        if let value { draft.value = value }
        if let date { draft.date = date }
        var next = document; next.draft = draft
        do { try persist(next) } catch { self.error = message(error) }
    }

    func cancelDraft() {
        var next = document; next.draft = nil
        do {
            try persist(next); refresh()
            if !path.isEmpty { path.removeLast() }
            if path.last == .focus, state.session?.ended == true { path.append(.summary) }
        } catch { self.error = message(error) }
    }

    func saveDraft() {
        refresh()
        guard let draft else { return }
        do {
            var next = document; next.undo = document.state
            switch draft.kind {
            case .progress:
                try next.state.setProgress(taskID: draft.taskID, progress: draft.value / 100)
                if next.state.session?.taskID == draft.taskID { next.state.reviewSession() }
            case .duration: try next.state.setDuration(taskID: draft.taskID, minutes: Int(draft.value), at: Date())
            case .deadline: try next.state.setDeadline(taskID: draft.taskID, date: draft.date)
            case .snooze, .reminder:
                guard let block = draft.blockID else { throw LocalWatchError.missingBlock }
                let date = draft.kind == .snooze ? Date().addingTimeInterval(draft.value * 60) : draft.date
                try next.state.setReminder(blockID: block, date: date, at: Date())
            }
            next.draft = nil
            try persist(next)
            if path.last == .editor { path.removeLast() }
            undoPath = path
            switch draft.kind {
            case .snooze, .reminder:
                resultTitle = "\(next.state.block(draft.blockID)?.reminderDate.formatted(date: .omitted, time: .shortened) ?? "") 再提醒"
                resultDetail = "只调整这一次提醒"
            case .progress:
                resultTitle = "进度已更新至 \(Int(draft.value))%"
                resultDetail = "任务保留，可继续安排"
            case .deadline:
                resultTitle = "截止日期已更新"; resultDetail = draft.date.formatted(date: .abbreviated, time: .shortened)
            case .duration:
                resultTitle = "时长已更新"; resultDetail = "\(Int(draft.value)) 分钟"
            }
            if draft.kind != .duration || state.session?.ended != false {
                if path.last == .summary { path = [.result] }
                else { path.append(.result) }
            }
        } catch { self.error = message(error) }
    }

    /// Foreground reminders use the same page as tapping a notification. Existing drafts and timers survive.
    @discardableResult
    func showReminder(taskID: UUID, blockID: UUID?, isSessionEnd: Bool = false) -> Bool {
        refresh()
        guard let task = state.task(taskID), !task.completed else { return false }
        if let blockID, state.block(blockID)?.taskID != taskID { return false }
        let route: WatchRoute = isSessionEnd ? .summary : .reminder(taskID, blockID)
        if path.last != route { path.append(route) }
        testReminderDate = nil
        return true
    }

    func refreshNotificationPermission() async {
        let allowed = await notifications.permissionStatus()
        notificationDenied = allowed == .denied
        notificationPermission = allowed == .authorized || allowed == .provisional ? "已允许" : allowed == .denied ? "未允许，请到手表系统设置开启" : "尚未授权"
    }

    private func receiveNotification(taskID: UUID, blockID: UUID?, action: String, isSessionEnd: Bool) {
        refresh()
        guard state.task(taskID) != nil else { error = "该测试任务已不存在。"; return }
        if isSessionEnd { path.append(.summary); return }
        switch action {
        case LocalWatchNotifications.startAction: start(taskID: taskID, blockID: blockID)
        case LocalWatchNotifications.snoozeAction: beginDraft(taskID: taskID, blockID: blockID, kind: .snooze)
        case LocalWatchNotifications.completeAction: complete(taskID: taskID, stepOnly: false)
        default: _ = showReminder(taskID: taskID, blockID: blockID, isSessionEnd: false)
        }
    }
}
