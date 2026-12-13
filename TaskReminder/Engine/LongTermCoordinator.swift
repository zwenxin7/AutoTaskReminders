import Foundation
import Combine

@MainActor
final class LongTermCoordinator: ObservableObject {
    static let shared = LongTermCoordinator()

    @Published private(set) var currentProposal: LongTermWeekProposal?
    @Published private(set) var calendarHealth: QuickTodoCalendarSyncStatus = .idle
    @Published private(set) var candidateGapsByDay: [Date: [DateInterval]] = [:]
    @Published private(set) var weeklyRiskMessage: String?

    private let store: LongTermStore
    private let calendarService: CalendarAvailabilityServicing
    private let nowProvider: () -> Date
    private let calendar: Calendar
    private var timer: Timer?
    private var isSleeping = false
    private var lastCalendarRefreshAt: Date?
    private var ownedReconciliationError: String?
    private var calendarRefreshGeneration = 0
    private let dailyCheckKey = "longTerm.dailyCheckShownDate"
    private let weeklyReviewKey = "longTerm.weeklyReviewShownWeek"

    init(
        store: LongTermStore? = nil,
        calendarService: CalendarAvailabilityServicing = QuickTodoCalendarSyncService.shared,
        nowProvider: @escaping () -> Date = { Date() },
        calendar: Calendar = .autoupdatingCurrent
    ) {
        self.store = store ?? .shared
        self.calendarService = calendarService
        self.nowProvider = nowProvider
        self.calendar = calendar
    }

    func prepare() {
        do {
            try store.reload()
            calendarHealth = .idle
        } catch {
            calendarHealth = .failed(error.localizedDescription)
        }
    }

    func start() {
        guard timer == nil else { return }
        isSleeping = false
        let timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.evaluateNow() }
        }
        timer.tolerance = 8
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        evaluateNow()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func prepareForSleep() {
        isSleeping = true
        stop()
    }

    func resumeAfterWake() async {
        isSleeping = false
        await refreshCalendar()
        start()
        evaluateNow()
    }

    @discardableResult
    func prepareWeek(containing date: Date? = nil, snapshots: [CalendarEventSnapshot]? = nil) throws -> LongTermWeekProposal {
        let now = nowProvider()
        let weekStart = LongTermPlanningRules.mondayStart(for: date ?? now, calendar: calendar)
        guard !LongTermPlanningRules.isWeekPlanned(starting: weekStart, in: store.weeks) else {
            throw LongTermPlanningError.weekAlreadyPlanned
        }
        let previousStart = calendar.date(byAdding: .day, value: -7, to: weekStart) ?? weekStart
        let previousWeeks = store.weeks.filter { calendar.isDate($0.weekStart, inSameDayAs: previousStart) }
        let previousAnchors = store.anchors.filter { anchor in
            previousWeeks.contains { $0.id == anchor.weekCommitmentID }
        }
        let fulfilledPlanIDs = Set(previousAnchors.filter {
            $0.state == .valid || $0.state == .completed
        }.map(\.planID))
        let unfulfilledPlanIDs = Set(previousWeeks.map(\.planID)).subtracting(fulfilledPlanIDs)
        let plans = LongTermPlanningRules.recommendedActivePlans(
            from: store.plans,
            unfulfilledPlanIDs: unfulfilledPlanIDs,
            now: now
        )
        let allocations = try LongTermPlanningRules.weeklyAllocations(for: plans)
        let commitments = plans.map { plan in
            LongTermWeekCommitment(
                id: UUID(),
                planID: plan.id,
                weekStart: weekStart,
                isActive: true,
                allocatedAnchorCount: allocations[plan.id] ?? 0,
                progressBaseline: ReminderSyncEngine.shared.allTasks.first {
                    $0.reminderID == plan.reminderID
                }?.progress ?? 0,
                outcomeMode: plan.outcomeMode,
                isConfirmed: false,
                obstacleNote: nil,
                createdAt: now,
                updatedAt: now
            )
        }
        let anchors = try allocateAnchors(
            plans: plans,
            commitments: commitments,
            allocations: allocations,
            weekStart: weekStart,
            snapshots: snapshots ?? store.externalCalendarEvents
        )
        let proposal = LongTermWeekProposal(
            weekStart: weekStart,
            plans: plans,
            allocations: allocations,
            commitments: commitments,
            anchors: anchors
        )
        currentProposal = proposal
        return proposal
    }

    func discardProposal() { currentProposal = nil }

    @discardableResult
    func confirmWeek(_ proposal: LongTermWeekProposal) -> Bool {
        let confirmed = proposal.commitments.map { value -> LongTermWeekCommitment in
            var value = value
            value.isConfirmed = true
            value.updatedAt = nowProvider()
            return value
        }
        let currentWeek = LongTermPlanningRules.mondayStart(for: nowProvider(), calendar: calendar)
        let accepted = store.saveWeek(commitments: confirmed, anchors: proposal.anchors,
            updateActivePool: calendar.isDate(proposal.weekStart, inSameDayAs: currentWeek))
        if accepted { currentProposal = nil }
        return accepted
    }

    func evaluateNow() {
        guard !isSleeping else { return }
        let now = nowProvider()
        updateExpiredAndConflictingAnchors(now: now)
        updateWeeklyRisk(now: now)

        if lastCalendarRefreshAt.map({ now.timeIntervalSince($0) >= 5 * 60 }) ?? true {
            lastCalendarRefreshAt = now
            Task { @MainActor [weak self] in await self?.refreshCalendar() }
        }

        guard CalendarDetector.shared.isWithinActiveTime(date: now),
              !CalendarDetector.shared.isInDNDPeriod(date: now),
              DailyPlanManager.shared.globalSnoozeUntil == nil,
              !DailyPlanManager.shared.hasActiveCalendarBlock(at: now),
              !AlertWindowController.shared.hasBlockingPopup() else { return }

        // Planning the week in Dashboard includes this review, so let daily planning open first.
        // The Plan window's pace and Re-spread replace the weekly review, target review and daily check.
        let reviewsRetired = PlannerRetirement.oldFlowsRetired
        if !reviewsRetired, !DailyPlanManager.shared.shouldShowPlanToday(), shouldShowWeeklyReview(at: now) {
            markWeeklyReviewShown()
            AlertWindowController.shared.showLongTermWeeklyReview(
                taskCount: store.plans.filter { $0.state != .completed }.count,
                onReview: { WeeklyCalendarWindowController.shared.showWindow(on: self.nowProvider(), view: .week, showTasks: true) },
                onLater: {}
            )
            return
        }

        if !reviewsRetired, let targetReview = dueTargetReview(at: now) {
            let report = TargetDateReviewReport.make(
                plan: targetReview.plan,
                task: targetReview.task,
                events: BehaviorAnalyticsStore.shared.fetchAllEvents(),
                now: now,
                calendar: calendar
            )
            UserDefaults.standard.set(
                targetReview.cycle,
                forKey: targetReviewKey(for: targetReview.plan)
            )
            AlertWindowController.shared.showLongTermTargetReview(report: report) {
                WeeklyCalendarWindowController.shared.showWindow(on: self.nowProvider(), view: .week, showTasks: true)
            }
            return
        }

        if !reviewsRetired, let todayAnchor = protectedAnchor(on: now), shouldShowDailyCheck(at: now) {
            markDailyCheckShown(at: now)
            AlertWindowController.shared.showLongTermDailyCheck(
                anchor: todayAnchor,
                onConfirm: {},
                onMove: { WeeklyCalendarWindowController.shared.showWindow(on: self.nowProvider(), view: .week, showTasks: true) }
            )
            return
        }

        let candidates = store.anchors.filter { anchor in
            guard anchor.state == .planned || anchor.state == .started else { return false }
            if DailyPlanManager.shared.calendarBlocks(on: now).contains(where: {
                $0.taskID == anchor.reminderID && [.pending, .started].contains($0.state) && $0.endDate > now
            }) { return false }
            if weeklyGoalMet(for: anchor) { return false }
            let familyID = ReminderSyncEngine.shared.groupID(for: anchor.reminderID)
            if let delay = DailyPlanManager.shared.reminderDelays[familyID], now < delay.until { return false }
            guard anchor.reminderCount < 2, now >= anchor.startDate, now < anchor.endDate else {
                return false
            }
            if anchor.reminderCount == 0 { return true }
            return now >= anchor.startDate.addingTimeInterval(15 * 60)
        }.sorted { $0.startDate < $1.startDate }

        guard var anchor = candidates.first,
              let task = ReminderSyncEngine.shared.allTasks.first(where: {
                $0.reminderID == anchor.reminderID && !$0.isCompleted
              }) else { return }
        anchor.reminderCount += 1
        anchor.lastReminderAt = now
        anchor.updatedAt = now
        guard store.saveAnchor(anchor, projectToCalendar: false) else { return }
        TaskScheduler.shared.showLongTermAnchor(anchor, task: task)
    }

    private func shouldShowDailyCheck(at date: Date) -> Bool {
        UserDefaults.standard.string(forKey: dailyCheckKey) != dayKey(date)
    }

    private func dueTargetReview(at date: Date) -> (
        plan: LongTermPlan, task: TaskItem, cycle: Int
    )? {
        guard AppHealthState.shared.canPresentAutomatically else { return nil }
        for plan in store.plans.sorted(by: { $0.createdAt < $1.createdAt }) {
            guard let cycle = TargetDateReviewRules.dueCycle(
                for: plan, now: date, calendar: calendar
            ), UserDefaults.standard.integer(forKey: targetReviewKey(for: plan)) != cycle,
               let task = ReminderSyncEngine.shared.allTasks.first(where: {
                   $0.reminderID == plan.reminderID && !$0.isCompleted
               }) else { continue }
            return (plan, task, cycle)
        }
        return nil
    }

    private func targetReviewKey(for plan: LongTermPlan) -> String {
        "longTerm.targetReviewShownCycle.\(plan.id.uuidString)"
    }

    private func shouldShowWeeklyReview(at date: Date) -> Bool {
        guard store.plans.contains(where: { $0.state != .completed && $0.state != .paused }) else {
            return false
        }
        let weekStart = LongTermPlanningRules.mondayStart(for: date, calendar: calendar)
        guard !LongTermPlanningRules.isWeekPlanned(starting: weekStart, in: store.weeks) else { return false }
        return UserDefaults.standard.string(forKey: weeklyReviewKey) != dayKey(weekStart)
    }

    func markWeeklyReviewShown() {
        let weekStart = LongTermPlanningRules.mondayStart(for: nowProvider(), calendar: calendar)
        UserDefaults.standard.set(dayKey(weekStart), forKey: weeklyReviewKey)
    }

    private func markDailyCheckShown(at date: Date) {
        UserDefaults.standard.set(dayKey(date), forKey: dailyCheckKey)
    }

    private func dayKey(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: calendar.startOfDay(for: date))
    }

    private func weeklyGoalMet(for anchor: LongTermAnchor) -> Bool {
        guard let commitment = store.weeks.first(where: { $0.id == anchor.weekCommitmentID }) else {
            return false
        }
        let validCount = store.anchors.filter {
            $0.weekCommitmentID == commitment.id && ($0.state == .valid || $0.state == .completed)
        }.count
        return validCount >= commitment.allocatedAnchorCount
    }

    private func updateWeeklyRisk(now: Date) {
        let weekStart = LongTermPlanningRules.mondayStart(for: now, calendar: calendar)
        let weekEnd = calendar.date(byAdding: .day, value: 7, to: weekStart)
            ?? weekStart.addingTimeInterval(7 * 86_400)
        let remainingAnchors = store.anchors.filter {
            $0.startDate >= weekStart && $0.startDate < weekEnd &&
                ![.valid, .completed].contains($0.state)
        }.count
        let today = calendar.startOfDay(for: now)
        let remainingDays = max(0, calendar.dateComponents([.day], from: today, to: weekEnd).day ?? 0)
        weeklyRiskMessage = remainingAnchors > 0 && remainingAnchors >= remainingDays
            ? "Weekly risk: \(remainingAnchors) Anchors remain across \(remainingDays) available days."
            : nil
    }

    @discardableResult
    func recordMiniProgress(_ item: MiniProgressItem) -> Bool {
        guard let anchorID = item.longTermAnchorID,
              var anchor = store.anchors.first(where: { $0.id == anchorID }),
              let plan = store.plans.first(where: { $0.id == anchor.planID }) else {
            return true
        }
        anchor.state = .started
        anchor.activeSeconds = max(anchor.activeSeconds, item.elapsedTime)
        let isStep = item.id != anchor.reminderID && ReminderSyncEngine.shared.groupID(for: item.id) == anchor.reminderID
        anchor.progressAfter = isStep
            ? ReminderSyncEngine.shared.task(withID: anchor.reminderID)?.progress ?? anchor.progressBaseline
            : item.progress
        var evidence = (item.noteHistory ?? []).last(where: {
            !$0.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        })?.note ?? item.notes
        if isStep && item.progress >= 1 { evidence = "Completed step: \(item.title)" }
        if !evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            anchor.milestoneEvidence = evidence
        }
        let hasOutcome: Bool
        switch plan.outcomeMode {
        case .percentage:
            hasOutcome = isStep ? item.progress > (item.sessions.first?.startProgress ?? item.progress)
                : item.progress > anchor.progressBaseline
        case .milestone:
            hasOutcome = !(anchor.milestoneEvidence ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if anchor.activeSeconds >= Double(plan.minimumFocusMinutes * 60), hasOutcome {
            anchor.state = !isStep && item.progress >= 1 ? .completed : .valid
        }
        anchor.updatedAt = nowProvider()
        let saved = store.saveAnchor(anchor, projectToCalendar: false)
        if saved,
           (anchor.state == .valid || anchor.state == .completed),
           weeklyGoalMet(for: anchor) {
            _ = AchievementStore.shared.recordWeeklyAnchorGoal(
                weekID: anchor.weekCommitmentID,
                now: anchor.updatedAt
            )
        }
        return saved
    }

    func resolveConflict(_ replacement: LongTermAnchor) -> Bool {
        guard replacement.state == .planned || replacement.state == .needsReplan ||
                replacement.state == .missed else {
            return false
        }
        var value = replacement
        if replacement.state == .missed {
            value.id = UUID()
            value.recoveryOfAnchorID = replacement.id
            value.calendarEventID = nil
            value.stableIdentity = "taskreminder://long-term-anchor/\(value.id.uuidString)"
            value.activeSeconds = 0
            value.progressAfter = nil
            value.milestoneEvidence = nil
            value.sessionDedupeKeys = []
            value.createdAt = nowProvider()
        }
        value.state = .planned
        value.reminderCount = 0
        value.lastReminderAt = nil
        value.updatedAt = nowProvider()
        guard let plan = store.plans.first(where: { $0.id == value.planID }),
              anchorIsEligible(value, plan: plan, snapshots: store.externalCalendarEvents) else {
            return false
        }
        return store.saveAnchor(value)
    }

    /// Browsing is read-only and never replaces the scheduler's current-week context.
    func calendarEvents(for weekStart: Date) async throws -> [CalendarEventSnapshot] {
        let end = calendar.date(byAdding: .day, value: 7, to: weekStart)!
        return try await calendarService.fetchCalendarEvents(in: DateInterval(start: weekStart, end: end), selectedCalendarIDs: store.selectedCalendarIDs)
            .filter { !$0.isOwnedSchedule && !$0.isOwnedAnchor }
    }

    func refreshCalendar(for weekStart: Date? = nil) async {
        calendarRefreshGeneration += 1
        let generation = calendarRefreshGeneration
        let start = weekStart ?? LongTermPlanningRules.mondayStart(for: nowProvider(), calendar: calendar)
        let end = calendar.date(byAdding: .day, value: 7, to: start)
            ?? start.addingTimeInterval(7 * 24 * 60 * 60)
        calendarHealth = .syncing
        do {
            let snapshots = try await calendarService.fetchCalendarEvents(
                in: DateInterval(start: start, end: end),
                selectedCalendarIDs: store.selectedCalendarIDs
            )
            guard generation == calendarRefreshGeneration else { return }
            ownedReconciliationError = nil
            await reconcileOwnedCalendarChanges()
            guard generation == calendarRefreshGeneration else { return }
            store.setExternalCalendarEvents(snapshots)
            calendarHealth = ownedReconciliationError.map(QuickTodoCalendarSyncStatus.failed) ?? .synced
            candidateGapsByDay = calculateCandidateGaps(weekStart: start, snapshots: snapshots)
            detectConflicts(using: snapshots)
        } catch {
            guard generation == calendarRefreshGeneration else { return }
            // Local schedule and confirmed Anchors remain authoritative and visible while the
            // external source is degraded. We do not auto-move anything from incomplete data.
            store.setExternalCalendarEvents([], error: error)
            calendarHealth = .failed(error.localizedDescription)
            candidateGapsByDay = calculateCandidateGaps(weekStart: start, snapshots: [])
        }
    }

    private func reconcileOwnedCalendarChanges() async {
        if let service = calendarService as? any ScheduleCalendarServicing {
            for event in store.scheduleEvents {
                guard !store.hasPendingScheduleIntent(id: event.id) else { continue }
                do {
                    let snapshot = try await service.observeScheduleEvent(
                        eventID: event.calendarEventID,
                        stableIdentity: event.stableIdentity,
                        now: nowProvider()
                    )
                    store.importExternalScheduleChange(id: event.id, snapshot: snapshot)
                } catch {
                    // A failed read is degraded, not an external deletion.
                    ownedReconciliationError = error.localizedDescription
                }
            }
        }
        if let service = calendarService as? any LongTermAnchorCalendarServicing {
            for anchor in store.anchors {
                guard !store.hasPendingCalendarIntent(
                    coalescingKey: SyncOperationKey.longTermAnchorCalendar(anchor.id)
                ) else { continue }
                do {
                    let snapshot = try await service.observeLongTermAnchor(
                        eventID: anchor.calendarEventID,
                        stableIdentity: anchor.stableIdentity,
                        now: nowProvider()
                    )
                    store.importExternalAnchorChange(id: anchor.id, snapshot: snapshot)
                } catch {
                    ownedReconciliationError = error.localizedDescription
                }
            }
        }
    }

    func candidateGaps(on date: Date) -> [DateInterval] {
        candidateGapsByDay[calendar.startOfDay(for: date)] ?? []
    }

    func candidateGaps(
        on date: Date,
        for taskTypeListID: String,
        minimumMinutes: Int = 35
    ) -> [DateInterval] {
        candidateGaps(
            on: date,
            for: taskTypeListID,
            minimumMinutes: minimumMinutes,
            snapshots: store.externalCalendarEvents
        )
    }

    func protectedAnchor(on date: Date = Date()) -> LongTermAnchor? {
        let eligiblePlanIDs = Set(store.plans.filter { $0.state != .completed }.map(\.id))
        return store.anchors.first {
            calendar.isDate($0.startDate, inSameDayAs: date) &&
                eligiblePlanIDs.contains($0.planID) &&
                [.planned, .started].contains($0.state)
        }
    }

    private func allocateAnchors(
        plans: [LongTermPlan],
        commitments: [LongTermWeekCommitment],
        allocations: [UUID: Int],
        weekStart: Date,
        snapshots: [CalendarEventSnapshot]
    ) throws -> [LongTermAnchor] {
        let now = nowProvider()
        var availableDays = (0..<7).compactMap {
            calendar.date(byAdding: .day, value: $0, to: weekStart)
        }.filter { $0 >= calendar.startOfDay(for: now) }
        func gaps(on date: Date, for plan: LongTermPlan, typeID: String) -> [DateInterval] {
            candidateGaps(on: date, for: typeID, minimumMinutes: plan.minimumFocusMinutes + 10, snapshots: snapshots).compactMap { gap in
                let start = max(now, gap.start)
                guard gap.end.timeIntervalSince(start) >= Double((plan.minimumFocusMinutes + 10) * 60) else { return nil }
                return DateInterval(start: start, end: gap.end)
            }
        }
        var result: [LongTermAnchor] = []
        var planQueue: [LongTermPlan] = []
        var remaining = allocations
        while remaining.values.reduce(0, +) > 0 {
            for plan in plans where remaining[plan.id, default: 0] > 0 {
                planQueue.append(plan)
                remaining[plan.id, default: 0] -= 1
            }
        }
        for plan in planQueue {
            guard let typeID = plan.taskTypeListIdentifier,
                  let selected = availableDays.first(where: { !gaps(on: $0, for: plan, typeID: typeID).isEmpty }),
                  let gap = gaps(on: selected, for: plan, typeID: typeID).first,
                  let commitment = commitments.first(where: { $0.planID == plan.id }) else {
                throw LongTermPlanningError.insufficientDays
            }
            availableDays.removeAll { calendar.isDate($0, inSameDayAs: selected) }
            let bufferedStart = gap.start.addingTimeInterval(5 * 60)
            let end = min(
                bufferedStart.addingTimeInterval(Double(plan.minimumFocusMinutes * 60)),
                gap.end.addingTimeInterval(-5 * 60)
            )
            result.append(
                LongTermAnchor(
                    planID: plan.id,
                    weekCommitmentID: commitment.id,
                    reminderID: plan.reminderID,
                    title: plan.title,
                    startDate: bufferedStart,
                    endDate: end,
                    progressBaseline: commitment.progressBaseline
                )
            )
        }
        return result.sorted { $0.startDate < $1.startDate }
    }

    private func calculateCandidateGaps(
        weekStart: Date,
        snapshots: [CalendarEventSnapshot]
    ) -> [Date: [DateInterval]] {
        var result: [Date: [DateInterval]] = [:]
        let typeIDs = Set(store.availabilityBlocks.flatMap(\.taskTypeListIDs))
        for offset in 0..<7 {
            guard let date = calendar.date(byAdding: .day, value: offset, to: weekStart) else {
                continue
            }
            let gaps = typeIDs.flatMap {
                candidateGaps(
                    on: date,
                    for: $0,
                    minimumMinutes: 35,
                    snapshots: snapshots
                )
            }
            result[calendar.startOfDay(for: date)] = Array(
                Set(gaps.map { DateInterval(start: $0.start, end: $0.end) })
            ).sorted { $0.start < $1.start }
        }
        return result
    }

    private func candidateGaps(
        on date: Date,
        for taskTypeListID: String,
        minimumMinutes: Int,
        snapshots: [CalendarEventSnapshot]
    ) -> [DateInterval] {
        guard let activeRange = activeRange(on: date) else { return [] }
        let busy = busyIntervals(on: date, within: activeRange, snapshots: snapshots)
        return AvailabilityRules.matchingIntervals(
            for: taskTypeListID,
            on: date,
            blocks: store.availabilityBlocks,
            calendar: calendar
        ).compactMap { interval -> DateInterval? in
            let start = max(interval.start, activeRange.start)
            let end = min(interval.end, activeRange.end)
            return end > start ? DateInterval(start: start, end: end) : nil
        }.flatMap {
            CalendarAvailabilityCalculator.candidateGaps(
                activeRange: $0,
                busy: busy,
                minimumMinutes: minimumMinutes,
                maximumCount: .max
            )
        }
    }

    private func busyIntervals(
        on date: Date,
        within activeRange: DateInterval,
        snapshots: [CalendarEventSnapshot],
        excludingAnchorID: UUID? = nil
    ) -> [CalendarBusyInterval] {
        var busy = snapshots.filter {
            !$0.isFree && !$0.isOwnedSchedule && !$0.isOwnedAnchor &&
                $0.endDate > activeRange.start && $0.startDate < activeRange.end
        }.map {
            CalendarBusyInterval(
                startDate: $0.startDate,
                endDate: $0.endDate,
                sourceID: $0.eventID
            )
        }
        busy += localScheduleIntervals(on: date)
        busy += store.anchors.filter {
            $0.endDate > activeRange.start && $0.startDate < activeRange.end &&
                $0.id != excludingAnchorID &&
                $0.state != .missed && $0.state != .completed
        }.map {
            CalendarBusyInterval(
                startDate: $0.startDate,
                endDate: $0.endDate,
                sourceID: $0.id.uuidString
            )
        }
        return busy
    }

    private func localScheduleIntervals(on date: Date) -> [CalendarBusyInterval] {
        CalendarScheduleRules.occurrences(events: store.scheduleEvents, exceptions: store.scheduleExceptions, on: date, calendar: calendar).map {
            CalendarBusyInterval(startDate: $0.startDate, endDate: $0.endDate, sourceID: $0.event.id.uuidString)
        } + DailyPlanManager.shared.calendarBlocks(on: date).filter { $0.state != .completed && $0.state != .needsReplan }.map {
            CalendarBusyInterval(startDate: $0.startDate, endDate: $0.endDate, sourceID: $0.taskID)
        }
    }

    private func activeRange(on date: Date) -> DateInterval? {
        let settings = SettingsManager.shared.settings
        let startMinutes = settings.activeTimeStartMinutes ?? 0
        let endMinutes = settings.activeTimeEndMinutes ?? 1439
        guard startMinutes < endMinutes else { return nil }
        let start = calendar.date(
            bySettingHour: startMinutes / 60,
            minute: startMinutes % 60,
            second: 0,
            of: date
        )
        let end = calendar.date(
            bySettingHour: endMinutes / 60,
            minute: endMinutes % 60,
            second: 0,
            of: date
        )
        guard let start, let end, end > start else { return nil }
        return DateInterval(start: start, end: end)
    }

    private func updateExpiredAndConflictingAnchors(now: Date) {
        for var anchor in store.anchors where
            (anchor.state == .planned || anchor.state == .started) && now >= anchor.endDate {
            anchor.state = .missed
            anchor.updatedAt = now
            _ = store.saveAnchor(anchor, projectToCalendar: false)
        }
    }

    private func detectConflicts(using snapshots: [CalendarEventSnapshot]) {
        for var anchor in store.anchors where anchor.isManuallyScheduled != true && (anchor.state == .planned || anchor.state == .started) {
            let remainsEligible = store.plans.first(where: { $0.id == anchor.planID }).map {
                anchorIsEligible(anchor, plan: $0, snapshots: snapshots)
            } ?? false
            guard !remainsEligible else { continue }
            anchor.state = .needsReplan
            anchor.updatedAt = nowProvider()
            _ = store.saveAnchor(anchor, projectToCalendar: false)
        }
    }

    private func anchorIsEligible(
        _ anchor: LongTermAnchor,
        plan: LongTermPlan,
        snapshots: [CalendarEventSnapshot]
    ) -> Bool {
        guard let taskTypeListID = plan.taskTypeListIdentifier,
              let activeRange = activeRange(on: anchor.startDate) else {
            return false
        }
        return AvailabilityRules.canPlaceAnchor(
            DateInterval(start: anchor.startDate, end: anchor.endDate),
            taskTypeListID: taskTypeListID,
            blocks: store.availabilityBlocks,
            activeRange: activeRange,
            busy: busyIntervals(
            on: anchor.startDate,
            within: activeRange,
            snapshots: snapshots,
            excludingAnchorID: anchor.id
            ),
            calendar: calendar
        )
    }
}
