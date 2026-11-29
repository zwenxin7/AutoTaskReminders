import SwiftUI
import AppKit

@MainActor
final class EdgeDeadlinePresentation: ObservableObject {
    enum Tab: String, CaseIterable { case deadlines = "Deadlines", calendar = "Calendar" }
    @Published var now = Date()
    @Published var presentationID = UUID()
    @Published var isPresented = false
    @Published var actionError: String?
    @Published var tab: Tab = .deadlines
    @Published var calendarDay = Calendar.autoupdatingCurrent.startOfDay(for: Date())
    var calendarPosition: CGFloat = {
        let calendar = Calendar.autoupdatingCurrent
        let day = calendar.startOfDay(for: Date())
        let morning = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: day)!
        return CGFloat(morning.timeIntervalSince(day) / 3600) * 56
    }()

    func refreshClock(_ date: Date = Date()) {
        let calendar = Calendar.autoupdatingCurrent
        let followsToday = calendar.isDate(calendarDay, inSameDayAs: now)
        now = date
        calendarDay = calendar.startOfDay(for: followsToday ? date : calendarDay)
    }

    func moveCalendarDay(_ direction: Int) {
        if let day = Calendar.autoupdatingCurrent.date(byAdding: .day, value: direction, to: calendarDay) {
            calendarDay = Calendar.autoupdatingCurrent.startOfDay(for: day)
        }
    }
}

@MainActor
struct EdgeDeadlinesView: View {
    @ObservedObject var presentation: EdgeDeadlinePresentation
    @ObservedObject private var sync = ReminderSyncEngine.shared
    @ObservedObject private var health = AppHealthState.shared
    @ObservedObject private var themes = ListThemeStore.shared
    @ObservedObject private var plans = DailyPlanManager.shared
    @ObservedObject private var longTerm = LongTermStore.shared
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    let onStart: (String) -> Void
    let onStartCalendar: (EdgeCalendarEntry) -> Void
    let onClose: () -> Void

    private var calendar: Calendar { .autoupdatingCurrent }
    private var days: [EdgeDeadlineDay] {
        EdgeDeadlineRules.days(tasks: sync.planningTasks, completed: sync.recentlyCompletedTasks,
                               now: presentation.now, calendar: calendar)
    }
    private var unavailable: String? {
        if !health.canUseLocalData { return health.storage.message ?? "Loading local tasks…" }
        if !health.hasReminderSnapshot { return health.reminders.message ?? "Loading reminders…" }
        return nil
    }
    private var error: String? {
        presentation.actionError ?? health.reminders.message ?? health.storage.message ?? sync.lastSyncError
    }

    var body: some View {
        let snapshot = days
        return VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 15) {
                        ForEach(EdgeDeadlinePresentation.Tab.allCases, id: \.self) { tab in
                            Button { presentation.tab = tab } label: {
                                Text(tab.rawValue).font(.system(size: 16, weight: presentation.tab == tab ? .semibold : .regular))
                                    .tracking(-0.4).foregroundColor(presentation.tab == tab ? .primary : .secondary)
                                    .padding(.vertical, 3)
                                    .overlay(alignment: .bottom) {
                                        if presentation.tab == tab { Capsule().fill(Color.primaryBlue.opacity(0.75)).frame(height: 2) }
                                    }
                            }.buttonStyle(.plain).accessibilityLabel(tab.rawValue)
                                .accessibilityValue(presentation.tab == tab ? "Selected" : "")
                                .accessibilityAddTraits(presentation.tab == tab ? .isSelected : [])
                                .accessibilityIdentifier("edge-tab-\(tab.rawValue.lowercased())")
                        }
                    }
                    if presentation.tab == .deadlines, let first = snapshot.first, let last = snapshot.last {
                        Text("\(first.date.formatted(.dateTime.month(.abbreviated).day())) – \(last.date.formatted(.dateTime.month(.abbreviated).day()))")
                            .font(.system(size: 10)).foregroundColor(.secondary)
                    }
                }
                Spacer(minLength: 4)
                Button(action: onClose) { Image(systemName: "chevron.left").frame(width: 26, height: 26) }
                    .buttonStyle(.plain).foregroundColor(.secondary)
                    .help("Close panel · Escape").accessibilityLabel("Close panel")
            }
            .padding(.horizontal, 13).frame(height: presentation.tab == .deadlines ? 58 : 45)
            Divider()
            if presentation.tab == .calendar {
                EdgeCalendarWorkspace(presentation: presentation, onStart: onStartCalendar, onClose: onClose)
            } else if let unavailable {
                Text(unavailable).font(.system(size: 12)).foregroundColor(.secondary)
                    .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                EdgeDeadlineDaysView(
                    days: snapshot, presentation: presentation, colors: themes.colors,
                    sessions: EdgeDeadlineRules.nextSessions(
                        blocks: plans.plannedCalendarBlocks, anchors: longTerm.anchors, now: presentation.now),
                    onStart: onStart
                )
                .id(presentation.presentationID)
            }
            if presentation.tab == .calendar, let unavailable {
                Text(unavailable).font(.system(size: 10)).foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            } else if unavailable == nil, let error {
                Text(error).font(.system(size: 10)).foregroundColor(.primaryRed)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    .accessibilityIdentifier("edge-deadline-error")
            }
            if presentation.tab == .deadlines {
                Divider()
                HStack(spacing: 6) {
                    if unavailable == nil { Text(unfinishedSummary(snapshot)) }
                    Spacer()
                    if sync.isSyncing {
                        ProgressView().controlSize(.mini)
                        Text("Syncing…")
                    } else if unavailable == nil, let first = snapshot.first {
                        Text("\(snapshot.reduce(0) { $0 + $1.completed.count }) done since \(first.date.formatted(.dateTime.weekday(.abbreviated)))")
                    }
                }
                .font(.system(size: 9)).foregroundColor(.secondary)
                .padding(.horizontal, 12).frame(height: 28)
            }
        }
        .background {
            if reduceTransparency { Color(nsColor: .windowBackgroundColor) }
            else { Rectangle().fill(.ultraThinMaterial) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        .overlay {
            RoundedRectangle(cornerRadius: 11.5)
                .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.07 : 0.55), lineWidth: 0.5)
                .padding(0.5).allowsHitTesting(false)
        }
        .onExitCommand(perform: onClose)
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { date in
            if presentation.isPresented { presentation.refreshClock(date) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edge-deadlines")
    }

    private func unfinishedSummary(_ days: [EdgeDeadlineDay]) -> String {
        let tasks = days.flatMap(\.tasks)
        let late = tasks.filter { EdgeDeadlineRules.daysLate($0, now: presentation.now, calendar: calendar) != nil }.count
        return (late > 0 ? "\(late) late · " : "") + "\(tasks.count - late) due"
    }
}

/// The shared day list. It opens with Today centered, or at Today's top if Today doesn't fit.
@MainActor
struct EdgeDeadlineDaysView: View {
    let days: [EdgeDeadlineDay]
    @ObservedObject var presentation: EdgeDeadlinePresentation
    let colors: [String: String]
    var sessions: [String: Date] = [:]
    let onStart: (String) -> Void

    private var today: EdgeDeadlineDay? {
        days.first { Calendar.autoupdatingCurrent.isDate($0.date, inSameDayAs: presentation.now) }
    }

    var body: some View {
        GeometryReader { geometry in
            let overview = EdgeDeadlineLayout.overview(
                viewportHeight: geometry.size.height,
                unfinishedToday: today?.tasks.count ?? 0, finishedToday: today?.completed.count ?? 0)
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        ForEach(days) { day in
                            let isToday = day.id == today?.id
                            EdgeDeadlineDayView(
                                day: day, presentation: presentation,
                                collapsedHeight: isToday ? overview.todayHeight : overview.dayHeight,
                                collapsedRows: isToday ? overview.todayRows : EdgeDeadlineRules.collapsedTaskLimit,
                                colors: colors, sessions: sessions, onStart: onStart
                            )
                            .id(day.id)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .accessibilityIdentifier("edge-deadline-days")
                .onAppear {
                    // Wait until the days have their final heights.
                    DispatchQueue.main.async {
                        guard let today else { return }
                        proxy.scrollTo(today.id, anchor: overview.todayHeight > geometry.size.height ? .top : .center)
                    }
                }
            }
        }
    }
}

@MainActor
struct EdgeDeadlineDayView: View {
    let day: EdgeDeadlineDay
    @ObservedObject var presentation: EdgeDeadlinePresentation
    let collapsedHeight: CGFloat
    let collapsedRows: Int
    let colors: [String: String]
    var sessions: [String: Date] = [:]
    let onStart: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    @State private var hovered = false
    @State private var openWork: DispatchWorkItem?
    @State private var closeWork: DispatchWorkItem?

    private var isToday: Bool {
        Calendar.autoupdatingCurrent.isDate(day.date, inSameDayAs: presentation.now)
    }
    private var isPast: Bool { !isToday && day.date < presentation.now }
    private var canExpand: Bool { day.rowCount > collapsedRows }
    private var height: CGFloat {
        expanded ? max(collapsedHeight, EdgeDeadlineLayout.height(rows: day.rowCount)) : collapsedHeight
    }
    /// Unfinished tasks come first, so finished tasks are hidden first when space runs out.
    private var visible: [TaskItem] {
        let rows = day.tasks + day.completed
        return expanded ? rows : Array(rows.prefix(collapsedRows))
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            dateCell.frame(width: EdgeDeadlineLayout.dateWidth, height: height, alignment: .top)
                .background(isToday ? Color.primaryBlue.opacity(0.055) : Color.primary.opacity(0.012))
            Rectangle().fill(Color.primary.opacity(0.09)).frame(width: 0.5)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(visible, id: \.edgeRowID) { task in
                    let color = Color(hex: colors[task.reminderListIdentifier ?? ""] ?? "#5B8DEF")
                    if task.isCompleted {
                        EdgeCompletedTaskRow(task: task, color: color).transition(.opacity)
                    } else {
                        EdgeDeadlineTaskRow(
                            task: task, color: color, now: presentation.now,
                            session: EdgeDeadlineRules.nextSession(for: task, in: sessions),
                            onStart: { onStart(task.id) }
                        )
                        .transition(.opacity)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(height: height, alignment: .top)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.09)).frame(height: 0.5) }
        .clipped()
        .contentShape(Rectangle())
        .onHover(perform: hoverChanged)
        .onDisappear(perform: cancelHover)
        .onChange(of: presentation.isPresented) { shown in
            if !shown { cancelHover(); expanded = false; hovered = false }
        }
        .onChange(of: canExpand) { available in
            if !available { cancelHover(); setExpanded(false) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(day.date.formatted(date: .complete, time: .omitted)), \(summary)")
        .accessibilityIdentifier("edge-deadline-day-\(day.date.timeIntervalSince1970)")
    }

    private var summary: String {
        let finished = day.completed.isEmpty ? "no finished tasks" : "\(day.completed.count) finished"
        if isPast { return finished }
        let unfinished = day.tasks.isEmpty ? "no unfinished tasks" : "\(day.tasks.count) unfinished"
        return isToday ? "\(unfinished), \(finished)" : unfinished
    }

    @ViewBuilder private var dateCell: some View {
        if canExpand {
            Button { cancelHover(); setExpanded(!expanded) } label: { dateLabel }
                .buttonStyle(.plain)
                .accessibilityLabel("\(day.date.formatted(date: .complete, time: .omitted)), \(summary)")
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                .accessibilityHint("Press to show or hide all tasks for this date")
                .onMoveCommand { direction in
                    if direction == .right { cancelHover(); setExpanded(true) }
                    if direction == .left { cancelHover(); setExpanded(false) }
                }
        } else { dateLabel }
    }

    private var dateLabel: some View {
        VStack(spacing: 4) {
            Text(day.date.formatted(.dateTime.weekday(.abbreviated))).font(.system(size: 8.5, weight: .medium)).tracking(0.25)
                .foregroundColor(isToday ? .primaryBlue : .secondary)
            Text(day.date.formatted(.dateTime.day())).font(.system(size: 21, weight: .light))
                .foregroundColor(isToday ? .primaryBlue : isPast ? .secondary : .primary)
            if isToday || Calendar.autoupdatingCurrent.component(.day, from: day.date) == 1 {
                Text(day.date.formatted(.dateTime.month(.abbreviated)))
                    .font(.system(size: 8)).foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity).padding(.top, 9)
    }

    private func setExpanded(_ value: Bool) {
        withAnimation(reduceMotion ? nil : .timingCurve(0.22, 1, 0.36, 1, duration: value ? EdgeDeadlineLayout.animationDuration : EdgeDeadlineLayout.collapseDuration)) {
            expanded = value && canExpand
        }
    }

    private func hoverChanged(_ value: Bool) {
        hovered = value
        cancelHover()
        guard canExpand else { return }
        let work = DispatchWorkItem {
            guard presentation.isPresented else { return }
            setExpanded(hovered)
        }
        if value {
            guard !expanded else { return }
            openWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + EdgeDeadlineLayout.hoverDelay, execute: work)
        } else if expanded {
            closeWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + EdgeDeadlineLayout.leaveDelay, execute: work)
        }
    }

    private func cancelHover() {
        openWork?.cancel(); openWork = nil
        closeWork?.cancel(); closeWork = nil
    }
}

private struct EdgeDeadlineTaskRow: View {
    let task: TaskItem
    let color: Color
    let now: Date
    let session: Date?
    let onStart: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 5) {
            Text(task.title.isEmpty ? "Untitled task" : task.title)
                .font(.system(size: 11.5, weight: .regular)).tracking(-0.1).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading).help(task.title)
            if let days = EdgeDeadlineRules.daysLate(task, now: now) {
                (Text("\(days)d late").foregroundColor(.primaryRed) +
                    Text(session.map { " · \(EdgeDeadlineRules.sessionLabel($0, now: now))" } ?? "").foregroundColor(.secondary))
                    .font(.system(size: 9)).monospacedDigit()
                    .fixedSize()
                    .help(lateDetail(days))
                    .accessibilityLabel(lateDetail(days))
            } else if task.dueDateHasTime, let date = task.dueDate {
                Text(date.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 9)).monospacedDigit()
                    .foregroundColor(date < now ? .primaryRed : .secondary)
                    .fixedSize()
                    .frame(width: EdgeDeadlineLayout.timeColumnWidth, alignment: .trailing)
            }
            Button(action: onStart) {
                Image(systemName: "play").font(.system(size: 10, weight: .medium)).frame(width: 24, height: 24)
            }
            .buttonStyle(.plain).foregroundColor(hovered ? .primaryBlue : .secondary)
            .help("Start in the existing focus window")
            .accessibilityLabel("Start \(task.title)")
            .accessibilityIdentifier("edge-deadline-start-\(task.id)")
        }
        .padding(.leading, 8).padding(.trailing, 3)
        .frame(height: EdgeDeadlineLayout.rowHeight)
        .background {
            GeometryReader { geometry in
                Rectangle().fill(color.opacity(colorScheme == .dark ? 0.24 : 0.16))
                    .frame(width: geometry.size.width * EdgeDeadlineRules.progress(task.progress))
            }
            .allowsHitTesting(false).accessibilityHidden(true)
        }
        .background(hovered ? Color.primaryBlue.opacity(0.025) : .clear)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 0.5) }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
        .accessibilityElement(children: .contain)
        .accessibilityValue("Progress \(Int(EdgeDeadlineRules.progress(task.progress) * 100)) percent")
    }

    private func lateDetail(_ days: Int) -> String {
        let late = "\(days) day\(days == 1 ? "" : "s") late"
        guard let session else { return "\(late), no planned time" }
        return "\(late), planned for \(session.formatted(date: .abbreviated, time: .shortened))"
    }
}

/// A checkmark replaces Start. Finished tasks are read-only.
private struct EdgeCompletedTaskRow: View {
    let task: TaskItem
    let color: Color

    private var title: String { task.title.isEmpty ? "Untitled task" : task.title }
    private var detail: String {
        guard let date = task.completedAt else { return "Finished" }
        return "Finished \(date.formatted(date: .omitted, time: .shortened))"
    }

    var body: some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.system(size: 11.5, weight: .regular)).tracking(-0.1).lineLimit(1).truncationMode(.tail)
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "checkmark").font(.system(size: 10, weight: .medium))
                .foregroundColor(color).frame(width: 24, height: 24)
        }
        .padding(.leading, 8).padding(.trailing, 3)
        .frame(height: EdgeDeadlineLayout.rowHeight)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 0.5) }
        .contentShape(Rectangle())
        .help("\(title)\n\(detail)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(detail)
        .accessibilityIdentifier("edge-deadline-finished-\(task.id)")
    }
}

struct EdgeDeadlineHandleView: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            VStack(spacing: 10) {
                Image(systemName: "calendar")
                    .font(.system(size: 11, weight: .medium))
                Capsule().frame(width: 2.5, height: 22)
                    .opacity(hovered ? 1 : 0.65)
            }
            .foregroundColor(.primaryBlue)
            .frame(width: 20, height: 68)
            .background {
                if reduceTransparency {
                    Color(nsColor: .windowBackgroundColor)
                } else {
                    Rectangle().fill(.thinMaterial)
                }
            }
            .overlay(Color.primaryBlue.opacity(hovered ? 0.10 : 0.035).allowsHitTesting(false))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.22), lineWidth: 0.5))
            .frame(width: 22, height: 88, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovered)
        .accessibilityLabel("Open deadlines and finished tasks")
        .help("Deadlines · Hover to open")
    }
}
