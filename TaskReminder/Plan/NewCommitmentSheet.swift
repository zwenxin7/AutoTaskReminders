import SwiftUI

struct NewCommitmentChoice {
    enum Source {
        case existing(TaskItem)
        case new(String)
    }
    var source: Source
    var date: Date
    var effortMinutes: Int
}

/// Picks an open task, or names a new one, and the date it must be done by.
struct NewCommitmentSheet: View {
    let tasks: [TaskItem]
    let now: Date
    var removed: [(reminderID: String, title: String)] = []
    var onAddBack: (String) -> Void = { _ in }
    let onSave: (NewCommitmentChoice) async -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var usesExisting = true
    @State private var taskID: String?
    @State private var title = ""
    @State private var date: Date
    @State private var effort = 60
    @State private var effortWasEdited = false
    @State private var error: String?
    @State private var saving = false

    init(tasks: [TaskItem], now: Date, removed: [(reminderID: String, title: String)] = [],
         onAddBack: @escaping (String) -> Void = { _ in },
         onSave: @escaping (NewCommitmentChoice) async -> String?) {
        self.tasks = tasks.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        self.now = now
        self.removed = removed
        self.onAddBack = onAddBack
        self.onSave = onSave
        _date = State(initialValue: Calendar.autoupdatingCurrent.date(byAdding: .day, value: 7, to: now) ?? now)
        _usesExisting = State(initialValue: !tasks.isEmpty)
    }

    private var selectedTask: TaskItem? { tasks.first { $0.id == taskID } }
    private var canSave: Bool {
        !saving && (usesExisting ? selectedTask != nil : !title.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New must-be-done-by").font(.system(size: 20, weight: .semibold, design: .serif))
            Picker("Task", selection: $usesExisting) {
                Text("Existing task").tag(true)
                Text("New task").tag(false)
            }
            .pickerStyle(.segmented).labelsHidden()
            if usesExisting {
                Picker("Task", selection: $taskID) {
                    Text("Choose a task").tag(String?.none)
                    ForEach(tasks) { Text($0.title).tag(Optional($0.id)) }
                }
                .onChange(of: taskID) { _ in
                    guard let task = selectedTask else { return }
                    if !effortWasEdited { effort = max(task.durationMinutes, 15) }
                    if let due = task.dueDate { date = due }
                }
            } else {
                TextField("What must be done?", text: $title).textFieldStyle(.roundedBorder)
                Text("Adds the task to Reminders with this date.").font(.system(size: 11)).foregroundColor(.secondary)
            }
            DatePicker("Done by", selection: $date, in: Calendar.autoupdatingCurrent.startOfDay(for: now)...,
                       displayedComponents: .date)
            Stepper(value: Binding(get: { effort }, set: { effort = $0; effortWasEdited = true }), in: 15...6000, step: 15) {
                HStack {
                    Text("Effort")
                    Spacer()
                    Text(PlanText.duration(effort)).monospacedDigit()
                }
            }
            .help("Defaults to the task's own estimate")
            if !removed.isEmpty {
                Divider()
                Text("Removed from the list").font(.system(size: 12, weight: .semibold))
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(removed, id: \.reminderID) { item in
                            HStack {
                                Text(item.title).font(.system(size: 12)).lineLimit(1)
                                Spacer()
                                Button("Add back") { onAddBack(item.reminderID); dismiss() }
                                    .controlSize(.small)
                            }
                        }
                    }
                }
                .frame(maxHeight: 120)
            }
            if let error { Text(error).font(.system(size: 12)).foregroundColor(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(saving ? "Saving…" : "Save and spread") { save() }
                    .keyboardShortcut(.defaultAction).disabled(!canSave)
            }
        }
        .padding(22)
        .frame(width: 420)
    }

    private func save() {
        let source: NewCommitmentChoice.Source
        if usesExisting, let task = selectedTask { source = .existing(task) }
        else { source = .new(title.trimmingCharacters(in: .whitespaces)) }
        saving = true
        Task {
            let message = await onSave(NewCommitmentChoice(source: source, date: date, effortMinutes: effort))
            saving = false
            if let message { error = message } else { dismiss() }
        }
    }
}


/// Changes the date, effort and name the Plan window uses for one item. Saved only in
/// TaskReminder; the task in Reminders keeps its own title and due date.
struct EditCommitmentSheet: View {
    let commitment: Commitment
    var heading = "Edit must-be-done-by"
    let onSave: (_ title: String, _ day: Date, _ effortMinutes: Int) -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var date: Date
    @State private var effort: Int
    @State private var error: String?

    init(commitment: Commitment, heading: String = "Edit must-be-done-by",
         onSave: @escaping (String, Date, Int) -> String?) {
        self.commitment = commitment
        self.heading = heading
        self.onSave = onSave
        _title = State(initialValue: commitment.title)
        _date = State(initialValue: commitment.mustBeDoneBy)
        _effort = State(initialValue: max(commitment.effortMinutes ?? 60, 15))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(heading).font(.system(size: 20, weight: .semibold, design: .serif))
            TextField("Name", text: $title).textFieldStyle(.roundedBorder)
            DatePicker("Done by", selection: $date, displayedComponents: .date)
            if let due = commitment.remindersDueDate,
               !Calendar.autoupdatingCurrent.isDate(due, inSameDayAs: date) {
                Text("Reminders says \(due.formatted(.dateTime.month(.abbreviated).day())). This date is kept in TaskReminder only.")
                    .font(.system(size: 11)).foregroundColor(.secondary)
            }
            Stepper(value: $effort, in: 15...6000, step: 15) {
                HStack {
                    Text("Effort")
                    Spacer()
                    Text(PlanText.duration(effort)).monospacedDigit()
                }
            }
            Text("Changes here don't edit the task in Reminders.").font(.system(size: 11)).foregroundColor(.secondary)
            if let error { Text(error).font(.system(size: 12)).foregroundColor(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    if let message = onSave(title, date, effort) { error = message } else { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 420)
    }
}
