import SwiftUI

struct TaskAlertView: View {
    let task: TaskItem
    let onStart: (TaskItem) -> Bool
    let onUpdate: (TaskItem) -> Bool
    let onSnooze: (TaskItem) -> Bool
    let onComplete: (TaskItem) -> Bool
    
    @State private var priority: TaskPriority
    @State private var category: TaskCategory
    @State private var durationMinutes: Int
    @State private var progress: Double
    @State private var difficulty: Int
    @State private var dueDate: Date?
    @State private var dueDateHasTime: Bool
    @State private var reminderMinutesPrior: Int?
    @State private var saveError: String?
    
    init(task: TaskItem, onStart: @escaping (TaskItem) -> Bool, onUpdate: @escaping (TaskItem) -> Bool, onSnooze: @escaping (TaskItem) -> Bool, onComplete: @escaping (TaskItem) -> Bool) {
        self.task = task
        self.onStart = onStart
        self.onUpdate = onUpdate
        self.onSnooze = onSnooze
        self.onComplete = onComplete
        let initialPriority: TaskPriority = task.category == .mustDo && task.priority == .low ? .medium : task.priority
        _priority = State(initialValue: initialPriority)
        _category = State(initialValue: task.category)
        _durationMinutes = State(initialValue: task.durationMinutes)
        _progress = State(initialValue: task.progress)
        _difficulty = State(initialValue: task.difficulty)
        _dueDate = State(initialValue: task.dueDate)
        _dueDateHasTime = State(initialValue: task.dueDateHasTime)
        _reminderMinutesPrior = State(initialValue: task.reminderMinutesPrior)
    }
    
    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: Spacing.xl) {
                    HStack(spacing: Spacing.md) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 40))
                            .foregroundColor(.urgentBadge)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Task Requires Attention")
                                .font(.system(size: 34, weight: .bold))
                                .foregroundColor(.textPrimary)
                            Text("Update progress or start a focused work session.")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundColor(.textSecondary)
                        }
                        Spacer()
                    }
                    .padding(.top, Spacing.xl)

                    VStack(alignment: .leading, spacing: Spacing.md) {
                        Text(task.title)
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundColor(.textPrimary)
                            .lineLimit(4)
                        HStack(spacing: Spacing.sm) {
                            Badge(text: priority.displayName, color: priorityColor)
                            Badge(text: category.displayName, color: categoryColor)
                            Badge(text: "Time Duration \(durationMinutes)m", color: .secondary)
                            Badge(text: "Difficulty \(difficulty)/10", color: .primaryOrange)
                            Badge(text: TaskRanker.shared.reminderTier(for: updatedTask()).displayName, color: tierColor)
                        }
                        if let dueDate {
                            Text(deadlineText(dueDate)).captionStyle()
                                .foregroundColor(dueDate < Date() ? .primaryRed : .textSecondary)
                        }
                    }
                    .cardStyle()

                    HStack(alignment: .top, spacing: Spacing.xl) {
                        VStack(alignment: .leading, spacing: Spacing.xs) {
                            Text("Priority").captionStyle()
                            Picker("Priority", selection: $priority) {
                                ForEach(category.allowedPriorities, id: \.self) { value in
                                    Text(value.displayName).tag(value)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                        }

                        VStack(alignment: .leading, spacing: Spacing.xs) {
                            Text("Type").captionStyle()
                            Picker("Type", selection: $category) {
                                ForEach(TaskCategory.allCases, id: \.self) { value in
                                    Text(value.displayName).tag(value)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .onChange(of: category) { _ in
                                if !category.allowedPriorities.contains(priority) {
                                    priority = .medium
                                }
                            }
                        }
                    }

                    DueDateEditor(
                        dueDate: $dueDate,
                        dueDateHasTime: $dueDateHasTime,
                        reminderMinutesPrior: $reminderMinutesPrior
                    )

                    VStack(spacing: Spacing.sm) {
                        Text("Progress")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.textPrimary)
                        HStack {
                            Button(action: { progress = max(0, progress - 0.1) }) {
                                Image(systemName: "minus.circle.fill").font(.system(size: 30))
                            }.buttonStyle(.plain)
                            Slider(value: $progress, in: 0...1.0)
                                .tint(.primaryGreen)
                            Button(action: { progress = min(1.0, progress + 0.1) }) {
                                Image(systemName: "plus.circle.fill").font(.system(size: 30))
                            }.buttonStyle(.plain)
                        }
                        Text("\(Int(progress * 100))% complete")
                            .font(.system(size: 22, weight: .bold, design: .monospaced))
                            .foregroundColor(.textPrimary)

                        ProgressNotesHistoryView(
                            notes: task.progressNotes,
                            maximumCount: 3,
                            showEmptyState: true,
                            compact: true
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    HStack(spacing: Spacing.xl) {
                        HStack {
                            Text("Time Duration")
                            CompactHoverWheelPicker(
                                selection: $durationMinutes,
                                options: stride(from: 5, through: 480, by: 5).map {
                                    HoverWheelOption(
                                        value: $0,
                                        title: HoverWheelRules.durationTitle(minutes: $0)
                                    )
                                },
                                compactWidth: 108,
                                accessibilityLabel: "Time duration"
                            )
                        }
                        HStack {
                            Text("Difficulty")
                            CompactHoverWheelPicker(
                                selection: $difficulty,
                                options: (1...10).map {
                                    HoverWheelOption(value: $0, title: "\($0) / 10")
                                },
                                compactWidth: 90,
                                accessibilityLabel: "Difficulty"
                            )
                        }
                    }
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(.textPrimary)

                    Text(encouragementText(progress))
                        .font(.system(size: 17, weight: .medium))
                        .foregroundColor(.textSecondary)
                        .multilineTextAlignment(.center)

                    if let saveError {
                        Label(saveError, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.primaryRed)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(Spacing.xxl)
            }

            Divider()

            HStack(spacing: Spacing.lg) {
                Button("Snooze") {
                    reportAcceptance(onSnooze(updatedTask()))
                }.buttonStyle(SecondaryButtonStyle())
                Button("Start Task") {
                    reportAcceptance(onStart(updatedTask()))
                }.buttonStyle(PrimaryButtonStyle())
                Button("Update Progress") {
                    let task = updatedTask(progress: progress >= 1.0 ? 1.0 : nil)
                    if task.progress >= 1.0 {
                        reportAcceptance(onComplete(task))
                    } else {
                        reportAcceptance(onUpdate(task))
                    }
                }
                .buttonStyle(PrimaryButtonStyle(color: progress >= 1 ? .primaryGreen : nil,
                                                fallback: .primaryBlue))
            }
            .padding(.horizontal, Spacing.xxl)
            .padding(.vertical, Spacing.lg)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .solidPanelStyle(cornerRadius: 18, borderWidth: 2)
        .listTheme(task.reminderListIdentifier)
    }
    
    var priorityColor: Color {
        switch priority { case .high: return .primaryRed; case .medium: return .primaryOrange; case .low: return .primaryYellow }
    }
    var categoryColor: Color {
        switch category { case .mustDo: return .mustDoColor; case .wantTo: return .wantToColor }
    }
    var tierColor: Color {
        switch TaskRanker.shared.reminderTier(for: updatedTask()) {
        case .critical: return .primaryRed
        case .focus: return .primaryOrange
        case .nudge: return .primaryBlue
        case .passive: return .textSecondary
        }
    }
    
    func deadlineText(_ date: Date) -> String {
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: Date()), to: Calendar.current.startOfDay(for: date)).day ?? 0
        if days < 0 { return "Overdue!" }
        if days == 0 { return "Due today!" }
        if days == 1 { return "Due tomorrow" }
        return "\(days) days remaining"
    }
    
    func encouragementText(_ p: Double) -> String {
        if category == .wantTo && TaskRanker.shared.reminderTier(for: updatedTask()) == .nudge {
            return "This is coming up, but it is still a Want To Do. Update progress, start it, or consider rescheduling if it no longer fits."
        }
        if p >= 1.0 { return "Ready to complete? Great work!" }
        if p >= 0.75 { return "Almost done! Give it that final push!" }
        if p >= 0.5 { return "You're halfway there! The hardest part is behind you." }
        if p >= 0.25 { return "You're making progress! Keep the momentum going." }
        return "You've got this! Every journey starts with a single step."
    }
    
    func updatedTask(progress forcedProgress: Double? = nil) -> TaskItem {
        var updated = task
        updated.priority = priority
        updated.category = category
        updated.durationMinutes = durationMinutes
        updated.progress = forcedProgress ?? progress
        updated.difficulty = difficulty
        updated.dueDate = dueDate
        updated.dueDateHasTime = dueDate != nil && dueDateHasTime
        updated.reminderMinutesPrior = TaskItem.normalizedMinutesPrior(
            reminderMinutesPrior,
            hasDueDateAndTime: dueDate != nil && dueDateHasTime
        )
        return updated
    }

    private func reportAcceptance(_ accepted: Bool) {
        saveError = accepted
            ? nil
            : "The change could not be saved locally. This alert will stay open so you can try again."
    }
}
