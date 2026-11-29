import Foundation
import CoreData
import Combine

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
    case presentPlannedReminder
    case presentClassification
    case waitForBlockingPopup
    case stopForSchedule
    case continueRegularScheduling
}

/// Explicit plans take priority over classification and active hours. DND still silences alerts.
struct TaskSchedulerTickPolicy {
    static func action(
        hasPendingClassification: Bool,
        hasBlockingPopup: Bool,
        isWithinActiveTime: Bool,
        isInDND: Bool,
        hasPlannedReminder: Bool = false
    ) -> TaskSchedulerTickAction {
        if hasPlannedReminder && !isInDND {
            return hasBlockingPopup ? .waitForBlockingPopup : .presentPlannedReminder
        }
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
    
    private var plannedTaskTimer: Timer?
    private var calendarPlanObserver: AnyCancellable?
    private var presentedPlanBlocks: [String: DailyPlanBlock] = [:]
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
                self?.evaluateNow()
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
        calendarPlanObserver = DailyPlanManager.shared.$calendarRevision.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.evaluateNow() }
        }
        armPlannedTaskTimer()
        showNextTaskForm()
    }
    
    func stop() {
        isRunning = false
        plannedTaskTimer?.invalidate(); plannedTaskTimer = nil
        calendarPlanObserver?.cancel(); calendarPlanObserver = nil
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
        guard task.hierarchy?.parentID == nil else { return }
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
        // Reminder snooze does not postpone the initial review of a new task.
        let now = nowProvider()
        guard isRunning,
              automaticPresentationAllowed,
              hasUsableReminderSnapshot,
              !DailyPlanManager.shared.hasActiveCalendarBlock(at: now),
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
              DailyPlanManager.shared.globalSnoozeUntil == nil,
              !DailyPlanManager.shared.hasActiveCalendarBlock(at: now),
              CalendarDetector.shared.isWithinActiveTime(date: now),
              !CalendarDetector.shared.isInDNDPeriod(date: now) else { return }
        guard !hasEligibleClassification(at: now),
              !AlertWindowController.shared.hasBlockingPopup(),
              !WeeklyCalendarWindowController.shared.isVisible else { return }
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
        WeeklyCalendarWindowController.shared.showWindow(on: nowProvider(), view: .day, showTasks: true)
        DailyPlanManager.shared.markPlanShown()
    }
    
    @discardableResult
    func snooze(task: TaskItem, forMinutes minutes: Int, plannedBlockID: String? = nil) -> Bool {
        let familyID = ReminderSyncEngine.shared.groupID(for: task.id)
        let now = nowProvider()
        let deadline = Self.snoozeDeadline(after: now, minutes: minutes)
        if let plannedBlockID {
            guard let block = DailyPlanManager.shared.scheduledBlock(id: plannedBlockID),
                  block.taskID == task.id || block.taskID == familyID,
                  block.state == .pending, now >= block.startDate, deadline < block.endDate
            else { return false }
        }
        let previousProgress = currentTask(for: task.id)?.progress ?? task.progress
        guard ReminderSyncEngine.shared.updateTask(task, status: task.status) else { return false }
        _ = BehaviorAnalyticsStore.shared.recordProgress(
            task: task,
            previousProgress: previousProgress
        )
        BehaviorAnalyticsStore.shared.recordSnooze(task: task)
        if let plannedBlockID {
            return DailyPlanManager.shared.snoozeScheduledBlock(id: plannedBlockID, until: deadline)
        }
        snoozedTasks[familyID] = deadline
        DailyPlanManager.shared.globalSnoozeUntil = max(
            DailyPlanManager.shared.globalSnoozeUntil ?? deadline,
            deadline
        )
        lastPopupTimes.removeValue(forKey: familyID)
        persistTaskState()
        return true
    }
    
    /// Waits one normal interval after work on a task instead of reminding again immediately.
    func restartReminderInterval(for taskID: String) {
        lastPopupTimes[ReminderSyncEngine.shared.groupID(for: taskID)] = nowProvider()
        persistTaskState()
    }

    @discardableResult
    func startTask(_ task: TaskItem) -> Bool {
        startTask(task, longTermAnchorID: nil)
    }

    @discardableResult
    func startTask(_ requested: TaskItem, longTermAnchorID: UUID?, plannedBlockID: String? = nil) -> Bool {
        guard let current = currentTask(for: requested.id), !current.isCompleted else { return false }
        let task = current.nextStep ?? requested
        let familyID = ReminderSyncEngine.shared.groupID(for: task.id)
        let planned: DailyPlanBlock?
        if let plannedBlockID {
            guard longTermAnchorID == nil,
                  let block = DailyPlanManager.shared.scheduledBlock(id: plannedBlockID),
                  block.taskID == task.id || block.taskID == familyID,
                  [.pending, .started].contains(block.state)
            else { return false }
            planned = block
        } else {
            planned = nil
        }
        let anchor = longTermAnchorID.flatMap { id in LongTermStore.shared.anchors.first { $0.id == id } }
        if longTermAnchorID != nil && anchor == nil { return false }
        let windows = MiniProgressController.shared
        let openSession = windows.activeItem(for: task.id)
        if let openSession {
            guard planned == nil || openSession.plannedBlockID == plannedBlockID else { return false }
            guard longTermAnchorID == nil || openSession.longTermAnchorID == longTermAnchorID else { return false }
        }
        let scheduledMinutes = anchor.map { max(1, Int($0.endDate.timeIntervalSince($0.startDate) / 60)) }
            ?? planned?.durationMinutes
        let previousProgress = currentTask(for: task.id)?.progress ?? task.progress
        guard ReminderSyncEngine.shared.updateTask(task, status: .inProgress) else { return false }
        _ = BehaviorAnalyticsStore.shared.recordProgress(
            task: task,
            previousProgress: previousProgress
        )
        let didShow = windows.show(
            title: task.focusTitle, id: task.id,
            progress: task.progress,
            estimatedMinutes: scheduledMinutes ?? task.durationMinutes,
            type: .task,
            longTermAnchorID: longTermAnchorID,
            reminderListIdentifier: task.reminderListIdentifier,
            scheduledWorkMinutes: scheduledMinutes,
            plannedBlockID: plannedBlockID
        )
        if didShow && openSession == nil { BehaviorAnalyticsStore.shared.beginTimedSession(for: task.id) }
        if didShow, let planned { DailyPlanManager.shared.markScheduledState(blockID: planned.id, state: .started) }
        return didShow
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
        DailyPlanManager.shared.recentlyProgressedTaskID = ReminderSyncEngine.shared.groupID(for: task.id)
        restartReminderInterval(for: task.id)
        return true
    }
    
    @discardableResult
    func completeTask(
        _ task: TaskItem,
        cumulativeActiveSeconds: TimeInterval? = nil,
        closeMiniProgress: Bool = true,
        plannedBlockID: String? = nil
    ) -> Bool {
        let familyID = ReminderSyncEngine.shared.groupID(for: task.id)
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
        if let blockID = MiniProgressController.shared.activeItem(for: task.id)?.plannedBlockID ?? plannedBlockID {
            DailyPlanManager.shared.markScheduledState(blockID: blockID, state: .completed)
        }
        if familyID != task.id {
            // A finished step completes its focus session, not the big task or its remaining work.
            DailyPlanManager.shared.recentlyProgressedTaskID = familyID
        }
        _ = LongTermStore.shared.markPlanCompleted(reminderID: task.reminderID)
        let showedAchievement = AchievementStore.shared.evaluate(
            completingTaskID: task.id,
            focusSessionID: sessionID,
            focusSessionSeconds: cumulativeActiveSeconds
        )
        if closeMiniProgress {
            MiniProgressController.shared.closeWindow(id: task.id)
        }
        if !showedAchievement && task.hierarchy?.parentID == nil {
            AlertWindowController.shared.showCelebration(after: 0.25, reminderListIdentifier: task.reminderListIdentifier)
        }
        return true
    }
    
    func clearDailyState() {
        let now = nowProvider()
        snoozedTasks = snoozedTasks.filter { $0.value > now }
        dailyStateDate = now
        persistTaskState()
        DailyPlanManager.shared.clearDailyState()
    }
    
    /// Evaluates reminder eligibility immediately without requiring the app or Dashboard to be
    /// active. Window activation remains confined to the presentation path when a reminder is due.
    func evaluateNow() {
        let now = nowProvider()
        defer { armPlannedTaskTimer() }
        refreshDailyStateIfNeeded(at: now)
        if hasUsableReminderSnapshot {
            DailyPlanManager.shared.reconcileCalendarPlan(tasks: ReminderSyncEngine.shared.allTasks, at: now)
            for (id, presented) in presentedPlanBlocks {
                let current = DailyPlanManager.shared.scheduledBlock(id: presented.id)
                if current?.state != .pending || current?.startDate != presented.startDate || current?.durationMinutes != presented.durationMinutes || now >= presented.endDate {
                    AlertWindowController.shared.closePopup(for: id)
                    presentedPlanBlocks.removeValue(forKey: id)
                }
            }
        }
        guard automaticPresentationAllowed else { return }
        guard hasUsableReminderSnapshot else {
            // Without a trustworthy task snapshot, an empty task array cannot prove that the user
            // is free. Fixed preferred-time habit windows remain safe and useful, however.
            guard CalendarDetector.shared.isWithinActiveTime(date: now),
                  !CalendarDetector.shared.isInDNDPeriod(date: now),
                  DailyPlanManager.shared.globalSnoozeUntil == nil,
                  !AlertWindowController.shared.hasBlockingPopup() else { return }
            if MiniProgressController.shared.hasActiveTaskWindow() {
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
        let plannedBlock = DailyPlanManager.shared.nextScheduledBlock(at: now)
        let action = TaskSchedulerTickPolicy.action(
            hasPendingClassification: hasEligibleClassification(at: now),
            hasBlockingPopup: AlertWindowController.shared.hasBlockingPopup(),
            isWithinActiveTime: CalendarDetector.shared.isWithinActiveTime(date: now),
            isInDND: CalendarDetector.shared.isInDNDPeriod(date: now),
            hasPlannedReminder: plannedBlock != nil
        )
        switch action {
        case .presentPlannedReminder:
            if let block = plannedBlock,
               let task = ReminderSyncEngine.shared.task(withID: block.taskID),
               !MiniProgressController.shared.hasActiveTaskWindow(),
               !MiniProgressController.shared.hasMiniWindow(for: task.id),
               showTaskPopup(task: task, plannedBlock: block) {
                presentedPlanBlocks[task.id] = block
                DailyPlanManager.shared.markScheduledNotification(block, at: now)
            }
            return
        case .presentClassification:
            showNextTaskForm()
            return
        case .waitForBlockingPopup, .stopForSchedule:
            return
        case .continueRegularScheduling:
            break
        }
        guard DailyPlanManager.shared.globalSnoozeUntil == nil else { return }
        if MiniProgressController.shared.hasActiveTaskWindow() {
            return
        }
        let tasks = ReminderSyncEngine.shared.automaticTasks
        guard !DailyPlanManager.shared.hasActiveCalendarBlock(at: now) else { return }
        let pool = DailyPlanManager.shared.automaticReminderTasks(from: tasks, at: now)
        let rankedCandidates = TaskRanker.shared.activeReminderCandidates(pool, at: now)
            .filter {
                AvailabilityRules.isEligible(
                    taskTypeListID: $0.reminderListIdentifier,
                    at: now,
                    blocks: availabilityBlocks(),
                    calendar: calendar
                )
            }
        let candidates = TaskRanker.shared.prioritizingDeadlineTasks(
            rankedCandidates, at: now, calendar: calendar
        )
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
            if MiniProgressController.shared.hasMiniWindow(for: task.id) ||
                task.steps.contains(where: { MiniProgressController.shared.hasMiniWindow(for: $0.id) }) { continue }
            guard showTaskPopup(task: task) else { return }
            lastPopupTimes[task.id] = now
            persistTaskState()
            return
        }
        
        HabitScheduler.shared.checkHabits(tasks: tasks)
    }

    private func presentDeferredDailyPlanIfPossible() {
        guard shouldShowDailyPlanAfterClassifications,
              DailyPlanManager.shared.shouldShowPlanToday(),
              isRunning,
              automaticPresentationAllowed,
              hasUsableReminderSnapshot,
              DailyPlanManager.shared.globalSnoozeUntil == nil,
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
        let base = TaskRanker.shared.reminderIntervalMinutes(for: task, at: date)
        if CalendarDetector.shared.isWeekend(date: date) && SettingsManager.shared.settings.weekendMode {
            return base * 2
        }
        return base
    }

    static func shuffleCandidates(
        from tasks: [TaskItem],
        excluding currentID: String,
        at date: Date,
        blocks: [AvailabilityBlock],
        calendar: Calendar = .current
    ) -> [TaskItem] {
        let eligibleIDs = AvailabilityRules.eligibleTaskTypeIDs(
            at: date, blocks: blocks, calendar: calendar
        )
        let eligible = tasks.filter {
            !$0.isCompleted && $0.id != currentID &&
                $0.reminderListIdentifier.map(eligibleIDs.contains) == true
        }
        let preferred = TaskRanker.shared.deadlinePriorityTasks(eligible, at: date, calendar: calendar)
        return preferred.isEmpty ? eligible : preferred
    }

    private func shuffledTask(excluding currentID: String) -> TaskItem? {
        let now = nowProvider()
        return Self.shuffleCandidates(
            from: DailyPlanManager.shared.automaticReminderTasks(from: ReminderSyncEngine.shared.automaticTasks, at: now),
            excluding: ReminderSyncEngine.shared.groupID(for: currentID),
            at: now,
            blocks: availabilityBlocks(),
            calendar: calendar
        ).randomElement()
    }
    
    private func plannedActionIsCurrent(_ block: DailyPlanBlock?) -> Bool {
        guard let block else { return true }
        DailyPlanManager.shared.reconcileCalendarPlan(tasks: ReminderSyncEngine.shared.allTasks, at: nowProvider())
        guard let current = DailyPlanManager.shared.scheduledBlock(id: block.id) else { return false }
        return current.state == .pending && current.startDate == block.startDate && current.durationMinutes == block.durationMinutes && nowProvider() >= current.startDate && nowProvider() < current.endDate
    }

    @discardableResult
    private func showTaskPopup(task: TaskItem, plannedBlock: DailyPlanBlock? = nil) -> Bool {
        AlertWindowController.shared.showTaskAlert(
            for: task,
            onStart: { [weak self] t in
                guard let self, self.plannedActionIsCurrent(plannedBlock) else { return false }
                return self.startTask(t, longTermAnchorID: nil, plannedBlockID: plannedBlock?.id)
            },
            onUpdate: { [weak self] t in
                guard let self, self.plannedActionIsCurrent(plannedBlock) else { return false }
                return self.updateTask(t)
            },
            onSnooze: { [weak self] t, minutes in
                guard let self, self.plannedActionIsCurrent(plannedBlock) else { return false }
                return self.snooze(task: t, forMinutes: minutes, plannedBlockID: plannedBlock?.id)
            },
            onComplete: { [weak self] t in
                guard let self, self.plannedActionIsCurrent(plannedBlock) else { return false }
                return self.completeTask(t, plannedBlockID: plannedBlock?.id)
            },
            onShuffle: plannedBlock == nil ? { [weak self] currentID in self?.shuffledTask(excluding: currentID) } : nil,
            plannedBlock: plannedBlock,
            onReplan: plannedBlock == nil ? nil : { [weak self] in self?.showDailyPlan() }
        )
    }

    private func armPlannedTaskTimer() {
        plannedTaskTimer?.invalidate(); plannedTaskTimer = nil
        guard isRunning else { return }
        let now = nowProvider()
        let dates = DailyPlanManager.shared.calendarBlocks(on: now).filter { $0.state == .pending }.flatMap { block in
            [block.snoozedUntil ?? block.startDate, block.endDate].filter { $0 > now }
        }
        guard let next = dates.min() else { return }
        let timer = Timer(timeInterval: max(0.1, next.timeIntervalSince(now)), repeats: false) { [weak self] _ in
            Task { @MainActor in self?.evaluateNow() }
        }
        plannedTaskTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func showLongTermAnchor(_ anchor: LongTermAnchor, task: TaskItem) {
        AlertWindowController.shared.showTaskAlert(
            for: task,
            onStart: { [weak self] value in
                self?.startTask(
                    value,
                    longTermAnchorID: ReminderSyncEngine.shared.groupID(for: value.id) == task.id ? anchor.id : nil
                ) ?? false
            },
            onUpdate: { [weak self] value in self?.updateTask(value) ?? false },
            onSnooze: { [weak self] value, minutes in
                self?.snooze(task: value, forMinutes: minutes) ?? false
            },
            onComplete: { [weak self] value in self?.completeTask(value) ?? false },
            onShuffle: { [weak self] currentID in self?.shuffledTask(excluding: currentID) }
        )
    }

    private func currentTask(for id: String) -> TaskItem? {
        ReminderSyncEngine.shared.task(withID: id)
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
        snoozedTasks = snoozedTasks.filter { $0.value > now }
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
            snoozedTasks = snoozedTasks.filter { $0.value > currentDate }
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
            ReminderSyncEngine.shared.allTasks.first(where: { $0.id == task.id })?.hierarchy?.parentID == nil &&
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
        Self.snoozeDeadline(after: date, minutes: snoozeDelayMinutes())
    }

    static func snoozeDeadline(after date: Date, minutes: Int) -> Date {
        date.addingTimeInterval(TimeInterval(max(minutes, 1) * 60))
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
