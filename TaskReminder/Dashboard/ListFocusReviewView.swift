import SwiftUI

struct ListFocusReviewView: View {
    @ObservedObject private var analytics = BehaviorAnalyticsStore.shared
    @ObservedObject private var reminders = ReminderSyncEngine.shared
    @ObservedObject private var themes = ListThemeStore.shared
    @ObservedObject private var settings = SettingsManager.shared
    @State private var granularity: ListFocusReport.Granularity = .day
    @State private var report = ListFocusReport.make(events: [])
    @State private var selectedDate: Date?
    @State private var selectedListID: String?
    @State private var detailsExpanded = false
    @FocusState private var focusedPeriod: Date?

    private let plotHeight: CGFloat = 130

    private var selectedPeriod: ListFocusReport.Period? {
        report.periods.first { $0.date == selectedDate } ?? report.periods.last
    }

    private var selectedTasks: [ListFocusReport.TaskFocus] {
        (selectedPeriod?.tasks ?? []).filter { selectedListID == nil || $0.id.listID == selectedListID }
    }

    private var chartMaximum: TimeInterval {
        max(3600, ceil((report.periods.map(\.seconds).max() ?? 0) / 3600) * 3600)
    }

    private var showsWeeks: Bool { report.granularity == .week }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(showsWeeks ? "Past 7 weeks" : "Past 7 days")
                    .font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 12)
                Picker("Focus history interval", selection: $granularity) {
                    ForEach(ListFocusReport.Granularity.allCases, id: \.self) { interval in
                        Text(interval.rawValue).tag(interval)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .fixedSize()
                .accessibilityIdentifier("achievement-focus-history-interval")
            }

            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(ListFocusReport.duration(report.totalSeconds))
                    .font(.system(size: 27, weight: .light))
                Text("Focus · \(ListFocusReport.duration(report.averageSeconds))/\(showsWeeks ? "week" : "day")")
                    .font(.system(size: 12))
                    .foregroundColor(.textSecondary)
                Spacer(minLength: 8)
                if let last = report.periods.last {
                    Text(dateRange(from: report.start, through: last.lastDate))
                        .font(.system(size: 11))
                        .foregroundColor(.textSecondary)
                }
            }
            .monospacedDigit()
            .help(report.usesLegacyListAttribution
                  ? "Recorded focus only. Older records use each reminder’s current Task Type, including completed reminders. Deleted or unavailable reminders appear as Unassigned."
                  : "Recorded focus during seven complete local calendar \(showsWeeks ? "weeks" : "days"). Pauses and estimated durations are excluded.")

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    focusChart.frame(minWidth: showsWeeks ? 310 : 180)
                    listTotals.frame(minWidth: 200, maxWidth: 300)
                }
                VStack(spacing: 12) {
                    focusChart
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
                    if let period = selectedPeriod {
                        Text("\(periodLabel(period)) · \(ListFocusReport.duration(selectedTasks.reduce(0) { $0 + $1.seconds }))")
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
        .onChange(of: granularity) { _ in
            focusedPeriod = nil
            selectedDate = nil
            reload()
        }
        .onChange(of: analytics.revision) { _ in reload() }
        .onReceive(reminders.$allTasks) { tasks in reload(tasks: tasks) }
        .onReceive(reminders.$recentlyCompletedTasks) { tasks in reload(completedTasks: tasks) }
        .onReceive(themes.$lists) { lists in reload(listNames: lists.mapValues(\.title)) }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in reload() }
        .onChange(of: focusedPeriod) { date in
            if let date { selectedDate = date }
        }
    }

    private var focusChart: some View {
        let maximum = chartMaximum
        return HStack(alignment: .top, spacing: 9) {
            VStack {
                Text("\((maximum / 3600).formatted(.number.precision(.fractionLength(0...1))))h")
                Spacer()
                Text("\((maximum / 7200).formatted(.number.precision(.fractionLength(0...1))))h")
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
                    ForEach(report.periods) { period in
                        periodColumn(period, chartMaximum: maximum)
                    }
                }
            }
        }
        .padding(.top, 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(showsWeeks ? "Weekly recorded focus by List, in hours" : "Daily recorded focus by List, in hours")
    }

    private func periodColumn(_ period: ListFocusReport.Period, chartMaximum: TimeInterval) -> some View {
        let isSelected = selectedPeriod?.date == period.date
        return Button {
            selectedDate = period.date
        } label: {
            VStack(spacing: 6) {
                ZStack(alignment: .bottom) {
                    Color.clear
                    VStack(spacing: 0) {
                        ForEach(report.lists.reversed()) { list in
                            Rectangle()
                                .fill(color(for: list))
                                .frame(height: plotHeight * period.seconds(for: list.id) / chartMaximum)
                                .opacity(selectedListID == nil || selectedListID == list.id ? 1 : 0.16)
                        }
                    }
                    .frame(maxWidth: 24)
                    .clipShape(RoundedRectangle(cornerRadius: 2))
                }
                .frame(height: plotHeight)
                .background(isSelected ? Color.primary.opacity(0.035) : .clear)

                Text(period.date.formatted(showsWeeks ? .dateTime.month(.defaultDigits).day() : .dateTime.day()))
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 22)
                    .background(isSelected ? Color.primary.opacity(0.06) : .clear)
                    .cornerRadius(4)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            // Keep the last preview when leaving a column so its details remain available.
            if inside { selectedDate = period.date }
        }
        .focused($focusedPeriod, equals: period.date)
        .accessibilityLabel("\(periodLabel(period)), \(ListFocusReport.duration(period.seconds)) focus")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help((["\(periodLabel(period)) · \(ListFocusReport.duration(period.seconds))"]
            + report.lists.filter { period.seconds(for: $0.id) > 0 }.map {
                "\($0.name): \(ListFocusReport.duration(period.seconds(for: $0.id)))"
            }).joined(separator: "\n"))
    }

    private func periodLabel(_ period: ListFocusReport.Period) -> String {
        showsWeeks ? dateRange(from: period.date, through: period.lastDate)
            : period.date.formatted(.dateTime.month(.abbreviated).day().weekday(.abbreviated))
    }

    private func dateRange(from start: Date, through end: Date) -> String {
        (start..<end).formatted(.interval.month(.abbreviated).day())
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
                Text(showsWeeks ? "No recorded focus in these 7 weeks." : "No recorded focus in these 7 days.")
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
            listNames: listNames ?? themes.lists.mapValues(\.title),
            granularity: granularity
        )
        if !report.periods.contains(where: { $0.date == selectedDate }) {
            selectedDate = report.periods.last?.date
        }
        if !report.lists.contains(where: { $0.id == selectedListID }) {
            selectedListID = nil
        }
    }
}
