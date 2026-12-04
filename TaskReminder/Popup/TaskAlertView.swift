import SwiftUI

struct TaskAlertView: View {
    @ObservedObject private var sync = ReminderSyncEngine.shared
    @State private var draft: TaskFieldDraft
    let onStart: (TaskItem) -> Bool
    let onUpdate: (TaskItem) -> Bool
    let onSnooze: (TaskItem, Int) -> Bool
    let onComplete: (TaskItem) -> Bool
    let onShuffle: ((String) -> TaskItem?)?
    let plannedBlock: DailyPlanBlock?
    let later: ReminderLater?
    @StateObject private var laterModel = SmartLaterModel()
    @State private var now = Date()
    @State private var snoozeMinutes = SettingsManager.shared.settings.snoozeDelayMinutes
    @State private var message: String?

    init(task: TaskItem, onStart: @escaping (TaskItem) -> Bool, onUpdate: @escaping (TaskItem) -> Bool,
         onSnooze: @escaping (TaskItem, Int) -> Bool, onComplete: @escaping (TaskItem) -> Bool,
         onShuffle: ((String) -> TaskItem?)? = nil, plannedBlock: DailyPlanBlock? = nil, later: ReminderLater? = nil) {
        _draft = State(initialValue: TaskFieldDraft(TaskRanker.shared.normalizedTask(task)))
        self.onStart = onStart; self.onUpdate = onUpdate; self.onSnooze = onSnooze
        self.onComplete = onComplete; self.onShuffle = onShuffle
        self.plannedBlock = plannedBlock; self.later = later
    }

    var body: some View {
        Group {
            if let parent = stepParent {
                StepTaskAlertView(parentID: parent.id, onStart: onStart, onSnooze: onSnooze,
                    onComplete: onComplete, onShuffle: onShuffle, plannedBlock: plannedBlock, later: later,
                    onSelectStandalone: receive, requestedStepID: task.id == parent.id ? nil : task.id)
            } else if let latest {
                let request = later.map { $0.coordinator.request(for: task, moving: $0.movingBlock) }
                let suggestions = request.map { laterModel.suggestions(for: $0, later!.coordinator) } ?? LaterSuggestions()
                ReminderAlertContent(task: Binding(get: { task }, set: { value in
                    draft = TaskFieldDraft(self.latest ?? latest)
                    draft.edited = value
                }),
                    plannedBlock: plannedBlock, missedBlock: later?.missedBlock, now: now,
                    notice: request.flatMap { laterModel.notice(for: $0, suggestions, later!.coordinator) }, message: message) {
                    ReminderAlertActions {
                        HStack(spacing: 6) {
                            if let onShuffle {
                                Button("Shuffle") {
                                    guard let next = onShuffle(task.id) else { message = "No other task is available right now."; return }
                                    receive(next)
                                }.fixedSize()
                            }
                            if let later, let request {
                                LaterButton(model: laterModel, later: later, request: request, suggestions: suggestions,
                                            now: now, message: $message, edits: { [task] }, onRemind: remind)
                            } else {
                                ReminderSnoozeControl(minutes: $snoozeMinutes) { accept(onSnooze(task, snoozeMinutes)) }
                            }
                        }.buttonStyle(.borderless).disabled(laterModel.isConfirming)
                    } primary: {
                        HStack(spacing: 6) {
                            Button(task.progress >= 1 ? "Complete task" : "Save progress") {
                                accept(task.progress >= 1 ? onComplete(task) : onUpdate(task))
                            }.buttonStyle(ReminderAlertButtonStyle())
                            Button("Start") { accept(onStart(task)) }
                                .buttonStyle(ReminderAlertButtonStyle(primary: true))
                                .disabled(plannedBlock.map { now >= $0.endDate } ?? false)
                            StartInFocusModeButton { onStart(task) } accepted: { accept($0) }
                                .disabled(plannedBlock.map { now >= $0.endDate } ?? false)
                        }.disabled(laterModel.isConfirming)
                    }
                }
            } else {
                Text("This task is no longer available.").font(.system(size: 13)).foregroundColor(.textSecondary)
            }
        }
        .onReceive(Timer.publish(every: 15, on: .main, in: .common).autoconnect()) { now = $0 }
        .task { if let later, stepParent == nil { await laterModel.refresh(later.coordinator) } }
    }

    private var stepParent: TaskItem? {
        sync.topLevelTasks.first { !$0.steps.isEmpty && ($0.id == task.id || $0.steps.contains { $0.id == task.id }) }
    }

    private var latest: TaskItem? {
        sync.task(withID: draft.original.id).map(TaskRanker.shared.normalizedTask)
    }

    private var task: TaskItem {
        latest.map(draft.merging(into:)) ?? draft.edited
    }

    private func remind(inMinutes minutes: Int) -> String? {
        if let error = ReminderDelayRules.error(minutes: minutes, block: plannedBlock, now: Date()) { return error }
        accept(onSnooze(task, minutes))
        return message
    }

    private func accept(_ accepted: Bool) {
        message = accepted ? nil : plannedBlock == nil
            ? "The change could not be saved. Retry; your edits are still here."
            : "The plan may have changed or ended, or the change could not be saved. Try again or choose another time."
    }

    private func receive(_ next: TaskItem) {
        draft = TaskFieldDraft(TaskRanker.shared.normalizedTask(next))
        message = nil
        if let later, case .loading = laterModel.calendarState { Task { await laterModel.refresh(later.coordinator) } }
        snoozeMinutes = SettingsManager.shared.settings.snoozeDelayMinutes
    }
}
