import SwiftUI

enum ReminderAlertSizing {
    static func width(in screen: CGRect) -> CGFloat { min(620, max(540, screen.width - 48)) }

    static func frame(for current: CGRect, contentHeight: CGFloat, in screen: CGRect) -> CGRect {
        let height = min(ceil(contentHeight), max(1, screen.height - 48))
        let width = min(current.width, screen.width)
        return CGRect(x: max(screen.minX, min(current.minX, screen.maxX - width)),
            y: max(screen.minY + 24, min(current.maxY - height, screen.maxY - 24 - height)),
            width: width, height: height)
    }
}

private struct ReminderAlertHeight: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct FittingReminderAlert<Content: View>: View {
    let width: CGFloat
    let onHeightChange: (CGFloat) -> Void
    @ViewBuilder let content: () -> Content
    var body: some View {
        content().frame(width: width).fixedSize(horizontal: false, vertical: true)
            .background(GeometryReader { geometry in
                Color.clear.preference(key: ReminderAlertHeight.self, value: geometry.size.height)
            })
            .onPreferenceChange(ReminderAlertHeight.self) { height in
                guard height.isFinite, height > 0 else { return }
                // AppKit resizing must happen after SwiftUI's layout transaction.
                DispatchQueue.main.async { onHeightChange(height) }
            }
    }
}

enum ReminderDelayRules {
    /// A delay within a planned session must leave time to start it.
    static func error(minutes: Int, block: DailyPlanBlock?, now: Date) -> String? {
        guard let block, now.addingTimeInterval(Double(minutes) * 60) >= block.endDate else { return nil }
        return "This session ends at \(LaterText.time(block.endDate)). Choose a shorter delay, or pick a new session time."
    }
}

enum ReminderDeadlineRules {
    static func settingDay(_ date: Date, on task: TaskItem, calendar: Calendar = .autoupdatingCurrent) -> TaskItem {
        var result = task
        result.dueDate = DueDateEditorRules.selectingDate(date, existingDueDate: task.dueDate,
            hasSpecificTime: task.dueDateHasTime, calendar: calendar)
        return result
    }

    static func minutes(for task: TaskItem, calendar: Calendar = .autoupdatingCurrent) -> Int? {
        guard let date = task.dueDate, task.dueDateHasTime else { return nil }
        return calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
    }

    static func settingTime(_ minutes: Int?, on task: TaskItem, now: Date = Date(),
                            calendar: Calendar = .autoupdatingCurrent) -> TaskItem {
        var result = task
        guard let minutes else {
            result.dueDate = task.dueDate.map { calendar.startOfDay(for: $0) }
            result.dueDateHasTime = false
            result.reminderMinutesPrior = nil
            return result
        }
        let normalized = HoverWheelRules.normalizedMinutesSinceMidnight(minutes)
        result.dueDate = calendar.date(bySettingHour: normalized / 60, minute: normalized % 60,
            second: 0, of: task.dueDate ?? now)
        result.dueDateHasTime = result.dueDate != nil
        // Existing nil lead time is deliberate; enabling time on an all-day task uses the established default.
        if !task.dueDateHasTime { result.reminderMinutesPrior = DueDateEditorRules.defaultMinutesPrior }
        return result
    }

    static func status(for task: TaskItem, now: Date, calendar: Calendar = .autoupdatingCurrent) -> String? {
        guard let date = task.dueDate else { return nil }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
            to: calendar.startOfDay(for: date)).day ?? 0
        if days < 0 { return "\(-days) day\(days == -1 ? "" : "s") overdue" }
        if days == 0 { return task.dueDateHasTime && date < now ? "Overdue" : "Due today" }
        return days == 1 ? "Due tomorrow" : "Due in \(days) days"
    }
}

/// The same content and typography serve standalone, planned and current-step reminders.
struct ReminderAlertContent<Actions: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Binding var task: TaskItem
    var classificationTask: Binding<TaskItem>? = nil
    var context: String? = nil
    var progressTitle = "Progress"
    var plannedBlock: DailyPlanBlock? = nil
    var missedBlock: DailyPlanBlock? = nil
    var now = Date()
    var notice: String? = nil
    var message: String? = nil
    var onShowSteps: (() -> Void)? = nil
    @ViewBuilder let actions: () -> Actions
    @State private var showHistory = false
    @State private var showTitle = false

    private var classification: Binding<TaskItem> { classificationTask ?? $task }
    private var assessed: TaskItem { classification.wrappedValue }
    private var assessment: Binding<PriorityAssessment?> {
        Binding(get: { assessed.priorityAssessment }, set: { value in
            var updated = assessed
            updated.priorityAssessment = value
            if let value { updated.priority = value.priority }
            classification.wrappedValue = updated
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 12)
            HStack(alignment: .top, spacing: 16) {
                routineFields.frame(maxWidth: .infinity, alignment: .leading).layoutPriority(1)
                priorityFields.padding(.leading, 14)
                    .overlay(alignment: .leading) { Rectangle().fill(Color.borderColor).frame(width: 1) }
            }
            .padding(.horizontal, 20).padding(.bottom, 14).zIndex(10)
            if let message {
                Text(message).font(.system(size: 12)).foregroundColor(.primaryRed)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20).padding(.bottom, 10)
                    .accessibilityIdentifier("reminder-message")
            }
            if message == nil, let notice {
                Text(notice).font(.system(size: 12)).foregroundColor(.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20).padding(.bottom, 10)
                    .accessibilityIdentifier("reminder-notice")
            }
            Divider()
            actions().padding(.horizontal, 16).padding(.vertical, 10)
                .accessibilityIdentifier("reminder-actions")
        }
        .environment(\.hoverWheelFont, .system(size: 13, weight: .medium))
        .solidPanelStyle(cornerRadius: 16, borderWidth: 1)
        .listTheme(assessed.reminderListIdentifier)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(Color.textSecondary).frame(width: 6, height: 6).accessibilityHidden(true)
                Text("TaskReminder")
                Spacer(minLength: 8)
                if let context { Text(context).multilineTextAlignment(.trailing).lineLimit(2).help(context) }
            }.font(.system(size: 11)).foregroundColor(.textSecondary)
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Button { showTitle = true } label: {
                    Text(task.title).font(.system(size: 20, weight: .semibold))
                        .foregroundColor(.textPrimary).multilineTextAlignment(.leading)
                        .lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain).help(task.title).accessibilityLabel(task.title)
                .popover(isPresented: $showTitle) {
                    ScrollView { Text(task.title).font(.system(size: 16)).textSelection(.enabled).padding(16) }
                        .frame(width: 440, height: 200)
                }
                if let status = ReminderDeadlineRules.status(for: task, now: now) {
                    Text(status).font(.system(size: 11, weight: .semibold)).fixedSize()
                        .foregroundColor(deadlineColor).padding(.horizontal, 7).padding(.vertical, 4)
                        .background(deadlineColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 5))
                }
            }
            if let block = plannedBlock {
                Text("Planned · \(block.startDate.formatted(date: .omitted, time: .shortened))–\(block.endDate.formatted(date: .omitted, time: .shortened)) · \(block.durationMinutes) min")
                    .font(.system(size: 12)).foregroundColor(.primaryBlue)
                RunningTaskNotice(plannedTaskID: block.taskID)
            } else if let block = missedBlock {
                Text("Missed · \(LaterText.day(block.startDate, now: now)), \(LaterText.range(block.interval))")
                    .font(.system(size: 12)).foregroundColor(.textSecondary)
            }
        }
    }

    private var deadlineColor: Color {
        guard let date = task.dueDate,
              date < (task.dueDateHasTime ? now : Calendar.current.startOfDay(for: now)) else { return .textSecondary }
        return Color(hex: colorScheme == .dark ? "#FF6266" : "#C42E36")
    }

    private var routineFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                fieldLabel("Deadline")
                HStack(spacing: 6) {
                    CompactHoverDateWheel(date: Binding(get: { task.dueDate ?? now }, set: {
                        task = ReminderDeadlineRules.settingDay($0, on: task)
                    }), compactWidth: 110, accessibilityLabel: "Deadline date",
                        compactTitle: task.dueDate.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "No date",
                        panelAlignment: .leading)
                    .contextMenu {
                        Button("Remove deadline") {
                            task.dueDate = nil; task.dueDateHasTime = false; task.reminderMinutesPrior = nil
                        }.disabled(task.dueDate == nil)
                    }
                    CompactHoverOptionalTimeWheel(minutesSinceMidnight: Binding(
                        get: { ReminderDeadlineRules.minutes(for: task) },
                        set: { task = ReminderDeadlineRules.settingTime($0, on: task, now: now) }),
                        accessibilityLabel: "Deadline time")
                }
            }.zIndex(30)
            HStack(spacing: 16) {
                HStack(spacing: 8) {
                    fieldLabel("Duration")
                    if task.steps.isEmpty {
                        CompactHoverDurationWheel(totalMinutes: $task.durationMinutes, minimumMinutes: 5,
                            maximumMinutes: 480, compactWidth: 76, labelStyle: .duration,
                            accessibilityLabel: "Task duration", panelAlignment: .leading)
                    } else {
                        TaskDurationSummary(task: task)
                    }
                }
                HStack(spacing: 6) {
                    Text("Difficulty").font(.system(size: 12)).foregroundColor(.textSecondary)
                    CompactHoverWheelPicker(selection: $task.difficulty,
                        options: (1...10).map { HoverWheelOption(value: $0, title: "\($0) / 10") },
                        compactWidth: 60, accessibilityLabel: "Task difficulty")
                }
            }.zIndex(20)
            VStack(spacing: 7) {
                HStack(alignment: .firstTextBaseline) {
                    Text(progressTitle).font(.system(size: 12)).foregroundColor(.textSecondary)
                    Spacer(minLength: 8)
                    Text("\(Int(task.progress * 100))%")
                        .font(.system(size: 18, weight: .semibold)).monospacedDigit()
                }
                HStack(spacing: 8) {
                    progressButton("minus", label: "Decrease progress") { task.progress = max(0, task.progress - 0.1) }
                    Slider(value: $task.progress, in: 0...1).tint(.primaryGreen)
                        .accessibilityLabel("Task progress").accessibilityIdentifier("reminder-progress")
                    progressButton("plus", label: "Increase progress") { task.progress = min(1, task.progress + 0.1) }
                }
            }
            if let note = task.progressNotes.last {
                Button { showHistory = true } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(note.note).font(.system(size: 12)).lineLimit(2)
                        Text("Latest note · \(note.timestamp.formatted(date: .omitted, time: .shortened)) · View history")
                            .font(.system(size: 11))
                    }.foregroundColor(.textSecondary).multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain).accessibilityLabel("View progress history")
                .popover(isPresented: $showHistory) {
                    ScrollView {
                        ProgressNotesHistoryView(notes: task.progressNotes, maximumCount: Int.max, showEmptyState: false, maximumNoteLines: nil)
                            .padding(16)
                    }.frame(width: 460, height: 300)
                }
            }
            if let onShowSteps {
                Button("View all steps", action: onShowSteps).buttonStyle(.borderless)
                    .font(.system(size: 12)).accessibilityIdentifier("reminder-steps")
            }
        }
    }

    private var priorityFields: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Priority").foregroundColor(.textSecondary)
                Spacer()
                if assessed.priorityAssessment == nil {
                    Menu(assessed.priority.displayName) {
                        ForEach(assessed.category.allowedPriorities, id: \.self) { priority in
                            Button(priority.displayName) { var value = assessed; value.priority = priority; classification.wrappedValue = value }
                        }
                    }.menuStyle(.borderlessButton).fixedSize()
                } else { Text(assessed.priority.displayName).fontWeight(.semibold) }
            }.font(.system(size: 12))
            PriorityMapView(assessment: assessment, presentation: .reminder)
            if let value = assessed.priorityAssessment {
                Text("\(value.importance < 1.0 / 3 ? "Small impact" : value.importance < 2.0 / 3 ? "Meaningful" : "Important") · \(value.urgency < 1.0 / 3 ? "Can wait" : value.urgency < 2.0 / 3 ? "Soon" : "Urgent")")
                    .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            }
            Menu {
                ForEach(TaskCategory.allCases, id: \.self) { category in
                    Button(category.displayName) {
                        var value = assessed; value.category = category
                        if value.priorityAssessment == nil, !category.allowedPriorities.contains(value.priority) { value.priority = .medium }
                        classification.wrappedValue = value
                    }
                }
            } label: {
                Text("\(assessed.category.displayName) · \(TaskRanker.shared.reminderTier(for: assessed).displayName)")
                    .font(.system(size: 12)).foregroundColor(.textSecondary)
            }.menuStyle(.borderlessButton).fixedSize()
        }.frame(width: 180)
    }

    private func fieldLabel(_ title: String) -> some View {
        Text(title).font(.system(size: 12)).foregroundColor(.textSecondary).frame(width: 60, alignment: .leading)
    }

    private func progressButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 12)).frame(width: 23, height: 23) }
            .buttonStyle(.plain).background(Color.textSecondary.opacity(0.10), in: Circle()).accessibilityLabel(label)
    }
}

/// Explains why a planned reminder appeared during other work. It goes away if that work stops.
struct RunningTaskNotice: View {
    let plannedTaskID: String
    @ObservedObject var sessions = MiniProgressController.shared

    var body: some View {
        let titles = sessions.runningTasks.filter { $0.id != plannedTaskID }.map(\.title)
        if !titles.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text("Still in progress: \(titles.joined(separator: ", "))")
                    .lineLimit(1).help(titles.joined(separator: ", "))
                Text("Start this task now, or use Later to move it.")
            }
            .font(.system(size: 12)).foregroundColor(.textSecondary)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("reminder-running-task")
        }
    }
}

struct ReminderAlertActions<Secondary: View, Primary: View>: View {
    @ViewBuilder let secondary: () -> Secondary
    @ViewBuilder let primary: () -> Primary
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { secondary(); Spacer(minLength: 6); primary() }
            VStack(alignment: .trailing, spacing: 8) {
                secondary().frame(maxWidth: .infinity, alignment: .leading)
                primary()
            }
        }.font(.system(size: 13))
    }
}

/// Used by long-term session reminders, which do not support Later.
struct ReminderSnoozeControl: View {
    @Binding var minutes: Int
    let action: () -> Void
    var body: some View {
        Button("Snooze", action: action)
        CompactHoverDurationWheel(totalMinutes: $minutes, minimumMinutes: 1, maximumMinutes: 1_440,
            compactWidth: 76, labelStyle: .duration, accessibilityLabel: "Snooze duration", panelAlignment: .bottomLeading)
    }
}

/// Starts the task like Start, then shows its timer full screen.
struct StartInFocusModeButton: View {
    let start: () -> Bool
    let accepted: (Bool) -> Void

    var body: some View {
        Button {
            let started = start()
            accepted(started)
            if started { MiniProgressController.shared.enterFocusMode() }
        } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 12, weight: .semibold))
        }
        .buttonStyle(ReminderAlertButtonStyle(primary: true))
        .help("Start in focus mode: the timer fills the screen")
        .accessibilityLabel("Start in focus mode")
    }
}

struct ReminderAlertButtonStyle: ButtonStyle {
    var primary = false
    @Environment(\.listTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: primary ? .semibold : .regular))
            .foregroundColor(primary ? (theme?.accentText ?? (colorScheme == .dark ? .black : .white)) : .textPrimary)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(primary ? (theme?.accent ?? Color(hex: colorScheme == .dark ? "#69ADFF" : "#0065CF")) : .cardBackground,
                        in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(primary ? Color.clear : .borderColor))
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}
