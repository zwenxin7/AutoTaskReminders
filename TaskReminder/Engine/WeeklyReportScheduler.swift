import Foundation

@MainActor
final class WeeklyReportScheduler: ObservableObject {
    static let shared = WeeklyReportScheduler()

    var onViewReport: (() -> Void)?

    private let lastHandledKey = "weeklyReportLastHandledEnd"
    private let laterAtKey = "weeklyReportLaterAt"
    private let laterPeriodKey = "weeklyReportLaterPeriodEnd"
    private var timer: Timer?

    private init() {}

    func start() {
        stop()
        timer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick()
            }
        }
        timer?.tolerance = 60
        if let timer { RunLoop.main.add(timer, forMode: .common) }
        tick()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func settingsDidChange() {
        tick()
    }

    func resumeAutomaticPresentation() {
        guard timer != nil else { return }
        tick()
    }

    func tick(now: Date = Date(), calendar: Calendar = .current) {
        let settings = SettingsManager.shared.settings
        guard automaticPresentationAllowed,
              settings.weeklyReportEnabled,
              settings.behaviorTrackingEnabled,
              CalendarDetector.shared.isWithinActiveTime(date: now),
              !CalendarDetector.shared.isInDNDPeriod(date: now),
              !AlertWindowController.shared.hasBlockingPopup(),
              !MiniProgressController.shared.hasActiveTaskWindow() else { return }

        let occurrence = mostRecentOccurrence(
            now: now,
            weekday: settings.weeklyReportWeekday,
            minutes: settings.weeklyReportTimeMinutes,
            calendar: calendar
        )
        let periodEnd = calendar.startOfDay(for: occurrence)
        if let handled = UserDefaults.standard.object(forKey: lastHandledKey) as? Date,
           handled >= periodEnd { return }

        if let laterAt = UserDefaults.standard.object(forKey: laterAtKey) as? Date,
           let laterPeriod = UserDefaults.standard.object(forKey: laterPeriodKey) as? Date,
           calendar.isDate(laterPeriod, inSameDayAs: periodEnd),
           now < laterAt { return }

        let periodStart = calendar.date(byAdding: .day, value: -7, to: periodEnd)
            ?? periodEnd.addingTimeInterval(-7 * 86400)
        let period = BehaviorReportPeriod(start: periodStart, end: periodEnd)
        let report = BehaviorAnalyticsStore.shared.report(for: period, calendar: calendar)
        guard report.hasActivity else {
            markHandled(periodEnd: periodEnd)
            return
        }

        let laterPeriod = UserDefaults.standard.object(forKey: laterPeriodKey) as? Date
        let canLater = laterPeriod.map { !calendar.isDate($0, inSameDayAs: periodEnd) } ?? true
        _ = AlertWindowController.shared.showWeeklyReportPrompt(
            period: period,
            canLater: canLater,
            onView: { [weak self] in
                self?.markHandled(periodEnd: periodEnd)
                self?.onViewReport?()
            },
            onLater: { [weak self] in
                self?.scheduleLater(periodEnd: periodEnd, now: now)
            },
            onSkip: { [weak self] in
                self?.markHandled(periodEnd: periodEnd)
            }
        )
    }

    func mostRecentOccurrence(
        now: Date,
        weekday: Int,
        minutes: Int,
        calendar: Calendar = .current
    ) -> Date {
        let today = calendar.startOfDay(for: now)
        let currentWeekday = calendar.component(.weekday, from: today)
        let normalizedWeekday = min(max(weekday, 1), 7)
        let daysBack = (currentWeekday - normalizedWeekday + 7) % 7
        let targetDay = calendar.date(byAdding: .day, value: -daysBack, to: today) ?? today
        var occurrence = calendar.date(byAdding: .minute, value: min(max(minutes, 0), 1439), to: targetDay) ?? targetDay
        if occurrence > now {
            occurrence = calendar.date(byAdding: .day, value: -7, to: occurrence)
                ?? occurrence.addingTimeInterval(-7 * 86400)
        }
        return occurrence
    }

    private func scheduleLater(periodEnd: Date, now: Date) {
        UserDefaults.standard.set(now.addingTimeInterval(3 * 60 * 60), forKey: laterAtKey)
        UserDefaults.standard.set(periodEnd, forKey: laterPeriodKey)
    }

    private func markHandled(periodEnd: Date) {
        UserDefaults.standard.set(periodEnd, forKey: lastHandledKey)
        UserDefaults.standard.removeObject(forKey: laterAtKey)
    }

    private var automaticPresentationAllowed: Bool {
        !ReliabilityFeatureFlags.shared.readinessGateEnabled ||
            AppHealthState.shared.canPresentAutomatically
    }
}
