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
                    VStack(spacing: 10) {
                        Image(systemName: "bell").font(.title2).foregroundStyle(.green)
                        Text("本地测试版").font(.headline)
                        Text("载入虚构任务，测试提醒和计时。").font(.caption2).foregroundStyle(.secondary)
                        Button("载入样例并启用提醒") { Task { await store.loadExamples() } }
                            .tint(.green)
                    }.scenePadding()
                } else { WatchHomeView() }
            }
            .navigationTitle("TaskReminder")
            .navigationDestination(for: WatchRoute.self) { route in
                switch route {
                case .today: WatchTodayView()
                case .detail(let task, let block): WatchTaskView(taskID: task, blockID: block)
                case .focus: WatchFocusView()
                case .summary: WatchSessionSummaryView()
                case .editor: WatchDraftView()
                case .result: WatchResultView()
                case .localInfo: WatchLocalInfoView()
                }
            }
        }
        .alert("未完成操作", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("知道了") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }
}

private struct WatchHomeView: View {
    @EnvironmentObject private var store: WatchLocalStore
    var body: some View {
        List {
            if let session = store.state.session, !session.ended || !session.reviewed,
               let task = store.state.currentTask {
                NavigationLink(value: session.ended ? WatchRoute.summary : .focus) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(session.ended ? "本次已结束 · 记录" : session.paused ? "专注已暂停" : "正在专注")
                            .font(.caption2).foregroundStyle(session.paused ? .orange : .green)
                        Text(task.title).font(.headline).lineLimit(2)
                    }
                }
            } else if let block = store.state.blocks.filter({ $0.state == .planned && $0.end > Date() && store.state.task($0.taskID)?.completed == false }).sorted(by: { $0.start < $1.start }).first,
                      let task = store.state.task(block.taskID) {
                Section("下一件事") {
                    NavigationLink(value: WatchRoute.detail(task.id, block.id)) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(task.title).font(.headline).lineLimit(2)
                            Text(block.reminderDate, style: .time).font(.caption)
                            ProgressView(value: task.progress).tint(.green)
                        }
                    }
                    Button("开始专注") { store.start(taskID: task.id, blockID: block.id) }.tint(.green)
                }
            } else {
                Label("今天，做得很好。", systemImage: "checkmark.circle").foregroundStyle(.green)
            }
            if store.draft != nil { NavigationLink("继续未保存的修改", value: WatchRoute.editor) }
            NavigationLink("今日安排", value: WatchRoute.today)
            NavigationLink("本地测试与通知", value: WatchRoute.localInfo)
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
                        Text(block.start, style: .time).font(.caption2).foregroundStyle(.green)
                        Text(task.title).lineLimit(2)
                        Text(block.state == .finished ? "本次已结束" : "\(block.durationMinutes) 分钟")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }.navigationTitle("今日安排")
    }
}

private struct WatchTaskView: View {
    @EnvironmentObject private var store: WatchLocalStore
    let taskID: UUID
    let blockID: UUID?
    var body: some View {
        List {
            if let task = store.state.task(taskID) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(task.title).font(.headline).lineLimit(3)
                    if let step = task.nextStep { Text("当前：\(step.title)").font(.caption2) }
                    if let block = store.state.block(blockID) {
                        Text("\(block.start.formatted(date: .omitted, time: .shortened))–\(block.end.formatted(date: .omitted, time: .shortened))").font(.caption2)
                    }
                    Text("\(task.deadline.formatted(date: .abbreviated, time: .shortened)) 截止")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Button(task.completed ? "任务已完成" : "开始专注") { store.start(taskID: taskID, blockID: blockID) }
                    .disabled(task.completed).tint(.green)
                edit("进度", value: "\(Int(task.progress * 100))%", kind: .progress)
                edit("专注时长", value: "\(task.durationMinutes) 分钟", kind: .duration)
                if blockID != nil {
                    edit("稍后提醒", value: "", kind: .snooze)
                    edit("下次提醒", value: "", kind: .reminder)
                }
                edit("截止日期", value: "", kind: .deadline)
                if task.nextStep != nil {
                    Button("完成当前步骤") { store.complete(taskID: taskID, stepOnly: true) }.disabled(task.completed)
                }
                Button("完成整个任务") { store.complete(taskID: taskID, stepOnly: false) }.disabled(task.completed)
                Button("测试提醒 · 5 秒后") { Task { await store.testNotification(taskID: taskID, blockID: blockID) } }
                    .disabled(task.completed)
            }
        }.navigationTitle("任务详情")
    }
    private func edit(_ label: String, value: String, kind: LocalWatchDraft.Kind) -> some View {
        Button { store.beginDraft(taskID: taskID, blockID: blockID, kind: kind) } label: {
            HStack { Text(label); Spacer(minLength: 4); Text(value).font(.caption2).foregroundStyle(.secondary) }
        }
    }
}

private struct WatchFocusView: View {
    @EnvironmentObject private var store: WatchLocalStore
    var body: some View {
        if let session = store.state.session, let task = store.state.currentTask {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remaining = session.remaining(at: context.date)
                VStack(spacing: 6) {
                    Text(task.nextStep?.title ?? task.title).font(.caption).lineLimit(1)
                    Button {
                        store.beginDraft(taskID: task.id, blockID: session.blockID, kind: .duration)
                    } label: {
                        ZStack {
                            Circle().stroke(.green.opacity(0.18), lineWidth: 3)
                            Circle().trim(from: 0, to: min(1, remaining / session.totalSeconds))
                                .stroke(session.paused ? .orange : .green, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            Text(clock(remaining)).font(.system(size: 29, weight: .medium, design: .rounded)).monospacedDigit()
                        }.frame(width: 100, height: 100)
                    }.buttonStyle(.plain).accessibilityLabel("剩余 \(Int(remaining / 60)) 分钟，点此调整时长")
                    HStack {
                        Button(session.paused ? "继续" : "暂停") { store.pauseOrResume() }
                        Button("结束") { store.end() }
                    }
                }
                .onChange(of: remaining <= 0) { _, ended in if ended { store.refresh() } }
            }.navigationTitle(session.paused ? "已暂停" : "正在专注")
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
        }.navigationTitle("结束本次")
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
                                dateField(draft.date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted))), label: "时", kind: .hour, width: 31)
                                dateField(draft.date.formatted(.dateTime.minute(.twoDigits)), label: "分", kind: .minute, width: 31)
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
                                Button("保存") { store.saveDraft() }.tint(.green)
                                Button("+") { change(1) }.buttonStyle(.plain).frame(width: 24, height: 40).accessibilityLabel("增加选中字段")
                            }
                        } else { Button("保存") { store.saveDraft() }.tint(.green) }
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
        VStack(spacing: 9) {
            Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
            Text(store.resultTitle).font(.headline)
            Text("已记录在此手表").font(.caption2).foregroundStyle(.secondary)
            Button("返回首页") { store.path = [] }.tint(.green)
            if store.document.undo != nil, store.resultTitle != "5 秒后测试提醒" {
                Button("撤销这次修改") { store.undo() }.buttonStyle(.plain).font(.caption)
            }
        }.navigationTitle("操作结果")
    }
}

private struct WatchLocalInfoView: View {
    @EnvironmentObject private var store: WatchLocalStore
    @State private var reset = false
    var body: some View {
        List {
            Section("免费本地测试版") {
                Text("使用虚构任务，只保存在此表。尚未连接电脑或云端同步。").font(.caption2)
                Text("个人团队签名有 7 天期限，到期需用 Xcode 重新安装。").font(.caption2)
            }
            Button("允许通知 / 重新检查") { Task { await store.enableNotifications() } }
            Text(store.notificationPermission).font(.caption2)
            Button("重新载入样例", role: .destructive) { reset = true }
        }.navigationTitle("本地测试")
            .confirmationDialog("替换本表测试数据和计时？", isPresented: $reset) {
                Button("载入新的虚构样例", role: .destructive) { Task { await store.loadExamples() } }
            }
    }
}
