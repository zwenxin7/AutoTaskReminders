import Foundation
import Combine

struct QuickTodoReminderPolicy {
    static let intervalRangeMinutes = 1...1_440

    let intervalMinutes: Int

    init(intervalMinutes: Int = 30) {
        self.intervalMinutes = min(
            max(intervalMinutes, Self.intervalRangeMinutes.lowerBound),
            Self.intervalRangeMinutes.upperBound
        )
    }

    var interval: TimeInterval {
        TimeInterval(intervalMinutes * 60)
    }

    func nextReminder(after date: Date) -> Date {
        date.addingTimeInterval(interval)
    }

    static func shouldDeferForBlockingPopup(
        manual: Bool,
        hasBlockingPopup: Bool
    ) -> Bool {
        !manual && hasBlockingPopup
    }

    func shouldPresent(
        now: Date,
        nextReminderAt: Date?,
        hasIncompleteItems: Bool,
        remindersEnabled: Bool,
        isWithinActiveTime: Bool,
        isInDND: Bool,
        hasBlockingPopup: Bool,
        isListVisible: Bool
    ) -> Bool {
        guard remindersEnabled,
              hasIncompleteItems,
              isWithinActiveTime,
              !isInDND,
              !hasBlockingPopup,
              !isListVisible,
              let nextReminderAt else {
            return false
        }
        return now >= nextReminderAt
    }
}

struct QuickTodoReminderDeadlineStore {
    static let defaultKey = "quickTodoNextReminderAt"

    let defaults: UserDefaults
    let key: String

    init(defaults: UserDefaults = .standard, key: String = Self.defaultKey) {
        self.defaults = defaults
        self.key = key
    }

    func load() -> Date? {
        defaults.object(forKey: key) as? Date
    }

    func save(_ date: Date?) {
        if let date {
            defaults.set(date, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

@MainActor
final class QuickTodoScheduler: ObservableObject {
    static let shared = QuickTodoScheduler()

    @Published private(set) var nextReminderAt: Date?

    private let deadlineStore: QuickTodoReminderDeadlineStore
    private var timer: Timer?
    private var itemsCancellable: AnyCancellable?
    private var isRunning = false
    private var remindersWereEnabled: Bool

    private init() {
        deadlineStore = QuickTodoReminderDeadlineStore()
        nextReminderAt = deadlineStore.load()
        remindersWereEnabled = SettingsManager.shared.settings.quickTodoRemindersEnabled
        itemsCancellable = QuickTodoStore.shared.$items
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] items in
                self?.handleItemsChanged(items)
            }
    }

    func start(now: Date = Date()) {
        stop()
        isRunning = true
        remindersWereEnabled = SettingsManager.shared.settings.quickTodoRemindersEnabled
        QuickTodoStore.shared.prepareForToday(now: now, syncCalendar: false)
        reconcileDeadline(now: now)

        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick()
            }
        }
        timer?.tolerance = 10
        if let timer {
            RunLoop.main.add(timer, forMode: .common)
        }
        tick(now: now)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        isRunning = false
    }

    func resetCountdown(now: Date = Date()) {
        guard SettingsManager.shared.settings.quickTodoRemindersEnabled,
              QuickTodoStore.shared.hasIncompleteItems else {
            setNextReminderAt(nil)
            return
        }
        setNextReminderAt(policy.nextReminder(after: now))
    }

    func settingsDidChange(enabled: Bool, now: Date = Date()) {
        remindersWereEnabled = enabled
        if enabled {
            resetCountdown(now: now)
        } else {
            setNextReminderAt(nil)
        }
    }

    func intervalDidChange(now: Date = Date()) {
        resetCountdown(now: now)
    }

    func handleDayChanged(now: Date = Date()) {
        QuickTodoStore.shared.prepareForToday(now: now)
        resetCountdown(now: now)
    }

    func resumeAutomaticPresentation(now: Date = Date()) {
        guard isRunning else { return }
        tick(now: now)
    }

    func showList(manual: Bool = true) {
        let didShow = AlertWindowController.shared.showQuickTodoList(manual: manual) { [weak self] in
            self?.resetCountdown()
        }
        if didShow {
            // The app already loaded today's list at launch. Refresh after the panel's
            // first frame so Core Data and Calendar work cannot delay a manual click.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                QuickTodoStore.shared.prepareForToday()
            }
        } else if manual && AlertWindowController.shared.isQuickTodoVisible {
            return
        }
    }

    private func tick(now: Date = Date()) {
        let enabled = SettingsManager.shared.settings.quickTodoRemindersEnabled
        if !enabled {
            remindersWereEnabled = false
            setNextReminderAt(nil)
            return
        }
        if !remindersWereEnabled {
            remindersWereEnabled = true
            resetCountdown(now: now)
            return
        }

        if !QuickTodoStore.shared.hasIncompleteItems {
            setNextReminderAt(nil)
            return
        }
        if nextReminderAt == nil && !AlertWindowController.shared.isQuickTodoVisible {
            setNextReminderAt(policy.nextReminder(after: now))
            return
        }

        guard automaticPresentationAllowed,
              !DailyPlanManager.shared.hasActiveCalendarBlock(at: now) else { return }

        let shouldPresent = policy.shouldPresent(
            now: now,
            nextReminderAt: nextReminderAt,
            hasIncompleteItems: QuickTodoStore.shared.hasIncompleteItems,
            remindersEnabled: enabled,
            isWithinActiveTime: CalendarDetector.shared.isWithinActiveTime(date: now),
            isInDND: CalendarDetector.shared.isInDNDPeriod(date: now),
            hasBlockingPopup: AlertWindowController.shared.hasBlockingPopup(excluding: "quick_todos"),
            isListVisible: AlertWindowController.shared.isQuickTodoVisible
        )
        if shouldPresent {
            showList(manual: false)
        }
    }

    private func handleItemsChanged(_ items: [QuickTodoItem]) {
        guard isRunning else { return }
        let hasIncompleteItems = items.contains { !$0.isCompleted }
        if !hasIncompleteItems {
            setNextReminderAt(nil)
        } else if nextReminderAt == nil && !AlertWindowController.shared.isQuickTodoVisible {
            resetCountdown()
        }
    }

    private var policy: QuickTodoReminderPolicy {
        QuickTodoReminderPolicy(
            intervalMinutes: SettingsManager.shared.settings.quickTodoReminderIntervalMinutes
        )
    }

    private var automaticPresentationAllowed: Bool {
        !ReliabilityFeatureFlags.shared.readinessGateEnabled ||
            AppHealthState.shared.canPresentAutomatically
    }

    private func reconcileDeadline(now: Date) {
        guard SettingsManager.shared.settings.quickTodoRemindersEnabled,
              QuickTodoStore.shared.hasIncompleteItems else {
            setNextReminderAt(nil)
            return
        }
        if nextReminderAt == nil {
            setNextReminderAt(policy.nextReminder(after: now))
        }
    }

    private func setNextReminderAt(_ date: Date?) {
        nextReminderAt = date
        deadlineStore.save(date)
    }
}
