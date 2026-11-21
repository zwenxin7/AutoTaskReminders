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
    let onReplan: (() -> Void)?
    @State private var now = Date()
    @State private var snoozeMinutes = SettingsManager.shared.settings.snoozeDelayMinutes
    @State private var message: String?

    init(task: TaskItem, onStart: @escaping (TaskItem) -> Bool, onUpdate: @escaping (TaskItem) -> Bool,
         onSnooze: @escaping (TaskItem, Int) -> Bool, onComplete: @escaping (TaskItem) -> Bool,
         onShuffle: ((String) -> TaskItem?)? = nil, plannedBlock: DailyPlanBlock? = nil, onReplan: (() -> Void)? = nil) {
        _draft = State(initialValue: TaskFieldDraft(TaskRanker.shared.normalizedTask(task)))
        self.onStart = onStart; self.onUpdate = onUpdate; self.onSnooze = onSnooze
        self.onComplete = onComplete; self.onShuffle = onShuffle
        self.plannedBlock = plannedBlock; self.onReplan = onReplan
    }

    var body: some View {
        Group {
            if let parent = stepParent {
                StepTaskAlertView(parentID: parent.id, onStart: onStart, onSnooze: onSnooze,
                    onComplete: onComplete, onShuffle: onShuffle, plannedBlock: plannedBlock, onReplan: onReplan,
                    onSelectStandalone: receive, requestedStepID: task.id == parent.id ? nil : task.id)
            } else if let latest {
                ReminderAlertContent(task: Binding(get: { task }, set: { value in
                    draft = TaskFieldDraft(self.latest ?? latest)
                    draft.edited = value
                }),
                    plannedBlock: plannedBlock, now: now, message: message) {
                    ReminderAlertActions {
                        HStack(spacing: 6) {
                            if let onShuffle {
                                Button("Shuffle") {
                                    guard let next = onShuffle(task.id) else { message = "No other task is available right now."; return }
                                    receive(next)
                                }
                            }
                            Button("Snooze") {
                                if let block = plannedBlock, now.addingTimeInterval(Double(snoozeMinutes) * 60) >= block.endDate {
                                    message = "Choose a shorter snooze or replan this block."
                                } else { accept(onSnooze(task, snoozeMinutes)) }
                            }
                            CompactHoverDurationWheel(totalMinutes: $snoozeMinutes, minimumMinutes: 1, maximumMinutes: 1_440,
                                compactWidth: 76, labelStyle: .duration, accessibilityLabel: "Snooze duration", panelAlignment: .bottomLeading)
                            if let onReplan { Button("Replan", action: onReplan) }
                        }.buttonStyle(.borderless)
                    } primary: {
                        HStack(spacing: 6) {
                            Button(task.progress >= 1 ? "Complete task" : "Save progress") {
                                accept(task.progress >= 1 ? onComplete(task) : onUpdate(task))
                            }.buttonStyle(ReminderAlertButtonStyle())
                            Button("Start") { accept(onStart(task)) }
                                .buttonStyle(ReminderAlertButtonStyle(primary: true))
                                .disabled(plannedBlock.map { now >= $0.endDate } ?? false)
                        }
                    }
                }
            } else {
                Text("This task is no longer available.").font(.system(size: 13)).foregroundColor(.textSecondary)
            }
        }
        .onReceive(Timer.publish(every: 15, on: .main, in: .common).autoconnect()) { now = $0 }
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

    private func accept(_ accepted: Bool) {
        message = accepted ? nil : plannedBlock == nil
            ? "The change could not be saved. Retry; your edits are still here."
            : "The plan may have changed or ended, or the change could not be saved. Replan or retry."
    }

    private func receive(_ next: TaskItem) {
        draft = TaskFieldDraft(TaskRanker.shared.normalizedTask(next))
        message = nil
        snoozeMinutes = SettingsManager.shared.settings.snoozeDelayMinutes
    }
}
