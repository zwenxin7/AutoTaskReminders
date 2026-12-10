import Combine
import Foundation

/// Saves the tasks chosen for each day and week, separately from deadlines and Calendar sessions.
@MainActor
final class FocusStore: ObservableObject {
    static let shared = FocusStore()

    struct Undo: Identifiable {
        let id = UUID()
        let message: String
        fileprivate let state: FocusSelections
        /// Reopens a plan that was just used.
        fileprivate let draft: FocusDraft?
    }

    @Published private(set) var state: FocusSelections
    @Published private(set) var draft: FocusDraft?
    @Published private(set) var undo: Undo?
    @Published private(set) var history = FocusHistory()
    @Published var showsToday = false

    private static let key = "focus.state.v1"
    private let defaults: UserDefaults
    private let nowProvider: () -> Date
    private let calendar: Calendar
    private let makePlanner: (@MainActor (FocusHistory) -> FocusPlanner)?
    private let isReady: @MainActor () -> Bool
    private let goalsNeedPlanning: @MainActor (FocusPeriod) -> Bool
    private let didOfferGoals: @MainActor () -> Void
    private let didHandleToday: @MainActor () -> Void

    init(defaults: UserDefaults = .standard, nowProvider: @escaping () -> Date = { Date() },
         calendar: Calendar = .autoupdatingCurrent,
         makePlanner: (@MainActor (FocusHistory) -> FocusPlanner)? = nil,
         isReady: @escaping @MainActor () -> Bool = {
             AppHealthState.shared.canUseLocalData && AppHealthState.shared.hasReminderSnapshot
         },
         goalsNeedPlanning: @escaping @MainActor (FocusPeriod) -> Bool = { period in
             LongTermStore.shared.plans.contains { $0.state != .completed && $0.state != .paused } &&
                 !LongTermPlanningRules.isWeekPlanned(starting: period.start, in: LongTermStore.shared.weeks)
         },
         didOfferGoals: @escaping @MainActor () -> Void = { LongTermCoordinator.shared.markWeeklyReviewShown() },
         didHandleToday: @escaping @MainActor () -> Void = { DailyPlanManager.shared.markPlanShown() }) {
        self.defaults = defaults; self.nowProvider = nowProvider; self.calendar = calendar
        self.makePlanner = makePlanner; self.isReady = isReady
        self.goalsNeedPlanning = goalsNeedPlanning
        self.didOfferGoals = didOfferGoals; self.didHandleToday = didHandleToday
        let data = defaults.data(forKey: Self.key)
        let saved = data.flatMap { try? JSONDecoder().decode(FocusSelections.self, from: $0) }
        // Keep a copy of data this version can't read, instead of overwriting it.
        if saved == nil, let data { defaults.set(data, forKey: Self.key + ".unreadable") }
        state = saved ?? FocusSelections()
    }

    // MARK: Reading

    func planner() -> FocusPlanner { makePlanner?(history) ?? livePlanner() }

    func period(_ kind: FocusPeriod.Kind, offset: Int = 0) -> FocusPeriod {
        FocusPeriod(kind, containing: nowProvider(), calendar: calendar).moved(by: offset, calendar: calendar)
    }

    func choices(in period: FocusPeriod) -> [String] { state.choices[period.id] ?? [] }
    func choices(on date: Date) -> [String] { choices(in: FocusPeriod(.day, containing: date, calendar: calendar)) }

    /// While a period's plan is open, shows its draft.
    func containsAnywhere(_ id: String) -> Bool { state.choices.values.contains { $0.contains(id) } }

    func contains(_ id: String, in period: FocusPeriod) -> Bool {
        if let draft, draft.period == period { return draft.items.contains { $0.id == id && $0.isOn } }
        return choices(in: period).contains(id)
    }

    func needsGoalPlanning(_ period: FocusPeriod) -> Bool { goalsNeedPlanning(period) }

    func refreshHistory() {
        let latest = FocusHistory.make(events: BehaviorAnalyticsStore.shared.fetchAllEvents(),
                                       runs: WorkHistoryStore.shared.runs, now: nowProvider(), calendar: calendar)
        if latest != history { history = latest }
    }

    private func livePlanner() -> FocusPlanner {
        let now = nowProvider()
        let sync = ReminderSyncEngine.shared
        let longTerm = LongTermStore.shared
        let plan = DailyPlanManager.shared
        let blocks = plan.plannedCalendarBlocks.map { FocusSession(block: $0, now: now) }
        let anchors = longTerm.anchors.map(FocusSession.init(anchor:))
        var goals: [String: [String]] = [:]
        for offset in 0...1 {
            let week = period(.week, offset: offset)
            goals[week.id] = longTerm.weeks.filter {
                $0.isActive && LongTermPlanningRules.isWeekPlanned(starting: week.start, in: [$0])
            }.compactMap { week in longTerm.plans.first { $0.id == week.planID && $0.state != .completed }?.reminderID }
        }
        return FocusPlanner(roots: sync.topLevelTasks,
                            completed: sync.completedHierarchyTasks + sync.recentlyCompletedTasks,
                            sessions: blocks + anchors, goals: goals, delays: plan.reminderDelays.mapValues(\.until),
                            history: history, now: now, calendar: calendar,
                            rank: { TaskRanker.shared.ranked($0, at: now) })
    }

    // MARK: Choosing

    func toggle(_ id: String, in period: FocusPeriod) {
        contains(id, in: period) ? remove(id, from: period) : add(id, to: period)
    }

    func add(_ id: String, to period: FocusPeriod) {
        if draft?.period == period {
            if let index = draft?.items.firstIndex(where: { $0.id == id }) {
                draft?.items[index].isOn = true
                draft?.items[index].isMore = false
            } else {
                draft?.items.append(FocusDraft.Item(id: id, reason: "Added", isOn: true))
            }
            return
        }
        guard !choices(in: period).contains(id) else { return }
        change("Added to \(name(of: period))") {
            $0.choices[period.id, default: []].append(id)
            $0.leftOut[period.id]?.removeAll { $0 == id }
        }
    }

    /// Saves a choice right away, even while that week's plan is open. Skipping the plan then keeps it.
    func choose(_ id: String, inPeriodID periodID: String) {
        if draft?.period.id == periodID {
            if let index = draft?.items.firstIndex(where: { $0.id == id }) {
                draft?.items[index].isOn = true
                draft?.items[index].isMore = false
            } else {
                draft?.items.append(FocusDraft.Item(id: id, reason: "Added", isOn: true))
            }
        }
        var updated = state
        if updated.choices[periodID]?.contains(id) != true { updated.choices[periodID, default: []].append(id) }
        updated.leftOut[periodID]?.removeAll { $0 == id }
        guard updated != state else { return }
        // An older Undo would also take out this choice.
        undo = nil
        save(updated)
    }

    func remove(_ id: String, from period: FocusPeriod) {
        if draft?.period == period {
            if let index = draft?.items.firstIndex(where: { $0.id == id }) { draft?.items[index].isOn = false }
            return
        }
        guard choices(in: period).contains(id) else { return }
        change("Removed from \(name(of: period))") {
            $0.choices[period.id]?.removeAll { $0 == id }
            // Don't offer a task the user just removed.
            if $0.leftOut[period.id]?.contains(id) != true { $0.leftOut[period.id, default: []].append(id) }
        }
    }

    func moveToTop(_ id: String) {
        let today = period(.day)
        guard let index = choices(in: today).firstIndex(of: id), index > 0 else { return }
        change("Moved to the top") {
            $0.choices[today.id]?.remove(at: index)
            $0.choices[today.id]?.insert(id, at: 0)
        }
    }

    /// For tasks that became Small To-Dos. A missing task is only hidden.
    func forgetTask(_ id: String) {
        var updated = state
        for key in updated.choices.keys { updated.choices[key]?.removeAll { $0 == id } }
        for key in updated.leftOut.keys { updated.leftOut[key]?.removeAll { $0 == id } }
        draft?.items.removeAll { $0.id == id }
        guard updated != state else { return }
        undo = nil
        save(updated)
    }

    func name(of period: FocusPeriod) -> String {
        switch period {
        case self.period(.day): return "Today"
        case self.period(.day, offset: 1): return "Tomorrow"
        case self.period(.week): return "This Week"
        case self.period(.week, offset: 1): return "Next Week"
        default: return period.start.formatted(date: .abbreviated, time: .omitted)
        }
    }

    // MARK: Planning

    /// Opens the plan once a day. `evenIfEmpty` is for the daily prompt, where the user can add tasks.
    func offerPlan(evenIfEmpty: Bool = false) {
        guard draft == nil, isReady() else { return }
        let today = period(.day)
        guard !state.handled.contains(today.id),
              evenIfEmpty || calendar.component(.hour, from: nowProvider()) >= 6 else { return }
        prepareSessions()
        let planner = planner()
        let week = planner.thisWeek
        if !planner.isWeekPlanned(state) {
            if evenIfEmpty || !planner.draft(.thisWeek, state: state).items.isEmpty ||
                !planner.goalIDs(in: week).isEmpty || goalsNeedPlanning(week) {
                open(.thisWeek, continuesToToday: true)
            }
        } else if !state.handled.contains(week.id),
           !planner.carryover(to: week, state: state).isEmpty || goalsNeedPlanning(week) {
            open(.thisWeek, continuesToToday: true)
        } else if evenIfEmpty || !planner.draft(.today, state: state).items.isEmpty {
            open(.today)
        }
    }

    /// Today's plan comes from the week's plan, so an unplanned week comes first.
    func openPlan(_ kind: FocusDraft.Kind) {
        guard isReady() else { return }
        prepareSessions()
        if kind == .today, !planner().isWeekPlanned(state) {
            open(.thisWeek, continuesToToday: true)
        } else {
            open(kind)
        }
    }

    /// Opens the week from Today's plan, then returns to it with the same choices.
    func changeWeek() {
        guard let plan = draft, plan.kind == .today, isReady() else { return }
        open(.thisWeek, continuesToToday: true,
             todayDraft: FocusDraft.TodayDraft(periodID: plan.period.id, items: plan.items))
    }

    /// Today can't be planned from an empty week.
    func canUsePlan(_ planner: FocusPlanner) -> Bool {
        guard let plan = draft, plan.continuesToToday else { return draft != nil }
        return plan.items.contains { $0.isOn && planner.isOpen($0.id) } ||
            choices(in: plan.period).contains { !planner.isOpen($0) } || !planner.goalIDs(in: plan.period).isEmpty
    }

    func togglePick(_ id: String) {
        guard let index = draft?.items.firstIndex(where: { $0.id == id }) else { return }
        draft?.items[index].isOn.toggle()
    }

    func toggleMore() {
        guard var value = draft else { return }
        if value.showsMore {
            // A chosen task stays visible when the list closes.
            for index in value.items.indices where value.items[index].isOn { value.items[index].isMore = false }
        }
        value.showsMore.toggle()
        draft = value
    }

    /// Saves the chosen tasks and what was left out together.
    func usePlan() {
        refreshPlan()
        guard let plan = draft, isReady() else { return }
        let planner = planner()
        guard canUsePlan(planner) else { return }
        let chosen = plan.items.filter { $0.isOn && planner.isOpen($0.id) }.map(\.id)
        // Keep finished tasks, and tasks missing from this sync.
        let kept = choices(in: plan.period).filter { !planner.isOpen($0) && !chosen.contains($0) }
        let left = planner.carryover(to: plan.period, state: state).map(\.id).filter { !chosen.contains($0) }
        let message = "\(name(of: plan.period)) is planned"
        change(message, reopening: plan) {
            $0.choices[plan.period.id] = chosen + kept
            let previous = ($0.leftOut[plan.period.id] ?? []).filter { !chosen.contains($0) }
            $0.leftOut[plan.period.id] = previous + left.filter { !previous.contains($0) }
            if plan.kind != .nextWeek { $0.handled.insert(plan.period.id) }
            if plan.kind != .today { $0.planned.insert(plan.period.id) }
        }
        finish(plan)
    }

    /// Closes the plan without changing any choices. If the week still isn't planned, Today is skipped too.
    func skipPlan() {
        guard let plan = draft else { return }
        if plan.kind != .nextWeek {
            let skipsToday = plan.continuesToToday && !planner().isWeekPlanned(state)
            var updated = state
            updated.handled.insert(plan.period.id)
            if skipsToday { updated.handled.insert(period(.day).id) }
            if updated != state { undo = nil; save(updated) }
            if skipsToday {
                didHandleToday()
                draft = nil
                return
            }
        }
        finish(plan)
    }

    /// Updates an open plan after tasks change or a new day begins. Returns true for a new day or week.
    @discardableResult
    func refreshPlan() -> Bool {
        guard let current = draft, isReady() else { return false }
        let planner = planner()
        guard current.period == planner.period(for: current.kind) else {
            draft = nil
            return true
        }
        var updated = current
        updated.merge(planner.draft(current.kind, state: state))
        if updated != current { draft = updated }
        return false
    }

    func undoLast() {
        guard let last = undo else { return }
        undo = nil
        save(last.state)
        if let plan = last.draft { show(plan) }
    }

    func dismissUndo() { undo = nil }

    private func finish(_ plan: FocusDraft) {
        if plan.kind == .today { didHandleToday() }
        if plan.continuesToToday { open(.today, todayDraft: plan.todayDraft) } else { draft = nil }
    }

    private func open(_ kind: FocusDraft.Kind, continuesToToday: Bool = false,
                      todayDraft: FocusDraft.TodayDraft? = nil) {
        var value = planner().draft(kind, state: state)
        value.continuesToToday = continuesToToday
        if kind == .today { todayDraft.map { value.restore($0) } } else { value.todayDraft = todayDraft }
        if kind == .thisWeek, goalsNeedPlanning(value.period) { didOfferGoals() }
        show(value)
    }

    private func show(_ plan: FocusDraft) {
        showsToday = plan.kind == .today
        draft = plan
    }

    /// Sessions that ended overnight must be marked before missed ones can be suggested.
    private func prepareSessions() {
        guard makePlanner == nil else { return }
        DailyPlanManager.shared.reconcileCalendarPlan(tasks: ReminderSyncEngine.shared.allTasks, at: nowProvider())
    }

    private func change(_ message: String, reopening plan: FocusDraft? = nil, _ edit: (inout FocusSelections) -> Void) {
        var updated = state
        edit(&updated)
        undo = Undo(message: message, state: state, draft: plan)
        save(updated)
    }

    private func save(_ value: FocusSelections) {
        var value = value
        // Carryover looks back four weeks at most.
        let oldestDay = period(.day, offset: -35).id, oldestWeek = period(.week, offset: -5).id
        func isCurrent(_ id: String) -> Bool { id.hasPrefix("day:") ? id >= oldestDay : id >= oldestWeek }
        value.choices = value.choices.filter { isCurrent($0.key) && !$0.value.isEmpty }
        value.leftOut = value.leftOut.filter { isCurrent($0.key) && !$0.value.isEmpty }
        value.handled = value.handled.filter(isCurrent)
        value.planned = value.planned.filter(isCurrent)
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: Self.key)
        state = value
    }
}

extension FocusSession {
    init(block: DailyPlanBlock, now: Date) {
        let status: Status
        switch block.state {
        case .pending: status = .live
        case .started: status = .started
        case .completed: status = .done
        case .needsReplan, .moved: status = .unfinished
        }
        self.init(id: block.id, taskID: block.taskID, title: block.title, start: block.startDate, end: block.endDate,
                  status: status, snoozedUntil: block.snoozedUntil,
                  // A later notification means the app already asked, or the user stopped the session.
                  isMissed: block.state == .needsReplan && block.endDate <= now &&
                      (block.lastNotifiedAt.map { $0 < block.endDate } ?? true))
    }

    init(anchor: LongTermAnchor) {
        let status: Status
        switch anchor.state {
        case .planned: status = .live
        case .started: status = .started
        case .valid, .completed: status = .done
        case .missed, .needsReplan, .moved: status = .unfinished
        }
        self.init(id: anchor.id.uuidString, taskID: anchor.reminderID, title: anchor.title,
                  start: anchor.startDate, end: anchor.endDate, status: status, anchorID: anchor.id)
    }
}
