import SwiftUI

enum TaskFormMode: String, CaseIterable {
    case task
    case reminder

    var title: String {
        switch self {
        case .task: return "Task"
        case .reminder: return "Reminder"
        }
    }

    var showsExtendedTaskFields: Bool { self == .task }
}

struct TaskClassificationProgress: Equatable {
    var mode: TaskFormMode? = nil
    var priority: TaskPriority? = nil
    var category: TaskCategory? = nil

    var showsPriorityStep: Bool { mode == .task }
    var showsCategoryStep: Bool { mode == .task && priority != nil }
    var isComplete: Bool {
        switch mode {
        case .reminder:
            return true
        case .task:
            guard let priority, let category else { return false }
            return category.allowedPriorities.contains(priority)
        case nil:
            return false
        }
    }

    func categoryIsAvailable(_ candidate: TaskCategory) -> Bool {
        guard let priority else { return false }
        return candidate.allowedPriorities.contains(priority)
    }
}

struct TaskFormView: View {
    let task: TaskItem
    let onSave: (TaskItem, LongTermPlanDraft?) -> Bool
    let onMoveToQuickTodos: () async throws -> Void
    let onSkip: () -> Void
    
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var priority: TaskPriority?
    @State private var category: TaskCategory?
    @State private var duration: Int = 30
    @State private var difficulty: Int = 5
    @State private var dueDate: Date?
    @State private var dueDateHasTime = false
    @State private var reminderMinutesPrior: Int?
    @State private var mode: TaskFormMode?
    @State private var titleScale: CGFloat = 0.9
    @State private var titleOpacity = 0.0
    @State private var didAnimateTitle = false
    @State private var isMovingToQuickTodos = false
    @State private var isMoveConfirmationPresented = false
    @State private var moveError: String?
    @State private var saveError: String?
    @State private var isLongTerm = false
    @State private var horizonKind: LongTermHorizonKind = .reviewDate
    @State private var horizonDate = Calendar.current.date(byAdding: .month, value: 1, to: Date()) ?? Date()
    @State private var desiredAnchors = 2
    @State private var minimumFocusMinutes = 25
    @State private var outcomeMode: LongTermOutcomeMode = .milestone
    
    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: Spacing.lg) {
                    HStack(alignment: .top, spacing: Spacing.md) {
                        Image(systemName: headerSymbolName)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundColor(.primaryBlue)
                            .frame(width: 26, height: 26)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("NEW TASK DETECTED")
                                .font(.system(size: 10, weight: .semibold))
                                .tracking(0.8)
                                .foregroundColor(.textSecondary)
                            Text(task.title)
                                .font(.system(size: 24, weight: .bold))
                                .foregroundColor(.textPrimary)
                                .lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                                .scaleEffect(titleScale, anchor: .leading)
                                .opacity(titleOpacity)
                        }
                        Spacer()
                    }

                    classificationStep(
                        number: 1,
                        title: "What is this?",
                        prompt: "Choose how TaskReminder should treat it."
                    ) {
                        HStack(spacing: 8) {
                            ForEach(TaskFormMode.allCases, id: \.self) { value in
                                choiceButton(
                                    title: value.title,
                                    systemImage: value == .task ? "checklist" : "bell"
                                ) {
                                    selectMode(value)
                                } isSelected: {
                                    mode == value
                                }
                            }
                        }
                    }

                    if classificationProgress.showsPriorityStep {
                        classificationStep(
                            number: 2,
                            title: "How important is it?",
                            prompt: "Choose the priority that is most accurate."
                        ) {
                            HStack(spacing: 8) {
                                ForEach(TaskPriority.allCases, id: \.self) { value in
                                    choiceButton(
                                        title: value.displayName,
                                        systemImage: value.sfSymbolName
                                    ) {
                                        priority = value
                                        if let category,
                                           !category.allowedPriorities.contains(value) {
                                            self.category = nil
                                        }
                                    } isSelected: {
                                        priority == value
                                    }
                                }
                            }
                        }
                        .transition(stepTransition)
                    }

                    if classificationProgress.showsCategoryStep {
                        classificationStep(
                            number: 3,
                            title: "What kind of commitment is it?",
                            prompt: "Choose the category without a suggested default."
                        ) {
                            HStack(spacing: 8) {
                                ForEach(TaskCategory.allCases, id: \.self) { value in
                                    choiceButton(
                                        title: value.displayName,
                                        systemImage: value.sfSymbolName,
                                        isEnabled: classificationProgress.categoryIsAvailable(value)
                                    ) {
                                        category = value
                                    } isSelected: {
                                        category == value
                                    }
                                }
                            }
                            if priority == .low {
                                Text("Must Do requires Medium or High priority.")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(.textSecondary)
                            }
                        }
                        .transition(stepTransition)
                    }

                    if classificationProgress.isComplete {
                        remainingPlanningControls
                            .transition(stepTransition)
                    }

                    if let formError = moveError ?? saveError ?? reminderTimingError {
                        Label(formError, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundColor(.primaryRed)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(Spacing.lg)
                .animation(stepAnimation, value: classificationProgress)
            }
            Divider()
            HStack(spacing: Spacing.lg) {
                Spacer()
                Button("Skip for 1 Hour", action: onSkip)
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(isMovingToQuickTodos)
                if classificationProgress.isComplete {
                    Button("Save", action: saveTask)
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(isMovingToQuickTodos || reminderTimingError != nil)
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
                Spacer()
            }
            .padding(.horizontal, Spacing.lg)
            .padding(.vertical, Spacing.md)
        }
        .frame(width: 520)
        .frame(maxHeight: .infinity)
        .solidPanelStyle(cornerRadius: 16, borderWidth: 1.5)
        .confirmationDialog(
            "Move only the title?",
            isPresented: $isMoveConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button("Move Title and Delete Reminder", role: .destructive) {
                moveToQuickTodos()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Small To-Dos store only the title. The Apple Reminder's due date, notes, recurrence, alarms, attachments, and list details will not be copied.")
        }
        .onAppear {
            duration = task.durationMinutes
            difficulty = task.difficulty
            dueDate = task.dueDate ?? DueDateEditorRules.defaultDueDate(
                referenceDate: Date(),
                calendar: .autoupdatingCurrent
            )
            dueDateHasTime = task.dueDate != nil && task.dueDateHasTime
            reminderMinutesPrior = task.reminderMinutesPrior
            startTitleAnimation()
        }
    }

    private var classificationProgress: TaskClassificationProgress {
        TaskClassificationProgress(mode: mode, priority: priority, category: category)
    }

    private var headerSymbolName: String {
        switch mode {
        case .task: return "checklist"
        case .reminder: return "bell.badge.fill"
        case nil: return "questionmark.circle"
        }
    }

    private var stepAnimation: Animation {
        reduceMotion
            ? .easeOut(duration: 0.12)
            : .spring(response: 0.42, dampingFraction: 0.86, blendDuration: 0.12)
    }

    private var stepTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .move(edge: .top).combined(with: .opacity)
    }

    private func classificationStep<Content: View>(
        number: Int,
        title: String,
        prompt: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Text("\(number)")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .frame(width: 22, height: 22)
                    .background(Color.primaryBlue)
                    .clipShape(Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                    Text(prompt)
                        .font(.system(size: 11))
                        .foregroundColor(.textSecondary)
                }
            }
            content()
        }
        .padding(14)
        .background(Color.cardBackground)
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.borderColor, lineWidth: 1)
        )
    }

    private func choiceButton(
        title: String,
        systemImage: String,
        isEnabled: Bool = true,
        action: @escaping () -> Void,
        isSelected: @escaping () -> Bool
    ) -> some View {
        Button {
            withAnimation(stepAnimation) { action() }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .semibold))
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundColor(isSelected() ? .white : .textPrimary)
            .frame(maxWidth: .infinity, minHeight: 36)
            .background(isSelected() ? Color.primaryBlue : Color.textSecondary.opacity(0.10))
            .cornerRadius(8)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(
                        isSelected() ? Color.primaryBlue : Color.borderColor,
                        lineWidth: 1
                    )
            )
            .opacity(isEnabled ? 1 : 0.38)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityValue(isSelected() ? "Selected" : "Not selected")
    }

    private var remainingPlanningControls: some View {
        VStack(spacing: Spacing.lg) {
            VStack(alignment: .leading, spacing: Spacing.md) {
                Text(mode == .reminder ? "Reminder details" : "Planning details")
                    .font(.system(size: 16, weight: .semibold))

                DueDateEditor(
                    dueDate: $dueDate,
                    dueDateHasTime: $dueDateHasTime,
                    reminderMinutesPrior: $reminderMinutesPrior,
                    showsReminderOptions: mode == .reminder
                )
            }

            if mode?.showsExtendedTaskFields == true {
                VStack(alignment: .leading, spacing: Spacing.md) {
                    HStack {
                        Text("Time Duration")
                        Spacer()
                        CompactHoverWheelPicker(
                            selection: $duration,
                            options: stride(from: 5, through: 480, by: 5).map {
                                HoverWheelOption(
                                    value: $0,
                                    title: HoverWheelRules.durationTitle(minutes: $0)
                                )
                            },
                            compactWidth: 126,
                            accessibilityLabel: "Time duration"
                        )
                    }

                    HStack {
                        Text("Difficulty")
                        Spacer()
                        CompactHoverWheelPicker(
                            selection: $difficulty,
                            options: (1...10).map {
                                HoverWheelOption(value: $0, title: "\($0) / 10")
                            },
                            compactWidth: 100,
                            accessibilityLabel: "Difficulty"
                        )
                    }

                    Toggle("Long-Term Task", isOn: $isLongTerm)
                        .font(.system(size: 14, weight: .semibold))

                    if isLongTerm {
                        longTermControls
                    }
                }

                Divider()
                moveToSmallTodosControl
            }
        }
    }

    private var reminderTimingError: String? {
        guard mode == .reminder else { return nil }
        guard let dueDate, dueDateHasTime else {
            return "Choose a reminder date and time."
        }
        guard DueDateEditorRules.isFutureReminder(dueDate, now: Date()) else {
            return "Choose a future reminder time."
        }
        let alertDate = DueDateEditorRules.reminderAlertDate(
            dueDate: dueDate,
            minutesPrior: reminderMinutesPrior ?? DueDateEditorRules.defaultMinutesPrior,
            calendar: .autoupdatingCurrent
        )
        guard alertDate > Date() else {
            return "The alert time has passed. Choose a later time or a shorter alert."
        }
        return nil
    }

    private func selectMode(_ selectedMode: TaskFormMode) {
        mode = selectedMode
        saveError = nil

        switch selectedMode {
        case .task:
            if let dueDate {
                self.dueDate = Calendar.autoupdatingCurrent.startOfDay(for: dueDate)
            }
            dueDateHasTime = false
            reminderMinutesPrior = nil
        case .reminder:
            priority = nil
            category = nil
            let calendar = Calendar.autoupdatingCurrent
            let selectedDate = dueDate ?? DueDateEditorRules.defaultDueDate(
                referenceDate: Date(),
                calendar: calendar
            )
            let defaultTime = calendar.date(
                bySettingHour: DueDateEditorRules.defaultReminderHour,
                minute: 0,
                second: 0,
                of: selectedDate
            ) ?? selectedDate
            dueDate = DueDateEditorRules.settingTime(
                dueDateHasTime ? selectedDate : defaultTime,
                on: selectedDate,
                referenceDate: Date(),
                calendar: calendar
            )
            dueDateHasTime = true
            reminderMinutesPrior = reminderMinutesPrior
                ?? DueDateEditorRules.defaultMinutesPrior
        }
    }

    private func startTitleAnimation() {
        guard !didAnimateTitle else { return }
        didAnimateTitle = true
        if reduceMotion {
            withAnimation(.easeOut(duration: 0.18)) {
                titleScale = 1
                titleOpacity = 1
            }
            return
        }
        withAnimation(.spring(response: 0.5, dampingFraction: 0.68, blendDuration: 0.1)) {
            titleScale = 1.08
            titleOpacity = 1
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.48) {
            withAnimation(.easeInOut(duration: 0.28)) {
                titleScale = 1
            }
        }
    }

    private func saveTask() {
        guard let mode, classificationProgress.isComplete,
              reminderTimingError == nil else { return }
        var updatedTask = task
        let resolvedDueDate = dueDate ?? DueDateEditorRules.defaultDueDate(
            referenceDate: Date(),
            calendar: .autoupdatingCurrent
        )
        if mode == .task {
            guard let priority, let category,
                  category.allowedPriorities.contains(priority) else { return }
            updatedTask.priority = priority
            updatedTask.category = category
        }
        updatedTask.durationMinutes = duration
        updatedTask.difficulty = difficulty
        updatedTask.dueDate = resolvedDueDate
        updatedTask.dueDateHasTime = dueDateHasTime
        updatedTask.reminderMinutesPrior = TaskItem.normalizedMinutesPrior(
            reminderMinutesPrior,
            hasDueDateAndTime: dueDateHasTime
        )
        saveError = nil
        let longTermDraft = mode.showsExtendedTaskFields && isLongTerm ? LongTermPlanDraft(
            horizonKind: horizonKind,
            horizonDate: horizonDate,
            desiredAnchorsPerWeek: desiredAnchors,
            minimumFocusMinutes: minimumFocusMinutes,
            outcomeMode: outcomeMode
        ) : nil
        if !onSave(updatedTask, longTermDraft) {
            saveError = "The task could not be saved locally. Your edits are still open so you can try again."
        }
    }

    private var longTermControls: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Picker("Planning horizon", selection: $horizonKind) {
                Text("Target Date").tag(LongTermHorizonKind.targetDate)
                Text("Review Date").tag(LongTermHorizonKind.reviewDate)
            }
            .pickerStyle(.segmented)
            HStack {
                Text(horizonKind == .targetDate ? "Target Date" : "Review Date")
                Spacer()
                CompactHoverDateWheel(
                    date: $horizonDate,
                    accessibilityLabel: horizonKind == .targetDate
                        ? "Target date"
                        : "Review date"
                )
            }
            HStack {
                Text("Anchors each week")
                Spacer()
                CompactHoverWheelPicker(
                    selection: $desiredAnchors,
                    options: (1...7).map {
                        HoverWheelOption(value: $0, title: "\($0)")
                    },
                    compactWidth: 64,
                    panelWidth: 92,
                    accessibilityLabel: "Anchors each week"
                )
            }
            HStack {
                Text("Valid focus")
                Spacer()
                CompactHoverDurationWheel(
                    totalMinutes: $minimumFocusMinutes,
                    minimumMinutes: 5,
                    maximumMinutes: 120,
                    compactWidth: 116,
                    labelStyle: .duration,
                    accessibilityLabel: "Valid focus duration"
                )
            }
            Picker("Progress evidence", selection: $outcomeMode) {
                Text("Percentage growth").tag(LongTermOutcomeMode.percentage)
                Text("Written milestone").tag(LongTermOutcomeMode.milestone)
            }
            .pickerStyle(.segmented)
            Text("Weekly Calendar will recommend 5–7 protected Anchors across up to three active long-term tasks.")
                .captionStyle()
        }
        .padding(Spacing.sm)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.cardBackground)
        )
    }

    private var moveToSmallTodosControl: some View {
        VStack(spacing: Spacing.xs) {
            Button(action: requestMoveToQuickTodos) {
                HStack(spacing: Spacing.sm) {
                    if isMovingToQuickTodos {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "checklist")
                    }
                    Text(isMovingToQuickTodos ? "Moving…" : "Move to Small To-Dos Only")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(isMovingToQuickTodos)

            Text("Only the title is kept. The Apple Reminder and its details will be deleted; normal Small To-Dos Calendar sync still applies.")
                .captionStyle()
                .multilineTextAlignment(.center)
        }
    }

    private func requestMoveToQuickTodos() {
        guard !isMovingToQuickTodos else { return }
        isMoveConfirmationPresented = true
    }

    private func moveToQuickTodos() {
        guard !isMovingToQuickTodos else { return }
        isMovingToQuickTodos = true
        moveError = nil
        Task {
            do {
                try await onMoveToQuickTodos()
            } catch {
                moveError = error.localizedDescription
                isMovingToQuickTodos = false
            }
        }
    }
}
