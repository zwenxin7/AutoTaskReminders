import AppKit
import Combine
import SwiftUI

/// Keeps work moving: offers the next session after finishing, and nudges after a break ends or
/// after a stretch with nothing started. Nudges only suggest; nothing starts without a click.
@MainActor
final class MomentumCoordinator {
    static let shared = MomentumCoordinator()

    private var timer: Timer?
    private(set) var state: MomentumState
    /// Breaks already handled, by task and the timer alert that ended them.
    private var handledBreaks: [String: UUID] = [:]
    /// The task whose finish or break the current nudge follows. Never suggested again by it.
    private var followedTaskID: String?
    /// Today's planned sessions and marked items as last seen, to notice plan edits.
    private var planSignature = ""
    private var subscriptions: [AnyCancellable] = []
    private let nowProvider: () -> Date
    private let calendar: Calendar
    static let popupID = "momentum-nudge"
    /// Sessions starting within this long are left to their own reminder.
    static let ownReminderWindow: TimeInterval = 15 * 60

    init(nowProvider: @escaping () -> Date = { Date() }, calendar: Calendar = .autoupdatingCurrent) {
        self.nowProvider = nowProvider
        self.calendar = calendar
        state = MomentumState(now: nowProvider())
    }

    var nudge: Nudge? { state.nudge }

    func start() {
        guard timer == nil else { return }
        state = MomentumState(now: nowProvider())
        planSignature = currentPlanSignature()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        // React to what the user does right away, instead of waiting for the next tick.
        subscriptions = [
            MiniProgressController.shared.$activeItems
                .map { items in items.contains(where: Self.isWorking) }
                .removeDuplicates()
                .sink { [weak self] working in
                    // Only the moment work starts or resumes counts, not every timer update.
                    guard working else { return }
                    Task { @MainActor in self?.didStartWork() }
                },
            Publishers.Merge3(
                DailyPlanManager.shared.$calendarRevision.map { _ in () },
                LongTermStore.shared.$anchors.map { _ in () },
                CommitmentPreferencesStore.shared.$value.map { _ in () }
            )
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] in Task { @MainActor in self?.planMayHaveChanged() } }
        ]
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        subscriptions = []
        state = MomentumState(now: nowProvider())
    }

    // MARK: What's next

    func nextUp(excluding ids: Set<String> = []) -> NextUp? {
        let sync = ReminderSyncEngine.shared
        let now = nowProvider()
        var excluded = ids
        for id in ids { excluded.insert(sync.groupID(for: id)) }
        excluded.formUnion(MiniProgressController.shared.activeItems.map(\.id))
        let ranked = TaskRanker.shared.focusCandidates(sync.allTasks, excluding: excluded, at: now, calendar: calendar)
        return MomentumRules.nextUp(excluding: excluded, sessions: CommitmentPlanner.shared.sessions, ranked: ranked,
                                    openTaskIDs: Set(sync.planningTasks.filter { !$0.isCompleted }.map(\.id)),
                                    now: now, calendar: calendar)
    }

    /// Starts the suggestion, connected to its planned session when it has one.
    @discardableResult
    func start(_ next: NextUp) -> Bool {
        guard let task = ReminderSyncEngine.shared.task(withID: next.taskID) else { return false }
        var blockID: String?
        var anchorID: UUID?
        switch next.session?.source {
        case .block(let id): blockID = id
        case .anchor(let id): anchorID = id
        case nil: break
        }
        let started = TaskScheduler.shared.startTask(task, longTermAnchorID: anchorID, plannedBlockID: blockID)
            || (blockID != nil || anchorID != nil) && TaskScheduler.shared.startTask(task)
        if started { didStartWork() }
        return started
    }

    // MARK: What the user does

    /// After a task is finished: the celebration offers what's next, and a nudge follows the break.
    func didFinish(taskID: String) {
        followedTaskID = taskID
        state.didFinish(taskID: taskID, at: nowProvider(), breakMinutes: FocusTimerSettings().breakMinutes)
        closePopup()
    }

    func didStartWork() {
        followedTaskID = nil
        state.userActed(at: nowProvider())
        closePopup()
    }

    /// A change to today's plan or the must-be-done-by list counts as the user acting: what the
    /// timer had lined up may no longer be right.
    private func planMayHaveChanged() {
        let signature = currentPlanSignature()
        guard signature != planSignature else { return }
        planSignature = signature
        followedTaskID = nil
        state.userActed(at: nowProvider())
        closePopup()
    }

    /// Sessions planned from now on and the marked list. Sessions passing or finishing by
    /// themselves don't change it; moving, adding or removing one does.
    private func currentPlanSignature() -> String {
        let now = nowProvider()
        let upcoming = CommitmentPlanner.shared.sessions.filter { $0.state == .planned && $0.start > now }
            .map { "\($0.id)@\($0.start.timeIntervalSinceReferenceDate)+\($0.minutes)" }.sorted()
        let marked = CommitmentPreferencesStore.shared.value.marked.sorted()
        return (upcoming + ["|"] + marked).joined(separator: ",")
    }

    /// A task timer counting work or a break. A finished break waiting for a choice isn't.
    nonisolated static func isWorking(_ item: MiniProgressItem) -> Bool {
        item.type == .task && !item.isPaused && (item.focusTimer.map { $0.phase.isRunning } ?? true)
    }

    /// A task reminder, form or celebration took the screen. The nudge steps aside.
    func otherPopupShown() {
        state.yieldToTaskReminder(at: nowProvider())
    }

    private func closePopup() {
        AlertWindowController.shared.closePopup(for: Self.popupID)
    }

    // MARK: Checking

    func tick() {
        let now = nowProvider()
        let items = MiniProgressController.shared.activeItems.filter { $0.type == .task }
        let working = items.contains(where: Self.isWorking)
        // A finished break that is still waiting gets one more ask, five minutes later.
        for item in items {
            guard let timer = item.focusTimer, timer.phase == .restComplete, let alert = timer.alertID,
                  handledBreaks[item.id] != alert else { continue }
            handledBreaks[item.id] = alert
            if state.nudge == nil {
                followedTaskID = item.id
                state.breakEnded(taskID: item.id, at: now)
            }
        }
        if case .breakEnded(let id) = state.nudge?.reason,
           items.first(where: { $0.id == id })?.focusTimer?.phase != .restComplete {
            state.userActed(at: now) // Resumed, switched or closed the timer.
        }
        let hours = SmartLaterRules.reminderHours(settings: SettingsManager.shared.settings, from: now,
                                                  calendar: calendar, days: 1)
        let today = CommitmentPlanner.shared.sessions.filter {
            $0.state == .planned && calendar.isDate($0.start, inSameDayAs: now)
        }
        // Everything is read now, at the moment a nudge would show.
        let live = MomentumState.Live(
            isWorking: working,
            next: nextUp(excluding: followedTaskID.map { [$0] } ?? []),
            plannedStarts: today.map(\.start),
            isWithinHours: IdleRules.isWithin(now, hours),
            canPresent: AppHealthState.shared.canPresentAutomatically
                && !AlertWindowController.shared.hasPendingPopup(excluding: Self.popupID),
            taskReminderOwnsNow: TaskScheduler.shared.hasPendingTaskReminder(at: now)
                || MomentumRules.hasSessionSoon(today, now: now, within: Self.ownReminderWindow))
        guard case .present(let next, let reason, let canSnooze) = state.decide(at: now, live: live) else { return }
        present(next, reason: reason, canSnooze: canSnooze)
    }

    private func present(_ next: NextUp, reason: Nudge.Reason, canSnooze: Bool) {
        let message: String
        switch reason {
        case .breakEnded: message = "Your break is over."
        case .finished: message = "Nice work. Ready for the next one?"
        case .idle: message = "Nothing's running. Want to pick something up?"
        }
        AlertWindowController.shared.showMomentumNudge(
            id: Self.popupID, message: message, next: next, canSnooze: canSnooze,
            onStart: { [weak self] in self?.start(next) },
            onSnooze: { [weak self] in
                guard let self else { return }
                self.state.snooze(at: self.nowProvider())
            },
            onDismiss: { [weak self] in
                guard let self else { return }
                self.state.notNow(at: self.nowProvider())
            })
    }
}

/// A small card that suggests the next session, in the Plan window's look.
struct MomentumNudgeView: View {
    let message: String
    let next: NextUp
    let canSnooze: Bool
    let onStart: () -> Void
    let onSnooze: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(message).font(.system(size: 12)).foregroundColor(PlanStyle.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text("UP NEXT").font(PlanStyle.label).tracking(0.6).foregroundColor(PlanStyle.secondary)
                Text(next.title).font(PlanStyle.display(18)).lineLimit(2)
                Text(next.detail).font(PlanStyle.digits(12)).foregroundColor(PlanStyle.secondary)
            }
            HStack(spacing: 8) {
                Button(action: onStart) { Label("Start", systemImage: "play.fill") }
                    .buttonStyle(PlanPrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                if canSnooze {
                    Button("In 10 min", action: onSnooze).buttonStyle(PlanSecondaryButtonStyle())
                }
                Spacer()
                Button("Not now", action: onDismiss)
                    .buttonStyle(.plain).font(.system(size: 12)).foregroundColor(PlanStyle.secondary)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .frame(width: 340, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: PlanStyle.radius, style: .continuous).fill(PlanStyle.page))
        .foregroundColor(PlanStyle.ink)
        .environment(\.colorScheme, .light)
    }
}
