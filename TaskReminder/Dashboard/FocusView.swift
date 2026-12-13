import AppKit
import SwiftUI

/// Dashboard's Focus section: what's next, choices for Today and This Week, and planning.
struct FocusSection: View {
    @ObservedObject var store: FocusStore
    let now: Date
    @ObservedObject private var sync = ReminderSyncEngine.shared
    @ObservedObject private var longTerm = LongTermStore.shared
    @ObservedObject private var plan = DailyPlanManager.shared
    /// Open editors stay below the list, so changing views doesn't lose unsaved edits.
    @State private var openDetails: [String] = []
    @State private var error: String?

    init(store: FocusStore? = nil, now: Date) {
        self.store = store ?? .shared
        self.now = now
    }

    var body: some View {
        let planner = store.planner()
        VStack(alignment: .leading, spacing: 0) {
            FocusNowLine(store: store, planner: planner, error: $error)
            if let draft = store.draft {
                FocusPlanList(store: store, planner: planner, draft: draft)
            } else {
                FocusChoices(store: store, planner: planner, error: $error, onOpen: openTask)
            }
            let details = openDetails.compactMap { id in planner.openTasks.first { $0.id == id } }
            if !details.isEmpty {
                VStack(spacing: Spacing.sm) {
                    ForEach(details) { task in
                        DashboardTaskRow(task: task, initiallyExpanded: true,
                                         onCollapse: { openDetails.removeAll { $0 == task.id } })
                    }
                }
                .padding([.horizontal, .bottom], Spacing.md)
            }
            if error != nil || store.undo != nil { messageBar }
        }
        // Beside the priority map, Focus grows to match its height, but its content never shrinks.
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(WorkspaceSurface())
        .cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dashboard-focus")
        .task(id: store.undo?.id) {
            guard let id = store.undo?.id else { return }
            do { try await Task.sleep(nanoseconds: 15_000_000_000) } catch { return }
            if store.undo?.id == id { store.dismissUndo() }
        }
    }

    private func openTask(_ id: String) {
        if !openDetails.contains(id) { openDetails.append(id) }
    }

    private var messageBar: some View {
        VStack(spacing: 0) {
            WorkspaceDivider()
            HStack(spacing: Spacing.sm) {
                if let error {
                    Text(error).foregroundColor(.primaryRed).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    closeButton { self.error = nil }
                } else if let undo = store.undo {
                    Text(undo.message).foregroundColor(.textSecondary)
                    Button("Undo") { store.undoLast() }
                        .buttonStyle(PillButtonStyle(kind: .quiet))
                        .accessibilityIdentifier("focus-undo")
                    Spacer()
                    closeButton { store.dismissUndo() }
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, Spacing.md).padding(.vertical, Spacing.sm)
        }
    }

    private func closeButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }
            .buttonStyle(PillButtonStyle(kind: .quiet, isSecondary: true)).accessibilityLabel("Dismiss message")
    }
}

enum FocusText {
    static func facts(_ values: [String?]) -> String {
        values.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    static func minutes(_ value: Int) -> String {
        value < 60 ? "\(value) min" : value % 60 == 0 ? "\(value / 60)h" : "\(value / 60)h \(value % 60)m"
    }

    static func progress(_ task: TaskItem) -> String? {
        if !task.steps.isEmpty { return task.stepSummary }
        return task.progress > 0 && task.progress < 1 ? "\(Int(task.progress * 100))%" : nil
    }

    static func due(_ task: TaskItem, _ planner: FocusPlanner) -> String? {
        guard let date = task.dueDate else { return nil }
        let days = planner.calendar.dateComponents([.day], from: planner.calendar.startOfDay(for: date),
                                                   to: planner.today.start).day ?? 0
        if planner.isLate(task) { return days < 1 ? "Late" : days == 1 ? "1 day late" : "\(days) days late" }
        let day = LaterText.day(date, now: planner.now, calendar: planner.calendar)
        let name = days == 0 || days == -1 ? day.lowercased() : day
        return "Due \(name)" + (task.dueDateHasTime ? " \(LaterText.time(date))" : "")
    }

    static func planned(_ task: TaskItem, _ planner: FocusPlanner) -> String? {
        let sessions = planner.openSessions(for: task.id)
        guard let next = sessions.first else { return nil }
        let day = LaterText.day(next.start, now: planner.now, calendar: planner.calendar)
        return "Planned " + (day == "Today" ? "" : day + " ") + LaterText.time(next.start) +
            (sessions.count > 1 ? " +\(sessions.count - 1)" : "")
    }

    static func week(_ period: FocusPeriod, _ planner: FocusPlanner) -> String {
        let end = planner.calendar.date(byAdding: .day, value: 6, to: period.start) ?? period.start
        return (period.start..<end).formatted(.interval.month(.abbreviated).day())
    }
}

// MARK: - Now

private struct FocusNowLine: View {
    @ObservedObject var store: FocusStore
    let planner: FocusPlanner
    @Binding var error: String?
    /// Only this line and the Start buttons update as the timer runs.
    @ObservedObject private var timers = MiniProgressController.shared

    var body: some View {
        let sessions = timers.activeItems.filter { $0.type == .task }
        let choices = store.choices(in: planner.today)
        if !sessions.isEmpty {
            VStack(spacing: 0) { ForEach(sessions, id: \.id, content: timer) }
            WorkspaceDivider()
        } else if store.draft == nil {
            Group {
                if let due = planner.sessionDueNow(), let task = planner.tasks[due.taskID] {
                    line("Planned now · \(LaterText.range(DateInterval(start: due.start, end: due.end)))",
                         planner.startable(task).title) { startButton(task, session: due) }
                } else if let first = planner.firstUnscheduled(in: choices) {
                    let target = planner.startable(first)
                    line("First in Today", target.title, FocusText.facts([
                        target.id == first.id ? planner.parent(of: first.id)?.title : first.title,
                        FocusText.minutes(planner.remainingMinutes(target)),
                        planner.nextSessionToday().map { "Next session \(LaterText.time($0.start))" }
                    ])) { startButton(first, session: nil) }
                } else if let next = planner.nextSessionToday() {
                    line("Now", "Free until \(LaterText.time(next.start))", "Next: \(next.title)") {
                        if choices.isEmpty { planButton }
                    }
                } else if choices.contains(where: planner.isOpen) {
                    line("Now", "Nothing else to start now", "Your remaining tasks are set for later.") { EmptyView() }
                } else if choices.contains(where: { planner.tasks[$0] != nil }) {
                    line("Now", "Everything in Today is done", "You can stop here or add something else.") { EmptyView() }
                } else {
                    line("Now", "Nothing chosen for today") { planButton }
                }
            }
            WorkspaceDivider()
        }
    }

    private func line<Action: View>(_ label: String, _ title: String, _ detail: String = "",
                                    @ViewBuilder action: () -> Action) -> some View {
        HStack(spacing: Spacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).captionStyle()
                Text(title).font(.system(size: 16, weight: .medium)).lineLimit(2)
                if !detail.isEmpty { Text(detail).captionStyle().lineLimit(1) }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: Spacing.sm)
            action()
        }
        .padding(Spacing.md)
    }

    private func timer(_ item: MiniProgressItem) -> some View {
        line(item.isPaused ? "Paused" : "Working on", item.title) {
            HStack(spacing: Spacing.sm) {
                Text(Self.clock(item.elapsedTime)).font(.system(size: 16, design: .monospaced))
                    .accessibilityLabel("Time worked")
                    .accessibilityValue(FocusText.minutes(Int(item.elapsedTime / 60)))
                Button {
                    error = timers.togglePause(id: item.id) ? nil : "The timer couldn't be changed. Try again."
                } label: {
                    Label(item.isPaused ? "Resume" : "Pause", systemImage: item.isPaused ? "play.fill" : "pause.fill")
                }
                .buttonStyle(PillButtonStyle(size: .regular))
            }
        }
    }

    private static func clock(_ time: TimeInterval) -> String {
        let seconds = max(0, Int(time))
        let tail = String(format: "%02d:%02d", seconds / 60 % 60, seconds % 60)
        return seconds < 3600 ? tail : "\(seconds / 3600):\(tail)"
    }

    private func startButton(_ task: TaskItem, session: FocusSession?) -> some View {
        Button { error = FocusActions.start(task, session: session) } label: { Label("Start", systemImage: "play.fill") }
            .buttonStyle(PillButtonStyle(size: .regular))
            .accessibilityLabel("Start \(planner.startable(task).title)")
            .accessibilityIdentifier("focus-start-now")
    }

    private var planButton: some View {
        HStack(spacing: Spacing.sm) {
            if !PlannerRetirement.oldFlowsRetired {
                Button("Plan today") { store.openPlan(.today) }
                    .buttonStyle(PillButtonStyle(size: .regular)).accessibilityIdentifier("focus-plan-today")
            }
            Button("Plan") { PlanWindowController.shared.showWindow() }
                .buttonStyle(PillButtonStyle(kind: .quiet, size: .regular)).accessibilityIdentifier("focus-open-plan")
                .help("Open the Plan window: what must be done by when, spread over the week")
        }
    }
}

@MainActor
enum FocusActions {
    /// Uses the session that's due, so its timer and status stay connected.
    static func start(_ task: TaskItem, session: FocusSession?) -> String? {
        let blockID = session.flatMap { $0.anchorID == nil ? $0.id : nil }
        return TaskScheduler.shared.startTask(task, longTermAnchorID: session?.anchorID, plannedBlockID: blockID)
            ? nil : "The task couldn't be started. Try again."
    }

    static func complete(_ task: TaskItem) -> String? {
        guard let latest = ReminderSyncEngine.shared.task(withID: task.id) else {
            return "This task is no longer available."
        }
        return TaskScheduler.shared.completeTask(latest) ? nil
            : ReminderSyncEngine.shared.lastSyncError ?? "The task couldn't be finished. Try again."
    }
}

// MARK: - Planning

private struct FocusPlanList: View {
    @ObservedObject var store: FocusStore
    let planner: FocusPlanner
    let draft: FocusDraft
    @ObservedObject private var timers = MiniProgressController.shared

    private var items: [FocusDraft.Item] { draft.items.filter { planner.isOpen($0.id) } }
    private var selected: [String] { items.filter(\.isOn).map(\.id) }
    private var title: String {
        switch draft.kind {
        case .today: return "Plan your day"
        case .thisWeek: return "Plan this week"
        case .nextWeek: return "Plan next week"
        }
    }

    var body: some View {
        let more = items.filter(\.isMore)
        let isWeekPlanned = planner.isWeekPlanned(store.state)
        let dueOutside = draft.kind == .today ? planner.dueOutsideWeek(store.state, choosing: items.map(\.id)) : 0
        VStack(alignment: .leading, spacing: Spacing.sm) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 16, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    if draft.kind == .today { FocusTotal(planner: planner, choices: selected) }
                    else { Text(FocusText.week(draft.period, planner)).captionStyle() }
                }
                Spacer()
                Button(draft.kind == .nextWeek ? "Cancel" : draft.todayDraft != nil ? "Back" : "Skip") { store.skipPlan() }
                    .buttonStyle(PillButtonStyle(kind: .quiet, size: .regular, isSecondary: true))
                    .accessibilityIdentifier("focus-skip-plan")
                useButton
            }
            if draft.continuesToToday && !isWeekPlanned { FocusWeekFirstReason() }
            VStack(spacing: 0) {
                ForEach(items.filter { !$0.isMore }, content: choice)
                fixedRows
                if draft.showsMore { ForEach(more, content: choice) }
            }
            if items.isEmpty {
                Text(draft.kind == .today ? "This Week has nothing else to choose for today."
                    : draft.kind == .thisWeek ? "Add what matters this week." : "Add what matters next week.").captionStyle()
            }
            if dueOutside > 0 {
                Text("\(dueOutside) \(dueOutside == 1 ? "task" : "tasks") due by tomorrow \(dueOutside == 1 ? "isn't" : "aren't") in This Week.")
                    .captionStyle().accessibilityIdentifier("focus-due-outside-week")
            }
            HStack(spacing: 2) {
                if draft.kind != .today {
                    FocusAddButton(store: store, planner: planner, period: draft.period)
                } else {
                    if planner.openTasks.contains(where: { planner.isInWeek($0.id, store.state) }) {
                        FocusAddButton(store: store, planner: planner, period: draft.period, onlyThisWeek: true)
                    }
                    Button("Change this week") { store.changeWeek() }
                        .buttonStyle(PillButtonStyle(kind: .quiet))
                        .accessibilityIdentifier("focus-change-week")
                }
                Spacer()
                // A long list can scroll the button at the top out of view.
                if draft.kind != .today, items.count > 12 {
                    Button(useLabel) { store.usePlan() }
                        .buttonStyle(PillButtonStyle(kind: .quiet)).disabled(!store.canUsePlan(planner))
                        .accessibilityIdentifier("focus-use-plan-bottom")
                }
                if !more.isEmpty {
                    Button(draft.showsMore ? "Show less" : "\(more.count) more") { store.toggleMore() }
                        .buttonStyle(PillButtonStyle(kind: .quiet))
                        .accessibilityValue(draft.showsMore ? "Expanded" : "Collapsed")
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, -9)
        }
        .padding(Spacing.md)
    }

    private var useLabel: String {
        draft.kind == .today ? "Use this plan" : draft.continuesToToday ? "Next" : "Save"
    }

    @ViewBuilder private var useButton: some View {
        let button = Button(useLabel) { store.usePlan() }
            .disabled(!store.canUsePlan(planner)).accessibilityIdentifier("focus-use-plan")
        // While a timer runs, its control is the highlighted button.
        if timers.activeItems.contains(where: { $0.type == .task }) {
            button.buttonStyle(PillButtonStyle(kind: .quiet, size: .regular))
        } else {
            button.buttonStyle(PillButtonStyle(size: .regular))
        }
    }

    private func choice(_ item: FocusDraft.Item) -> some View {
        let task = planner.tasks[item.id]
        let due = item.dueTaskID.flatMap { planner.tasks[$0] }.flatMap { FocusText.due($0, planner) }
        let detail = FocusText.facts([
            item.reason == "Already in Today" ? item.reason : due ?? item.reason,
            draft.kind == .today ? task.map { FocusText.minutes(planner.remainingMinutes($0)) } : task.flatMap(FocusText.progress)
        ])
        // A round blue mark means chosen. Finishing a task uses a square checkbox.
        return Button { store.togglePick(item.id) } label: {
            HStack(spacing: Spacing.sm) {
                Image(systemName: item.isOn ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(item.isOn ? .primaryBlue : .textSecondary).frame(width: 18)
                Text(task?.title ?? "").font(.system(size: 13)).foregroundColor(.textPrimary).lineLimit(1)
                Spacer(minLength: Spacing.sm)
                Text(detail).captionStyle().lineLimit(1).layoutPriority(1)
            }
            .frame(minHeight: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(task?.title ?? ""), \(choiceName)")
        .accessibilityValue(FocusText.facts([item.isOn ? "Selected" : "Not selected", detail]))
        .accessibilityAddTraits(item.isOn ? .isSelected : [])
        .accessibilityIdentifier("focus-choice-\(item.id)")
    }

    private var choiceName: String {
        switch draft.kind {
        case .today: return "do today"
        case .thisWeek: return "focus on this week"
        case .nextWeek: return "focus on next week"
        }
    }

    @ViewBuilder private var fixedRows: some View {
        if draft.kind == .today {
            let sessions = planner.sessionsToday().filter { session in
                session.isOpen && session.end > planner.now && planner.isOpen(session.taskID) &&
                    !selected.contains { planner.openSessions(for: $0).contains(session) }
            }
            ForEach(sessions) { session in
                fixedRow("clock", session.title, FocusText.facts([
                    LaterText.time(session.start), FocusText.minutes(Int(session.end.timeIntervalSince(session.start) / 60))
                ]))
            }
        } else {
            let goals = planner.goalIDs(in: draft.period).filter { id in
                planner.isOpen(id) && !items.contains { $0.id == id }
            }
            ForEach(goals, id: \.self) { id in
                fixedRow("target", planner.tasks[id]?.title ?? "", "Long-term goal")
            }
            if store.needsGoalPlanning(draft.period) { FocusGoalPlanningRow(period: draft.period) }
        }
    }

    private func fixedRow(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(spacing: Spacing.sm) {
            Image(systemName: icon).foregroundColor(.textSecondary).frame(width: 18).accessibilityHidden(true)
            Text(title).font(.system(size: 13)).lineLimit(1)
            Spacer(minLength: Spacing.sm)
            Text(detail).captionStyle().lineLimit(1).layoutPriority(1)
        }
        .frame(minHeight: 32)
        .accessibilityElement(children: .combine)
    }
}

/// Shown only when planning today has to start with the week.
private struct FocusWeekFirstReason: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Every task → This week → Today").font(.system(size: 13, weight: .medium))
                .accessibilityLabel("From every task, to this week, to today")
            Text("Plan the week first. Your day comes from your week, and your week comes from the whole picture: every task. That's how small plans add up to progress. Without it, your days can turn into chaos.")
                .font(.system(size: 12)).foregroundColor(.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("focus-week-first")
    }
}

/// Long-term goals are still chosen and scheduled in Calendar.
private struct FocusGoalPlanningRow: View {
    let period: FocusPeriod

    var body: some View {
        HStack(spacing: Spacing.sm) {
            Image(systemName: "target").foregroundColor(.textSecondary).frame(width: 18).accessibilityHidden(true)
            Text("Long-term goals aren't planned").font(.system(size: 13))
            Spacer()
            Button("Plan in Calendar") {
                WeeklyCalendarWindowController.shared.showWindow(on: period.start, view: .week, showTasks: true)
            }
            .buttonStyle(PillButtonStyle(kind: .quiet)).padding(.trailing, -9)
        }
        .frame(minHeight: 32)
    }
}

private struct FocusTotal: View {
    let planner: FocusPlanner
    let choices: [String]

    var body: some View {
        let total = planner.plannedMinutes(for: choices)
        if let usual = planner.history.usualMinutes {
            let isOver = total > usual
            // Orange text is hard to read on a light background, so only the icon uses it.
            HStack(spacing: 5) {
                if isOver {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.primaryOrange)
                        .accessibilityHidden(true)
                }
                Text("\(FocusText.minutes(total)) of your usual \(FocusText.minutes(usual))" + (isOver ? ". Choose what can wait." : ""))
                    .foregroundColor(isOver ? .textPrimary : .textSecondary)
            }
                .font(.system(size: 12))
                .accessibilityElement(children: .combine)
                .help("Based on the days you recorded focus in the past four weeks. It's only a guide.")
                .accessibilityIdentifier("focus-total")
        } else if total > 0 {
            Text("\(FocusText.minutes(total)) for today").captionStyle().accessibilityIdentifier("focus-total")
        }
    }
}

// MARK: - Today and This Week

private struct FocusChoices: View {
    @ObservedObject var store: FocusStore
    let planner: FocusPlanner
    @Binding var error: String?
    let onOpen: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            HStack {
                Text("Focus priorities").font(.system(size: 16, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                FocusPeriodSwitch(showsToday: $store.showsToday)
            }
            HStack(spacing: 2) {
                Text(store.showsToday ? planner.now.formatted(.dateTime.weekday(.wide).month(.wide).day())
                    : FocusText.week(planner.thisWeek, planner)).captionStyle()
                Spacer(minLength: Spacing.md)
                FocusAddButton(store: store, planner: planner, period: store.showsToday ? planner.today : planner.thisWeek)
                if !store.showsToday && !PlannerRetirement.oldFlowsRetired {
                    Button("Plan next week") { store.openPlan(.nextWeek) }
                        .buttonStyle(PillButtonStyle(kind: .quiet))
                        .accessibilityIdentifier("focus-plan-next-week")
                }
            }
            .font(.system(size: 12))
            // Quiet pills show their shape only on hover, so their text lines up with the edge above.
            .padding(.trailing, -9)
            if store.showsToday { today } else { week }
        }
        .padding(Spacing.md)
    }

    @ViewBuilder private var today: some View {
        let ids = store.choices(in: planner.today)
        let tasks = ids.compactMap { planner.tasks[$0] }
        let sessions = planner.sessionsToday().filter { session in
            planner.tasks[session.taskID] != nil && !ids.contains { $0 == session.taskID || planner.parent(of: session.taskID)?.id == $0 }
        }
        VStack(spacing: 0) {
            ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                FocusRow(store: store, planner: planner, task: task, period: planner.today,
                         canMoveUp: index > 0, error: $error, onOpen: onOpen)
            }
            ForEach(sessions) { session in
                HStack(spacing: Spacing.sm) {
                    Image(systemName: "clock").foregroundColor(.textSecondary).frame(width: 18).accessibilityHidden(true)
                    Text(session.title).font(.system(size: 13)).lineLimit(1)
                    Spacer(minLength: Spacing.sm)
                    Text(FocusText.facts([LaterText.time(session.start), status(of: session),
                                          FocusText.minutes(Int(session.end.timeIntervalSince(session.start) / 60))]))
                        .captionStyle()
                }
                .frame(minHeight: 34)
                .accessibilityElement(children: .combine)
            }
        }
        if tasks.isEmpty && sessions.isEmpty { Text("Choose what to work on today.").captionStyle() }
        review(planner.today, kind: .today)
        FocusTotal(planner: planner, choices: ids)
    }

    private func status(of session: FocusSession) -> String? {
        switch session.status {
        case .live: return nil
        case .started: return "Started"
        case .done: return "Done"
        case .unfinished: return "Unfinished"
        }
    }

    @ViewBuilder private var week: some View {
        let chosen = store.choices(in: planner.thisWeek)
        let goals = planner.goalIDs(in: planner.thisWeek).filter { !chosen.contains($0) }
        let tasks = (chosen + goals).compactMap { planner.tasks[$0] }
        VStack(spacing: 0) {
            ForEach(tasks) { task in
                FocusRow(store: store, planner: planner, task: task, period: planner.thisWeek,
                         isGoal: goals.contains(task.id), error: $error, onOpen: onOpen)
            }
            if store.needsGoalPlanning(planner.thisWeek) { FocusGoalPlanningRow(period: planner.thisWeek) }
        }
        if tasks.isEmpty { Text("Choose what to move forward this week.").captionStyle() }
        review(planner.thisWeek, kind: .thisWeek)
    }

    // Outside planning, unfinished work takes one quiet line.
    @ViewBuilder private func review(_ period: FocusPeriod, kind: FocusDraft.Kind) -> some View {
        let count = planner.carryover(to: period, state: store.state).count
        if count > 0 && !PlannerRetirement.oldFlowsRetired {
            HStack {
                Text("\(count) unfinished \(count == 1 ? "task" : "tasks") from \(kind == .today ? "earlier" : "past weeks")")
                    .captionStyle()
                Spacer()
                Button("Review") { store.openPlan(kind) }
                    .buttonStyle(PillButtonStyle(kind: .quiet))
                    .accessibilityIdentifier("focus-review")
            }
            .padding(.trailing, -9)
        }
    }
}

/// Today and This Week as two pills in one track, matching the card's other buttons.
private struct FocusPeriodSwitch: View {
    @Binding var showsToday: Bool

    var body: some View {
        HStack(spacing: 2) {
            option("Today", isToday: true)
            option("This Week", isToday: false)
        }
        .padding(2)
        .background(Color.primary.opacity(0.05), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Focus period")
        .accessibilityIdentifier("focus-period")
    }

    private func option(_ title: String, isToday: Bool) -> some View {
        let isSelected = showsToday == isToday
        return Button(title) { showsToday = isToday }
            .buttonStyle(PillButtonStyle(kind: isSelected ? .tinted : .quiet, isSecondary: !isSelected))
            .accessibilityLabel("Show \(title)")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityIdentifier("focus-period-\(isToday ? "today" : "week")")
    }
}

private struct FocusRow: View {
    private enum Control: Hashable { case title, schedule, top, remove, add, start }

    @ObservedObject var store: FocusStore
    let planner: FocusPlanner
    let task: TaskItem
    let period: FocusPeriod
    var canMoveUp = false
    var isGoal = false
    @Binding var error: String?
    let onOpen: (String) -> Void
    @ObservedObject private var timers = MiniProgressController.shared
    @State private var isHovered = false
    @State private var showsSchedule = false
    @FocusState private var focused: Control?

    private var target: TaskItem { planner.startable(task) }
    private var isToday: Bool { period.kind == .day }
    private var showsActions: Bool { !task.isCompleted && (isHovered || showsSchedule || focused != nil) }
    private var canReopen: Bool { task.isCompleted && planner.parent(of: task.id) != nil }
    private var dueSession: FocusSession? {
        planner.sessionDueNow().flatMap { planner.openSessions(for: task.id).contains($0) ? $0 : nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Spacing.sm) {
                Button(action: finishOrReopen) {
                    Image(systemName: task.isCompleted ? "checkmark.square.fill" : "square")
                        .foregroundColor(task.isCompleted ? .primaryGreen : .textSecondary).frame(width: 18, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(task.isCompleted && !canReopen)
                .accessibilityLabel(task.isCompleted ? (canReopen ? "Reopen \(task.title)" : "\(task.title), done")
                    : "Finish \(task.title)")
                .accessibilityIdentifier("focus-finish-\(task.id)")
                Button { onOpen(task.id) } label: {
                    Text(task.title).font(.system(size: 13)).lineLimit(1)
                        .strikethrough(task.isCompleted)
                        .foregroundColor(task.isCompleted ? .textSecondary : .textPrimary)
                        .frame(minHeight: 34).contentShape(Rectangle())
                }
                .buttonStyle(.plain).focused($focused, equals: .title).disabled(task.isCompleted)
                .help("Show task details").accessibilityHint("Shows task details")
                .accessibilityActions { namedActions }
                Spacer(minLength: Spacing.sm)
                ZStack(alignment: .trailing) {
                    Text(detail).captionStyle().lineLimit(1).opacity(showsActions ? 0 : 1)
                        .accessibilityHidden(showsActions)
                    if !task.isCompleted { actions.opacity(showsActions ? 1 : 0).allowsHitTesting(showsActions) }
                }
                .layoutPriority(1)
                if !task.isCompleted {
                    if isToday { start }
                    else if planner.startable(task).id == task.id { addToToday }
                } else {
                    removeButton
                }
            }
            if !isToday, !task.isCompleted, target.id != task.id {
                HStack(spacing: Spacing.sm) {
                    Text("Next step").captionStyle()
                    Text(target.title).font(.system(size: 12)).lineLimit(1)
                    Text(FocusText.minutes(planner.remainingMinutes(target))).captionStyle()
                    Spacer(minLength: Spacing.sm)
                    addToToday
                }
                .padding(.leading, 26).frame(minHeight: 28)
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .contextMenu { if !task.isCompleted { namedActions } else { removeMenuItem } }
        .onDrag { NSItemProvider(object: (CalendarTaskDragPayload.plan + target.id) as NSString) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("focus-row-\(task.id)")
    }

    private var detail: String {
        if task.isCompleted { return "Done" }
        let planned = FocusText.planned(task, planner)
        if isToday {
            let reason = planned ?? (planner.isDueSoon(task) ? FocusText.due(task, planner) : nil)
                ?? planner.parent(of: task.id)?.title ?? (target.id == task.id ? nil : "Next: \(target.title)")
            return FocusText.facts([reason, FocusText.progress(task), FocusText.minutes(planner.remainingMinutes(task))])
        }
        return FocusText.facts([planner.parent(of: task.id)?.title, FocusText.due(task, planner),
                                FocusText.progress(task), isGoal ? "Long-term goal" : nil, planned])
    }

    private func finishOrReopen() {
        if task.isCompleted {
            error = ReminderSyncEngine.shared.reopenStep(task.id) ? nil
                : ReminderSyncEngine.shared.lastSyncError ?? "The step couldn't be reopened. Try again."
        } else { error = FocusActions.complete(task) }
    }

    private var actions: some View {
        HStack(spacing: 4) {
            Button { showsSchedule = true } label: { Label("Schedule", systemImage: "calendar") }
                .focused($focused, equals: .schedule)
                .accessibilityLabel("Schedule \(target.title)")
                .accessibilityIdentifier("focus-schedule-\(task.id)")
                .popover(isPresented: $showsSchedule, arrowEdge: .bottom) {
                    FocusScheduleView(taskID: target.id) { showsSchedule = false }
                }
            if canMoveUp {
                Button { store.moveToTop(task.id) } label: { Image(systemName: "arrow.up").font(.system(size: 10, weight: .semibold)) }
                    .focused($focused, equals: .top).help("Move to top")
                    .accessibilityLabel("Move \(task.title) to the top")
            }
            if !isGoal { removeButton }
        }
        .buttonStyle(PillButtonStyle(kind: .quiet))
    }

    private var removeButton: some View {
        Button { store.remove(task.id, from: period) } label: {
            Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
        }
            .buttonStyle(PillButtonStyle(kind: .quiet, isSecondary: true)).disabled(isGoal).opacity(isGoal ? 0 : 1)
            .focused($focused, equals: .remove).help("Remove from \(store.name(of: period))")
            .accessibilityLabel("Remove \(task.title) from \(store.name(of: period))")
            .accessibilityIdentifier("focus-remove-\(task.id)")
    }

    @ViewBuilder private var namedActions: some View {
        if !task.isCompleted {
            Button("Schedule…") { showsSchedule = true }
            if canMoveUp { Button("Move to top") { store.moveToTop(task.id) } }
        }
        removeMenuItem
    }

    @ViewBuilder private var removeMenuItem: some View {
        if !isGoal { Button("Remove from \(store.name(of: period))") { store.remove(task.id, from: period) } }
    }

    @ViewBuilder private var addToToday: some View {
        if store.contains(target.id, in: planner.today) {
            Text("In Today").captionStyle()
        } else {
            Button { store.add(target.id, to: planner.today) } label: { Label("Add to Today", systemImage: "plus") }
                .buttonStyle(PillButtonStyle())
                .focused($focused, equals: .add)
                .accessibilityLabel("Add \(target.title) to Today")
                .accessibilityIdentifier("focus-add-today-\(target.id)")
        }
    }

    @ViewBuilder private var start: some View {
        if timers.hasMiniWindow(for: task.id) || timers.hasMiniWindow(for: target.id) {
            Label("In session", systemImage: "timer").font(.system(size: 12, weight: .medium))
                .foregroundColor(.primaryBlue).padding(.horizontal, 9).frame(minHeight: 24)
        } else {
            Button { error = FocusActions.start(task, session: dueSession) } label: {
                Label("Start", systemImage: "play.fill")
            }
            .buttonStyle(PillButtonStyle())
            .focused($focused, equals: .start)
            .accessibilityLabel("Start \(target.title)")
            .accessibilityIdentifier("focus-start-\(task.id)")
        }
    }
}

// MARK: - Scheduling

/// Uses Later's free times and calendar check to add a session. It never moves another session.
private struct FocusScheduleView: View {
    let taskID: String
    let onDone: () -> Void
    private let coordinator = SmartLaterCoordinator.shared
    @StateObject private var model = SmartLaterModel()
    @State private var error: String?
    @State private var now = Date()

    var body: some View {
        Group {
            if let task = ReminderSyncEngine.shared.task(withID: taskID) {
                let group = ReminderSyncEngine.shared.groupTask(for: task)
                let request = coordinator.request(for: task, parent: group.id == task.id ? nil : group, moving: nil)
                if case .loading = model.calendarState {
                    HStack { ProgressView().controlSize(.small); Text("Checking your calendar…") }
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(task.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                        let suggestions = model.suggestions(for: request, coordinator)
                        LaterOptionsView(request: request, slots: suggestions.slots, slotsTitle: "Free times",
                                         review: { coordinator.review($0, for: request, events: model.events) },
                                         now: now) { slot, isSuggested in schedule(slot, request, isSuggested) }
                        if case .failed = model.calendarState {
                            message("Your calendar couldn't be checked. You can still choose a time.")
                        } else if suggestions.slots.isEmpty {
                            message("No free time was found. You can still choose a time.")
                        }
                        if let error { message(error).foregroundColor(.primaryRed) }
                    }
                    .disabled(model.isConfirming)
                }
            } else {
                Text("This task is no longer available.")
            }
        }
        .font(.system(size: 13)).padding(14).frame(width: 340)
        .task {
            now = Date()
            await model.refresh(coordinator)
        }
    }

    private func message(_ text: String) -> Text { Text(text).font(.system(size: 12)) }

    private func schedule(_ slot: DateInterval, _ request: LaterRequest, _ isSuggested: Bool) {
        let fromKeyboard = NSApp.currentEvent?.type == .keyDown
        func save() -> String? {
            switch coordinator.schedule(slot, for: request, edits: []) {
            case .failure(let failure): return failure.message
            case .success(let change):
                onDone()
                TaskScheduler.shared.evaluateNow()
                LaterConfirmationController.shared.show(change, coordinator: coordinator, takesFocus: fromKeyboard) {
                    TaskScheduler.shared.evaluateNow()
                }
                return nil
            }
        }
        guard isSuggested else { error = save(); return }
        Task { @MainActor in error = await model.confirm(slot, for: request, coordinator, save: save) }
    }
}

// MARK: - Adding tasks

private struct FocusAddButton: View {
    @ObservedObject var store: FocusStore
    let planner: FocusPlanner
    let period: FocusPeriod
    var onlyThisWeek = false
    @State private var isShown = false

    var body: some View {
        Button { isShown = true } label: {
            Label(onlyThisWeek ? "Add from This Week" : "Add task", systemImage: "plus")
        }
            .buttonStyle(PillButtonStyle(kind: .quiet))
            .accessibilityLabel("Add task \(onlyThisWeek ? "from This Week " : "")to \(store.name(of: period))")
            .accessibilityIdentifier("focus-add-task")
            .popover(isPresented: $isShown, arrowEdge: .bottom) {
                FocusTaskPicker(store: store, planner: planner, period: period, onlyThisWeek: onlyThisWeek)
            }
    }
}

/// Stays open so several tasks can be added. Choosing a task again removes it.
struct FocusTaskPicker: View {
    @ObservedObject var store: FocusStore
    let planner: FocusPlanner
    let period: FocusPeriod
    /// Today's plan offers only This Week's tasks and their steps.
    var onlyThisWeek = false
    @State private var search = ""
    @FocusState private var isSearching: Bool

    static func matches(_ search: String, in planner: FocusPlanner) -> [TaskItem] {
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return planner.openTasks }
        return planner.openTasks.filter {
            $0.title.localizedCaseInsensitiveContains(text) ||
                planner.parent(of: $0.id)?.title.localizedCaseInsensitiveContains(text) == true
        }
    }

    var body: some View {
        let tasks = Self.matches(search, in: planner).filter {
            !onlyThisWeek || planner.isInWeek($0.id, store.state)
        }
        VStack(alignment: .leading, spacing: Spacing.sm) {
            TextField("Find a task or step", text: $search)
                .textFieldStyle(.roundedBorder).focused($isSearching)
                .onSubmit {
                    let hasSearch = !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    if hasSearch, let first = tasks.first(where: { !store.contains($0.id, in: period) }) {
                        store.add(first.id, to: period)
                    }
                }
                .accessibilityIdentifier("focus-task-search")
            if tasks.isEmpty {
                Text("No matching tasks.").captionStyle()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) { ForEach(tasks, content: row) }
                }
                .frame(height: min(320, CGFloat(tasks.count) * 40))
            }
        }
        .padding(Spacing.md).frame(width: 360)
        .onAppear { isSearching = true }
    }

    private func row(_ task: TaskItem) -> some View {
        let isChosen = store.contains(task.id, in: period)
        let parent = planner.parent(of: task.id)
        return Button { store.toggle(task.id, in: period) } label: {
            HStack(spacing: Spacing.sm) {
                Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(isChosen ? .primaryBlue : .textSecondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(task.title).font(.system(size: 13)).lineLimit(1)
                    let detail = FocusText.facts([parent?.title, FocusText.due(task, planner)])
                    if !detail.isEmpty { Text(detail).captionStyle().lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, parent == nil ? 0 : 16)
            .frame(height: 40).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isChosen ? "In \(store.name(of: period))" : "Not chosen")
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .accessibilityIdentifier("focus-pick-\(task.id)")
    }
}

/// Adds any task or step to Focus from the task lists and Upcoming Deadlines.
struct FocusMenu: View {
    let taskID: String
    let title: String
    @ObservedObject private var store = FocusStore.shared

    var body: some View {
        Menu {
            ForEach([store.period(.day), store.period(.day, offset: 1),
                     store.period(.week), store.period(.week, offset: 1)], id: \.id) { period in
                Toggle(store.name(of: period), isOn: Binding(
                    get: { store.contains(taskID, in: period) },
                    set: { $0 ? store.add(taskID, to: period) : store.remove(taskID, from: period) }))
            }
        } label: {
            Image(systemName: "scope").frame(width: 24, height: 24)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Add to Focus").accessibilityLabel("Add \(title) to Focus")
        .accessibilityIdentifier("focus-menu-\(taskID)")
    }
}
