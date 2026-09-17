import SwiftUI

struct TaskFormView: View {
    let task: TaskItem
    let onSave: (TaskItem, LongTermPlanDraft?) -> Bool
    let onMoveToQuickTodos: () async throws -> Void
    let onSkip: () -> Void
    
    @State private var priority: TaskPriority = .medium
    @State private var category: TaskCategory = .mustDo
    @State private var duration: Int = 30
    @State private var difficulty: Int = 5
    @State private var dueDate: Date?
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
        VStack(spacing: Spacing.lg) {
            Text("New Task Detected").titleStyle()
            Text(task.title).subtitleStyle().lineLimit(2).multilineTextAlignment(.center)
            
            Picker("Priority:", selection: $priority) {
                ForEach(category.allowedPriorities, id: \.self) { p in Text(p.displayName).tag(p) }
            }.pickerStyle(.segmented)
            
            Picker("Category:", selection: $category) {
                ForEach(TaskCategory.allCases, id: \.self) { c in Text(c.displayName).tag(c) }
            }
            .pickerStyle(.segmented)
            .onChange(of: category) { _ in
                if !category.allowedPriorities.contains(priority) {
                    priority = .medium
                }
            }
            
            DueDateEditor(dueDate: $dueDate)
            
            Stepper("Time Duration: \(duration) minutes", value: $duration, in: 5...480, step: 5)
            Stepper("Difficulty: \(difficulty)/10", value: $difficulty, in: 1...10)

            Toggle("Long-Term Task", isOn: $isLongTerm)
                .font(.system(size: 14, weight: .semibold))

            if isLongTerm {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    Picker("Planning horizon", selection: $horizonKind) {
                        Text("Target Date").tag(LongTermHorizonKind.targetDate)
                        Text("Review Date").tag(LongTermHorizonKind.reviewDate)
                    }
                    .pickerStyle(.segmented)
                    DatePicker(
                        horizonKind == .targetDate ? "Target Date" : "Review Date",
                        selection: $horizonDate,
                        displayedComponents: .date
                    )
                    Stepper("Anchors each week: \(desiredAnchors)", value: $desiredAnchors, in: 1...7)
                    Stepper("Valid focus: \(minimumFocusMinutes) minutes", value: $minimumFocusMinutes, in: 5...120, step: 5)
                    Picker("Progress evidence", selection: $outcomeMode) {
                        Text("Percentage growth").tag(LongTermOutcomeMode.percentage)
                        Text("Written milestone").tag(LongTermOutcomeMode.milestone)
                    }
                    .pickerStyle(.segmented)
                    Text("Weekly Calendar will recommend 5–7 protected Anchors across up to three active long-term tasks.")
                        .captionStyle()
                }
                .padding(Spacing.sm)
                .background(Color.cardBackground)
                .cornerRadius(10)
            }

            Divider()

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

            if let formError = moveError ?? saveError {
                Label(formError, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundColor(.primaryRed)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            
            HStack(spacing: Spacing.lg) {
                Button("Skip for Now", action: onSkip)
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(isMovingToQuickTodos)
                Button("Save") {
                    var t = task
                    t.priority = priority
                    t.category = category
                    t.durationMinutes = duration
                    t.difficulty = difficulty
                    t.dueDate = dueDate
                    saveError = nil
                    let longTermDraft = isLongTerm ? LongTermPlanDraft(
                        horizonKind: horizonKind,
                        horizonDate: horizonDate,
                        desiredAnchorsPerWeek: desiredAnchors,
                        minimumFocusMinutes: minimumFocusMinutes,
                        outcomeMode: outcomeMode
                    ) : nil
                    if !onSave(t, longTermDraft) {
                        saveError = "The task could not be saved locally. Your edits are still open so you can try again."
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(isMovingToQuickTodos)
            }
        }
        .padding()
        .frame(width: 400)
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
            priority = task.category == .mustDo && task.priority == .low ? .medium : task.priority
            category = task.category
            duration = task.durationMinutes
            difficulty = task.difficulty
            dueDate = task.dueDate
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
