import Foundation
import CoreData

struct NewTaskClassificationQueue {
    private(set) var tasks: [TaskItem] = []
    private var transferTaskIDsInFlight: Set<String> = []

    var first: TaskItem? { tasks.first }
    var isEmpty: Bool { tasks.isEmpty }

    func contains(taskID: String) -> Bool {
        tasks.contains { $0.id == taskID }
    }

    @discardableResult
    mutating func enqueue(_ task: TaskItem) -> Bool {
        guard !tasks.contains(where: { $0.id == task.id }) else { return false }
        tasks.append(task)
        return true
    }

    mutating func remove(taskID: String) {
        tasks.removeAll { $0.id == taskID }
    }

    /// Rehydrates persisted IDs from the authoritative Reminder snapshot and preserves the
    /// persisted order. Tasks already queued during this process are kept after that order.
    mutating func restore(
        taskIDs: [String],
        availableTasks: [TaskItem],
        preserveUnlistedTasks: Bool = true
    ) {
        var taskByID = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
        for task in availableTasks {
            taskByID[task.id] = task
        }

        var seen = Set<String>()
        var restored: [TaskItem] = []
        for id in taskIDs where seen.insert(id).inserted {
            if let task = taskByID[id] {
                restored.append(task)
            }
        }
        if preserveUnlistedTasks {
            for task in tasks where seen.insert(task.id).inserted {
                restored.append(task)
            }
        }
        tasks = restored
    }

    mutating func beginTransfer(taskID: String) -> Bool {
        transferTaskIDsInFlight.insert(taskID).inserted
    }

    mutating func endTransfer(taskID: String) {
        transferTaskIDsInFlight.remove(taskID)
    }

    func isTransferInFlight(taskID: String) -> Bool {
        transferTaskIDsInFlight.contains(taskID)
    }
}

enum TaskSchedulerTickAction: Equatable {
    case presentClassification
    case waitForBlockingPopup
    case stopForSchedule
    case continueRegularScheduling
}

/// Classification is not Task-Type gated, but every automatic window still respects the
/// user's active hours and DND schedule.
struct TaskSchedulerTickPolicy {
    static func action(
        hasPendingClassification: Bool,
        hasBlockingPopup: Bool,
        isWithinActiveTime: Bool,
        isInDND: Bool
    ) -> TaskSchedulerTickAction {
        guard isWithinActiveTime, !isInDND else { return .stopForSchedule }
        guard !hasBlockingPopup else { return .waitForBlockingPopup }
        if hasPendingClassification { return .presentClassification }
        return .continueRegularScheduling
    }
}

@MainActor
class TaskScheduler: ObservableObject {
    static let shared = TaskScheduler()
    static let dailyPlanRetryInterval: TimeInterval = 60
    static let classificationSkipInterval: TimeInterval = 60 * 60

    typealias NowProvider = () -> Date
    typealias ClassificationMetadataLookup = (String) -> Bool
    typealias SnoozeDelayProvider = () -> Int
    typealias AvailabilityProvider = @MainActor () -> [AvailabilityBlock]
    
    private var mainTimer: Timer?
    private var dailyPlanRetryTimer: Timer?
    private var snoozedTasks: [String: Date] = [:]
    private var lastPopupTimes: [String: Date] = [:]
    private var newTaskQueue = NewTaskClassificationQueue()
    private var pendingClassificationTaskIDs: [String] = []
    private var classificationSnoozeDeadlines: [String: Date] = [:]
    private var dailyStateDate: Date
    private var blockingPopupsClearedObserver: NSObjectProtocol?
    private(set) var isRunning = false
    private var shouldShowDailyPlanAfterClassifications = false

    private let stateStore: SchedulerStateStoring
    private let stateMode: SchedulerStateExecutionMode
    private let nowProvider: NowProvider
    private let calendar: Calendar
    private let hasClassificationMetadata: ClassificationMetadataLookup
    private let snoozeDelayMinutes: SnoozeDelayProvider
    private let availabilityBlocks: AvailabilityProvider

    init(
        stateStore: SchedulerStateStoring = UserDefaultsSchedulerStateStore.shared,
        stateMode: SchedulerStateExecutionMode = ReliabilityFeatureFlags.shared.schedulerStateMode,
        nowProvider: @escaping NowProvider = { Date() },
        calendar: Calendar = .autoupdatingCurrent,
        hasClassificationMetadata: @escaping ClassificationMetadataLookup = { taskID in
            let request = NSFetchRequest<NSManagedObject>(entityName: "ReminderMetadata")
            request.predicate = NSPredicate(format: "reminderID == %@", taskID)
            request.fetchLimit = 1
            return ((try? CoreDataStack.shared.viewContext.count(for: request)) ?? 0) > 0
        },
        snoozeDelayMinutes: @escaping SnoozeDelayProvider = {
            SettingsManager.shared.settings.snoozeDelayMinutes
        },
        availabilityBlocks: @escaping AvailabilityProvider = {
            LongTermStore.shared.availabilityBlocks
        }
    ) {
        self.stateStore = stateStore
        self.stateMode = stateMode
        self.nowProvider = nowProvider
        self.calendar = calendar
        self.hasClassificationMetadata = hasClassificationMetadata
        self.snoozeDelayMinutes = snoozeDelayMinutes
        self.availabilityBlocks = availabilityBlocks
        self.dailyStateDate = nowProvider()

        if stateMode == .restore {
            restorePersistedTaskState()
        }
    }
    
    func start() {
        stop()
        isRunning = true
        refreshDailyStateIfNeeded(at: nowProvider())
        hydratePersistedClassifications(
            from: ReminderSyncEngine.shared.allTasks,
            pruneMissing: false
        )
        blockingPopupsClearedObserver = NotificationCenter.default.addObserver(
            forName: .taskReminderBlockingPopupsDidClear,
            object: AlertWindowController.shared,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.showNextTaskForm()
                self?.presentDeferredDailyPlanIfPossible()
            }
        }
        mainTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.evaluateNow() }
        }
        mainTimer?.tolerance = 10
        RunLoop.main.add(mainTimer!, forMode: .common)
        dailyPlanRetryTimer = Timer.scheduledTimer(
            withTimeInterval: Self.dailyPlanRetryInterval,
            repeats: true
        ) { [weak self] _ in
            Task { @MainActor in
                self?.scheduleDailyPlanAfterClassifications()
            }
        }
        dailyPlanRetryTimer?.tolerance = 5
        RunLoop.main.add(dailyPlanRetryTimer!, forMode: .common)
        showNextTaskForm()
    }
    
    func stop() {
        isRunning = false
        mainTimer?.invalidate()
        mainTimer = nil
        dailyPlanRetryTimer?.invalidate()
        dailyPlanRetryTimer = nil
        if let blockingPopupsClearedObserver {
            NotificationCenter.default.removeObserver(blockingPopupsClearedObserver)
            self.blockingPopupsClearedObserver = nil
        }
        persistTaskState()
    }
    
    func enqueueNewTask(_ task: TaskItem) {
        let wasQueued = newTaskQueue.contains(taskID: task.id)
        hydratePersistedClassifications(
            from: ReminderSyncEngine.shared.allTasks,
            pruneMissing: false
        )
        let didEnqueue = newTaskQueue.enqueue(task)
        let becameAvailable = !wasQueued && newTaskQueue.contains(taskID: task.id)
        if !pendingClassificationTaskIDs.contains(task.id) {
            pendingClassificationTaskIDs.append(task.id)
        }
        newTaskQueue.restore(
            taskIDs: pendingClassificationTaskIDs,
            availableTasks: [task]
        )
        guard didEnqueue || becameAvailable else { return }
        persistTaskState()
        showNextTaskForm()
    }

    /// Rebuilds persisted classification work after the initial Reminder snapshot is ready.
    /// Calling this before that point is intentionally avoided because an empty, not-yet-loaded
    /// snapshot must not be interpreted as deletion of every queued Reminder.
    func restoreState(availableTasks: [TaskItem]) {
        guard stateMode == .restore else { return }
        let now = nowProvider()
        let availableIDs = Set(availableTasks.map(\.id))
        snoozedTasks = snoozedTasks.filter {
            availableIDs.contains($0.key) && $0.value > now
        }
        lastPopupTimes = lastPopupTimes.filter { availableIDs.contains($0.key) }
        classificationSnoozeDeadlines = classificationSnoozeDeadlines.filter {
            availableIDs.contains($0.key) && $0.value > now
        }
        let unclassifiedTasks = availableTasks.filter {
            !hasClassificationMetadata($0.id)
        }
        hydratePersistedClassifications(from: unclassifiedTasks, pruneMissing: true)
    }
    
    private func showNextTaskForm() {
        let now = nowProvider()
        guard isRunning,
              automaticPresentationAllowed,
              hasUsableReminderSnapshot,
              CalendarDetector.shared.isWithinActiveTime(date: now),
              !CalendarDetector.shared.isInDNDPeriod(date: now) else { return }
        guard let task = nextEligibleClassificationTask(at: now) else { return }
        guard !newTaskQueue.isTransferInFlight(taskID: task.id) else { return }
        guard !AlertWindowController.shared.hasBlockingPopup() else { return }
        AlertWindowController.shared.showTaskForm(
            for: task,
            onSave: { [weak self] t, longTermDraft in
                guard ReminderSyncEngine.shared.updateTask(
                    t,
                    status: t.status,
                    longTermDraft: longTermDraft
                ) else {
                    return false
                }
                self?.finishNewTaskClassification(taskID: t.id)
                return true
            },
            onMoveToQuickTodos: { [weak self] in
                guard let self,
                      self.newTaskQueue.beginTransfer(taskID: task.id) else { return }
                defer { self.newTaskQueue.endTransfer(taskID: task.id) }
                _ = try await TaskToQuickTodoTransferService.shared.move(task)
                ReminderSyncEngine.shared.removeTransferredTask(task)
                self.finishNewTaskClassification(taskID: task.id, deferPresentation: true)
            },
            onSkip: { [weak self] in
                self?.skipNewTaskClassification(taskID: task.id)
            }
        )
    }

    func skipNewTaskClassification(taskID: String) {
        guard pendingClassificationTaskIDs.contains(taskID),
              newTaskQueue.contains(taskID: taskID) else { return }
        classificationSnoozeDeadlines[taskID] = nowProvider()
            .addingTimeInterval(Self.classificationSkipInterval)
        persistTaskState()
        showNextTaskForm()
        presentDeferredDailyPlanIfPossible()
    }

    private func finishNewTaskClassification(
        taskID: String,
        deferPresentation: Bool = false
    ) {
        newTaskQueue.remove(taskID: taskID)
        pendingClassificationTaskIDs.removeAll { $0 == taskID }
        classificationSnoozeDeadlines.removeValue(forKey: taskID)
        persistTaskState()
        if deferPresentation {
            DispatchQueue.main.async { [weak self] in
                self?.showNextTaskForm()
                self?.presentDeferredDailyPlanIfPossible()
            }
        } else {
            showNextTaskForm()
            presentDeferredDailyPlanIfPossible()
        }
    }
    
    func showCurrentTasks() {
        DashboardWindowController.shared.showWindow()
    }
    
    func showDailyPlanIfNeeded() {
        let now = nowProvider()
        guard DailyPlanManager.shared.shouldShowPlanToday(),
              CalendarDetector.shared.isWithinActiveTime(date: now),
              !CalendarDetector.shared.isInDNDPeriod(date: now) else { return }
        guard !hasEligibleClassification(at: now),
              !AlertWindowController.shared.hasBlockingPopup() else { return }
        showDailyPlan()
    }

    /// Records startup's Daily Plan intent without competing with classification forms. The plan
    /// is shown only after the queue drains and lifecycle readiness permits automatic UI.
    func scheduleDailyPlanAfterClassifications() {
        guard !DailyPlanManager.shared.hasShownPlanToday else {
            shouldShowDailyPlanAfterClassifications = false
            return
        }
        shouldShowDailyPlanAfterClassifications = true
        presentDeferredDailyPlanIfPossible()
    }

    /// Re-evaluates work that was deliberately held while startup or wake reconciliation ran.
    func resumeAutomaticPresentation() {
        guard isRunning, automaticPresentationAllowed else { return }
        showNextTaskForm()
        presentDeferredDailyPlanIfPossible()
        evaluateNow()
    }
    
    func showDailyPlan() {
        let protectedAnchor = LongTermCoordinator.shared.protectedAnchor()
        let maximumShortTermTasks = protectedAnchor == nil ? 5 : 4
        let tasks = TaskRanker.shared.sortTasks(ReminderSyncEngine.shared.allTasks).filter {
            !$0.isCompleted && $0.reminderID != protectedAnchor?.reminderID
        }
        let hasSavedPlan = !DailyPlanManager.shared.todayTaskIDs.isEmpty
        let plan = hasSavedPlan
            ? (
                today: Array(DailyPlanManager.shared.plannedTasks(from: tasks).prefix(maximumShortTermTasks)),
                later: DailyPlanManager.shared.otherTasks(from: tasks)
            )
            : DailyPlanManager.shared.defaultPlan(from: tasks, maximumTasks: maximumShortTermTasks)
        if !hasSavedPlan {
            DailyPlanManager.shared.saveTodayTaskIDs(plan.today.map(\.id))
        }
        AlertWindowController.shared.showDailyPlan(
            today: plan.today,
            later: plan.later,
            protectedAnchor: protectedAnchor
        ) { selectedTasks in
            DailyPlanManager.shared.saveTodayTaskIDs(
                Array(selectedTasks.prefix(maximumShortTermTasks)).map(\.id)
            )
        }
        DailyPlanManager.shared.markPlanShown()
    }
    
    @discardableResult
    func snooze(task: TaskItem) -> Bool {
        let previousProgress = currentTask(for: task.id)?.progress ?? task.progress
        guard ReminderSyncEngine.shared.updateTask(task, status: task.status) else { return false }
        _ = BehaviorAnalyticsStore.shared.recordProgress(
            task: task,
            previousProgress: previousProgress
        )
        BehaviorAnalyticsStore.shared.recordSnooze(task: task)
        let snoozeUntil = configuredSnoozeDeadline(after: nowProvider())
        DailyPlanManager.shared.globalSnoozeUntil = snoozeUntil
        snoozedTasks[task.id] = snoozeUntil
        persistTaskState()
        return true
    }
    
    @discardableResult
    func startTask(_ task: TaskItem) -> Bool {
        startTask(task, longTermAnchorID: nil)
    }

    @discardableResult
    func startTask(_ task: TaskItem, longTermAnchorID: UUID?) -> Bool {
        let previousProgress = currentTask(for: task.id)?.progress ?? task.progress
        guard ReminderSyncEngine.shared.updateTask(task, status: .inProgress) else { return false }
        _ = BehaviorAnalyticsStore.shared.recordProgress(
            task: task,
            previousProgress: previousProgress
        )
        let alreadyOpen = MiniProgressController.shared.hasMiniWindow(for: task.id)
        let didShow = MiniProgressController.shared.show(
            title: task.title, id: task.id,
            progress: task.progress,
            estimatedMinutes: task.durationMinutes,
            type: .task,
            longTermAnchorID: longTermAnchorID,
            reminderListIdentifier: task.reminderListIdentifier
        )
        if didShow && !alreadyOpen {
            BehaviorAnalyticsStore.shared.beginTimedSession(for: task.id)
        }
        return true
    }
    
    func updateProgress(
        for taskID: String,
        progress: Double,
        cumulativeActiveSeconds: TimeInterval? = nil
    ) {
        guard let task = ReminderSyncEngine.shared.allTasks.first(where: { $0.id == taskID }) else { return }
        guard abs(task.progress - progress) > 0.0001 else { return }
        var updatedTask = task
        updatedTask.progress = progress
        updateTask(
            updatedTask,
            status: .inProgress,
            cumulativeActiveSeconds: cumulativeActiveSeconds
        )
    }

    @discardableResult
    func updateFromMiniProgress(
        for taskID: String,
        item: MiniProgressItem
    ) -> Bool {
        guard var task = currentTask(for: taskID) else { return false }
        let previousTask = task
        task.progress = item.progress
        task.mergeProgressNotes(item.noteHistory ?? [])
        if task == previousTask {
            let sessionID = BehaviorAnalyticsStore.shared.timedSessionID(for: taskID)?.uuidString
            _ = BehaviorAnalyticsStore.shared.recordProgress(
                task: task,
                previousProgress: previousTask.progress,
                cumulativeActiveSeconds: item.elapsedTime
            )
            _ = AchievementStore.shared.evaluate(
                focusSessionID: sessionID,
                focusSessionSeconds: item.elapsedTime
            )
            return true
        }
        return updateTask(
            task,
            status: .inProgress,
            cumulativeActiveSeconds: item.elapsedTime,
            closeMiniProgressOnCompletion: false
        )
    }
    
    @discardableResult
    func updateTask(
        _ task: TaskItem,
        status: TaskStatus = .inProgress,
        cumulativeActiveSeconds: TimeInterval? = nil,
        closeMiniProgressOnCompletion: Bool = true
    ) -> Bool {
        if task.progress >= 1.0 {
            return completeTask(
                task,
                cumulativeActiveSeconds: cumulativeActiveSeconds,
                closeMiniProgress: closeMiniProgressOnCompletion
            )
        }
        let previousProgress = currentTask(for: task.id)?.progress ?? task.progress
        guard ReminderSyncEngine.shared.updateTask(task, status: status) else { return false }
        let sessionID = BehaviorAnalyticsStore.shared.timedSessionID(for: task.id)?.uuidString
        _ = BehaviorAnalyticsStore.shared.recordProgress(
            task: task,
            previousProgress: previousProgress,
            cumulativeActiveSeconds: cumulativeActiveSeconds
        )
        _ = AchievementStore.shared.evaluate(
            focusSessionID: sessionID,
            focusSessionSeconds: cumulativeActiveSeconds
        )
        DailyPlanManager.shared.recentlyProgressedTaskID = task.id
        return true
    }
    
    @discardableResult
    func completeTask(
        _ task: TaskItem,
        cumulativeActiveSeconds: TimeInterval? = nil,
        closeMiniProgress: Bool = true
    ) -> Bool {
        let previousProgress = currentTask(for: task.id)?.progress ?? task.progress
        let sessionID = BehaviorAnalyticsStore.shared.timedSessionID(for: task.id)?.uuidString
        let completionCorrelationID = UUID()
        guard ReminderSyncEngine.shared.completeTask(
            task,
            completionCorrelationID: completionCorrelationID
        ) else { return false }
        BehaviorAnalyticsStore.shared.recordTaskCompletion(
            task: task,
            previousProgress: previousProgress,
            cumulativeActiveSeconds: cumulativeActiveSeconds,
            completionCorrelationID: completionCorrelationID
        )
        _ = LongTermStore.shared.markPlanCompleted(reminderID: task.reminderID)
        let showedAchievement = AchievementStore.shared.evaluate(
            completingTaskID: task.id,
            focusSessionID: sessionID,
            focusSessionSeconds: cumulativeActiveSeconds
        )
        if closeMiniProgress {
            MiniProgressController.shared.closeWindow(id: task.id)
        }
        if !showedAchievement {
            AlertWindowController.shared.showCelebration(after: 0.25, reminderListIdentifier: task.reminderListIdentifier)
        }
        return true
    }
    
    func clearDailyState() {
        snoozedTasks.removeAll()
        dailyStateDate = nowProvider()
        persistTaskState()
        DailyPlanManager.shared.clearDailyState()
    }
    
    /// Evaluates reminder eligibility immediately without requiring the app or Dashboard to be
    /// active. Window activation remains confined to the presentation path when a reminder is due.
    func evaluateNow() {
        let now = nowProvider()
        refreshDailyStateIfNeeded(at: now)
        guard automaticPresentationAllowed else { return }
        guard hasUsableReminderSnapshot else {
            // Without a trustworthy task snapshot, an empty task array cannot prove that the user
            // is free. Fixed preferred-time habit windows remain safe and useful, however.
            guard CalendarDetector.shared.isWithinActiveTime(date: now),
                  !CalendarDetector.shared.isInDNDPeriod(date: now),
                  !AlertWindowController.shared.hasBlockingPopup() else { return }
            if MiniProgressController.shared.hasActiveTaskWindow(),
               DailyPlanManager.shared.globalSnoozeUntil == nil {
                return
            }
            HabitScheduler.shared.checkHabits(
                tasks: [],
                allowFreePeriodInference: false
            )
            return
        }
        hydratePersistedClassifications(
            from: ReminderSyncEngine.shared.allTasks,
            pruneMissing: false
        )
        let action = TaskSchedulerTickPolicy.action(
            hasPendingClassification: hasEligibleClassification(at: now),
            hasBlockingPopup: AlertWindowController.shared.hasBlockingPopup(),
            isWithinActiveTime: CalendarDetector.shared.isWithinActiveTime(date: now),
            isInDND: CalendarDetector.shared.isInDNDPeriod(date: now)
        )
        switch action {
        case .presentClassification:
            showNextTaskForm()
            return
        case .waitForBlockingPopup, .stopForSchedule:
            return
        case .continueRegularScheduling:
            break
        }
        if DailyPlanManager.shared.globalSnoozeUntil != nil {
            HabitScheduler.shared.checkHabits(tasks: ReminderSyncEngine.shared.allTasks)
            return
        }
        if MiniProgressController.shared.hasActiveTaskWindow() {
            return
        }
        let tasks = ReminderSyncEngine.shared.allTasks
        let plannedIDs = DailyPlanManager.shared.todayTaskIDs
        let pool = plannedIDs.isEmpty ? tasks : tasks.filter { plannedIDs.contains($0.id) }
        let candidates = TaskRanker.shared.activeReminderCandidates(pool)
            .filter {
                AvailabilityRules.isEligible(
                    taskTypeListID: $0.reminderListIdentifier,
                    at: now,
                    blocks: availabilityBlocks(),
                    calendar: calendar
                )
            }
        guard !candidates.isEmpty else {
            HabitScheduler.shared.checkHabits(tasks: tasks)
            return
        }
        
        for task in candidates {
            if DailyPlanManager.shared.recentlyProgressedTaskID == task.id {
                DailyPlanManager.shared.recentlyProgressedTaskID = nil
                continue
            }
            if let snoozeUntil = snoozedTasks[task.id], now < snoozeUntil { continue }
            let interval = reminderInterval(for: task, at: now)
            if let lastTime = lastPopupTimes[task.id],
               now.timeIntervalSince(lastTime) < TimeInterval(interval * 60) { continue }
            if MiniProgressController.shared.hasMiniWindow(for: task.id) { continue }
            showTaskPopup(task: task)
            lastPopupTimes[task.id] = now
            persistTaskState()
            return
        }
        
        HabitScheduler.shared.checkHabits(tasks: tasks)
    }

    private func presentDeferredDailyPlanIfPossible() {
        guard shouldShowDailyPlanAfterClassifications,
              isRunning,
              automaticPresentationAllowed,
              hasUsableReminderSnapshot,
              !hasEligibleClassification(at: nowProvider()),
              !AlertWindowController.shared.hasBlockingPopup() else { return }
        shouldShowDailyPlanAfterClassifications = false
        showDailyPlanIfNeeded()
    }

    private var automaticPresentationAllowed: Bool {
        !ReliabilityFeatureFlags.shared.readinessGateEnabled ||
            AppHealthState.shared.canPresentAutomatically
    }

    private var hasUsableReminderSnapshot: Bool {
        !ReliabilityFeatureFlags.shared.readinessGateEnabled ||
            AppHealthState.shared.hasReminderSnapshot
    }
    
    private func reminderInterval(for task: TaskItem, at date: Date) -> Int {
        let base = TaskRanker.shared.reminderIntervalMinutes(for: task)
        if CalendarDetector.shared.isWeekend(date: date) && SettingsManager.shared.settings.weekendMode {
            return base * 2
        }
        return base
    }
    
    private func showTaskPopup(task: TaskItem) {
        AlertWindowController.shared.showTaskAlert(
            for: task,
            onStart: { [weak self] t in self?.startTask(t) ?? false },
            onUpdate: { [weak self] t in self?.updateTask(t) ?? false },
            onSnooze: { [weak self] t in self?.snooze(task: t) ?? false },
            onComplete: { [weak self] t in self?.completeTask(t) ?? false }
        )
    }

    func showLongTermAnchor(_ anchor: LongTermAnchor, task: TaskItem) {
        AlertWindowController.shared.showTaskAlert(
            for: task,
            onStart: { [weak self] value in
                self?.startTask(value, longTermAnchorID: anchor.id) ?? false
            },
            onUpdate: { [weak self] value in self?.updateTask(value) ?? false },
            onSnooze: { [weak self] value in self?.snooze(task: value) ?? false },
            onComplete: { [weak self] value in self?.completeTask(value) ?? false }
        )
    }

    private func currentTask(for id: String) -> TaskItem? {
        ReminderSyncEngine.shared.allTasks.first { $0.id == id }
    }

    private func restorePersistedTaskState() {
        let now = nowProvider()
        let snapshot = stateStore.update { snapshot in
            snapshot.normalize(for: now, calendar: calendar)
            snapshot.taskSnoozeDeadlines = snapshot.taskSnoozeDeadlines.filter {
                $0.value > now
            }
        }
        dailyStateDate = snapshot.dailyStateDate
        snoozedTasks = snapshot.taskSnoozeDeadlines
        lastPopupTimes = snapshot.taskLastPopupTimes
        pendingClassificationTaskIDs = snapshot.pendingClassificationTaskIDs
        classificationSnoozeDeadlines = snapshot.classificationSnoozeDeadlines
    }

    private func refreshDailyStateIfNeeded(at now: Date) {
        guard !calendar.isDate(dailyStateDate, inSameDayAs: now) else { return }
        dailyStateDate = now
        snoozedTasks.removeAll()
        persistTaskState(now: now)
    }

    private func hydratePersistedClassifications(
        from availableTasks: [TaskItem],
        pruneMissing: Bool
    ) {
        guard stateMode == .restore else { return }
        if pruneMissing {
            let availableIDs = Set(availableTasks.map(\.id))
            pendingClassificationTaskIDs.removeAll { !availableIDs.contains($0) }
            let pendingIDs = Set(pendingClassificationTaskIDs)
            classificationSnoozeDeadlines = classificationSnoozeDeadlines.filter {
                pendingIDs.contains($0.key)
            }
        }
        newTaskQueue.restore(
            taskIDs: pendingClassificationTaskIDs,
            availableTasks: availableTasks,
            preserveUnlistedTasks: !pruneMissing
        )
        if pruneMissing {
            persistTaskState()
        }
    }

    private func persistTaskState(now: Date? = nil) {
        guard stateMode != .memoryOnly else { return }
        let currentDate = now ?? nowProvider()
        if !calendar.isDate(dailyStateDate, inSameDayAs: currentDate) {
            dailyStateDate = currentDate
            snoozedTasks.removeAll()
        }
        let currentSnoozes = snoozedTasks
        let currentPopupTimes = lastPopupTimes
        let currentClassificationIDs = pendingClassificationTaskIDs
        let currentClassificationSnoozes = classificationSnoozeDeadlines
        _ = stateStore.update { snapshot in
            snapshot.normalize(for: currentDate, calendar: calendar)
            snapshot.taskSnoozeDeadlines = currentSnoozes
            snapshot.taskLastPopupTimes = currentPopupTimes
            snapshot.pendingClassificationTaskIDs = currentClassificationIDs
            snapshot.classificationSnoozeDeadlines = currentClassificationSnoozes
        }
    }

    private func nextEligibleClassificationTask(at now: Date) -> TaskItem? {
        newTaskQueue.tasks.first { task in
            classificationIsEligible(taskID: task.id, at: now)
        }
    }

    private func classificationIsEligible(taskID: String, at now: Date) -> Bool {
        guard let deadline = classificationSnoozeDeadlines[taskID] else { return true }
        return now >= deadline
    }

    private func hasEligibleClassification(at now: Date) -> Bool {
        nextEligibleClassificationTask(at: now) != nil
    }

    // Internal diagnostics keep persistence tests independent from AppKit presentation.
    func snoozeDeadline(for taskID: String) -> Date? {
        snoozedTasks[taskID]
    }

    func lastPopupTime(for taskID: String) -> Date? {
        lastPopupTimes[taskID]
    }

    func configuredSnoozeDeadline(after date: Date) -> Date {
        date.addingTimeInterval(TimeInterval(max(snoozeDelayMinutes(), 1) * 60))
    }

    func classificationSnoozeDeadline(for taskID: String) -> Date? {
        classificationSnoozeDeadlines[taskID]
    }

    func eligibleClassificationTaskIDs(at date: Date) -> [String] {
        newTaskQueue.tasks.compactMap { task in
            classificationIsEligible(taskID: task.id, at: date) ? task.id : nil
        }
    }

    var queuedClassificationTaskIDs: [String] {
        newTaskQueue.tasks.map(\.id)
    }
}
