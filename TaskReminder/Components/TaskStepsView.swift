import SwiftUI
import UniformTypeIdentifiers

/// Shared by Dashboard, Deadlines and task reminders. Editing stays inline; each step is
/// still the same Apple reminder when attached, reordered, completed or detached.
struct TaskStepsView: View {
    let parentID: String
    var allowsEditing = true
    var addRequest = 0
    /// Supplied by the Calendar sidebar so a step can be planned at a precise time.
    var onChooseTime: ((TaskItem) -> Void)? = nil
    @ObservedObject var planningManager: DailyPlanManager = .shared
    @ObservedObject private var sync = ReminderSyncEngine.shared
    @State private var draft = ""
    @State private var identities: [UUID] = []
    @State private var adding = false
    @State private var error: String?
    @State private var expandedStep: String?
    @State private var showsAddField = false
    @FocusState private var isAddingStep: Bool

    private var parent: TaskItem? { sync.task(withID: parentID) }
    private var steps: [TaskItem] { parent?.steps ?? [] }
    private var attachable: [TaskItem] {
        sync.topLevelTasks.filter { $0.id != parentID && $0.steps.isEmpty && !$0.isCompleted }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !steps.isEmpty {
                HStack {
                    Text(parent?.stepSummary ?? "Steps").foregroundColor(.textSecondary)
                    Spacer(minLength: 4)
                    if allowsEditing {
                        AddTaskStepsButton(parentID: parentID, action: beginAdding)
                        attachMenu
                    }
                }.font(.system(size: 11))
            }
            if !steps.isEmpty {
                ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Button {
                                accept(step.isCompleted ? sync.reopenStep(step.id) : TaskScheduler.shared.completeTask(step))
                            } label: {
                                Image(systemName: step.isCompleted ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(step.isCompleted ? .primaryGreen : .textSecondary)
                            }
                            .buttonStyle(.plain).accessibilityLabel("\(step.isCompleted ? "Reopen" : "Complete") \(step.title)")
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(index + 1). \(step.title)")
                                    .strikethrough(step.isCompleted).foregroundColor(step.isCompleted ? .textSecondary
                                        : parent?.nextStep?.id == step.id ? .primaryBlue : .textPrimary)
                                if onChooseTime != nil {
                                    Text(HoverWheelRules.durationTitle(minutes: step.durationMinutes))
                                        .font(.system(size: 10)).foregroundColor(.textSecondary)
                                }
                                if let date = step.dueDate {
                                    Text(date.formatted(date: .abbreviated, time: step.dueDateHasTime ? .shortened : .omitted))
                                        .font(.system(size: 10)).foregroundColor(.textSecondary)
                                }
                                if onChooseTime != nil, let planned = planningManager.nextPlannedBlock(for: step.id) {
                                    Text("Planned \(planned.startDate.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.system(size: 10)).foregroundColor(.primaryBlue)
                                        .accessibilityIdentifier("calendar-planned-\(step.id)")
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            if !step.isCompleted, onChooseTime == nil {
                                CompactHoverDurationWheel(totalMinutes: Binding(get: { step.durationMinutes }, set: { minutes in
                                    guard var latest = sync.task(withID: step.id) else { return }
                                    latest.durationMinutes = minutes
                                    accept(sync.updateTask(latest, status: latest.status))
                                }), minimumMinutes: 5, maximumMinutes: 480, compactWidth: 70,
                                    labelStyle: .duration, accessibilityLabel: "\(step.title) duration", panelAlignment: .trailing)
                                Button { accept(TaskScheduler.shared.startTask(step)) } label: { Image(systemName: "play.fill") }
                                    .buttonStyle(.plain).help("Start this step").accessibilityLabel("Start \(step.title)")
                            }
                            if let onChooseTime, !step.isCompleted {
                                PlanningTaskButton(task: step, onChooseTime: onChooseTime)
                            }
                            if allowsEditing, !step.isCompleted { FocusMenu(taskID: step.id, title: step.title) }
                            if allowsEditing {
                                Menu {
                                    if let onChooseTime, !step.isCompleted {
                                        Button("Choose time…") { onChooseTime(step) }
                                        Button("Start now") { accept(TaskScheduler.shared.startTask(step)) }
                                    }
                                    if !step.isCompleted { Button("Edit details") { expandedStep = expandedStep == step.id ? nil : step.id } }
                                    Button("Move up") { accept(sync.moveStep(step.id, by: -1)) }.disabled(index == 0)
                                    Button("Move down") { accept(sync.moveStep(step.id, by: 1)) }.disabled(index == steps.count - 1)
                                    if !step.isCompleted { Button("Make standalone") { accept(sync.detachStep(step.id)) } }
                                } label: { Image(systemName: "ellipsis") }
                                .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Options for \(step.title)")
                            }
                        }
                        .font(.system(size: 11)).padding(.vertical, 4).contentShape(Rectangle())
                        .onDrag { NSItemProvider(object: ("taskreminder-step:" + step.id) as NSString) }
                        .modifier(TaskHierarchyDropTarget(enabled: onChooseTime == nil) { providers in
                            Self.readTask(providers) { id in
                                if sync.groupID(for: id) != parentID,
                                   !sync.attachStep(id, to: parentID) { accept(false); return }
                                accept(sync.moveStep(id, before: step.id))
                            }
                        })
                        .modifier(PlanningChooseTimeAction(
                            onChooseTime: step.isCompleted ? nil : onChooseTime.map { choose in { choose(step) } }))
                        if expandedStep == step.id, !step.isCompleted {
                            AnyView(DashboardTaskRow(task: step, initiallyExpanded: true, presentation: .deadlines, onChooseTime: onChooseTime, planningManager: planningManager))
                        }
                    }
                }
            }
            if allowsEditing && (showsAddField || !steps.isEmpty) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    TextField("Add a step…", text: $draft, axis: .vertical)
                        .lineLimit(1...5).textFieldStyle(.roundedBorder).onSubmit(add)
                        .focused($isAddingStep)
                        .accessibilityIdentifier("task-new-step-\(parentID)")
                        .disabled(adding).accessibilityLabel("Add steps, one per line")
                    if !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button(action: add) { Image(systemName: adding ? "hourglass" : "plus.circle.fill") }
                            .buttonStyle(.plain).disabled(adding).help("Add steps, one per line").accessibilityLabel("Add steps")
                    } else if steps.isEmpty { attachMenu }
                }.font(.system(size: 11))
            }
            if let error {
                HStack(alignment: .top) {
                    Text(error).foregroundColor(.primaryRed)
                    if !draft.isEmpty { Button("Retry", action: add).disabled(adding) }
                }.font(.system(size: 11))
            }
        }
        .onChange(of: draft) { _ in if !adding { identities = [] } }
        .onAppear { if addRequest > 0 { beginAdding() } }
        .onChange(of: addRequest) { _ in beginAdding() }
    }

    private func beginAdding() {
        showsAddField = true
        isAddingStep = true
    }

    private var attachMenu: some View {
        Menu {
            ForEach(attachable) { task in Button(task.title) { accept(sync.attachStep(task.id, to: parentID)) } }
            if attachable.isEmpty { Text("No standalone reminders to attach") }
        } label: { Image(systemName: "link.badge.plus") }
        .menuStyle(.borderlessButton).fixedSize().help("Attach an existing reminder")
        .accessibilityLabel("Attach an existing reminder")
    }

    private func accept(_ result: Bool) {
        error = result ? nil : sync.lastSyncError ?? "Could not save this step. Try again."
    }

    private func add() {
        guard !adding else { return }
        let lines = draft.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { return }
        if identities.count != lines.count { identities = lines.map { _ in UUID() } }
        adding = true; error = nil
        Task { @MainActor in
            var remaining = lines
            defer { adding = false }
            do {
                while let title = remaining.first, let id = identities.first {
                    try await sync.addStep(title: title, to: parentID, identity: id)
                    remaining.removeFirst(); identities.removeFirst()
                    draft = remaining.joined(separator: "\n")
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    @discardableResult
    static func readTask(_ providers: [NSItemProvider], receive: @escaping @MainActor (String) -> Void) -> Bool {
        guard let provider = providers.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else { return false }
        _ = provider.loadObject(ofClass: NSString.self) { value, _ in
            guard let value = value as? String else { return }
            let prefixes = ["taskreminder-step:", "taskreminder-task:", "taskreminder-plan:"]
            guard let prefix = prefixes.first(where: value.hasPrefix) else { return }
            let id = String(value.dropFirst(prefix.count))
            Task { @MainActor in receive(id) }
        }
        return true
    }
}

struct AddTaskStepsButton: View {
    let parentID: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { Label("Add steps", systemImage: "plus") }
            .font(.system(size: 11)).buttonStyle(.bordered).controlSize(.small).fixedSize()
            .help("Add subtasks, one per line")
            .accessibilityIdentifier("task-add-steps-\(parentID)")
    }
}

/// Derived duration has no adjustment control: edit the individual steps instead.
struct TaskDurationSummary: View {
    let task: TaskItem

    var body: some View {
        Text(HoverWheelRules.durationTitle(minutes: task.durationMinutes))
            .font(.system(size: 12, weight: .medium)).monospacedDigit()
            .padding(.horizontal, 10).frame(minHeight: 28)
            .help("Total duration of all steps. Adjust a step's duration to change the total.")
            .accessibilityLabel("Total step duration")
            .accessibilityValue("\(task.durationMinutes) minutes")
            .accessibilityIdentifier("task-total-duration-\(task.id)")
    }
}
