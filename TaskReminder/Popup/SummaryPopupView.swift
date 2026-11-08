import SwiftUI

struct SummaryPopupView: View {
    let tasks: [TaskItem]
    let onClose: () -> Void
    let onStart: (TaskItem) -> Void
    let onUpdate: (TaskItem) -> Void
    let onComplete: (TaskItem) -> Void
    
    var body: some View {
        VStack(spacing: Spacing.md) {
            HStack {
                Image(systemName: "list.bullet.rectangle")
                    .font(.system(size: 20))
                    .foregroundColor(.primaryBlue)
                Text("Current Tasks").titleStyle()
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundColor(.textSecondary)
                }
                .buttonStyle(.plain)
            }
            
            if tasks.isEmpty {
                VStack(spacing: Spacing.lg) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 36))
                        .foregroundColor(.primaryGreen)
                    Text("All Caught Up!").subtitleStyle()
                    Text("No pending tasks.").bodyStyle()
                }
                .padding(.vertical, Spacing.xl)
            } else {
                ScrollView {
                    VStack(spacing: Spacing.sm) {
                        ForEach(tasks.prefix(10)) { task in
                            TaskSummaryRow(
                                task: task,
                                onStart: onStart,
                                onUpdate: onUpdate,
                                onComplete: onComplete
                            )
                        }
                    }
                }
                .frame(maxHeight: 400)
            }
        }
        .padding(Spacing.lg)
        .frame(width: 620)
        .solidPanelStyle(cornerRadius: 16, borderWidth: 1.5)
    }
}

private struct TaskSummaryRow: View {
    let task: TaskItem
    @Environment(\.listTheme) private var listTheme
    let onStart: (TaskItem) -> Void
    let onUpdate: (TaskItem) -> Void
    let onComplete: (TaskItem) -> Void
    
    @State private var isExpanded = false
    @State private var priority: TaskPriority
    @State private var category: TaskCategory
    @State private var durationMinutes: Int
    @State private var difficulty: Int
    @State private var progress: Double
    @State private var dueDate: Date?
    @State private var dueDateHasTime: Bool
    @State private var reminderMinutesPrior: Int?
    
    init(task: TaskItem, onStart: @escaping (TaskItem) -> Void, onUpdate: @escaping (TaskItem) -> Void, onComplete: @escaping (TaskItem) -> Void) {
        self.task = task
        self.onStart = onStart
        self.onUpdate = onUpdate
        self.onComplete = onComplete
        let initialPriority: TaskPriority = task.category == .mustDo && task.priority == .low ? .medium : task.priority
        _priority = State(initialValue: initialPriority)
        _category = State(initialValue: task.category)
        _durationMinutes = State(initialValue: task.durationMinutes)
        _difficulty = State(initialValue: task.difficulty)
        _progress = State(initialValue: task.progress)
        _dueDate = State(initialValue: task.dueDate)
        _dueDateHasTime = State(initialValue: task.dueDateHasTime)
        _reminderMinutesPrior = State(initialValue: task.reminderMinutesPrior)
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack(spacing: Spacing.sm) {
                Image(systemName: priority.sfSymbolName)
                    .foregroundColor(priorityColor(priority))
                    .font(.system(size: 14, weight: .bold))
                
                VStack(alignment: .leading, spacing: 2) {
                    Text(task.title)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(isExpanded ? 3 : 1)
                    HStack(spacing: 4) {
                        Text(category.displayName)
                            .font(.system(size: 10))
                            .foregroundColor(category == .mustDo ? .mustDoColor : .wantToColor)
                        if let due = dueDate {
                            Text("-")
                            Text(deadlineText(due))
                                .font(.system(size: 10))
                                .foregroundColor(due < Date() ? .primaryRed : .textSecondary)
                        }
                        Text("-")
                        Text("~\(task.steps.isEmpty ? durationMinutes : task.durationMinutes)m")
                            .font(.system(size: 10))
                            .foregroundColor(.textSecondary)
                        Text("-")
                        Text("D\(difficulty)")
                            .font(.system(size: 10))
                            .foregroundColor(.primaryOrange)
                        Text("-")
                        Text("\(Int(progress * 100))%")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.primaryGreen)
                    }
                }
                Spacer()
                Button(action: { withAnimation(.easeInOut(duration: 0.18)) { isExpanded.toggle() } }) {
                    Image(systemName: isExpanded ? "chevron.up.circle.fill" : "chevron.down.circle")
                        .font(.system(size: 18))
                        .foregroundColor(listTheme?.accent ?? .primaryBlue)
                }
                .buttonStyle(.plain)
            }
            
            if isExpanded {
                VStack(alignment: .leading, spacing: Spacing.md) {
                    if let listName = task.reminderListName {
                        Label(listName, systemImage: "list.bullet")
                            .captionStyle()
                    }
                    if let due = dueDate {
                        Label(deadlineText(due), systemImage: "calendar")
                            .captionStyle()
                    }
                    Label(task.status.rawValue, systemImage: "circle.dashed")
                        .captionStyle()
                    Label(TaskRanker.shared.reminderTier(for: updatedTask()).displayName, systemImage: "bell.badge")
                        .captionStyle()
                    
                    Picker("Priority", selection: $priority) {
                        ForEach(category.allowedPriorities, id: \.self) { p in
                            Text(p.displayName).tag(p)
                        }
                    }
                    .pickerStyle(.segmented)
                    
                    Picker("Type", selection: $category) {
                        ForEach(TaskCategory.allCases, id: \.self) { c in
                            Text(c.displayName).tag(c)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: category) { _ in
                        if !category.allowedPriorities.contains(priority) {
                            priority = .medium
                        }
                    }
                    
                    DueDateEditor(
                        dueDate: $dueDate,
                        dueDateHasTime: $dueDateHasTime,
                        reminderMinutesPrior: $reminderMinutesPrior
                    )
                    
                    HStack {
                        Text("Time Duration")
                        Spacer()
                        if task.steps.isEmpty {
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
                        } else {
                            TaskDurationSummary(task: task)
                        }
                    }
                    HStack {
                        Text("Difficulty")
                        Spacer()
                        CompactHoverWheelPicker(
                            selection: $difficulty,
                            options: (1...10).map {
                                HoverWheelOption(value: $0, title: "\($0) / 10")
                            },
                            compactWidth: 90,
                            accessibilityLabel: "Difficulty"
                        )
                    }
                    
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text("Progress: \(Int(progress * 100))%")
                            .captionStyle()
                        Slider(value: $progress, in: 0...1.0)
                            .tint(.primaryGreen)
                    }
                    
                    HStack {
                        Button("Start Task") {
                            onStart(updatedTask())
                        }
                        .buttonStyle(PrimaryButtonStyle())
                        
                        Button("Update Progress") {
                            let updated = updatedTask(progress: progress >= 1.0 ? 1.0 : nil)
                            if updated.progress >= 1.0 {
                                onComplete(updated)
                            } else {
                                onUpdate(updated)
                            }
                        }
                        .buttonStyle(PrimaryButtonStyle(color: progress >= 1 ? .primaryGreen : nil,
                                                        fallback: .primaryBlue))
                    }
                }
                .padding(Spacing.md)
                .listThemeSurface(.inner, radius: 10)
            }
        }
        .padding(.vertical, Spacing.sm)
        .padding(.horizontal, Spacing.md)
        .listThemeSurface(.outer, radius: 10)
        .listTheme(task.reminderListIdentifier)
    }
    
    private func updatedTask(progress forcedProgress: Double? = nil) -> TaskItem {
        var updated = task
        updated.priority = priority
        updated.category = category
        updated.durationMinutes = durationMinutes
        updated.difficulty = difficulty
        updated.dueDate = dueDate
        updated.dueDateHasTime = dueDate != nil && dueDateHasTime
        updated.reminderMinutesPrior = TaskItem.normalizedMinutesPrior(
            reminderMinutesPrior,
            hasDueDateAndTime: dueDate != nil && dueDateHasTime
        )
        updated.progress = forcedProgress ?? progress
        return updated
    }
    
    private func priorityColor(_ p: TaskPriority) -> Color {
        switch p {
        case .high: return .primaryRed
        case .medium: return .primaryOrange
        case .low: return .primaryYellow
        }
    }
    
    private func deadlineText(_ date: Date) -> String {
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: Date()), to: Calendar.current.startOfDay(for: date)).day ?? 0
        if days < 0 { return "Overdue" }
        if days == 0 { return "Today" }
        if days == 1 { return "Tomorrow" }
        return "\(days)d left"
    }
}
