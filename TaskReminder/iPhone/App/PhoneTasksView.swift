#if os(iOS)
import SwiftUI

struct PhoneTasksView: View {
    @ObservedObject var store: PhoneStore
    let openPermissionSetup: () -> Void
    let scheduleTask: (String) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var search = ""
    @State private var selectedListID: String?
    @State private var completed = false
    @State private var editor: Editor?
    @State private var pendingSchedule: String?
    @State private var overviewAnchors: [Bool: String] = [:]
    @State private var railAnchor: String?
    @State private var taskAnchors: [ScrollKey: String] = [:]

    private struct Editor: Identifiable {
        let id = UUID()
        var task: PhoneTask?
        var preferredListID: String?
    }

    private struct ScrollKey: Hashable {
        let list: String
        let completed: Bool
    }

    private var searching: Bool { !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var board: PhoneTaskBoard {
        PhoneTaskBoard(tasks: store.rootTasks, completed: completed, query: search)
    }
    private var separator: Color { Color(uiColor: .separator).opacity(0.6) }

    var body: some View {
        NavigationStack {
            Group {
                if store.remindersAccess {
                    boardContent(board)
                        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always),
                                    prompt: "Search all lists")
                        .refreshable { await store.refreshReminders() }
                } else {
                    ContentUnavailableView {
                        Label("Apple Reminders", systemImage: "checklist")
                    } description: {
                        Text("Connect your Reminders lists to see and plan your tasks.")
                    } actions: {
                        Button("Set Up Permissions", action: openPermissionSetup).buttonStyle(.borderedProminent)
                    }
                }
            }
            .navigationTitle("Tasks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if store.remindersAccess {
                    ToolbarItem(placement: .topBarLeading) {
                        Menu {
                            Picker("Show", selection: $completed) {
                                Text("Active Tasks").tag(false)
                                Text("Completed Tasks").tag(true)
                            }
                        } label: {
                            Text(completed ? "Completed" : "Active")
                        }
                        .accessibilityHint("Filter by completion status")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        let openGroup = searching ? nil : board.groups.first { $0.id == selectedListID }
                        editor = Editor(preferredListID: openGroup?.id)
                    } label: { Image(systemName: "plus") }
                    .accessibilityLabel("New task")
                    .disabled(!store.remindersAccess || store.lists.isEmpty)
                }
            }
            .sheet(item: $editor, onDismiss: proceedToPlan) { editor in
                PhoneTaskEditor(store: store, task: editor.task, preferredListID: editor.preferredListID) { id in
                    pendingSchedule = id
                }
            }
        }
    }

    private func proceedToPlan() {
        guard let id = pendingSchedule else { return }
        pendingSchedule = nil
        scheduleTask(id)
    }

    @ViewBuilder private func boardContent(_ snapshot: PhoneTaskBoard) -> some View {
        if snapshot.groups.isEmpty {
            ScrollView {
                if searching { ContentUnavailableView.search(text: search) }
                else {
                    ContentUnavailableView(completed ? "No completed tasks" : "No active tasks", systemImage: "checklist")
                }
            }
            .scrollBounceBehavior(.always)
        } else if searching {
            searchResults(snapshot.groups)
        } else if let selected = snapshot.groups.first(where: { $0.id == selectedListID }) {
            GeometryReader { geometry in
                if typeSize.isAccessibilitySize {
                    // Keep both panes reachable at the largest text sizes, where
                    // the side-by-side layout cannot fit readable task rows.
                    VStack(spacing: 8) {
                        categoryRail(snapshot.groups, horizontal: true)
                        taskPane(selected)
                    }
                    .padding(.horizontal, 12)
                } else {
                    HStack(alignment: .top, spacing: 8) {
                        categoryRail(snapshot.groups, horizontal: false)
                            .frame(width: min(114, max(80, (geometry.size.width - 24) * 0.28)))
                        taskPane(selected)
                    }
                    .padding(.horizontal, 12)
                }
            }
        } else {
            overview(snapshot)
        }
    }

    private func overview(_ snapshot: PhoneTaskBoard) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top),
                            count: typeSize.isAccessibilitySize ? 1 : 2)
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(snapshot.groups) { group in
                        categoryCard(group, compact: snapshot.usesCompactCards)
                    }
                }
                .scrollTargetLayout()
                if !snapshot.upcoming.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Upcoming Deadlines").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                        rowList(snapshot.upcoming, showsList: true)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(separator).allowsHitTesting(false) }
                    }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 5)
        }
        .scrollPosition(id: Binding(get: { overviewAnchors[completed] }, set: {
            if let id = $0 { overviewAnchors[completed] = id }
        }), anchor: .top)
    }

    private func categoryCard(_ group: PhoneTaskBoard.Group, compact: Bool) -> some View {
        Button {
            railAnchor = group.id
            selectedListID = group.id
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(group.name).font(.subheadline.weight(.medium)).lineLimit(1)
                countLine(group)
                if !compact {
                    Divider().padding(.vertical, 2)
                    ForEach(group.rows.prefix(2)) { row in
                        Text(row.task.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: compact ? 52 : 93, alignment: .topLeading)
            .padding(9)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11))
            .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(separator).allowsHitTesting(false) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(group.name)
        .accessibilityValue(taskCount(group.rows.count))
        .accessibilityHint("Opens the tasks in this list on the same page")
    }

    @ViewBuilder private func categoryRail(_ groups: [PhoneTaskBoard.Group], horizontal: Bool) -> some View {
        ScrollView(horizontal ? .horizontal : .vertical) {
            if horizontal {
                LazyHStack(spacing: 5) {
                    ForEach(groups) { group in railButton(group) }
                }
                .scrollTargetLayout()
            } else {
                LazyVStack(spacing: 5) {
                    ForEach(groups) { group in railButton(group) }
                }
                .scrollTargetLayout()
            }
        }
        .scrollPosition(id: $railAnchor, anchor: horizontal ? .leading : .top)
    }

    private func railButton(_ group: PhoneTaskBoard.Group) -> some View {
        let selected = group.id == selectedListID
        return Button {
            selectedListID = selected ? nil : group.id
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(group.name).font(.caption.weight(.medium)).lineLimit(1)
                countLine(group)
            }
            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background {
                RoundedRectangle(cornerRadius: 9).fill(selected ? Color.accentColor.opacity(0.13) : Color(uiColor: .secondarySystemBackground))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 9).strokeBorder(selected ? Color.accentColor : separator)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(group.name)
        .accessibilityValue(taskCount(group.rows.count))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func taskPane(_ group: PhoneTaskBoard.Group) -> some View {
        let key = ScrollKey(list: group.id, completed: completed)
        return VStack(spacing: 0) {
            HStack(spacing: 4) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(group.name).font(.subheadline.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(taskCount(group.rows.count)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button {
                    selectedListID = nil
                } label: {
                    Image(systemName: "xmark").font(.caption.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close task list")
            }
            .padding(.leading, 9)
            .background(.regularMaterial, in: UnevenRoundedRectangle(topLeadingRadius: 11, topTrailingRadius: 11))
            Divider()
            ScrollView {
                rowList(group.rows)
                    .scrollTargetLayout()
                    .background(.regularMaterial, in: UnevenRoundedRectangle(bottomLeadingRadius: 11, bottomTrailingRadius: 11))
            }
            .scrollPosition(id: Binding(get: { taskAnchors[key] }, set: {
                if let id = $0 { taskAnchors[key] = id }
            }), anchor: .top)
            .id(key)
        }
        .clipShape(RoundedRectangle(cornerRadius: 11))
    }

    private func searchResults(_ groups: [PhoneTaskBoard.Group]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            colorDot(group.color)
                            Text(group.name).font(.subheadline.weight(.medium)).accessibilityAddTraits(.isHeader)
                        }
                        rowList(group.rows)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 5)
        }
    }

    private func rowList(_ rows: [PhoneTaskBoard.Row], showsList: Bool = false) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(rows) { row in
                VStack(spacing: 0) {
                    if row.id != rows.first?.id { Divider().padding(.horizontal, 8).accessibilityHidden(true) }
                    Button { editor = Editor(task: row.task) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.task.title).font(.subheadline).lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                            HStack(spacing: 4) {
                                if showsList {
                                    colorDot(row.task.listColor)
                                    Text(row.task.listName).lineLimit(1)
                                    Text("·").accessibilityHidden(true)
                                }
                                if let due = row.dueDate {
                                    Text(due, format: .dateTime.month(.abbreviated).day())
                                        .foregroundStyle(row.deadline.map { !row.task.done && $0 <= .now } == true ? Color.red : Color.secondary)
                                    Text("·").accessibilityHidden(true)
                                }
                                Text("\(store.details(for: row.task).estimate) min").fixedSize()
                            }
                            .font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func countLine(_ group: PhoneTaskBoard.Group) -> some View {
        HStack(spacing: 4) {
            colorDot(group.color)
            Text(taskCount(group.rows.count)).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func taskCount(_ count: Int) -> String {
        count == 1 ? String(localized: "1 task") : String(localized: "\(count) tasks")
    }

    private func colorDot(_ rgb: UInt32?) -> some View {
        let color = rgb.map {
            Color(red: Double(($0 >> 16) & 255) / 255, green: Double(($0 >> 8) & 255) / 255, blue: Double($0 & 255) / 255)
        } ?? .secondary
        return Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
    }
}

private struct PhoneTaskEditor: View {
    @ObservedObject var store: PhoneStore
    let task: PhoneTask?
    let scheduleTask: (String) -> Void
    private let initialDraft: PhoneTaskDraft
    private let initialDue: Date
    @State private var draft: PhoneTaskDraft
    @State private var due: Date
    @State private var hasDue: Bool
    @State private var timed: Bool
    @State private var saving = false
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    init(store: PhoneStore, task: PhoneTask?, preferredListID: String?, scheduleTask: @escaping (String) -> Void) {
        self.store = store; self.task = task; self.scheduleTask = scheduleTask
        var draft = store.draft(for: task)
        if task == nil, let preferredListID, store.lists.contains(where: { $0.id == preferredListID }) {
            draft.listID = preferredListID
        }
        initialDraft = draft
        initialDue = draft.due.flatMap { Calendar.autoupdatingCurrent.date(from: $0) } ?? .now
        _draft = State(initialValue: draft)
        _due = State(initialValue: initialDue)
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
                    if !task.done {
                        Button("Schedule in Plan", systemImage: "calendar.badge.plus") {
                            guard !hasUnsavedChanges else {
                                failure = "Save your changes before scheduling this task."
                                return
                            }
                            scheduleTask(task.id)
                            dismiss()
                        }
                    }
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

    private var hasUnsavedChanges: Bool {
        draft != initialDraft ||
        hasDue != (initialDraft.due != nil) ||
        (hasDue && (timed != (initialDraft.due?.hour != nil) ||
                    !Calendar.autoupdatingCurrent.isDate(due, equalTo: initialDue, toGranularity: timed ? .minute : .day)))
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
                    NavigationLink("Set Up Permissions") { PhonePermissionGuide(store: store) }
                    if let status = store.notificationStatus {
                        Text(status).font(.footnote).foregroundStyle(.secondary)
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
struct PhonePermissionGuide: View {
    @ObservedObject var store: PhoneStore
    @Environment(\.openURL) private var openURL
    @State private var working: PhonePermission?
    @State private var failure: String?

    var body: some View {
        Form {
            Section {
                ForEach(PhonePermission.allCases, id: \.self) { permission in
                    step(permission)
                }
            } header: {
                Text("Choose what to enable")
            } footer: {
                Text("You can return here anytime from Plan settings.")
            }

            if let failure { Text(failure).foregroundStyle(.red) }
        }
        .navigationTitle("Permission Setup")
        .navigationBarTitleDisplayMode(.inline)
        .task { await store.refreshPermissionSettings() }
    }

    private func step(_ permission: PhonePermission) -> some View {
        let state = store.permissionState(permission)
        return VStack(alignment: .leading, spacing: 6) {
            Label(permission.title, systemImage: state == .enabled ? "checkmark.circle.fill" : permission.symbol)
                .font(.subheadline.weight(.semibold))
            Text(permission.detail)
                .font(.footnote).foregroundStyle(.secondary)
            switch state {
            case .checking:
                ProgressView().controlSize(.small).accessibilityLabel("Checking permission")
            case .request, .enableInApp:
                Button(permission.enableTitle) { request(permission) }
                    .disabled(working != nil)
            case .settings:
                Text(permission.settingsHint).font(.footnote).foregroundStyle(.secondary)
                Button("Open Settings") { goToSettings(for: permission) }
                    .disabled(working != nil)
            case .enabled:
                Text("Enabled").font(.footnote).foregroundStyle(.secondary)
            case .restricted:
                Text("Restricted by iOS").font(.footnote).foregroundStyle(.secondary)
            case .unsupported:
                Text("Requires iOS 26 or later").font(.footnote).foregroundStyle(.secondary)
            }
            if permission == .alarms, store.prominentAlarms, state == .enabled || state == .settings {
                Button("Turn Off Prominent Alarms") { store.setProminentAlarms(false) }
                    .disabled(working != nil)
            }
        }
        .padding(.vertical, 3)
    }

    private func request(_ permission: PhonePermission) {
        guard working == nil else { return }
        working = permission
        failure = nil
        Task {
            defer { working = nil }
            do { try await store.requestPermission(permission) }
            catch {
                failure = error.localizedDescription
                await store.refreshPermissionSettings()
            }
        }
    }

    private func goToSettings(for permission: PhonePermission) {
        let target = permission == .notifications ? UIApplication.openNotificationSettingsURLString : UIApplication.openSettingsURLString
        guard let url = URL(string: target) else { return }
        failure = nil
        openURL(url) { accepted in
            if accepted {
                if permission == .alarms { store.setProminentAlarms(true) }
            } else {
                failure = "Open Settings → Apps → TaskReminder to change this permission."
            }
        }
    }
}

private extension PhonePermission {
    var title: LocalizedStringKey {
        switch self {
        case .reminders: "Apple Reminders"
        case .calendar: "Apple Calendar"
        case .notifications: "Standard Notifications"
        case .alarms: "Prominent System Alarms"
        }
    }

    var detail: LocalizedStringKey {
        switch self {
        case .reminders: "Read and edit the tasks you want to plan."
        case .calendar: "Show Apple Calendar events alongside your plans."
        case .notifications: "Get regular alerts for planned blocks and completed focus timers."
        case .alarms: "Ring a system alarm at the start of planned blocks. It can sound in Silent mode and Focus."
        }
    }

    var symbol: String {
        switch self {
        case .reminders: "checklist"
        case .calendar: "calendar"
        case .notifications: "bell"
        case .alarms: "alarm"
        }
    }

    var enableTitle: LocalizedStringKey {
        switch self {
        case .reminders: "Connect Apple Reminders"
        case .calendar: "Show Apple Calendar Events"
        case .notifications: "Enable Notifications"
        case .alarms: "Enable Prominent System Alarms"
        }
    }

    var settingsHint: LocalizedStringKey {
        switch self {
        case .reminders: "Under Reminders, select Full Access."
        case .calendar: "Under Calendars, select Full Access."
        case .notifications: "Turn on Allow Notifications."
        case .alarms: "Turn on Alarms for TaskReminder in iOS Settings."
        }
    }
}
#endif
