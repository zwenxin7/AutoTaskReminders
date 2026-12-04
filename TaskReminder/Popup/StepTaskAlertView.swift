import SwiftUI

struct StepTaskAlertView: View {
    @State var parentID: String
    let onStart: (TaskItem) -> Bool
    let onSnooze: (TaskItem, Int) -> Bool
    let onComplete: (TaskItem) -> Bool
    let onShuffle: ((String) -> TaskItem?)?
    let plannedBlock: DailyPlanBlock?
    let later: ReminderLater?
    let onSelectStandalone: (TaskItem) -> Void
    var requestedStepID: String? = nil
    @ObservedObject private var sync = ReminderSyncEngine.shared
    @StateObject private var laterModel = SmartLaterModel()
    @State private var selectedID: String?
    @State private var draft: TaskFieldDraft?
    @State private var parentDraft: TaskFieldDraft?
    @State private var showSteps = false
    @State private var snoozeMinutes = SettingsManager.shared.settings.snoozeDelayMinutes
    @State private var error: String?
    @State private var now = Date()

    private var parent: TaskItem? { sync.task(withID: parentID) }
    private func next(in parent: TaskItem) -> TaskItem? {
        parent.steps.first { $0.id == (selectedID ?? requestedStepID) && !$0.isCompleted } ?? parent.nextStep
    }
    private func current(in parent: TaskItem) -> TaskItem {
        let selected = next(in: parent) ?? parent
        if selected.id == parent.id { return editedParent(parent) }
        let edited = draft?.original.id == selected.id ? draft?.merging(into: selected) ?? selected : selected
        return TaskHierarchyRules.inheriting(task: edited, from: editedParent(parent))
    }

    private func editedParent(_ parent: TaskItem) -> TaskItem {
        parentDraft?.merging(into: parent) ?? parent
    }

    private func editParent(_ value: TaskItem, from parent: TaskItem) {
        var edits = TaskFieldDraft(self.parent ?? parent)
        edits.edited = value
        parentDraft = edits
    }

    private func context(for parent: TaskItem) -> String {
        var value = "\(parent.title) · \(parent.stepSummary)"
        if let date = parent.dueDate {
            value += " · Parent due \(date.formatted(date: .abbreviated, time: parent.dueDateHasTime ? .shortened : .omitted))"
        }
        return value
    }

    var body: some View {
        Group {
            if let parent {
                let request = later.map { later -> LaterRequest in
                    let value = current(in: parent)
                    return later.coordinator.request(for: value, parent: value.id == parent.id ? nil : editedParent(parent),
                                                     moving: later.movingBlock)
                }
                let suggestions = request.map { laterModel.suggestions(for: $0, later!.coordinator) } ?? LaterSuggestions()
                ReminderAlertContent(task: Binding(get: { current(in: self.parent ?? parent) }, set: { value in
                    let latest = self.parent ?? parent
                    if let step = next(in: latest) {
                        var edits = TaskFieldDraft(step)
                        edits.edited = value
                        draft = edits
                    } else {
                        editParent(value, from: latest)
                    }
                }),
                    classificationTask: Binding(get: { editedParent(self.parent ?? parent) }, set: { editParent($0, from: parent) }),
                    context: context(for: parent),
                    progressTitle: next(in: parent) == nil ? "Overall progress" : "Step progress",
                    plannedBlock: plannedBlock, missedBlock: later?.missedBlock, now: now,
                    notice: request.flatMap { laterModel.notice(for: $0, suggestions, later!.coordinator) }, message: error,
                    onShowSteps: { if saveEdits(in: parent) { showSteps = true } }) {
                    ReminderAlertActions {
                        secondaryActions(parent, request, suggestions).disabled(laterModel.isConfirming)
                    } primary: {
                        primaryActions(parent).disabled(laterModel.isConfirming)
                    }
                }
                .popover(isPresented: $showSteps) {
                    VStack(alignment: .leading, spacing: 12) {
                        Menu("Choose step") {
                            ForEach(parent.steps.filter { !$0.isCompleted }) { step in
                                Button(step.title) {
                                    guard saveEdits(in: parent) else { return }
                                    selectedID = step.id; draft = nil; showSteps = false
                                }
                            }
                        }.fixedSize()
                        ScrollView { TaskStepsView(parentID: parentID, allowsEditing: false) }
                    }.padding(16).frame(width: 480, height: 340)
                }
            } else {
                Text("This task is no longer available.").font(.system(size: 13)).foregroundColor(.textSecondary).padding(20)
            }
        }
        .onReceive(Timer.publish(every: 15, on: .main, in: .common).autoconnect()) { now = $0 }
        .task { if let later { await laterModel.refresh(later.coordinator) } }
    }

    private func secondaryActions(_ parent: TaskItem, _ request: LaterRequest?, _ suggestions: LaterSuggestions) -> some View {
        HStack(spacing: 6) {
            if let onShuffle {
                Button("Shuffle") {
                    guard saveEdits(in: parent) else { return }
                    guard let other = onShuffle(parent.id) else { error = "No other task is available."; return }
                    if other.steps.isEmpty { onSelectStandalone(other) }
                    else { parentID = other.id; selectedID = nil; draft = nil; parentDraft = nil; error = nil }
                }.fixedSize()
            }
            if let later, let request {
                LaterButton(model: laterModel, later: later, request: request, suggestions: suggestions, now: now,
                            message: $error, edits: { pendingEdits(in: self.parent ?? parent) },
                            onRemind: { remind(inMinutes: $0, parent: self.parent ?? parent) })
            } else {
                ReminderSnoozeControl(minutes: $snoozeMinutes) { _ = remind(inMinutes: snoozeMinutes, parent: parent) }
            }
        }.buttonStyle(.borderless)
    }

    private func remind(inMinutes minutes: Int, parent: TaskItem) -> String? {
        if let message = ReminderDelayRules.error(minutes: minutes, block: plannedBlock, now: Date()) { return message }
        guard saveEdits(in: parent) else { return error }
        let target = plannedBlock.flatMap { sync.task(withID: $0.taskID) } ?? sync.task(withID: parent.id) ?? parent
        accept(onSnooze(target, minutes))
        return error
    }

    /// Only changed items are saved, so a step doesn't store values inherited from its parent.
    private func pendingEdits(in parent: TaskItem) -> [TaskItem] {
        var edits: [TaskItem] = []
        let editedParent = editedParent(parent)
        if parentDraft != nil, editedParent != parent { edits.append(editedParent) }
        let value = current(in: parent)
        if draft?.original.id == value.id, value != sync.task(withID: value.id) { edits.append(value) }
        return edits
    }

    private func primaryActions(_ parent: TaskItem) -> some View {
        HStack(spacing: 6) {
            if next(in: parent) != nil {
                Button("Step done") {
                    guard saveParentEdits() else { return }
                    let value = current(in: self.parent ?? parent)
                    let accepted = plannedBlock?.taskID == value.id ? onComplete(value) : TaskScheduler.shared.completeTask(value)
                    accept(accepted)
                    if accepted { selectedID = nil; draft = nil }
                }.buttonStyle(ReminderAlertButtonStyle())
                Button("Start step") {
                    guard saveParentEdits() else { return }
                    accept(onStart(current(in: self.parent ?? parent)))
                }.buttonStyle(ReminderAlertButtonStyle(primary: true))
                    .disabled(plannedBlock.map { now >= $0.endDate } ?? false)
                StartInFocusModeButton {
                    guard saveParentEdits() else { return false }
                    return onStart(current(in: self.parent ?? parent))
                } accepted: { accept($0) }
                    .disabled(plannedBlock.map { now >= $0.endDate } ?? false)
            } else {
                Button("Complete big task") { accept(onComplete(current(in: parent))) }
                    .buttonStyle(ReminderAlertButtonStyle(primary: true))
            }
        }
    }

    /// Switching steps or snoozing must not throw away edits to the current step or its parent classification.
    private func saveEdits(in parent: TaskItem) -> Bool {
        guard saveParentEdits() else { return false }
        let value = current(in: self.parent ?? parent)
        guard draft?.original.id == value.id else { return true }
        guard value != sync.task(withID: value.id) else { self.draft = nil; return true }
        guard accept(TaskScheduler.shared.updateTask(value, status: value.status)) else { return false }
        self.draft = nil
        return true
    }

    private func saveParentEdits() -> Bool {
        guard parentDraft != nil else { return true }
        guard let parent else { return accept(false) }
        let value = editedParent(parent)
        guard value == parent || accept(sync.updateTask(value, status: parent.status)) else { return false }
        self.parentDraft = nil
        return true
    }

    @discardableResult
    private func accept(_ result: Bool) -> Bool {
        error = result ? nil : sync.lastSyncError ?? "The change could not be saved. Try again or choose another time."
        return result
    }
}
