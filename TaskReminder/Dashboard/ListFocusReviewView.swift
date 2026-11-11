import SwiftUI

struct ListFocusReviewView: View {
    @ObservedObject private var analytics = BehaviorAnalyticsStore.shared
    @ObservedObject private var reminders = ReminderSyncEngine.shared
    @ObservedObject private var themes = ListThemeStore.shared
    @ObservedObject private var settings = SettingsManager.shared
    @State private var report = ListFocusReport.make(events: [])
    @State private var selectedDate: Date?
    @State private var selectedListID: String?
    @State private var detailsExpanded = false
    @FocusState private var focusedDay: Date?

    private let plotHeight: CGFloat = 130

    private var selectedDay: ListFocusReport.Day? {
        report.days.first { $0.date == selectedDate } ?? report.days.last
    }

    private var selectedTasks: [ListFocusReport.TaskFocus] {
        (selectedDay?.tasks ?? []).filter { selectedListID == nil || $0.id.listID == selectedListID }
    }

    private var chartMaximum: TimeInterval {
        max(3600, ceil((report.days.map(\.seconds).max() ?? 0) / 3600) * 3600)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Past 7 days")
                    .font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 12)
                if let last = report.days.last {
                    Text("\(report.start.formatted(.dateTime.month(.defaultDigits).day()))–\(last.date.formatted(.dateTime.month(.defaultDigits).day())) · Through yesterday")
                        .font(.system(size: 11))
                        .foregroundColor(.textSecondary)
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(ListFocusReport.duration(report.totalSeconds))
                    .font(.system(size: 27, weight: .semibold))
                Text("Focus · \(ListFocusReport.duration(report.dailyAverageSeconds))/day")
                    .font(.system(size: 12))
                    .foregroundColor(.textSecondary)
            }
            .monospacedDigit()
            .help(report.usesLegacyListAttribution
                  ? "Recorded focus only. Older records use each reminder’s current Task Type, including completed reminders. Deleted or unavailable reminders appear as Unassigned."
                  : "Recorded focus during the seven complete local calendar days before today. Pauses and estimated durations are excluded.")

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    dailyChart.frame(minWidth: 180)
                    listTotals.frame(minWidth: 200, maxWidth: 300)
                }
                VStack(spacing: 12) {
                    dailyChart
                    listTotals
                }
            }

            if !settings.settings.behaviorTrackingEnabled {
                Text("Focus recording is off. Existing records are shown.")
                    .font(.system(size: 11))
                    .foregroundColor(.textSecondary)
            }

            Divider()
            DisclosureGroup(isExpanded: $detailsExpanded) {
                taskDetails
                    .padding(.top, 8)
            } label: {
                HStack {
                    if let day = selectedDay {
                        Text("\(day.date.formatted(.dateTime.month(.defaultDigits).day().weekday(.abbreviated))) · \(ListFocusReport.duration(selectedTasks.reduce(0) { $0 + $1.seconds }))")
                            .foregroundColor(.textSecondary)
                    }
                    Spacer(minLength: 8)
                    Text("\(selectedTasks.count) tasks")
                }
                .font(.system(size: 11))
                .monospacedDigit()
            }
        }
        .padding(18)
        .background(WorkspaceSurface())
        .cornerRadius(14)
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
        .onAppear { reload() }
        .onChange(of: analytics.revision) { _ in reload() }
        .onReceive(reminders.$allTasks) { tasks in reload(tasks: tasks) }
        .onReceive(reminders.$recentlyCompletedTasks) { tasks in reload(completedTasks: tasks) }
        .onReceive(themes.$lists) { lists in reload(listNames: lists.mapValues(\.title)) }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in reload() }
        .onChange(of: focusedDay) { date in
            if let date { selectedDate = date }
        }
    }

    private var dailyChart: some View {
        HStack(alignment: .top, spacing: 9) {
            VStack {
                Text("\((chartMaximum / 3600).formatted(.number.precision(.fractionLength(0...1))))h")
                Spacer()
                Text("\((chartMaximum / 7200).formatted(.number.precision(.fractionLength(0...1))))h")
                Spacer()
                Text("0")
            }
            .font(.system(size: 11))
            .foregroundColor(.textSecondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .frame(width: 32, height: plotHeight)
            .offset(y: -6)
            .accessibilityHidden(true)

            ZStack(alignment: .top) {
                VStack {
                    Divider()
                    Spacer()
                    Divider()
                    Spacer()
                    Divider()
                }
                .frame(height: plotHeight)
                .allowsHitTesting(false)

                HStack(alignment: .top, spacing: 6) {
                    ForEach(report.days) { day in
                        dayColumn(day)
                    }
                }
            }
        }
        .padding(.top, 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Daily recorded focus by List, in hours")
    }

    private func dayColumn(_ day: ListFocusReport.Day) -> some View {
        Button {
            selectedDate = day.date
        } label: {
            VStack(spacing: 6) {
                ZStack(alignment: .bottom) {
                    Color.clear
                    VStack(spacing: 0) {
                        ForEach(report.lists.reversed()) { list in
                            Rectangle()
                                .fill(color(for: list))
                                .frame(height: plotHeight * day.seconds(for: list.id) / chartMaximum)
                                .opacity(selectedListID == nil || selectedListID == list.id ? 1 : 0.16)
                        }
                    }
                    .frame(maxWidth: 24)
                    .clipShape(RoundedRectangle(cornerRadius: 2))
                }
                .frame(height: plotHeight)
                .background(selectedDay?.date == day.date ? Color.primary.opacity(0.035) : .clear)

                Text(day.date.formatted(.dateTime.day()))
                    .font(.system(size: 11, weight: selectedDay?.date == day.date ? .semibold : .regular))
                    .frame(maxWidth: .infinity, minHeight: 22)
                    .background(selectedDay?.date == day.date ? Color.primary.opacity(0.06) : .clear)
                    .cornerRadius(4)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            // Keep the last preview when leaving a column so its details remain available.
            if inside { selectedDate = day.date }
        }
        .focused($focusedDay, equals: day.date)
        .accessibilityLabel("\(day.date.formatted(date: .complete, time: .omitted)), \(ListFocusReport.duration(day.seconds)) focus")
        .accessibilityAddTraits(selectedDay?.date == day.date ? .isSelected : [])
        .help((["\(day.date.formatted(date: .abbreviated, time: .omitted)) · \(ListFocusReport.duration(day.seconds))"]
            + report.lists.filter { day.seconds(for: $0.id) > 0 }.map {
                "\($0.name): \(ListFocusReport.duration(day.seconds(for: $0.id)))"
            }).joined(separator: "\n"))
    }

    private var listTotals: some View {
        VStack(spacing: 2) {
            HStack(spacing: 8) {
                Text("Task Type").frame(maxWidth: .infinity, alignment: .leading)
                Text("Focus").frame(width: 64, alignment: .trailing)
                Text("Share").frame(width: 46, alignment: .trailing)
            }
            .font(.system(size: 11))
            .foregroundColor(.textSecondary)

            if report.lists.isEmpty {
                Text("No recorded focus in these 7 days.")
                    .font(.system(size: 12))
                    .foregroundColor(.textSecondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            }

            ForEach(report.lists) { list in
                Button {
                    selectedListID = selectedListID == list.id ? nil : list.id
                } label: {
                    HStack(spacing: 8) {
                        HStack(spacing: 7) {
                            Circle().fill(color(for: list)).frame(width: 7, height: 7)
                            Text(list.name)
                                .fontWeight(selectedListID == list.id ? .semibold : .regular)
                                .lineLimit(1)
                                .help(list.name)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text(ListFocusReport.duration(list.seconds))
                            .frame(width: 64, alignment: .trailing)
                        Text(report.share(for: list.id), format: .percent.precision(.fractionLength(1)))
                            .font(.system(size: 11))
                            .foregroundColor(.textSecondary)
                            .frame(width: 46, alignment: .trailing)
                    }
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .frame(minHeight: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(list.name), \(ListFocusReport.duration(list.seconds)), \(Int((report.share(for: list.id) * 100).rounded())) percent of all focus")
                .accessibilityAddTraits(selectedListID == list.id ? .isSelected : [])
            }
        }
    }

    private var taskDetails: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 20)], alignment: .leading, spacing: 12) {
            if selectedTasks.isEmpty {
                Text("No recorded focus for this selection.")
                    .font(.system(size: 12))
                    .foregroundColor(.textSecondary)
            }
            ForEach(selectedTasks) { task in
                HStack(spacing: 7) {
                    if let list = report.lists.first(where: { $0.id == task.id.listID }) {
                        Circle().fill(color(for: list)).frame(width: 7, height: 7)
                    }
                    Text(task.title).lineLimit(2).help(task.title)
                    Spacer(minLength: 8)
                    Text(ListFocusReport.duration(task.seconds))
                        .monospacedDigit()
                        .foregroundColor(.textSecondary)
                }
                .font(.system(size: 12))
            }
        }
    }

    private func color(for list: ListFocusReport.ListTotal) -> Color {
        themes.colorHex(for: list.reminderListIdentifier).map { Color(hex: $0) } ?? .secondary
    }

    private func reload(
        tasks: [TaskItem]? = nil,
        completedTasks: [TaskItem]? = nil,
        listNames: [String: String]? = nil
    ) {
        report = ListFocusReport.make(
            events: analytics.fetchAllEvents(),
            tasks: (completedTasks ?? reminders.recentlyCompletedTasks) + (tasks ?? reminders.allTasks),
            listNames: listNames ?? themes.lists.mapValues(\.title)
        )
        if !report.days.contains(where: { $0.date == selectedDate }) {
            selectedDate = report.days.last?.date
        }
        if !report.lists.contains(where: { $0.id == selectedListID }) {
            selectedListID = nil
        }
    }
}
