import SwiftUI

struct DailyPlanView: View {
    let initialToday: [TaskItem]
    let initialLater: [TaskItem]
    let protectedAnchor: LongTermAnchor?
    let onConfirm: ([TaskItem]) -> Void
    let onClose: () -> Void
    
    @State private var today: [TaskItem]
    @State private var later: [TaskItem]
    
    init(
        initialToday: [TaskItem],
        initialLater: [TaskItem],
        protectedAnchor: LongTermAnchor? = nil,
        onConfirm: @escaping ([TaskItem]) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.initialToday = initialToday
        self.initialLater = initialLater
        self.protectedAnchor = protectedAnchor
        self.onConfirm = onConfirm
        self.onClose = onClose
        _today = State(initialValue: initialToday)
        _later = State(initialValue: initialLater)
    }
    
    var body: some View {
        VStack(spacing: Spacing.xl) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Plan Today")
                        .font(.system(size: 34, weight: .bold))
                        .foregroundColor(.textPrimary)
                    Text(protectedAnchor == nil
                         ? "These 5 tasks will be the only tasks that can actively interrupt you today."
                         : "Today's Long-Term Anchor is protected; choose up to four short-term tasks.")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(.textSecondary)
                }
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 22))
                        .foregroundColor(.textSecondary)
                }
                .buttonStyle(.plain)
            }
            
            HStack(alignment: .top, spacing: Spacing.xl) {
                taskColumn(
                    title: "Today",
                    subtitle: "\(today.count)/\(shortTermLimit) short-term",
                    tasks: today,
                    isTodayColumn: true
                )
                
                Rectangle()
                    .fill(Color.borderColor)
                    .frame(width: 1)
                
                taskColumn(
                    title: "Other Tasks",
                    subtitle: "\(later.count) waiting",
                    tasks: later,
                    isTodayColumn: false
                )
            }
            
            HStack {
                Spacer()
                Button("Confirm Today's Plan") {
                    onConfirm(Array(today.prefix(shortTermLimit)))
                }
                .buttonStyle(PrimaryButtonStyle(color: .primaryBlue))
            }
        }
        .padding(Spacing.xxl)
        .solidPanelStyle(cornerRadius: 18, borderWidth: 2)
    }
    
    private func taskColumn(title: String, subtitle: String, tasks: [TaskItem], isTodayColumn: Bool) -> some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack {
                Text(title)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(.textPrimary)
                Spacer()
                Text(subtitle).captionStyle()
            }
            
            ScrollView {
                LazyVStack(spacing: Spacing.sm) {
                    if isTodayColumn, let protectedAnchor {
                        protectedAnchorRow(protectedAnchor)
                            .dashboardEntrance(order: 0)
                    }
                    ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                        DailyPlanTaskRow(
                            task: task,
                            isTodayColumn: isTodayColumn,
                            canMoveToToday: today.count < shortTermLimit,
                            canMoveUp: isTodayColumn && index > 0,
                            canMoveDown: isTodayColumn && index < today.count - 1,
                            onMovePrimary: {
                                if isTodayColumn { moveToLater(task) }
                                else { moveToToday(task) }
                            },
                            onMoveUp: { moveTodayTask(from: index, to: index - 1) },
                            onMoveDown: { moveTodayTask(from: index, to: index + 1) }
                        )
                        .dashboardEntrance(order: index + (isTodayColumn && protectedAnchor != nil ? 1 : 0))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    
    private func moveToToday(_ task: TaskItem) {
        guard today.count < shortTermLimit else { return }
        later.removeAll { $0.id == task.id }
        today.append(task)
    }
    
    private func moveToLater(_ task: TaskItem) {
        today.removeAll { $0.id == task.id }
        later.insert(task, at: 0)
    }
    
    private func moveTodayTask(from source: Int, to destination: Int) {
        guard today.indices.contains(source), today.indices.contains(destination) else { return }
        let item = today.remove(at: source)
        today.insert(item, at: destination)
    }

    private var shortTermLimit: Int { protectedAnchor == nil ? 5 : 4 }

    private func protectedAnchorRow(_ anchor: LongTermAnchor) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack {
                Label("Protected Long-Term Anchor", systemImage: "lock.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.primaryBlue)
                Spacer()
                Text(anchor.state.rawValue.capitalized).captionStyle()
            }
            Text(anchor.title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.textPrimary)
            Text("\(anchor.startDate.formatted(date: .omitted, time: .shortened))–\(anchor.endDate.formatted(date: .omitted, time: .shortened)) · Move it in Weekly Calendar")
                .captionStyle()
        }
        .padding(Spacing.md)
        .background(Color.primaryBlue.opacity(0.10))
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primaryBlue.opacity(0.5)))
    }
}

private struct DailyPlanTaskRow: View {
    let task: TaskItem
    let isTodayColumn: Bool
    let canMoveToToday: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onMovePrimary: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Text(task.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.textPrimary)
                .lineLimit(2)
            HStack(spacing: 4) {
                Text(TaskRanker.shared.reminderTier(for: task).displayName)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.primaryBlue)
                Text("-").captionStyle()
                Text(task.category.displayName).captionStyle()
                Text("-").captionStyle()
                Text("D\(task.difficulty)").captionStyle()
                if let due = task.dueDate {
                    Text("-").captionStyle()
                    Text(due.formatted(date: .abbreviated, time: .omitted)).captionStyle()
                }
            }
            
            HStack {
                if isTodayColumn {
                    Button(action: onMoveUp) { Image(systemName: "arrow.up") }
                        .disabled(!canMoveUp)
                    Button(action: onMoveDown) { Image(systemName: "arrow.down") }
                        .disabled(!canMoveDown)
                    Spacer()
                    Button("Move to Later", action: onMovePrimary)
                } else {
                    Spacer()
                    Button("Move to Today", action: onMovePrimary)
                        .disabled(!canMoveToToday)
                }
            }
            .buttonStyle(.plain)
            .foregroundColor(.primaryBlue)
            .font(.system(size: 12, weight: .medium))
        }
        .padding(Spacing.md)
        .background(Color.cardBackground)
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.borderColor, lineWidth: 1)
        )
    }
}
