#if os(iOS)
import SwiftUI

struct PhoneTasksView: View {
    @ObservedObject var store: PhoneStore
    @State private var search = ""
    @State private var listID = ""
    @State private var completed = false
    @State private var editor: Editor?

    private struct Editor: Identifiable {
        let id = UUID()
        var task: PhoneTask?
    }

    private var visible: [PhoneTask] {
        store.rootTasks.filter { task in
            task.done == completed && (listID.isEmpty || task.listID == listID) &&
                (search.isEmpty || task.title.localizedStandardContains(search) || task.notes.localizedStandardContains(search))
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.remindersAccess {
                    List {
                        Picker("List", selection: $listID) {
                            Text("All lists").tag("")
                            ForEach(store.lists, id: \.id) { list in Text(list.title).tag(list.id) }
                        }
                        Toggle("Completed", isOn: $completed)
                        ForEach(visible) { task in
                            Button { editor = Editor(task: task) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(task.title).font(.body).foregroundStyle(.primary)
                                    Text("\(task.listName) · \(store.details(for: task).estimate) min")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        if visible.isEmpty { Text("No tasks match.").foregroundStyle(.secondary) }
                    }
                    .searchable(text: $search)
                    .refreshable { await store.refreshReminders() }
                } else {
                    ContentUnavailableView {
                        Label("Apple Reminders", systemImage: "checklist")
                    } description: {
                        Text("Connect your Reminders lists to see and plan your tasks.")
                    } actions: {
                        Button("Connect Reminders") { Task { await store.connectReminders() } }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            .navigationTitle("Tasks")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { editor = Editor() } label: { Image(systemName: "plus") }
                        .accessibilityLabel("New task")
                        .disabled(!store.remindersAccess || store.lists.isEmpty)
                }
            }
            .sheet(item: $editor) { editor in
                PhoneTaskEditor(store: store, task: editor.task)
            }
        }
    }
}

private struct PhoneTaskEditor: View {
    @ObservedObject var store: PhoneStore
    let task: PhoneTask?
    @State private var draft: PhoneTaskDraft
    @State private var due: Date
    @State private var hasDue: Bool
    @State private var timed: Bool
    @State private var saving = false
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    init(store: PhoneStore, task: PhoneTask?) {
        self.store = store; self.task = task
        let draft = store.draft(for: task)
        _draft = State(initialValue: draft)
        _due = State(initialValue: draft.due.flatMap { Calendar.autoupdatingCurrent.date(from: $0) } ?? .now)
        _hasDue = State(initialValue: draft.due != nil)
        _timed = State(initialValue: draft.due?.hour != nil)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Task name", text: $draft.title)
                    Picker("List", selection: $draft.listID) {
                        ForEach(store.lists, id: \.id) { list in Text(list.title).tag(list.id) }
                    }
                    Picker("Priority", selection: $draft.priority) {
                        Text("Normal").tag(0); Text("High").tag(1); Text("Low").tag(-1)
                    }
                }
                Section {
                    Toggle("Deadline", isOn: $hasDue)
                    if hasDue {
                        DatePicker("Due", selection: $due, displayedComponents: timed ? [.date, .hourAndMinute] : .date)
                        Toggle("Specific time", isOn: $timed)
                    }
                }
                Section("Steps") {
                    if draft.steps.isEmpty {
                        Stepper("Estimate · \(draft.minutes) min", value: $draft.minutes, in: 1...480)
                    } else {
                        LabeledContent("Total", value: "\(draft.steps.reduce(0) { $0 + $1.minutes }) min")
                    }
                    ForEach($draft.steps) { $step in
                        VStack(alignment: .leading, spacing: 6) {
                            TextField("Step name", text: $step.title)
                            Toggle("Completed", isOn: $step.done)
                            Stepper("Duration · \(step.minutes) min", value: $step.minutes, in: 1...480)
                        }
                    }.onDelete { draft.steps.remove(atOffsets: $0) }
                    Button { draft.steps.append(PhoneStep()) } label: { Label("Add step", systemImage: "plus") }
                }
                Section("Notes") { TextField("Notes", text: $draft.notes, axis: .vertical) }
                if let task {
                    Button(task.done ? "Reopen task" : "Complete task") {
                        run { try await store.completeTask(task, done: !task.done) }
                    }
                }
                if let failure { Text(failure).foregroundStyle(.red) }
            }
            .disabled(saving)
            .navigationTitle(task == nil ? "New task" : "Edit task").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var value = draft
                        if hasDue {
                            let parts: Set<Calendar.Component> = timed ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day]
                            value.due = Calendar.autoupdatingCurrent.dateComponents(parts, from: due)
                        } else { value.due = nil }
                        run { try await store.saveTask(value, original: task) }
                    }
                    .disabled(saving || store.lists.isEmpty)
                }
            }
            .interactiveDismissDisabled(saving)
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do { try await action(); dismiss() }
            catch { failure = error.localizedDescription }
        }
    }
}

struct PhoneSettingsView: View {
    @ObservedObject var store: PhoneStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Permissions") {
                    if !store.remindersAccess {
                        Button("Connect Apple Reminders") { Task { await store.connectReminders() } }
                    }
                    if !store.calendarAccess {
                        Button("Show Apple Calendar events") { Task { await store.connectCalendar() } }
                    }
                    if let status = store.notificationStatus {
                        Text(status).font(.footnote).foregroundStyle(.secondary)
                        Button("Enable notifications") { Task { await store.connectNotifications() } }
                    }
                    if #available(iOS 26, *) {
                        Toggle("Prominent system alarms", isOn: Binding(get: { store.prominentAlarms }, set: { enabled in
                            Task { await store.setProminentAlarms(enabled) }
                        }))
                    }
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        Link("System settings", destination: url)
                    }
                }
                Section("Sync with Mac") {
                    if store.cloudAvailable {
                        Toggle("Sync plans with iCloud", isOn: Binding(get: { store.cloudEnabled }, set: store.setCloudEnabled))
                        if store.cloudEnabled {
                            Button("Sync now", action: store.requestCloudSync)
                            if let status = store.cloudStatus { Text(status).font(.footnote) }
                        }
                    } else {
                        Text("iCloud has not been configured for this build. Plans are saved on this device.")
                    }
                    ForEach(store.conflicts) { conflict in
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Choose a plan version").font(.subheadline.weight(.medium))
                            Button("Keep iPhone · " + describe(conflict.local)) { store.resolve(conflict.id, keepLocal: true) }
                                .buttonStyle(.borderless)
                            Button("Keep iCloud · " + describe(conflict.cloud)) { store.resolve(conflict.id, keepLocal: false) }
                                .buttonStyle(.borderless)
                        }
                    }
                }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func describe(_ entry: PhonePlanReplica.Entry) -> String {
        switch entry {
        case .deleted: return "Removed"
        case let .plan(plan):
            return plan.time.start.formatted(date: .abbreviated, time: .shortened) + " · \(plan.time.minutes) min"
        }
    }
}
#endif
