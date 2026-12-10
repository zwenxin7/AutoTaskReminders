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

/// The done-by date: quick chips plus a compact date field.
struct PlanDateChooser: View {
    @Binding var date: Date
    let now: Date
    var calendar: Calendar = .autoupdatingCurrent
    @State private var showsCalendar = false

    var body: some View {
        HStack(spacing: 6) {
            ForEach(PlanSheetChoices.quickDates(now: now, calendar: calendar), id: \.title) { choice in
                PlanChip(title: choice.title, isOn: calendar.isDate(choice.day, inSameDayAs: date)) { date = choice.day }
            }
            Spacer(minLength: 8)
            Button { showsCalendar.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "calendar").font(.system(size: 11))
                    Text(date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                        .font(PlanStyle.digits(12, weight: .medium))
                }
                .foregroundColor(PlanStyle.ink)
                .padding(.horizontal, 11).padding(.vertical, 5)
                .background(PlanOutlinedCapsule(border: PlanStyle.hairline))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Done by \(date.formatted(date: .complete, time: .omitted)). Choose a date")
            .popover(isPresented: $showsCalendar) {
                DatePicker("Done by", selection: $date, displayedComponents: .date)
                    .datePickerStyle(.graphical).labelsHidden()
                    .padding(12).environment(\.colorScheme, .light).tint(PlanStyle.ink)
            }
        }
    }
}

/// Effort: chips for the usual sizes, and a custom amount in quarter hours.
struct PlanEffortChooser: View {
    @Binding var minutes: Int
    var onEdit: () -> Void = {}

    private var isCustom: Bool { !PlanSheetChoices.efforts.contains(minutes) }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(PlanSheetChoices.efforts, id: \.self) { value in
                PlanChip(title: PlanText.duration(value), isOn: minutes == value) { minutes = value; onEdit() }
            }
            Spacer(minLength: 8)
            HStack(spacing: 2) {
                Button { minutes = max(15, minutes - 15); onEdit() } label: {
                    Image(systemName: "minus").font(.system(size: 10, weight: .bold)).frame(width: 22, height: 22)
                }
                .accessibilityLabel("15 minutes less")
                Text(PlanText.duration(minutes)).font(PlanStyle.digits(12, weight: .semibold))
                    .frame(minWidth: 52)
                    .foregroundColor(isCustom ? PlanStyle.ink : PlanStyle.secondary)
                Button { minutes = min(6000, minutes + 15); onEdit() } label: {
                    Image(systemName: "plus").font(.system(size: 10, weight: .bold)).frame(width: 22, height: 22)
                }
                .accessibilityLabel("15 minutes more")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 4).padding(.vertical, 2)
            .background(Capsule().fill(PlanStyle.field))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Custom effort, \(PlanText.duration(minutes))")
        }
    }
}

/// "3 days left · about 1h 20m/day needed" under the fields.
private struct PlanPreviewLine: View {
    let text: String
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "chart.line.uptrend.xyaxis").font(.system(size: 11))
            Text(text).font(PlanStyle.digits(12, weight: .medium))
        }
        .foregroundColor(PlanStyle.ink)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: PlanStyle.controlRadius, style: .continuous).fill(PlanStyle.card))
    }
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
    @State private var search = ""
    @State private var title = ""
    @State private var date: Date
    @State private var effort = 60
    @State private var effortWasEdited = false
    @State private var showsRemoved = false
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
    private var matches: [TaskItem] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? tasks : tasks.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }
    private var canSave: Bool {
        !saving && (usesExisting ? selectedTask != nil : !title.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("New must-be-done-by").font(PlanStyle.display(24))
                Text("Only what you mark shows on the runway.").font(PlanStyle.body).foregroundColor(PlanStyle.secondary)
            }
            PlanSegmented(options: [(true, "Existing task"), (false, "New task")], selection: $usesExisting)
                .frame(width: 260)
            if usesExisting { taskPicker } else { newTask }
            PlanFieldGroup(label: "Done by") { PlanDateChooser(date: $date, now: now) }
            PlanFieldGroup(label: "Effort") {
                PlanEffortChooser(minutes: $effort) { effortWasEdited = true }
            }
            PlanPreviewLine(text: PlanSheetChoices.preview(day: date, effortMinutes: effort, now: now,
                                                           calendar: .autoupdatingCurrent))
            if !removed.isEmpty { removedSection }
            if let error { Text(error).font(.system(size: 12)).foregroundColor(PlanStyle.warning) }
            HStack(spacing: 10) {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(PlanSecondaryButtonStyle()).keyboardShortcut(.cancelAction)
                Button(saving ? "Saving…" : "Save and spread") { save() }
                    .buttonStyle(PlanPrimaryButtonStyle()).keyboardShortcut(.defaultAction).disabled(!canSave)
            }
        }
        .modifier(PlanSheetSurface())
    }

    private var taskPicker: some View {
        PlanFieldGroup(label: "Task") {
            PlanTextField(placeholder: "Search your tasks", text: $search, icon: "magnifyingglass")
            ScrollView {
                VStack(spacing: 2) {
                    if matches.isEmpty {
                        Text("No open task matches.").font(PlanStyle.body).foregroundColor(PlanStyle.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                    }
                    ForEach(matches) { task in taskRow(task) }
                }
                .padding(4)
            }
            .frame(height: 150)
            .background(RoundedRectangle(cornerRadius: PlanStyle.controlRadius, style: .continuous).fill(PlanStyle.card))
        }
    }

    private func taskRow(_ task: TaskItem) -> some View {
        let isOn = task.id == taskID
        return Button { choose(task) } label: {
            HStack(spacing: 8) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13)).foregroundColor(isOn ? PlanStyle.ink : PlanStyle.tertiary)
                Text(task.title.isEmpty ? "Untitled task" : task.title).font(PlanStyle.body).lineLimit(1)
                Spacer()
                if let due = task.dueDate {
                    Text(due.formatted(.dateTime.month(.abbreviated).day())).font(PlanStyle.digits(11))
                        .foregroundColor(PlanStyle.secondary)
                }
                Text(PlanText.duration(task.durationMinutes)).font(PlanStyle.digits(11)).foregroundColor(PlanStyle.secondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isOn ? PlanStyle.field : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
    }

    private var newTask: some View {
        PlanFieldGroup(label: "Task") {
            PlanTextField(placeholder: "What must be done?", text: $title)
            Text("Adds the task to Reminders with this date.").font(.system(size: 11)).foregroundColor(PlanStyle.secondary)
        }
    }

    private var removedSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.easeOut(duration: 0.15)) { showsRemoved.toggle() } } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(showsRemoved ? 90 : 0))
                    Text("Removed from the list (\(removed.count))").font(.system(size: 12, weight: .medium))
                }
                .foregroundColor(PlanStyle.secondary)
            }
            .buttonStyle(.plain)
            if showsRemoved {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(removed, id: \.reminderID) { item in
                            HStack {
                                Text(item.title).font(.system(size: 12)).foregroundColor(PlanStyle.secondary).lineLimit(1)
                                Spacer()
                                Button("Add back") { onAddBack(item.reminderID); dismiss() }
                                    .buttonStyle(PlanPillStyle(text: PlanStyle.ink, fill: PlanStyle.field))
                            }
                        }
                    }
                }
                .frame(maxHeight: 110)
            }
        }
    }

    private func choose(_ task: TaskItem) {
        taskID = task.id
        if !effortWasEdited { effort = max(task.durationMinutes, 15) }
        if let due = task.dueDate { date = due }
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

/// Changes the date, effort and name the Plan window uses for one item, or marks a task. Saved
/// only in TaskReminder; the task in Reminders keeps its own title and due date.
struct EditCommitmentSheet: View {
    let commitment: Commitment
    var heading = "Edit must-be-done-by"
    var doneMinutes = 0
    var now = Date()
    let onSave: (_ title: String, _ day: Date, _ effortMinutes: Int) -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var date: Date
    @State private var effort: Int
    @State private var error: String?

    init(commitment: Commitment, heading: String = "Edit must-be-done-by", doneMinutes: Int = 0, now: Date = Date(),
         onSave: @escaping (String, Date, Int) -> String?) {
        self.commitment = commitment
        self.heading = heading
        self.doneMinutes = doneMinutes
        self.now = now
        self.onSave = onSave
        _title = State(initialValue: commitment.title)
        _date = State(initialValue: commitment.mustBeDoneBy)
        _effort = State(initialValue: max(commitment.effortMinutes ?? 60, 15))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(heading).font(PlanStyle.display(24))
                Text("Saved in TaskReminder only. Reminders stays as it is.").font(PlanStyle.body)
                    .foregroundColor(PlanStyle.secondary)
            }
            PlanFieldGroup(label: "Name") { PlanTextField(placeholder: "Name", text: $title) }
            PlanFieldGroup(label: "Done by") {
                PlanDateChooser(date: $date, now: now)
                if let due = commitment.remindersDueDate,
                   !Calendar.autoupdatingCurrent.isDate(due, inSameDayAs: date) {
                    Label("Reminders says \(due.formatted(.dateTime.month(.abbreviated).day()))", systemImage: "info.circle")
                        .font(.system(size: 11)).foregroundColor(PlanStyle.secondary)
                }
            }
            PlanFieldGroup(label: "Effort") { PlanEffortChooser(minutes: $effort) }
            PlanPreviewLine(text: PlanSheetChoices.preview(day: date, effortMinutes: effort, doneMinutes: doneMinutes,
                                                           now: now, calendar: .autoupdatingCurrent))
            if let error { Text(error).font(.system(size: 12)).foregroundColor(PlanStyle.warning) }
            HStack(spacing: 10) {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(PlanSecondaryButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Save") {
                    if let message = onSave(title, date, effort) { error = message } else { dismiss() }
                }
                .buttonStyle(PlanPrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .modifier(PlanSheetSurface())
    }
}
