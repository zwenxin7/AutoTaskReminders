import AppKit
import SwiftUI

/// Keeps work moving: offers the next session after finishing, and nudges after a break ends or
/// after a stretch with nothing started. Nudges only suggest; nothing starts without a click.
@MainActor
final class MomentumCoordinator {
    static let shared = MomentumCoordinator()

    private var timer: Timer?
    private(set) var nudge: Nudge?
    private var lastActivity = Date()
    /// Breaks already handled, by task and the timer alert that ended them.
    private var handledBreaks: [String: UUID] = [:]
    private let nowProvider: () -> Date
    private let calendar: Calendar
    private static let popupID = "momentum-nudge"

    init(nowProvider: @escaping () -> Date = { Date() }, calendar: Calendar = .autoupdatingCurrent) {
        self.nowProvider = nowProvider
        self.calendar = calendar
    }

    func start() {
        guard timer == nil else { return }
        lastActivity = nowProvider()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        nudge = nil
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

    // MARK: Events

    /// After a task is finished: the celebration offers what's next, and a nudge follows the break.
    func didFinish(taskID: String) {
        let breakMinutes = FocusTimerSettings().breakMinutes
        nudge = Nudge.finished(taskID: taskID, at: nowProvider(), breakMinutes: breakMinutes)
        lastActivity = nowProvider()
    }

    func didStartWork() {
        nudge = nil
        lastActivity = nowProvider()
        AlertWindowController.shared.closePopup(for: Self.popupID)
    }

    // MARK: Checking

    func tick() {
        let now = nowProvider()
        let items = MiniProgressController.shared.activeItems.filter { $0.type == .task }
        let working = items.contains { !$0.isPaused && $0.focusTimer.map { $0.phase.isRunning } ?? true }
        if working {
            lastActivity = now
            if case .breakEnded = nudge?.reason {} else if nudge != nil { nudge = nil }
        }
        // A finished break that is still waiting gets one more ask, five minutes later.
        for item in items {
            guard let timer = item.focusTimer, timer.phase == .restComplete, let alert = timer.alertID,
                  handledBreaks[item.id] != alert else { continue }
            handledBreaks[item.id] = alert
            if nudge == nil { nudge = .breakEnded(taskID: item.id, at: now) }
        }
        if case .breakEnded(let id) = nudge?.reason,
           items.first(where: { $0.id == id })?.focusTimer?.phase != .restComplete {
            nudge = nil // Resumed, switched or closed.
        }
        if nudge == nil, !working, items.allSatisfy({ $0.isPaused }),
           IdleRules.shouldStartNudge(now: now, lastActivity: lastActivity, isRunning: !items.isEmpty && working,
                                      hours: reminderHours(now)) {
            nudge = Nudge(reason: .idle, firstAt: now)
        }
        guard var current = nudge, current.isDue(at: now) else { return }
        if case .idle = current.reason, !IdleRules.isWithin(now, reminderHours(now)) { return }
        guard AppHealthState.shared.canPresentAutomatically,
              !AlertWindowController.shared.hasBlockingPopup() else { return }
        let excluded: Set<String>
        switch current.reason {
        case .finished(let id), .breakEnded(let id): excluded = [id]
        case .idle: excluded = []
        }
        guard let next = nextUp(excluding: excluded) else {
            nudge = nil
            return
        }
        current.didAsk(at: now)
        nudge = current
        present(next, reason: current.reason, canSnooze: current.canSnooze)
    }

    private func reminderHours(_ now: Date) -> [DateInterval] {
        SmartLaterRules.reminderHours(settings: SettingsManager.shared.settings, from: now, calendar: calendar, days: 1)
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
                self.nudge?.snooze(at: self.nowProvider())
            },
            onDismiss: { [weak self] in
                guard let self else { return }
                self.nudge = nil
                self.lastActivity = self.nowProvider()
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
