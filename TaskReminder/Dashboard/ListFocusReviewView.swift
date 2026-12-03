import SwiftUI

/// Where the previewed bar is, so its details can appear beside it without changing the layout.
private struct PreviewedBarKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>?
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

struct ListFocusReviewView: View {
    @ObservedObject private var analytics = BehaviorAnalyticsStore.shared
    @ObservedObject private var reminders = ReminderSyncEngine.shared
    @ObservedObject private var themes = ListThemeStore.shared
    @ObservedObject private var settings = SettingsManager.shared
    private let work = WorkHistoryStore.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var granularity: ListFocusReport.Granularity = .day
    @State private var page = 0
    @State private var report = ListFocusReport.make(events: [])
    @State private var previousAverage: TimeInterval?
    /// Nil shows the average for all seven periods.
    @State private var selectedDate: Date?
    @State private var selectedListID: String?
    @State private var detailsExpanded = false
    @State private var hoveredDate: Date?
    @FocusState private var focusedPeriod: Date?

    private let plotHeight: CGFloat = 150
    private let axisWidth: CGFloat = 36
    private let previewWidth: CGFloat = 196

    private var selectedPeriod: ListFocusReport.Period? {
        report.periods.first { $0.date == selectedDate }
    }

    private var previewedPeriod: ListFocusReport.Period? {
        report.periods.first { $0.date == hoveredDate ?? focusedPeriod }
    }

    private var selectedTasks: [ListFocusReport.TaskFocus] {
        (selectedPeriod?.tasks ?? report.tasks).filter { selectedListID == nil || $0.id.listID == selectedListID }
    }

    private var chartMinWidth: CGFloat { showsWeeks ? 270 : 240 }
    private var unit: String { showsWeeks ? "week" : "day" }
    private var reportRange: String { dateRange(from: report.start, through: report.periods.last?.lastDate ?? report.end) }
    private var averageColor: Color { colorScheme == .dark ? Color(hex: "#30D158") : Color(hex: "#1D7F37") }

    private var showsWeeks: Bool { report.granularity == .week }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(page == 0 ? "Past 7 \(unit)s" : reportRange)
                    .font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 12)
                pageButton("chevron.left", label: "Previous 7 \(unit)s", change: 1)
                    .disabled(!report.hasEarlierFocus)
                pageButton("chevron.right", label: "Next 7 \(unit)s", change: -1)
                    .disabled(page == 0)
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

            summary

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    focusChart.frame(minWidth: chartMinWidth)
                    listTotals.frame(minWidth: 200, maxWidth: 300)
                }
                // The two sides can split the width evenly, so half must be enough for the chart.
                .frame(minWidth: chartMinWidth * 2 + 16)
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
                    Text("\(selectedPeriod.map(periodLabel) ?? reportRange) · \(ListFocusReport.duration(selectedTasks.reduce(0) { $0 + $1.seconds }))")
                        .foregroundColor(.textSecondary)
                    Spacer(minLength: 8)
                    Text(count(selectedTasks.count, "task"))
                }
                .font(.system(size: 11))
                .monospacedDigit()
            }
        }
        .padding(18)
        .background(WorkspaceSurface())
        .cornerRadius(14)
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
        .overlayPreferenceValue(PreviewedBarKey.self) { anchor in
            GeometryReader { proxy in
                if let anchor, let period = previewedPeriod {
                    preview(period).offset(previewOffset(beside: proxy[anchor], in: proxy.size.width))
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .onAppear { reload() }
        .onChange(of: granularity) { _ in
            page = 0
            showNewPeriods()
        }
        .onChange(of: analytics.revision) { _ in reload() }
        .onReceive(reminders.$allTasks) { tasks in reload(tasks: tasks) }
        .onReceive(reminders.$recentlyCompletedTasks) { tasks in reload(completedTasks: tasks) }
        .onReceive(themes.$lists) { lists in reload(listNames: lists.mapValues(\.title)) }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in reload() }
    }

    // Like Screen Time, the average is the main number until a bar is selected.
    private var summary: some View {
        let title = selectedPeriod.map(periodLabel) ?? (showsWeeks ? "Weekly average" : "Daily average")
        let value = selectedPeriod.map { ListFocusReport.duration($0.seconds) }
            ?? report.averageSeconds.map(ListFocusReport.duration) ?? "No focus"
        return HStack(alignment: .bottom, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12))
                    .foregroundColor(.textSecondary)
                Text(value)
                    .font(.system(size: 30))
                // A space keeps the line's height, so selecting a bar doesn't move the chart.
                Text(summaryNote.isEmpty ? " " : summaryNote)
                    .font(.system(size: 12))
                    .foregroundColor(.textSecondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([title, value, summaryNote].filter { !$0.isEmpty }.joined(separator: ", "))
            .accessibilityIdentifier("achievement-focus-summary")
            Spacer(minLength: 8)
            if selectedPeriod != nil {
                Button("Show average") { selectedDate = nil }
                    .buttonStyle(.plain)
                    .foregroundColor(.accentColor)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("achievement-focus-show-average")
            } else if let change = ListFocusReport.percentChange(to: report.averageSeconds, from: previousAverage) {
                Text(change == 0 ? "Same as previous 7 \(unit)s"
                     : "\(change > 0 ? "↑" : "↓") \(abs(change))% from previous 7 \(unit)s")
                    .foregroundColor(.textSecondary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(change == 0 ? "Same as previous 7 \(unit)s"
                                        : "\(change > 0 ? "Up" : "Down") \(abs(change)) percent from previous 7 \(unit)s")
            }
        }
        .font(.system(size: 12))
        .lineLimit(1)
        .monospacedDigit()
        .help("Recorded focus during seven complete local calendar \(unit)s. Pauses and estimated durations are excluded. Averages leave out \(unit)s without focus. Less than a minute in a day doesn’t count."
              + (report.usesLegacyListAttribution
                 ? " Older records use each reminder’s current Task Type, including completed reminders. Deleted or unavailable reminders appear as Unassigned."
                 : ""))
    }

    private var summaryNote: String {
        if let period = selectedPeriod { return note(for: period) }
        let counted = report.countedPeriods.count
        return [page == 0 ? reportRange : nil, counted > 0 ? "\(count(counted, unit)) with focus" : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func note(for period: ListFocusReport.Period) -> String {
        guard let average = period.dailyAverageSeconds else {
            if period.seconds <= 0 { return "Not in average" }
            return showsWeeks ? "Less than 1 minute a day · Not in average" : "Less than 1 minute · Not in average"
        }
        return showsWeeks
            ? "\(count(period.focusedDays.count, "day")) with focus · \(ListFocusReport.duration(average)) daily average" : ""
    }

    private func count(_ number: Int, _ noun: String) -> String {
        "\(number) \(noun)\(number == 1 ? "" : "s")"
    }

    private func pageButton(_ symbol: String, label: String, change: Int) -> some View {
        Button {
            page = max(0, page + change)
            showNewPeriods()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(label)
        .accessibilityLabel(label)
    }

    private func showNewPeriods() {
        focusedPeriod = nil
        hoveredDate = nil
        selectedDate = nil
        reload()
    }

    private func select(_ period: ListFocusReport.Period) {
        selectedDate = selectedDate == period.date ? nil : period.date
        // A type with no focus here has no row, so there'd be no way to turn off its highlight.
        if let listID = selectedListID, selectedDate != nil, period.seconds(for: listID) <= 0 {
            selectedListID = nil
        }
    }

    private var focusChart: some View {
        let maximum = report.axisHours * 3600
        let averageY = report.averageSeconds.map { plotHeight * (1 - $0 / maximum) }
        return HStack(alignment: .top, spacing: 0) {
            ZStack(alignment: .top) {
                ForEach([0, 0.5, 1], id: \.self) { position in
                    Divider().offset(y: plotHeight * position)
                }
                .allowsHitTesting(false)

                HStack(alignment: .top, spacing: 0) {
                    ForEach(report.periods) { period in
                        periodColumn(period, chartMaximum: maximum)
                    }
                }

                if let averageY {
                    Line()
                        .stroke(averageColor, style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
                        .frame(height: 1.5)
                        .offset(y: averageY - 0.75)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }

            ZStack(alignment: .topLeading) {
                Color.clear
                ForEach([0, 0.5, 1], id: \.self) { position in
                    let y = plotHeight * position
                    // Leaves room for the avg label.
                    if averageY.map({ abs($0 - y) >= 14 }) ?? true {
                        axisLabel(position == 1 ? "0" : "\((report.axisHours * (1 - position)).formatted(.number.precision(.fractionLength(0...1))))h", at: y)
                            .foregroundColor(.textSecondary)
                    }
                }
                if let averageY {
                    axisLabel("avg", at: averageY)
                        .foregroundColor(averageColor)
                }
            }
            .frame(width: axisWidth, height: plotHeight)
            .accessibilityHidden(true)
        }
        .padding(.top, 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(showsWeeks ? "Weekly recorded focus by List, in hours" : "Daily recorded focus by List, in hours")
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.minX, y: rect.midY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            }
        }
    }

    private func axisLabel(_ text: String, at y: CGFloat) -> some View {
        Text(text)
            .font(.system(size: 11))
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .frame(height: 14)
            .offset(x: 5, y: y - 7)
    }

    private func periodColumn(_ period: ListFocusReport.Period, chartMaximum: TimeInterval) -> some View {
        let isSelected = selectedPeriod?.date == period.date
        let isPreviewed = previewedPeriod?.date == period.date
        return Button {
            select(period)
        } label: {
            VStack(spacing: 4) {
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
                    .frame(maxWidth: 26)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                    .padding(.horizontal, 5)
                    .opacity(selectedPeriod == nil || isSelected ? 1 : 0.28)
                }
                .frame(height: plotHeight)

                Text(period.date.formatted(showsWeeks ? .dateTime.month(.defaultDigits).day() : .dateTime.weekday(.abbreviated)))
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    .foregroundColor(isSelected ? .primary : .textSecondary)
                    .opacity(isSelected || period.isCounted ? 1 : 0.7)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 20)
            }
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(isPreviewed ? 0.05 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                hoveredDate = period.date
            } else if hoveredDate == period.date {
                hoveredDate = nil
            }
        }
        .focused($focusedPeriod, equals: period.date)
        .anchorPreference(key: PreviewedBarKey.self, value: .bounds) { isPreviewed ? $0 : nil }
        .accessibilityLabel(([periodLabel(period), "\(ListFocusReport.duration(period.seconds)) focus", note(for: period)]
            + report.lists(in: period).map { "\($0.name) \(ListFocusReport.duration($0.seconds))" })
            .filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("achievement-focus-period-\(report.periods.firstIndex { $0.date == period.date } ?? 0)")
    }

    private func preview(_ period: ListFocusReport.Period) -> some View {
        let note = note(for: period)
        return VStack(alignment: .leading, spacing: 2) {
            Text(periodLabel(period)).foregroundColor(.textSecondary)
            Text(ListFocusReport.duration(period.seconds)).font(.system(size: 15, weight: .semibold))
            if !note.isEmpty {
                Text(note)
                    .foregroundColor(.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(report.lists(in: period)) { list in
                HStack(spacing: 6) {
                    Circle().fill(color(for: list)).frame(width: 7, height: 7)
                    Text(list.name).foregroundColor(.textSecondary).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(ListFocusReport.duration(list.seconds))
                }
            }
        }
        .font(.system(size: 11))
        .monospacedDigit()
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(width: previewWidth, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.2), radius: 7, y: 3)
    }

    /// Prefers the right of the bar. Later bars use the left when there's room, so the table stays visible.
    private func previewOffset(beside bar: CGRect, in width: CGFloat) -> CGSize {
        let left = bar.minX - previewWidth - 2, right = bar.maxX + 2
        let fitsRight = right + previewWidth <= width - 4
        let isLater = previewedPeriod.map { period in report.periods.suffix(3).contains { $0.date == period.date } } ?? false
        let x = left >= 4 && (isLater || !fitsRight) ? left : min(right, max(4, width - previewWidth - 4))
        return CGSize(width: x, height: bar.minY)
    }

    private func periodLabel(_ period: ListFocusReport.Period) -> String {
        showsWeeks ? dateRange(from: period.date, through: period.lastDate)
            : period.date.formatted(.dateTime.month(.abbreviated).day().weekday(.abbreviated))
    }

    private func dateRange(from start: Date, through end: Date) -> String {
        (start..<end).formatted(.interval.month(.abbreviated).day())
    }

    private var listTotals: some View {
        ZStack(alignment: .topLeading) {
            // Keeps the rows below still when the selected period has fewer types.
            if selectedPeriod != nil { listTable(for: nil).hidden() }
            listTable(for: selectedPeriod)
        }
    }

    private func listTable(for period: ListFocusReport.Period?) -> some View {
        let lists = report.lists(in: period)
        let total = period?.seconds ?? report.totalSeconds
        return VStack(spacing: 2) {
            if lists.isEmpty {
                Text(period == nil ? "No recorded focus in these 7 \(unit)s."
                     : showsWeeks ? "No recorded focus in this week." : "No recorded focus on this day.")
                    .font(.system(size: 12))
                    .foregroundColor(.textSecondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                HStack(spacing: 8) {
                    Text("Task Type").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Focus").frame(width: 64, alignment: .trailing)
                    Text("Share").frame(width: 46, alignment: .trailing)
                }
                .font(.system(size: 11))
                .foregroundColor(.textSecondary)
            }

            ForEach(lists) { list in
                let share = total > 0 ? list.seconds / total : 0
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
                        Text(share, format: .percent.precision(.fractionLength(1)))
                            .font(.system(size: 11))
                            .foregroundColor(.textSecondary)
                            .frame(width: 46, alignment: .trailing)
                    }
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .frame(minHeight: 30)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(list.name), \(ListFocusReport.duration(list.seconds)), \(Int((share * 100).rounded())) percent of \(period == nil ? "all focus" : "this \(unit)’s focus")")
                .accessibilityAddTraits(selectedListID == list.id ? .isSelected : [])
            }

            if period == nil, !lists.isEmpty {
                Divider().padding(.vertical, 3)
                totalRow("Total focus", report.totalSeconds)
                if showsWeeks, let average = report.dailyAverageSeconds {
                    totalRow("Daily average", average)
                }
            }
        }
    }

    private func totalRow(_ title: String, _ seconds: TimeInterval) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .foregroundColor(.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(ListFocusReport.duration(seconds))
                .fontWeight(.semibold)
                .fixedSize()
                .padding(.trailing, 54) // Lines up with the Focus column.
        }
        .font(.system(size: 12))
        .monospacedDigit()
        .frame(minHeight: 21)
        .accessibilityElement(children: .combine)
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
        let events = analytics.fetchAllEvents()
        let tasks = (completedTasks ?? reminders.recentlyCompletedTasks) + (tasks ?? reminders.allTasks)
        let names = listNames ?? themes.lists.mapValues(\.title)
        let runs = work.runs
        report = ListFocusReport.make(events: events, runs: runs, tasks: tasks, listNames: names,
                                      granularity: granularity, page: page)
        previousAverage = ListFocusReport.make(events: events, runs: runs, granularity: granularity, page: page + 1).averageSeconds
        if !report.periods.contains(where: { $0.date == selectedDate }) {
            selectedDate = nil
        }
        if !report.lists.contains(where: { $0.id == selectedListID }) {
            selectedListID = nil
        }
    }
}
