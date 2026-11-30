import SwiftUI

@MainActor
struct RecurringTasksView: View {
    @ObservedObject var store: RecurringTaskStore
    var fetchLists: () async throws -> [ReminderListSnapshot] = { try await ReminderStore.shared.fetchAllLists() }
    let onRulesChanged: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var editor: Editor?
    @State private var lists: [ReminderListSnapshot] = []
    @State private var listError: String?
    @State private var isLoadingLists = false

    private struct Editor: Identifiable {
        let draft: RecurringTaskRule
        let original: RecurringTaskRule?
        var id: UUID { draft.id }
    }

    var body: some View {
        Group {
            if let editor {
                RecurringTaskEditor(
                    draft: editor.draft, original: editor.original, store: store, lists: lists,
                    listError: listError, isLoadingLists: isLoadingLists,
                    reloadLists: { Task { await loadLists() } },
                    onCancel: { self.editor = nil },
                    onSave: { draft in
                        try store.save(draft, original: editor.original)
                        self.editor = nil
                        onRulesChanged()
                    },
                    onDelete: {
                        try store.remove(editor.id)
                        self.editor = nil
                        onRulesChanged()
                    }
                )
                .id(editor.id)
            } else {
                rulesList
            }
        }
        .padding(Spacing.lg)
        .frame(width: 470, alignment: .leading)
        .background(WorkspaceSurface(kind: .window))
        .workspaceAppearance()
        .task {
            store.load()
            await loadLists()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await loadLists() }
        }
    }

    private var rulesList: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack {
                Text("Recurring Tasks").font(.headline)
                Spacer()
                Button {
                    var draft = RecurringTaskRule()
                    if lists.count == 1, let list = lists.first {
                        draft.listID = list.calendarIdentifier
                        draft.listName = list.title
                    }
                    editor = Editor(draft: draft, original: nil)
                } label: {
                    Label("Add Rule", systemImage: "plus")
                }
                .disabled(store.storageError != nil)
                .accessibilityIdentifier("recurring-task-add-rule")
            }
            if let error = store.storageError {
                Text(error).foregroundStyle(Color.primaryRed)
            } else if store.rules.isEmpty {
                Text("Add a rule to put each assignment in Tasks before it’s due.")
                    .foregroundStyle(.secondary)
            } else if store.rules.count > 5 {
                ScrollView { ruleRows }
                    .frame(height: 320)
            } else {
                ruleRows
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private var ruleRows: some View {
        VStack(spacing: 0) {
            ForEach(store.rules) { rule in
                WorkspaceDivider()
                Button {
                    editor = Editor(draft: rule, original: rule)
                    Task { await loadLists() }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(rule.title)
                            Text("\(lists.first { $0.calendarIdentifier == rule.listID }?.title ?? rule.listName) · \(rule.cadence.title)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let error = store.errors[rule.id] {
                                Text(error).font(.caption).foregroundStyle(Color.primaryRed)
                            } else if !rule.pending.isEmpty {
                                Text("\(rule.pending.count) waiting to be added").font(.caption).foregroundStyle(.secondary)
                            } else if let releaseDay = rule.nextReleaseDay {
                                Text("Next adds \(recurringDateText(releaseDay, calendar: rule.calendar))")
                                    .font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text("Ended").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, Spacing.sm)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Edit recurring rule")
                .accessibilityElement(children: .combine)
            }
            WorkspaceDivider()
        }
    }

    private func loadLists() async {
        guard !isLoadingLists else { return }
        isLoadingLists = true
        defer { isLoadingLists = false }
        do {
            lists = try await fetchLists().filter {
                $0.allowsTaskCreation && $0.calendarIdentifier != IdeasStore.shared.list?.id
            }.sorted {
                $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
            listError = lists.isEmpty ? "Create a writable list in Apple Reminders, then refresh." : nil
        } catch {
            lists = []
            listError = error.localizedDescription
        }
    }
}

@MainActor
private struct RecurringTaskEditor: View {
    @State var draft: RecurringTaskRule
    let original: RecurringTaskRule?
    @ObservedObject var store: RecurringTaskStore
    let lists: [ReminderListSnapshot]
    let listError: String?
    let isLoadingLists: Bool
    let reloadLists: () -> Void
    let onCancel: () -> Void
    let onSave: (RecurringTaskRule) throws -> Void
    let onDelete: () throws -> Void

    @State private var showDefaults = false
    @State private var isConfirmingDelete = false
    @State private var actionError: String?

    private static let leadOptions = (0...RecurringTaskRule.maximumLeadDays).map {
        HoverWheelOption(value: $0, title: $0 == 1 ? "1 day" : "\($0) days")
    }

    private var isBusy: Bool { store.activeRuleID == draft.id }

    var body: some View {
        let preview = Result { try store.preview(draft, original: original) }
        VStack(alignment: .leading, spacing: Spacing.md) {
            Text(original == nil ? "New Recurring Task" : "Edit Recurring Task").font(.headline)
            TextField("Task name", text: $draft.title, prompt: Text("e.g. ECON assignment"))
                .accessibilityIdentifier("recurring-task-title")
            listPicker
            Picker("Repeat", selection: $draft.cadence) {
                ForEach(RecurringTaskCadence.allCases, id: \.self) { cadence in
                    Text(cadence.title).tag(cadence)
                }
            }
            .accessibilityIdentifier("recurring-task-cadence")
            HStack(spacing: Spacing.sm) {
                Text(original == nil ? "First deadline" : "Next deadline")
                Spacer()
                CompactHoverDateWheel(date: deadlineDate, calendar: draft.calendar,
                                      accessibilityLabel: "Recurring task deadline date")
                    .zIndex(2)
                CompactHoverOptionalTimeWheel(minutesSinceMidnight: $draft.dueMinutes,
                                              accessibilityLabel: "Recurring task deadline time")
            }
            .zIndex(4)
            HStack {
                Text("Add before deadline")
                Spacer()
                CompactHoverWheelPicker(selection: $draft.leadDays, options: Self.leadOptions,
                                        compactWidth: 82, accessibilityLabel: "Days before deadline")
            }
            .zIndex(3)
            HStack {
                Toggle("Set last deadline", isOn: hasEndDay)
                Spacer()
                if draft.endDay != nil {
                    CompactHoverDateWheel(
                        date: Binding(get: { draft.endDay ?? draft.nextDueDay }, set: { draft.endDay = $0 }),
                        calendar: draft.calendar, accessibilityLabel: "Last recurring task deadline"
                    )
                }
            }
            .zIndex(2)
            taskDefaults
                .zIndex(1)
            if let actionError {
                Text(actionError).foregroundStyle(Color.primaryRed).font(.caption)
            } else if case .failure(let error as RecurringTaskError) = preview,
                      error == .dateAlreadyQueued || error == .endBeforeFirstDue {
                Text(error.localizedDescription).foregroundStyle(Color.primaryRed).font(.caption)
            } else if let updated = try? preview.get() {
                schedulePreview(updated)
            }
            HStack {
                if original != nil {
                    Button("Delete Rule…", role: .destructive) { isConfirmingDelete = true }
                        .disabled(isBusy)
                }
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Save") {
                    perform { try onSave(draft) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isBusy || (try? preview.get()) == nil)
                .accessibilityIdentifier("recurring-task-save")
            }
        }
        .confirmationDialog("Delete “\(original?.title ?? draft.title)”?", isPresented: $isConfirmingDelete,
                            titleVisibility: .visible) {
            Button("Delete Rule", role: .destructive) { perform(onDelete) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Tasks already added will stay in Apple Reminders.")
        }
        .onChange(of: draft) { _ in actionError = nil }
    }

    private var listPicker: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Picker("Reminders list", selection: Binding(get: { draft.listID }, set: { id in
                draft.listID = id
                draft.listName = lists.first { $0.calendarIdentifier == id }?.title ?? ""
            })) {
                if draft.listID.isEmpty {
                    Text("Choose a list").tag("")
                } else if !lists.contains(where: { $0.calendarIdentifier == draft.listID }) {
                    Text(draft.listName).tag(draft.listID)
                }
                ForEach(lists, id: \.calendarIdentifier) { list in
                    Text(list.title).tag(list.calendarIdentifier)
                }
            }
            .disabled(lists.isEmpty)
            .accessibilityIdentifier("recurring-task-list")
            if let listError {
                HStack {
                    Text(listError).font(.caption).foregroundStyle(Color.primaryRed)
                    Spacer()
                    Button("Refresh Lists", action: reloadLists).disabled(isLoadingLists)
                }
            } else if isLoadingLists, lists.isEmpty {
                Text("Loading Reminders lists…").font(.caption).foregroundStyle(.secondary)
            } else if !draft.listID.isEmpty, !lists.contains(where: { $0.calendarIdentifier == draft.listID }) {
                Text(RecurringTaskError.listUnavailable.localizedDescription).font(.caption)
                    .foregroundStyle(Color.primaryRed)
            }
        }
    }

    private var taskDefaults: some View {
        DisclosureGroup(isExpanded: $showDefaults) {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                Picker("Category", selection: $draft.category) {
                    ForEach(TaskCategory.allCases, id: \.self) { category in
                        Text(category.displayName).tag(category)
                    }
                }
                .onChange(of: draft.category) { category in
                    if !category.allowedPriorities.contains(draft.priority) { draft.priority = .medium }
                }
                Picker("Importance", selection: $draft.priority) {
                    ForEach(draft.category.allowedPriorities, id: \.self) { priority in
                        Text(priority.displayName).tag(priority)
                    }
                }
                HStack {
                    Text("Estimated duration")
                    Spacer()
                    CompactHoverDurationWheel(totalMinutes: $draft.durationMinutes, minimumMinutes: 1,
                                              compactWidth: 98, labelStyle: .duration,
                                              accessibilityLabel: "Recurring task estimate")
                }
            }
            .padding(.top, Spacing.sm)
        } label: {
            Text("\(draft.category.displayName) · \(draft.priority.displayName) · \(HoverWheelRules.durationTitle(minutes: draft.durationMinutes))")
                .accessibilityLabel("Task defaults: \(draft.category.displayName), \(draft.priority.displayName) importance, \(HoverWheelRules.durationTitle(minutes: draft.durationMinutes))")
        }
    }

    @ViewBuilder
    private func schedulePreview(_ rule: RecurringTaskRule) -> some View {
        if let occurrence = rule.pending.first ?? rule.nextOccurrence {
            let calendar = rule.calendar
            let due = recurringDateText(occurrence.dueDate(in: calendar), calendar: calendar,
                                        hasTime: occurrence.dueMinutes != nil)
            let summary = if rule.pending.count > 1 {
                "Adds \(rule.pending.count) tasks when synced · First due \(due)"
            } else if rule.pending.isEmpty, let release = rule.nextReleaseDay {
                "Adds \(recurringDateText(release, calendar: calendar)) · Due \(due)"
            } else {
                "Adds when synced · Due \(due)"
            }
            Text(summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("recurring-task-preview")
        } else {
            Text("No more deadlines are scheduled.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var hasEndDay: Binding<Bool> {
        Binding(get: { draft.endDay != nil }, set: { enabled in
            draft.endDay = enabled ? deadlineDate.wrappedValue : nil
        })
    }

    private var deadlineDate: Binding<Date> {
        Binding(get: {
            if draft.nextDueDay == original?.nextDueDay,
               let current = store.rules.first(where: { $0.id == draft.id }) {
                return current.nextDueDay
            }
            return draft.nextDueDay
        }, set: {
            draft.nextDueDay = $0
        })
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() }
        catch { actionError = error.localizedDescription }
    }
}

private func recurringDateText(_ date: Date, calendar: Calendar, hasTime: Bool = false) -> String {
    date.formatted(Date.FormatStyle(date: .abbreviated, time: hasTime ? .shortened : .omitted,
                                    calendar: calendar, timeZone: calendar.timeZone))
}
