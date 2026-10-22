import SwiftUI

struct StepTaskAlertView: View {
    @State var parentID: String
    let onStart: (TaskItem) -> Bool
    let onSnooze: (TaskItem, Int) -> Bool
    let onComplete: (TaskItem) -> Bool
    let onShuffle: ((String) -> TaskItem?)?
    let plannedBlock: DailyPlanBlock?
    let onReplan: (() -> Void)?
    let onSelectStandalone: (TaskItem) -> Void
    var requestedStepID: String? = nil
    @ObservedObject private var sync = ReminderSyncEngine.shared
    @State private var selectedID: String?
    @State private var showSteps = false
    @State private var snoozeMinutes = SettingsManager.shared.settings.snoozeDelayMinutes
    @State private var error: String?
    @State private var now = Date()

    private var parent: TaskItem? { sync.task(withID: parentID) }
    private var next: TaskItem? {
        parent?.steps.first { $0.id == (selectedID ?? requestedStepID) && !$0.isCompleted } ?? parent?.nextStep
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let parent {
                ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                Text(parent.title).font(.system(size: 17, weight: .semibold)).lineLimit(3)
                HStack(spacing: 8) {
                    Text(parent.stepSummary)
                    if let block = plannedBlock {
                        Text("· \(block.startDate.formatted(date: .omitted, time: .shortened))–\(block.endDate.formatted(date: .omitted, time: .shortened))")
                    } else if let due = parent.dueDate { Text("· Due \(due.formatted(date: .abbreviated, time: .omitted))") }
                }.font(.system(size: 11)).foregroundColor(.textSecondary)
                if let next {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(next.title).font(.system(size: 23, weight: .semibold))
                            if let date = next.dueDate {
                                Text("Step due \(date.formatted(date: .abbreviated, time: next.dueDateHasTime ? .shortened : .omitted))")
                                    .font(.system(size: 11)).foregroundColor(.textSecondary)
                            }
                            if let note = next.progressNotes.last { Text(note.note).font(.system(size: 12)).lineLimit(3) }
                        }
                        Spacer(minLength: 8)
                        CompactHoverDurationWheel(totalMinutes: Binding(get: { next.durationMinutes }, set: { value in
                            guard var step = sync.task(withID: next.id) else { return }
                            step.durationMinutes = value
                            accept(sync.updateTask(step, status: step.status))
                        }), minimumMinutes: 5, maximumMinutes: 480, compactWidth: 82,
                            labelStyle: .duration, accessibilityLabel: "Step duration", panelAlignment: .trailing)
                    }
                    DisclosureGroup(isExpanded: $showSteps) {
                        TaskStepsView(parentID: parentID, allowsEditing: false)
                    } label: {
                        HStack {
                            Text("All steps")
                            Spacer()
                            Menu("Choose step") {
                                ForEach(parent.steps.filter { !$0.isCompleted }) { step in
                                    Button(step.title) { selectedID = step.id }
                                }
                            }.menuStyle(.borderlessButton).fixedSize()
                        }
                    }.font(.system(size: 11))
                } else {
                    Text("All steps are done. Is the big task finished?")
                        .font(.system(size: 20, weight: .medium))
                    TaskStepsView(parentID: parentID)
                }
                }.frame(maxWidth: .infinity, alignment: .leading)
                }
                if let error { Text(error).font(.system(size: 11)).foregroundColor(.primaryRed) }
                Divider()
                ViewThatFits(in: .horizontal) {
                    HStack { secondaryActions(parent); Spacer(minLength: 6); primaryActions(parent) }
                    VStack(alignment: .leading, spacing: 8) { primaryActions(parent); secondaryActions(parent) }
                }
            } else { Text("This task is no longer available.").foregroundColor(.textSecondary) }
        }
        .padding(22).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .solidPanelStyle(cornerRadius: 16).listTheme(parent?.reminderListIdentifier)
        .onReceive(Timer.publish(every: 15, on: .main, in: .common).autoconnect()) { now = $0 }
    }

    private func secondaryActions(_ parent: TaskItem) -> some View {
        HStack(spacing: 7) {
            Button("Snooze") {
                if let block = plannedBlock, now.addingTimeInterval(Double(snoozeMinutes) * 60) >= block.endDate {
                    error = "Choose a shorter snooze or replan this block."
                } else {
                    let target = plannedBlock.flatMap { sync.task(withID: $0.taskID) } ?? parent
                    accept(onSnooze(target, snoozeMinutes))
                }
            }
            CompactHoverDurationWheel(totalMinutes: $snoozeMinutes, minimumMinutes: 1, maximumMinutes: 1_440,
                compactWidth: 72, labelStyle: .duration, accessibilityLabel: "Snooze duration", panelAlignment: .leading)
            if let onReplan { Button("Replan", action: onReplan) }
            if let onShuffle {
                Menu {
                    Button("Shuffle") {
                        guard let other = onShuffle(parent.id) else { error = "No other task is available."; return }
                        // The parent alert can also shuffle to a standalone reminder.
                        if other.steps.isEmpty { onSelectStandalone(other) }
                        else { parentID = other.id; selectedID = nil; error = nil }
                    }
                } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).fixedSize()
            }
        }.buttonStyle(.borderless).font(.system(size: 12))
    }

    private func primaryActions(_ parent: TaskItem) -> some View {
        HStack(spacing: 7) {
            if let next {
                Button("Step done") {
                    if plannedBlock?.taskID == next.id { accept(onComplete(next)) }
                    else { accept(TaskScheduler.shared.completeTask(next)) }
                    selectedID = nil
                }.buttonStyle(SecondaryButtonStyle())
                Button("Start step") { accept(onStart(next)) }.buttonStyle(PrimaryButtonStyle())
                    .disabled(plannedBlock.map { now >= $0.endDate } ?? false)
            } else {
                Button("Complete big task") { accept(onComplete(parent)) }.buttonStyle(PrimaryButtonStyle())
            }
        }
    }

    private func accept(_ result: Bool) {
        error = result ? nil : sync.lastSyncError ?? "The change could not be saved. Retry, or replan if this block has ended."
    }
}
