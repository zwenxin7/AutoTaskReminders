import SwiftUI
import TaskReminderShared

struct WatchRootView: View {
    @EnvironmentObject private var store: WatchLocalStore
    var body: some View {
        NavigationStack(path: $store.path) {
            Group {
                if let failure = store.storageFailure {
                    ScrollView {
                        Text("未能读取本地数据").font(.headline)
                        Text(failure).font(.caption2)
                        Button("重试读取") { store.reload() }
                    }
                } else if store.state.tasks.isEmpty {
                    ScrollView { VStack(spacing: 8) {
                        Image(systemName: "bell.badge.fill").font(.system(size: 32)).foregroundStyle(.green)
                        Text("到点，抬腕就好").font(.headline)
                        Text("查看安排、开始专注，\n也能随手调整进度。").font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        WatchActionButton("载入样例并开始", primary: true) { Task { await store.loadExamples() } }
                        Text("本地测试 · 使用虚构任务").font(.system(size: 10)).foregroundStyle(.secondary)
                    }.padding(.horizontal, 4).padding(.vertical, 3) }
                } else { WatchHomeView() }
            }
            .navigationTitle("TaskReminder").navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: WatchRoute.self) { route in
                switch route {
                case .today: WatchTodayView()
                case .detail(let task, let block): WatchTaskView(taskID: task, blockID: block)
                case .reminder(let task, let block): WatchReminderView(taskID: task, blockID: block)
                case .focus: WatchFocusView()
                case .summary: WatchSessionSummaryView()
                case .editor: WatchDraftView()
                case .result: WatchResultView()
                case .localInfo: WatchLocalInfoView()
                }
            }
        }
        .task { await store.refreshNotificationPermission() }
        .alert("未完成操作", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("知道了") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }
}

enum WatchFormat {
    static func time(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(Locale(identifier: "en_GB")))
    }
    static func deadline(_ date: Date) -> String {
        let calendar = Calendar.autoupdatingCurrent
        let day = calendar.isDateInToday(date) ? "今天" : calendar.isDateInTomorrow(date) ? "明天" : date.formatted(.dateTime.month(.twoDigits).day(.twoDigits))
        return "\(day) \(time(date)) 截止"
    }
}

struct WatchProgressBar: View {
    let value: Double
    var body: some View {
        GeometryReader { size in
            Capsule().fill(.green.opacity(0.22))
                .overlay(alignment: .leading) { Capsule().fill(.green).frame(width: size.size.width * min(1, max(0, value))) }
        }.frame(height: 3)
            .accessibilityElement().accessibilityLabel("任务进度").accessibilityValue("\(Int(value * 100))%")
    }
}

struct WatchActionButton: View {
    let title: String
    var primary = false
    let action: () -> Void
    init(_ title: String, primary: Bool = false, action: @escaping () -> Void) {
        self.title = title; self.primary = primary; self.action = action
    }
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 33)
                .foregroundStyle(primary ? .black : .white)
                .background(primary ? Color.green : Color.white.opacity(0.13), in: Capsule())
        }.buttonStyle(.plain)
    }
}

/// Shared task content for the app reminder and the system's custom long notification.
struct WatchReminderSummary: View {
    let content: LocalReminderContent
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(content.title).font(.system(size: 17, weight: .semibold)).lineLimit(3)
            if let step = content.step { Text(step).font(.caption2).foregroundStyle(.secondary).lineLimit(2) }
            if let start = content.plannedStart, let end = content.plannedEnd {
                Text("\(WatchFormat.time(start))–\(WatchFormat.time(end)) · 本次计划")
                    .font(.system(size: 11)).foregroundStyle(.green)
            }
            Text(WatchFormat.deadline(content.deadline))
                .font(.system(size: 10)).foregroundStyle(.secondary)
            HStack {
                Text("已完成 \(Int(content.progress * 100))%")
                Spacer(minLength: 3)
                Text("\(content.durationMinutes) 分钟")
            }.font(.system(size: 11))
            WatchProgressBar(value: content.progress)
        }
    }
}

private struct WatchHomeView: View {
    @EnvironmentObject private var store: WatchLocalStore
    private var nextBlock: LocalWatchBlock? {
        store.state.blocks.filter { $0.state == .planned && $0.end > Date() && store.state.task($0.taskID)?.completed == false }
            .sorted { $0.reminderDate < $1.reminderDate }.first
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if store.notificationDenied {
                    NavigationLink(value: WatchRoute.localInfo) {
                        Label("提醒未开启", systemImage: "bell.slash").font(.caption2).foregroundStyle(.orange)
                    }.buttonStyle(.plain)
                }
                if let session = store.state.session, !session.ended || !session.reviewed,
                   let task = store.state.currentTask {
                    Text(session.ended ? "本次已结束" : session.paused ? "专注已暂停" : "正在专注")
                        .font(.caption2).foregroundStyle(session.paused ? .orange : .green)
                    Text(task.title).font(.system(size: 18, weight: .semibold)).lineLimit(2)
                    if let step = task.nextStep { Text(step.title).font(.caption2).foregroundStyle(.secondary) }
                    WatchActionButton(session.ended ? "记录本次" : "继续专注", primary: true) {
                        store.path.append(session.ended ? .summary : .focus)
                    }
                } else if let task = nextBlock.flatMap({ store.state.task($0.taskID) }) ?? store.state.tasks.first(where: { !$0.completed }) {
                    Button { _ = store.showReminder(taskID: task.id, blockID: nextBlock?.id) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text("下一件事").font(.system(size: 10, weight: .semibold)).foregroundStyle(.green)
                                Spacer()
                                if let block = nextBlock { Text(block.reminderDate, style: .time).font(.system(size: 11)).foregroundStyle(.secondary) }
                            }
                            Text(task.title).font(.system(size: 18, weight: .semibold)).lineLimit(2)
                            if let step = task.nextStep { Text(step.title).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                            WatchProgressBar(value: task.progress)
                            Text("已完成 \(Int(task.progress * 100))% · \(task.durationMinutes) 分钟").font(.system(size: 10)).foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    WatchActionButton("开始专注", primary: true) { store.start(taskID: task.id, blockID: nextBlock?.id) }
                    HStack(spacing: 6) {
                        NavigationLink("任务详情", value: WatchRoute.detail(task.id, nextBlock?.id))
                        NavigationLink("今日安排", value: WatchRoute.today)
                    }.font(.system(size: 11)).buttonStyle(.bordered)
                } else {
                    Image(systemName: "checkmark.circle").font(.largeTitle).foregroundStyle(.green)
                    Text("今天，做得很好。").font(.headline)
                    NavigationLink("查看安排", value: WatchRoute.today)
                }
                if store.draft != nil { NavigationLink("继续未保存的修改", value: WatchRoute.editor).font(.caption2) }
                if store.state.session != nil { NavigationLink("今日安排", value: WatchRoute.today).font(.caption2) }
                NavigationLink("本地测试与通知", value: WatchRoute.localInfo).font(.system(size: 10)).foregroundStyle(.secondary)
            }.padding(.horizontal, 3).padding(.bottom, 6)
        }
    }
}

private struct WatchTodayView: View {
    @EnvironmentObject private var store: WatchLocalStore
    var body: some View {
        List(store.state.blocks.sorted { $0.start < $1.start }) { block in
            if let task = store.state.task(block.taskID) {
                NavigationLink(value: WatchRoute.detail(task.id, block.id)) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(block.start.formatted(date: Calendar.current.isDateInToday(block.start) ? .omitted : .abbreviated, time: .shortened))
                            .font(.caption2).foregroundStyle(.green)
                        Text(task.title).font(.system(size: 14, weight: .medium)).lineLimit(2)
                        Text(task.completed ? "任务已完成" : block.state == .finished ? "本次已结束" : "\(block.durationMinutes) 分钟")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }.navigationTitle("今日安排").navigationBarTitleDisplayMode(.inline)
    }
}

private struct WatchReminderView: View {
    @EnvironmentObject private var store: WatchLocalStore
    let taskID: UUID
    let blockID: UUID?
    var body: some View {
        ScrollView {
            if let task = store.state.task(taskID), !task.completed {
                VStack(alignment: .leading, spacing: 5) {
                    Text(task.title).font(.system(size: 16, weight: .semibold)).lineLimit(2)
                    HStack(spacing: 3) {
                        if let block = store.state.block(blockID) {
                            Text("\(WatchFormat.time(block.start))–\(WatchFormat.time(block.end))")
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 2)
                        Button("\(task.durationMinutes) 分钟") { store.beginDraft(taskID: taskID, blockID: blockID, kind: .duration) }
                            .foregroundStyle(.green)
                    }.font(.system(size: 10)).buttonStyle(.plain).frame(minHeight: 18)
                    HStack(spacing: 3) {
                        Button(WatchFormat.deadline(task.deadline)) { store.beginDraft(taskID: taskID, blockID: blockID, kind: .deadline) }
                            .lineLimit(1).foregroundStyle(.secondary)
                            .accessibilityLabel("截止日期 \(task.deadline.formatted(date: .complete, time: .shortened))，点此调整")
                        Spacer(minLength: 1)
                        Button("\(Int(task.progress * 100))%") { store.beginDraft(taskID: taskID, blockID: blockID, kind: .progress) }
                            .foregroundStyle(.green).accessibilityLabel("进度 \(Int(task.progress * 100))%，点此调整")
                    }.font(.system(size: 10)).buttonStyle(.plain).frame(minHeight: 18)
                    WatchProgressBar(value: task.progress).padding(.bottom, 3)
                    HStack(spacing: 6) {
                        WatchActionButton("开始", primary: true) { store.start(taskID: taskID, blockID: blockID) }
                        if blockID != nil {
                            WatchActionButton("稍后") { store.beginDraft(taskID: taskID, blockID: blockID, kind: .snooze) }
                        }
                    }
                    Button("完成整个任务") { store.complete(taskID: taskID, stepOnly: false) }
                        .font(.system(size: 11)).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 27).buttonStyle(.plain)
                }.padding(.horizontal, 3)
            } else {
                Text("这个任务已完成或已移除").font(.headline)
                Button("返回首页") { store.path = [] }
            }
        }.navigationTitle("计划提醒").navigationBarTitleDisplayMode(.inline)
    }
}

private struct WatchTaskView: View {
    @EnvironmentObject private var store: WatchLocalStore
    let taskID: UUID
    let blockID: UUID?
    var body: some View {
        ScrollView {
            if let task = store.state.task(taskID) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(task.title).font(.system(size: 17, weight: .semibold)).lineLimit(3)
                    if let step = task.nextStep { Text("当前：\(step.title)").font(.caption2).foregroundStyle(.secondary) }
                    if let block = store.state.block(blockID) {
                        Text("\(WatchFormat.time(block.start))–\(WatchFormat.time(block.end)) · 本次计划")
                            .font(.system(size: 10)).foregroundStyle(.green)
                    }
                    HStack(spacing: 6) {
                        value("进度", "\(Int(task.progress * 100))%", kind: .progress)
                        value("专注时长", "\(task.durationMinutes) 分钟", kind: .duration)
                    }
                    WatchProgressBar(value: task.progress)
                    WatchActionButton(task.completed ? "任务已完成" : "开始专注", primary: true) { store.start(taskID: taskID, blockID: blockID) }.disabled(task.completed)
                    if blockID != nil {
                        row("下次提醒", store.state.block(blockID)?.reminderDate.formatted(date: .omitted, time: .shortened) ?? "", kind: .reminder)
                        row("稍后提醒", "", kind: .snooze)
                    }
                    row("截止日期", task.deadline.formatted(date: .abbreviated, time: .shortened), kind: .deadline)
                    if task.nextStep != nil {
                        Button("完成当前步骤") { store.complete(taskID: taskID, stepOnly: true) }.disabled(task.completed).font(.caption2)
                    }
                    Button("完成整个任务") { store.complete(taskID: taskID, stepOnly: false) }.disabled(task.completed).font(.caption2)
                }.padding(.horizontal, 3).padding(.bottom, 6)
            }
        }.navigationTitle("任务详情").navigationBarTitleDisplayMode(.inline)
    }
    private func value(_ title: String, _ value: String, kind: LocalWatchDraft.Kind) -> some View {
        Button { store.beginDraft(taskID: taskID, blockID: blockID, kind: kind) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 10)).foregroundStyle(.secondary)
                Text(value).font(.system(size: 16, weight: .medium)).foregroundStyle(.green)
            }.frame(maxWidth: .infinity, minHeight: 37, alignment: .leading)
        }.buttonStyle(.plain)
    }
    private func row(_ title: String, _ value: String, kind: LocalWatchDraft.Kind) -> some View {
        Button { store.beginDraft(taskID: taskID, blockID: blockID, kind: kind) } label: {
            HStack {
                Text(title)
                Spacer(minLength: 3)
                Text(value).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(.secondary)
            }.font(.system(size: 11)).frame(minHeight: 30)
        }.buttonStyle(.plain)
    }
}

private struct WatchFocusView: View {
    @EnvironmentObject private var store: WatchLocalStore
    var body: some View {
        if let session = store.state.session, let task = store.state.currentTask {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remaining = session.remaining(at: context.date)
                ScrollView { VStack(spacing: 4) {
                    Text(task.title).font(.system(size: 11, weight: .medium)).lineLimit(1)
                    if let step = task.nextStep { Text(step.title).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1) }
                    Button {
                        store.beginDraft(taskID: task.id, blockID: session.blockID, kind: .duration)
                    } label: {
                        ZStack {
                            Circle().stroke(.green.opacity(0.18), lineWidth: 3)
                            Circle().trim(from: 0, to: min(1, remaining / session.totalSeconds))
                                .stroke(session.paused ? .orange : .green, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            VStack(spacing: 2) {
                                Text(clock(remaining)).font(.system(size: 26, weight: .medium, design: .rounded)).monospacedDigit()
                                Text(session.paused ? "已暂停" : "剩余时间").font(.system(size: 9)).foregroundStyle(.secondary)
                            }
                        }.frame(width: 78, height: 78)
                    }.buttonStyle(.plain).accessibilityLabel("剩余 \(Int(remaining / 60)) 分钟，点此调整时长")
                    HStack {
                        WatchActionButton(session.paused ? "继续" : "暂停", primary: session.paused) { store.pauseOrResume() }
                        WatchActionButton("结束") { store.end() }
                    }
                }
                }
                .onChange(of: remaining <= 0) { _, ended in if ended { store.refresh() } }
            }.navigationTitle(session.paused ? "已暂停" : "正在专注").navigationBarTitleDisplayMode(.inline)
                .onAppear { store.refresh() }
        } else { Text("当前没有专注任务") }
    }
    private func clock(_ value: Double) -> String {
        let seconds = max(0, Int(ceil(value)))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

private struct WatchSessionSummaryView: View {
    @EnvironmentObject private var store: WatchLocalStore
    var body: some View {
        List {
            if let session = store.state.session, let task = store.state.currentTask {
                Text("已投入 \(Int(session.elapsed(at: Date()) / 60)) 分钟").font(.headline)
                Text(task.title).font(.caption2)
                Button("更新进度") { store.beginDraft(taskID: task.id, blockID: session.blockID, kind: .progress) }.tint(.green)
                Button("再做 5 分钟") { store.continueFive() }
                if task.nextStep != nil { Button("完成当前步骤") { store.complete(taskID: task.id, stepOnly: true) } }
                Button("完成整个任务") { store.complete(taskID: task.id, stepOnly: false) }
                Button("结束本次，暂不记录") { store.reviewWithoutProgress() }
            } else { Text("没有待记录的专注") }
        }.navigationTitle("结束本次").navigationBarTitleDisplayMode(.inline)
    }
}

private struct WatchDraftView: View {
    @EnvironmentObject private var store: WatchLocalStore
    @State private var rotation = 0.0
    @State private var field: DateField = .day
    @FocusState private var crownFocused: Bool
    private enum DateField { case day, hour, minute }
    var body: some View {
        Group {
            if let draft = store.draft {
                ScrollView {
                    VStack(spacing: 7) {
                        Text(store.state.task(draft.taskID)?.title ?? "").font(.caption2).lineLimit(1).foregroundStyle(.secondary)
                        if draft.kind == .deadline || draft.kind == .reminder {
                            HStack(spacing: 4) {
                                if draft.kind == .deadline {
                                    dateField(draft.date.formatted(.dateTime.month().day()), label: "日期", kind: .day, width: 66)
                                }
                                dateField(String(format: "%02d", Calendar.autoupdatingCurrent.component(.hour, from: draft.date)), label: "时", kind: .hour, width: 31)
                                dateField(String(format: "%02d", Calendar.autoupdatingCurrent.component(.minute, from: draft.date)), label: "分", kind: .minute, width: 31)
                            }
                        } else {
                            HStack(spacing: 7) {
                                Button("−") { change(-1) }.buttonStyle(.plain).frame(width: 29, height: 42)
                                Text("\(Int(draft.value))\(draft.kind == .progress ? "%" : "分")")
                                    .font(.system(size: 29, weight: .medium)).monospacedDigit().foregroundStyle(.green)
                                    .accessibilityAdjustableAction { direction in change(direction == .increment ? 1 : -1) }
                                Button("+") { change(1) }.buttonStyle(.plain).frame(width: 29, height: 42)
                            }
                        }
                        if draft.kind == .deadline || draft.kind == .reminder {
                            HStack(spacing: 5) {
                                Button("−") { change(-1) }.buttonStyle(.plain).frame(width: 24, height: 40).accessibilityLabel("减少选中字段")
                                Button(saveTitle(draft.kind)) { store.saveDraft() }.tint(.green)
                                Button("+") { change(1) }.buttonStyle(.plain).frame(width: 24, height: 40).accessibilityLabel("增加选中字段")
                            }
                        } else { Button(saveTitle(draft.kind)) { store.saveDraft() }.tint(.green) }
                        Button("取消") { store.cancelDraft() }.buttonStyle(.plain).font(.caption)
                    }.frame(maxWidth: .infinity)
                    .focusable().focused($crownFocused)
                    .digitalCrownRotation($rotation, from: -10_000, through: 10_000, by: 1,
                                          sensitivity: .low, isContinuous: false, isHapticFeedbackEnabled: true)
                    .onChange(of: rotation) { old, new in change(Int(new - old)) }
                }
                .navigationTitle(title(draft.kind))
                .onAppear { field = draft.kind == .reminder ? .minute : .day; crownFocused = true }
            } else { Text("没有未保存的修改") }
        }
    }
    private func dateField(_ value: String, label: String, kind: DateField, width: CGFloat) -> some View {
        Button { field = kind; crownFocused = true } label: {
            VStack(spacing: 1) { Text(label).font(.system(size: 9)); Text(value).font(.system(size: kind == .day ? 12 : 18)).monospacedDigit() }
                .frame(width: width, height: 43)
                .background(field == kind ? .green.opacity(0.17) : .gray.opacity(0.15), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(field == kind ? .green : .clear, lineWidth: 1))
        }.buttonStyle(.plain).accessibilityLabel("\(label) \(value)，点选后转动表冠调整")
    }
    private func saveTitle(_ kind: LocalWatchDraft.Kind) -> String {
        switch kind {
        case .snooze: return "确认延后"
        case .progress: return "保存进度"
        case .duration: return "保存时长"
        case .reminder: return "保存提醒"
        case .deadline: return "保存日期"
        }
    }
    private func title(_ kind: LocalWatchDraft.Kind) -> String {
        switch kind {
        case .progress: return "更新进度"
        case .duration: return "专注时长"
        case .snooze: return "稍后提醒"
        case .reminder: return "下次提醒"
        case .deadline: return "截止日期"
        }
    }
    private func change(_ delta: Int) {
        guard delta != 0, let draft = store.draft else { return }
        if draft.kind == .deadline || draft.kind == .reminder {
            let component: Calendar.Component = field == .day ? .day : field == .hour ? .hour : .minute
            if let date = Calendar.autoupdatingCurrent.date(byAdding: component, value: delta, to: draft.date) {
                store.updateDraft(date: date)
            }
        } else {
            let step = draft.kind == .progress ? 5 : 1
            let minimum = draft.kind == .progress ? 0 : 1
            let maximum = draft.kind == .progress ? 100 : draft.kind == .snooze ? 120 : 180
            store.updateDraft(value: Double(min(max(Int(draft.value) + delta * step, minimum), maximum)))
        }
    }
}

private struct WatchResultView: View {
    @EnvironmentObject private var store: WatchLocalStore
    var body: some View {
        ScrollView { VStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
            Text(store.resultTitle).font(.headline)
            if !store.resultDetail.isEmpty { Text(store.resultDetail).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            WatchActionButton("返回首页", primary: true) { store.path = [] }
            if store.document.undo != nil {
                Button("撤销这次修改") { store.undo() }.buttonStyle(.plain).font(.caption)
            }
        }.padding(.horizontal, 4) }.navigationTitle("已保存").navigationBarTitleDisplayMode(.inline)
    }
}

private struct WatchLocalInfoView: View {
    @EnvironmentObject private var store: WatchLocalStore
    @State private var reset = false
    private var testBlock: LocalWatchBlock? {
        store.state.blocks.filter { $0.state == .planned && store.state.task($0.taskID)?.completed == false }
            .sorted { $0.reminderDate < $1.reminderDate }.first
    }
    var body: some View {
        List {
            if let block = testBlock, let task = store.state.task(block.taskID) {
                Section("提醒测试") {
                    Text("\(task.title) · \(WatchFormat.time(block.start))").font(.caption2)
                    Button("查看完整提醒") { _ = store.showReminder(taskID: task.id, blockID: block.id) }
                    Button("5 秒后真实通知") { Task { await store.testNotification(taskID: task.id, blockID: block.id) } }
                    if store.testReminderDate != nil {
                        Text("已安排。留在 App 可看完整提醒；回表盘可测试系统通知。").font(.caption2).foregroundStyle(.green)
                    }
                }
            }
            Section("通知权限") {
                Text(store.notificationPermission).font(.caption2)
                Button("允许通知 / 重新检查") { Task { await store.enableNotifications() } }
            }
            Section("免费本地测试版") {
                Text("使用虚构任务，只保存在此表。尚未连接电脑或云端同步。").font(.caption2)
                Text("个人团队签名有 7 天期限，到期需用 Xcode 重新安装。").font(.caption2)
            }
            Button("重新载入样例", role: .destructive) { reset = true }
        }.navigationTitle("本地测试").navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("替换本表测试数据和计时？", isPresented: $reset) {
                Button("载入新的虚构样例", role: .destructive) { Task { await store.loadExamples() } }
            }
    }
}
