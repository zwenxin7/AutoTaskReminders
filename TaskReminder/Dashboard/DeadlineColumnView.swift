import SwiftUI
import AppKit

enum DeadlineDisplayRange {
    case nextDays(Int)
    case through(Date, hasTime: Bool)
}

enum DeadlineColumnRules {
    static func cutoff(for range: DeadlineDisplayRange, now: Date, calendar: Calendar = .autoupdatingCurrent) -> Date {
        switch range {
        case .nextDays(let days):
            let day = calendar.startOfDay(for: now)
            let nextDay = calendar.date(byAdding: .day, value: min(max(days, 0), 365) + 1, to: day)!
            return Date(timeIntervalSinceReferenceDate: nextDay.timeIntervalSinceReferenceDate.nextDown)
        case .through(let date, let hasTime):
            if hasTime { return date }
            let nextDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date))!
            return Date(timeIntervalSinceReferenceDate: nextDay.timeIntervalSinceReferenceDate.nextDown)
        }
    }

    static func deadline(for task: TaskItem, calendar: Calendar = .autoupdatingCurrent) -> Date? {
        guard let date = task.dueDate else { return nil }
        return cutoff(for: .through(date, hasTime: task.dueDateHasTime), now: date, calendar: calendar)
    }

    static func isOverdue(_ task: TaskItem, now: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        guard let date = task.dueDate else { return false }
        return task.dueDateHasTime ? date < now
            : calendar.startOfDay(for: date) < calendar.startOfDay(for: now)
    }

    static func tasks(
        _ tasks: [TaskItem], through cutoff: Date, now: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) -> (overdue: [TaskItem], upcoming: [TaskItem]) {
        let pending = tasks.filter { !$0.isCompleted && $0.dueDate != nil }.sorted {
            let lhs = deadline(for: $0, calendar: calendar)!
            let rhs = deadline(for: $1, calendar: calendar)!
            return lhs == rhs ? $0.id < $1.id : lhs < rhs
        }
        var overdue: [TaskItem] = []
        var upcoming: [TaskItem] = []
        for task in pending {
            if isOverdue(task, now: now, calendar: calendar) {
                overdue.append(task)
            } else if deadline(for: task, calendar: calendar)! <= cutoff {
                upcoming.append(task)
            }
        }
        return (overdue, upcoming)
    }
}

struct DeadlineColumnView: View {
    let onClose: () -> Void
    @ObservedObject private var syncEngine = ReminderSyncEngine.shared
    @ObservedObject private var health = AppHealthState.shared
    @ObservedObject private var listThemes = ListThemeStore.shared
    @AppStorage("dashboard.deadlines.range") private var savedRange = "3"
    @AppStorage("dashboard.deadlines.customDays") private var customDays = 7
    @AppStorage("dashboard.deadlines.useDate") private var useCustomDate = false
    @AppStorage("dashboard.deadlines.cutoff") private var customCutoff =
        (Calendar.current.date(byAdding: .day, value: 7, to: Date()) ?? Date()).timeIntervalSinceReferenceDate
    @AppStorage("dashboard.deadlines.hasTime") private var customHasTime = false

    @State private var now = Date()
    @State private var showOverdue = false
    @State private var showAll = false
    @State private var editingCustom = false
    @State private var hoveredRange: String?
    @State private var draftDays = 7
    @State private var draftUseDate = false
    @State private var draftDate = Date()
    @State private var draftHasTime = false

    private var range: DeadlineDisplayRange {
        if savedRange == "custom" {
            return useCustomDate ? .through(Date(timeIntervalSinceReferenceDate: customCutoff), hasTime: customHasTime)
                : .nextDays(customDays)
        }
        return .nextDays(savedRange == "5" ? 5 : 3)
    }

    private var cutoff: Date { DeadlineColumnRules.cutoff(for: range, now: now) }

    private var cutoffText: String {
        switch range {
        case .through(_, let hasTime):
            return "Through \(cutoff.formatted(date: .abbreviated, time: hasTime ? .shortened : .omitted))" +
                (hasTime ? "" : " · End of day")
        case .nextDays:
            return "Today through \(cutoff.formatted(date: .abbreviated, time: .omitted)) · End of day"
        }
    }

    private var unavailableMessage: String? {
        if !health.canUseLocalData { return health.storage.message ?? "Loading local tasks…" }
        if !health.hasReminderSnapshot { return health.reminders.message ?? "Loading Apple Reminders…" }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack(spacing: Spacing.sm) {
                Label("Upcoming Deadlines", systemImage: "calendar.badge.clock")
                    .font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 0)
                Button(action: onClose) { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .help("Hide deadline column")
                    .accessibilityLabel("Hide deadline column")
            }
            if let unavailableMessage {
                Text(unavailableMessage).captionStyle()
                Spacer()
            } else {
                if !editingCustom {
                    rangeSelector
                        .zIndex(200)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: Spacing.md) {
                        if editingCustom {
                            customEditor
                        } else {
                            deadlineList
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(Spacing.lg)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.cardBackground)
        .accessibilityIdentifier("dashboard-deadline-column")
        .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { now = $0 }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in now = Date() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in now = Date() }
    }

    private var deadlineList: some View {
        let snapshot = DeadlineColumnRules.tasks(syncEngine.planningTasks, through: cutoff, now: now)
        let visible = showAll ? snapshot.upcoming : Array(snapshot.upcoming.prefix(5))
        let groups = Dictionary(grouping: visible) { Calendar.autoupdatingCurrent.startOfDay(for: $0.dueDate!) }
        return VStack(alignment: .leading, spacing: Spacing.md) {
            Text(cutoffText).captionStyle()
            Button("Through a date…", action: editCustomDate)
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundColor(.primaryBlue)
                .accessibilityIdentifier("deadline-custom-date")

            if !snapshot.overdue.isEmpty {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    Button {
                        showOverdue.toggle()
                    } label: {
                        HStack {
                            Label("Overdue · \(snapshot.overdue.count)", systemImage: "exclamationmark.circle")
                            Spacer()
                            Image(systemName: showOverdue ? "chevron.up" : "chevron.down")
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.primaryRed)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(showOverdue ? "Expanded" : "Collapsed")
                    if showOverdue {
                        deadlineTaskGroups(snapshot.overdue)
                    }
                }
                .padding(Spacing.sm)
                .background(Color.primaryRed.opacity(0.08))
                .cornerRadius(8)
            }

            if snapshot.upcoming.isEmpty {
                Text("No upcoming deadlines through \(cutoff.formatted(date: .abbreviated, time: .omitted)).")
                    .captionStyle()
                    .padding(.vertical, Spacing.lg)
            } else {
                ForEach(groups.keys.sorted(), id: \.self) { day in
                    VStack(alignment: .leading, spacing: Spacing.sm) {
                        Text(dayLabel(day)).font(.system(size: 12, weight: .semibold)).foregroundColor(.textSecondary)
                        deadlineTaskGroups(groups[day] ?? [])
                    }
                }
            }

            HStack {
                Text("\(snapshot.upcoming.count) upcoming").captionStyle()
                Spacer()
                if snapshot.upcoming.count > 5 {
                    Button(showAll ? "Show fewer" : "Show all \(snapshot.upcoming.count)") { showAll.toggle() }
                        .buttonStyle(.plain)
                        .foregroundColor(.primaryBlue)
                        .font(.system(size: 12))
                }
            }
            Divider()
            Text("Unfinished tasks · By due date and task type").captionStyle()
            if let message = health.reminders.message {
                Text(message).captionStyle()
            }
        }
    }

    private var rangeSelector: some View {
        HStack(spacing: 2) {
            rangeButton("3 days", value: "3")
            rangeButton("5 days", value: "5")
            CompactHoverWheelPicker(
                selection: Binding(
                    get: { min(max(customDays, 1), 365) },
                    set: {
                        customDays = $0
                        selectRange("custom")
                    }
                ),
                options: (1...365).map {
                    HoverWheelOption(value: $0, title: $0 == 1 ? "1 day" : "\($0) days")
                },
                compactWidth: 106,
                accessibilityLabel: "Custom deadline days",
                compactTitle: savedRange == "custom" && !useCustomDate ? "Custom · \(customDays)d" : "Custom",
                panelAlignment: .topTrailing,
                onSelectionChange: { selectRange("custom") }
            )
            .accessibilityAddTraits(savedRange == "custom" ? .isSelected : [])
            .accessibilityIdentifier("deadline-range-custom")
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
        .task(id: hoveredRange) {
            guard let target = hoveredRange, target != savedRange else { return }
            do { try await Task.sleep(nanoseconds: 300_000_000) }
            catch { return }
            guard !Task.isCancelled, hoveredRange == target else { return }
            selectRange(target)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            hoveredRange = nil
        }
        .onDisappear { hoveredRange = nil }
    }

    private func rangeButton(_ title: String, value: String) -> some View {
        Button {
            selectRange(value)
        } label: {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(savedRange == value ? .primaryBlue : .textSecondary)
                .frame(maxWidth: .infinity, minHeight: 28)
                .background(savedRange == value ? Color.cardBackground : .clear)
                .cornerRadius(6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(savedRange == value ? .isSelected : [])
        .accessibilityIdentifier("deadline-range-\(value)")
        .onHover { inside in
            if inside { hoveredRange = value }
            else if hoveredRange == value { hoveredRange = nil }
        }
    }

    private func selectRange(_ value: String) {
        hoveredRange = nil
        if value == "custom" {
            customDays = min(max(customDays, 1), 365)
            useCustomDate = false
        }
        savedRange = value
        showAll = false
    }

    private func editCustomDate() {
        hoveredRange = nil
        draftDays = min(max(customDays, 1), 365)
        draftUseDate = true
        draftDate = max(Date(timeIntervalSinceReferenceDate: customCutoff), Calendar.current.startOfDay(for: now))
        draftHasTime = customHasTime
        editingCustom = true
    }

    private func deadlineTaskGroups(_ tasks: [TaskItem]) -> some View {
        ForEach(DashboardGrouping.taskGroups(from: tasks, listNamesByID: [:])) { group in
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack(alignment: .top, spacing: Spacing.sm) {
                    Text(group.name)
                        .font(.system(size: 15, weight: .bold))
                        .fixedSize(horizontal: false, vertical: true)
                    Circle()
                        .fill(listThemes.colorHex(for: group.id).map(Color.init(hex:)) ?? .textSecondary)
                        .frame(width: 16, height: 16)
                        .padding(3)
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                    Text("\(group.tasks.count) \(group.tasks.count == 1 ? "task" : "tasks")")
                        .captionStyle()
                        .fixedSize()
                }
                ForEach(group.tasks) { task in
                    DashboardTaskRow(task: task, presentation: .deadlines)
                        .accessibilityIdentifier("deadline-task-\(task.id)")
                }
            }
            .padding(Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .listThemeSurface(.outer, radius: 10)
            .listTheme(group.id == "unassigned" ? nil : group.id)
        }
    }

    private var validCustomRange: Bool {
        !draftUseDate || (draftHasTime ? draftDate > now
                         : Calendar.current.startOfDay(for: draftDate) >= Calendar.current.startOfDay(for: now))
    }

    private var customEditor: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            backButton { editingCustom = false }
            Text("Custom range").subtitleStyle()
            Picker("Range type", selection: $draftUseDate) {
                Text("Number of days").tag(false)
                Text("Through a date").tag(true)
            }
            .pickerStyle(.radioGroup)
            if draftUseDate {
                HStack {
                    Text("Through")
                    Spacer()
                    CompactHoverDateWheel(date: $draftDate, minimumDate: now,
                        accessibilityLabel: "Deadline cutoff date")
                }
                .zIndex(200)
                Toggle("Set a cutoff time", isOn: $draftHasTime)
                if draftHasTime {
                    HStack {
                        Text("Time")
                        Spacer()
                        CompactHoverTimeWheel(date: $draftDate, accessibilityLabel: "Deadline cutoff time")
                    }
                    .zIndex(190)
                }
            } else {
                HStack {
                    Text("Next")
                    Spacer()
                    CompactHoverWheelPicker(selection: $draftDays,
                        options: (1...365).map { HoverWheelOption(value: $0, title: "\($0) days") },
                        compactWidth: 86, accessibilityLabel: "Custom deadline days")
                }
                .zIndex(200)
            }
            if !validCustomRange {
                Text("Choose a future cutoff.").captionStyle().foregroundColor(.primaryRed)
            }
            HStack {
                Spacer()
                Button("Cancel") { editingCustom = false }
                Button("Apply") {
                    guard validCustomRange else { return }
                    customDays = draftDays
                    useCustomDate = draftUseDate
                    customCutoff = draftDate.timeIntervalSinceReferenceDate
                    customHasTime = draftHasTime
                    savedRange = "custom"
                    editingCustom = false
                    showAll = false
                }
                .disabled(!validCustomRange)
            }
        }
        .font(.system(size: 12))
    }

    private func backButton(action: @escaping () -> Void) -> some View {
        Button(action: action) { Label("Back to deadlines", systemImage: "arrow.left") }
            .buttonStyle(.plain).foregroundColor(.primaryBlue).font(.system(size: 12))
    }

    private func dayLabel(_ date: Date) -> String {
        let calendar = Calendar.autoupdatingCurrent
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return "Tomorrow"
        }
        return date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }

}
