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

    init(tasks: [TaskItem], now: Date, onSave: @escaping (NewCommitmentChoice) async -> String?) {
        self.tasks = tasks.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        self.now = now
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
