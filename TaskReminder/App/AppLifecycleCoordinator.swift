import Foundation

@MainActor
struct AppLifecycleDependencies {
    typealias Action = () -> Void
    typealias ThrowingAction = () throws -> Void
    typealias AsyncThrowingAction = () async throws -> Void
    typealias ReminderReconciler = (ReminderSyncReason) async -> ReminderSyncOutcome
    typealias CalendarReconciler = () async -> QuickTodoCalendarSyncStatus

    let now: () -> Date
    let backupStoreIfNeeded: ThrowingAction
    let prepareStorage: AsyncThrowingAction
    let prepareExternalSync: AsyncThrowingAction
    let startExternalSync: Action
    let stopExternalSync: Action
    let prepareLocalState: Action
    let prepareWakeState: Action
    let prepareAchievements: Action
    let installCallbacks: Action
    let startLocalSchedulers: Action
    let stopLocalSchedulers: Action
    let startTaskScheduler: Action
    let stopTaskScheduler: Action
    let startReminderAutoSync: Action
    let stopReminderAutoSync: Action
    let retryBlockedReminderSync: AsyncThrowingAction
    let retryBlockedCalendarSync: AsyncThrowingAction
    let reconcileReminders: ReminderReconciler
    let restoreTaskSchedulerState: Action
    let scheduleDailyPlan: Action
    let reconcileCalendar: CalendarReconciler
    let resumeAutomaticPresentation: Action
    let restorePendingPopups: Action
    let evaluateTaskReminders: Action
    let prepareMiniProgressForSleep: Action
    let resumeMiniProgressAfterWake: Action
    let saveLocalState: Action
    let closePopups: Action
    let presentStorageBlockedUI: Action
    let handleDayChanged: Action

    init(
        now: @escaping () -> Date = { Date() },
        backupStoreIfNeeded: @escaping ThrowingAction = {},
        prepareStorage: @escaping AsyncThrowingAction = {},
        prepareExternalSync: @escaping AsyncThrowingAction = {},
        startExternalSync: @escaping Action = {},
        stopExternalSync: @escaping Action = {},
        prepareLocalState: @escaping Action = {},
        prepareWakeState: @escaping Action = {},
        prepareAchievements: @escaping Action = {},
        installCallbacks: @escaping Action = {},
        startLocalSchedulers: @escaping Action = {},
        stopLocalSchedulers: @escaping Action = {},
        startTaskScheduler: @escaping Action = {},
        stopTaskScheduler: @escaping Action = {},
        startReminderAutoSync: @escaping Action = {},
        stopReminderAutoSync: @escaping Action = {},
        retryBlockedReminderSync: @escaping AsyncThrowingAction = {},
        retryBlockedCalendarSync: @escaping AsyncThrowingAction = {},
        reconcileReminders: @escaping ReminderReconciler = { _ in .succeeded },
        restoreTaskSchedulerState: @escaping Action = {},
        scheduleDailyPlan: @escaping Action = {},
        reconcileCalendar: @escaping CalendarReconciler = { .idle },
        resumeAutomaticPresentation: @escaping Action = {},
        restorePendingPopups: @escaping Action = {},
        evaluateTaskReminders: @escaping Action = {},
        prepareMiniProgressForSleep: @escaping Action = {},
        resumeMiniProgressAfterWake: @escaping Action = {},
        saveLocalState: @escaping Action = {},
        closePopups: @escaping Action = {},
        presentStorageBlockedUI: @escaping Action = {},
        handleDayChanged: @escaping Action = {}
    ) {
        self.now = now
        self.backupStoreIfNeeded = backupStoreIfNeeded
        self.prepareStorage = prepareStorage
        self.prepareExternalSync = prepareExternalSync
        self.startExternalSync = startExternalSync
        self.stopExternalSync = stopExternalSync
        self.prepareLocalState = prepareLocalState
        self.prepareWakeState = prepareWakeState
        self.prepareAchievements = prepareAchievements
        self.installCallbacks = installCallbacks
        self.startLocalSchedulers = startLocalSchedulers
        self.stopLocalSchedulers = stopLocalSchedulers
        self.startTaskScheduler = startTaskScheduler
        self.stopTaskScheduler = stopTaskScheduler
        self.startReminderAutoSync = startReminderAutoSync
        self.stopReminderAutoSync = stopReminderAutoSync
        self.retryBlockedReminderSync = retryBlockedReminderSync
        self.retryBlockedCalendarSync = retryBlockedCalendarSync
        self.reconcileReminders = reconcileReminders
        self.restoreTaskSchedulerState = restoreTaskSchedulerState
        self.scheduleDailyPlan = scheduleDailyPlan
        self.reconcileCalendar = reconcileCalendar
        self.resumeAutomaticPresentation = resumeAutomaticPresentation
        self.restorePendingPopups = restorePendingPopups
        self.evaluateTaskReminders = evaluateTaskReminders
        self.prepareMiniProgressForSleep = prepareMiniProgressForSleep
        self.resumeMiniProgressAfterWake = resumeMiniProgressAfterWake
        self.saveLocalState = saveLocalState
        self.closePopups = closePopups
        self.presentStorageBlockedUI = presentStorageBlockedUI
        self.handleDayChanged = handleDayChanged
    }

    static var live: AppLifecycleDependencies {
        AppLifecycleDependencies(
            backupStoreIfNeeded: {
                guard case .production = CoreDataStack.shared.configuration.storeLocation else {
                    return
                }
                try PersistentStoreBackupManager().createVerifiedPreV8BackupIfNeeded()
            },
            prepareStorage: {
                try await CoreDataStack.shared.prepare()
            },
            prepareExternalSync: {
                try await ExternalSyncReconciler.shared.prepareForLaunch()
            },
            startExternalSync: {
                ExternalSyncReconciler.shared.startAutomaticReconciliation()
            },
            stopExternalSync: {
                ExternalSyncReconciler.shared.stop()
            },
            prepareLocalState: {
                _ = SettingsManager.shared.settings
                QuickTodoStore.shared.prepareForToday(syncCalendar: false)
                ReminderSyncEngine.shared.purgeTransferredLocalState()
                BehaviorAnalyticsStore.shared.backfillExistingQuickTodosIfNeeded()
                MiniProgressController.shared.restoreAllState()
                LongTermCoordinator.shared.prepare()
            },
            prepareWakeState: {
                QuickTodoStore.shared.prepareForToday(syncCalendar: false)
            },
            prepareAchievements: {
                AchievementStore.shared.prepare()
            },
            installCallbacks: {
                ReminderSyncEngine.shared.onNewReminderDetected = { task in
                    TaskScheduler.shared.enqueueNewTask(task)
                }
                ReminderSyncEngine.shared.onSnapshotUpdated = {
                    MiniProgressController.shared.reconcileSessions(availableTasks: ReminderSyncEngine.shared.allTasks)
                    AppLifecycleCoordinator.shared.reminderSnapshotDidUpdate()
                    PhoneMacPlanSync.shared.requestSync()
                }
                ExternalSyncReconciler.shared.onReminderStateChanged = {
                    ReminderSyncEngine.shared.requestSync(reason: .taskMutation)
                }
                MiniProgressController.shared.onSessionEnded = { item in
                    guard item.type == .task else { return }
                    TaskScheduler.shared.restartReminderInterval(for: item.id)
                }
                MiniProgressController.shared.onSessionReleased = {
                    Task { @MainActor in TaskScheduler.shared.evaluateNow() }
                }
                MiniProgressController.shared.taskSnapshot = { ReminderSyncEngine.shared.allTasks }
                MiniProgressController.shared.startNextTask = { TaskScheduler.shared.startTask($0) }
                MiniProgressController.shared.onRecoverySaved = { item in
                    guard item.type == .task,
                          var task = ReminderSyncEngine.shared.allTasks.first(where: { $0.id == item.id }),
                          !task.isCompleted, task.status != .completed else { return false }
                    task.progress = max(task.progress, item.progress)
                    task.mergeProgressNotes(item.noteHistory ?? [])
                    return TaskScheduler.shared.updateTask(task, status: task.status)
                }
                MiniProgressController.shared.itemUpdateFailureMessage = { id in
                    guard ReminderSyncEngine.shared.allTasks.contains(where: { $0.id == id }) else {
                        return "The task is not currently available. Retry after syncing, or force end this session to keep a local recovery record."
                    }
                    return "The task or session could not be saved. Retry, or force end this session to keep a local recovery record."
                }
                MiniProgressController.shared.onItemUpdated = { id, item in
                    switch item.type {
                    case .task:
                        guard let task = ReminderSyncEngine.shared.allTasks.first(where: { $0.id == id }),
                              !task.isCompleted, task.status != .completed else { return false }
                        guard TaskScheduler.shared.updateFromMiniProgress(for: id, item: item) else {
                            return false
                        }
                        return LongTermCoordinator.shared.recordMiniProgress(item)
                    case .habit:
                        if item.progress >= 1.0, let habitID = UUID(uuidString: id) {
                            return HabitScheduler.shared.completeHabit(id: habitID)
                        }
                        return true
                    }
                }
            },
            startLocalSchedulers: {
                QuickTodoScheduler.shared.start()
                LongTermCoordinator.shared.start()
            },
            stopLocalSchedulers: {
                QuickTodoScheduler.shared.stop()
                LongTermCoordinator.shared.stop()
            },
            startTaskScheduler: {
                TaskScheduler.shared.start()
                MomentumCoordinator.shared.start()
            },
            stopTaskScheduler: {
                TaskScheduler.shared.stop()
                MomentumCoordinator.shared.stop()
            },
            startReminderAutoSync: {
                ReminderSyncEngine.shared.startAutoSync()
            },
            stopReminderAutoSync: {
                ReminderSyncEngine.shared.stopAutoSync()
            },
            retryBlockedReminderSync: {
                await ExternalSyncReconciler.shared.reconcileRemindersAndWait(
                    forceBlockedRetry: true
                )
            },
            retryBlockedCalendarSync: {
                await ExternalSyncReconciler.shared.reconcileCalendarAndWait(
                    forceBlockedRetry: true
                )
            },
            reconcileReminders: { reason in
                await ReminderSyncEngine.shared.requestSyncAndWait(reason: reason)
            },
            restoreTaskSchedulerState: {
                TaskScheduler.shared.restoreState(
                    availableTasks: ReminderSyncEngine.shared.allTasks
                )
            },
            scheduleDailyPlan: {
                TaskScheduler.shared.scheduleDailyPlanAfterClassifications()
            },
            reconcileCalendar: {
                if ReliabilityFeatureFlags.shared.calendarSyncMode == .shadow {
                    // Launch/wake in shadow mode is read-only: validate durable intent left by a
                    // prior direct mutation without replaying the EventKit write.
                    await ExternalSyncReconciler.shared.reconcileCalendarAndWait()
                    await LongTermCoordinator.shared.refreshCalendar()
                    if case .failed = LongTermCoordinator.shared.calendarHealth {
                        return LongTermCoordinator.shared.calendarHealth
                    }
                    return ExternalSyncReconciler.shared.calendarReconciliationStatus()
                }
                _ = await QuickTodoStore.shared.syncAllWithCalendarAndWait()
                // Active mode and the legacy fallback adapter both drain the complete Calendar
                // domain here, including durable deletes that no longer have a local row.
                await ExternalSyncReconciler.shared.reconcileCalendarAndWait()
                await LongTermCoordinator.shared.refreshCalendar()
                if case .failed = LongTermCoordinator.shared.calendarHealth {
                    return LongTermCoordinator.shared.calendarHealth
                }
                return ExternalSyncReconciler.shared.calendarReconciliationStatus()
            },
            resumeAutomaticPresentation: {
                TaskScheduler.shared.resumeAutomaticPresentation()
                QuickTodoScheduler.shared.resumeAutomaticPresentation()
                LongTermCoordinator.shared.evaluateNow()
            },
            restorePendingPopups: {
                AlertWindowController.shared.restorePendingPopupsAfterUserReturn()
            },
            evaluateTaskReminders: {
                TaskScheduler.shared.evaluateNow()
            },
            prepareMiniProgressForSleep: {
                MiniProgressController.shared.prepareForSleep()
                LongTermCoordinator.shared.prepareForSleep()
            },
            resumeMiniProgressAfterWake: {
                MiniProgressController.shared.resumeAfterWake()
            },
            saveLocalState: {
                MiniProgressController.shared.saveAllState()
                SettingsManager.shared.save()
                guard CoreDataStack.shared.saveContextReportingFailure() else { return }
            },
            closePopups: {
                AlertWindowController.shared.closeAllPopups()
            },
            presentStorageBlockedUI: {
                DashboardWindowController.shared.showWindow()
            },
            handleDayChanged: {
                TaskScheduler.shared.clearDailyState()
                HabitScheduler.shared.clearDailyState()
                QuickTodoScheduler.shared.handleDayChanged()
                let now = Date()
                if RecurringTaskStore.shared.rules.contains(where: { rule in
                    rule.nextReleaseDay.map { $0 <= now } ?? false
                }) {
                    ReminderSyncEngine.shared.requestSync(reason: .periodic)
                }
                Task { @MainActor in
                    await LongTermCoordinator.shared.refreshCalendar()
                    LongTermCoordinator.shared.evaluateNow()
                }
            }
        )
    }
}

/// Owns startup and system lifecycle ordering. Automatic UI remains readiness-gated until each
/// transition reaches its final `running` state.
@MainActor
final class AppLifecycleCoordinator {
    static let shared = AppLifecycleCoordinator(
        dependencies: .live,
        health: .shared
    )

    private let dependencies: AppLifecycleDependencies
    private let health: AppHealthState

    private(set) var isStorageReady = false
    private var isStorageBlocked = false
    private var didBeginLaunch = false
    private var didInitializeLocalState = false
    private var didAttemptBackup = false
    private var localSchedulersRunning = false
    private var taskSchedulerRunning = false
    private var reminderAutoSyncRunning = false
    private var externalSyncPrepared = false
    private var externalSyncAutomaticRunning = false
    private var isExplicitReconciliationInProgress = false
    private var pendingUserSessionRecovery = false
    private var transitionGeneration: UInt = 0

    init(
        dependencies: AppLifecycleDependencies,
        health: AppHealthState
    ) {
        self.dependencies = dependencies
        self.health = health
    }

    func launch(onLocalStateReady: (() -> Void)? = nil) async {
        guard !didBeginLaunch else { return }
        didBeginLaunch = true
        let generation = beginTransition(.launching)
        health.setStorage(.starting)
        health.setReminders(.starting)
        health.setCalendar(.starting)

        guard await prepareStorageIfNeeded(),
              await prepareExternalSyncForTransition(),
              isCurrent(generation) else { return }
        initializeLocalStateIfNeeded()
        onLocalStateReady?()

        // These local-only schedulers can maintain timers and state while Reminders loads. Their
        // presentation paths remain closed until lifecycle becomes running.
        startLocalSchedulersIfNeeded()
        startReminderAutoSyncIfNeeded()

        let hasSnapshot = await reconcileReminders(reason: .initial)
        guard isCurrent(generation) else { return }
        dependencies.prepareAchievements()
        if hasSnapshot {
            dependencies.restoreTaskSchedulerState()
        }

        // The task timer also supplies fixed-window habit checks when Reminders is unavailable.
        startTaskSchedulerIfNeeded()
        if hasSnapshot {
            dependencies.scheduleDailyPlan()
        }

        await reconcileCalendar()
        guard isCurrent(generation) else { return }
        startExternalSyncIfNeeded()
        health.setLifecycle(.running)
        dependencies.resumeAutomaticPresentation()
        finishUserSessionRecoveryIfNeeded()
    }

    func applicationDidBecomeActive() async {
        guard isStorageReady, health.lifecycle == .running,
              health.isUserSessionAvailable,
              !isExplicitReconciliationInProgress else { return }
        let generation = transitionGeneration
        isExplicitReconciliationInProgress = true
        defer {
            isExplicitReconciliationInProgress = false
            finishUserSessionRecoveryIfNeeded()
        }
        do {
            try await dependencies.retryBlockedReminderSync()
        } catch {
            health.setReminders(
                .degraded(message: error.localizedDescription, lastSuccess: health.reminders.lastSuccess)
            )
        }
        let hasSnapshot = await reconcileReminders(reason: .manual)
        guard isCurrent(generation), health.lifecycle == .running else { return }
        if hasSnapshot {
            dependencies.restoreTaskSchedulerState()
            dependencies.scheduleDailyPlan()
        }
        // Returning from System Settings is also the no-relaunch recovery path for Calendar
        // authorization. Keep it after Reminders so the two EventKit domains remain ordered.
        do {
            try await dependencies.retryBlockedCalendarSync()
        } catch {
            health.setCalendar(
                .degraded(message: error.localizedDescription, lastSuccess: health.calendar.lastSuccess)
            )
        }
        await reconcileCalendar()
        guard isCurrent(generation), health.lifecycle == .running else { return }
        dependencies.resumeAutomaticPresentation()
    }

    func userSessionDidResignActive() {
        health.setUserSessionAvailable(false)
    }

    /// Unlocking must recover the same work as opening Dashboard, without requiring app focus.
    func userSessionDidBecomeActive() async {
        guard health.lifecycle != .terminating else { return }
        health.setUserSessionAvailable(true)
        pendingUserSessionRecovery = true
        switch health.lifecycle {
        case .sleeping:
            await resumeAfterWake()
        case .running:
            await applicationDidBecomeActive()
        case .launching, .terminating:
            break // The in-flight transition drains the pending recovery when ready.
        }
    }

    private func finishUserSessionRecoveryIfNeeded() {
        guard pendingUserSessionRecovery,
              !isExplicitReconciliationInProgress,
              health.canPresentAutomatically else { return }
        pendingUserSessionRecovery = false
        dependencies.restorePendingPopups()
    }

    /// Successful periodic and EventKit-driven snapshots arrive here even while the app is not
    /// active. Explicit launch/wake/activation flows perform their own ordered presentation pass.
    func reminderSnapshotDidUpdate() {
        guard isStorageReady,
              health.lifecycle == .running,
              !isExplicitReconciliationInProgress else { return }
        dependencies.evaluateTaskReminders()
    }

    func prepareForSleep() {
        guard health.lifecycle != .terminating else { return }
        _ = beginTransition(.sleeping)
        stopRuntimeSchedulers()
        guard didInitializeLocalState else { return }
        dependencies.prepareMiniProgressForSleep()
        dependencies.saveLocalState()
    }

    func resumeAfterWake() async {
        // Unlock can start recovery before the system wake notification arrives.
        guard health.lifecycle == .sleeping else { return }
        let generation = beginTransition(.launching)
        guard await prepareStorageIfNeeded(),
              await prepareExternalSyncForTransition(),
              isCurrent(generation) else { return }
        initializeLocalStateIfNeeded()
        dependencies.prepareWakeState()

        // Explicit reconciliation happens while every automatic presentation source is stopped.
        let hasSnapshot = await reconcileReminders(reason: .wake)
        guard isCurrent(generation) else { return }
        if hasSnapshot {
            dependencies.restoreTaskSchedulerState()
        }
        dependencies.resumeMiniProgressAfterWake()

        startLocalSchedulersIfNeeded()
        startTaskSchedulerIfNeeded()
        startReminderAutoSyncIfNeeded()
        if hasSnapshot {
            dependencies.scheduleDailyPlan()
        }

        await reconcileCalendar()
        guard isCurrent(generation) else { return }
        startExternalSyncIfNeeded()
        health.setLifecycle(.running)
        dependencies.resumeAutomaticPresentation()
        finishUserSessionRecoveryIfNeeded()
    }

    func handleDayChanged() {
        guard isStorageReady, health.lifecycle != .terminating else { return }
        dependencies.handleDayChanged()
    }

    func terminate() {
        _ = beginTransition(.terminating)
        stopRuntimeSchedulers()
        guard didInitializeLocalState else { return }
        dependencies.closePopups()
        dependencies.saveLocalState()
    }

    private func prepareStorageIfNeeded() async -> Bool {
        if isStorageReady { return true }
        if isStorageBlocked {
            health.setLifecycle(.running)
            return false
        }
        do {
            if !didAttemptBackup {
                didAttemptBackup = true
                try dependencies.backupStoreIfNeeded()
            }
            try await dependencies.prepareStorage()
            isStorageReady = true
            health.setStorage(.ready(lastSuccess: dependencies.now()))
            return true
        } catch {
            isStorageBlocked = true
            failClosedForStorage(error)
            return false
        }
    }

    private func initializeLocalStateIfNeeded() {
        guard !didInitializeLocalState else { return }
        dependencies.prepareLocalState()
        dependencies.installCallbacks()
        didInitializeLocalState = true
    }

    private func prepareExternalSyncForTransition() async -> Bool {
        guard !externalSyncPrepared else { return true }
        do {
            try await dependencies.prepareExternalSync()
            externalSyncPrepared = true
            return true
        } catch {
            isStorageBlocked = true
            failClosedForStorage(error)
            return false
        }
    }

    @discardableResult
    private func reconcileReminders(reason: ReminderSyncReason) async -> Bool {
        let priorSuccess = health.reminders.lastSuccess
        health.setReminders(.syncing(lastSuccess: priorSuccess))
        let outcome = await dependencies.reconcileReminders(reason)
        switch outcome {
        case .succeeded:
            health.setReminders(.ready(lastSuccess: dependencies.now()))
        case .authorizationDenied:
            health.setReminders(.blocked(message: "Apple Reminders access is not granted."))
        case .failed(let message):
            health.setReminders(.degraded(message: message, lastSuccess: priorSuccess))
        }
        return health.hasReminderSnapshot
    }

    private func reconcileCalendar() async {
        let priorSuccess = health.calendar.lastSuccess
        health.setCalendar(.syncing(lastSuccess: priorSuccess))
        let status = await dependencies.reconcileCalendar()
        switch status {
        case .idle:
            health.setCalendar(.ready(lastSuccess: priorSuccess))
        case .synced:
            health.setCalendar(.ready(lastSuccess: dependencies.now()))
        case .syncing:
            health.setCalendar(.syncing(lastSuccess: priorSuccess))
        case .failed(let message):
            if message == QuickTodoCalendarSyncError.accessDenied.localizedDescription {
                health.setCalendar(.blocked(message: message))
            } else {
                health.setCalendar(.degraded(message: message, lastSuccess: priorSuccess))
            }
        }
    }

    private func startLocalSchedulersIfNeeded() {
        guard !localSchedulersRunning else { return }
        dependencies.startLocalSchedulers()
        localSchedulersRunning = true
    }

    private func startTaskSchedulerIfNeeded() {
        guard !taskSchedulerRunning else { return }
        dependencies.startTaskScheduler()
        taskSchedulerRunning = true
    }

    private func startReminderAutoSyncIfNeeded() {
        guard !reminderAutoSyncRunning else { return }
        dependencies.startReminderAutoSync()
        reminderAutoSyncRunning = true
    }

    private func startExternalSyncIfNeeded() {
        guard externalSyncPrepared, !externalSyncAutomaticRunning else { return }
        dependencies.startExternalSync()
        externalSyncAutomaticRunning = true
    }

    private func stopRuntimeSchedulers() {
        if taskSchedulerRunning {
            dependencies.stopTaskScheduler()
            taskSchedulerRunning = false
        }
        if localSchedulersRunning {
            dependencies.stopLocalSchedulers()
            localSchedulersRunning = false
        }
        if reminderAutoSyncRunning {
            dependencies.stopReminderAutoSync()
            reminderAutoSyncRunning = false
        }
        if externalSyncPrepared {
            dependencies.stopExternalSync()
            externalSyncPrepared = false
            externalSyncAutomaticRunning = false
        }
    }

    private func failClosedForStorage(_ error: Error) {
        stopRuntimeSchedulers()
        isStorageReady = false
        let message = error.localizedDescription
        health.setStorage(.blocked(message: message))
        health.setReminders(.blocked(message: "Local storage is unavailable."))
        health.setCalendar(.blocked(message: "Local storage is unavailable."))
        health.setLifecycle(.running)
        dependencies.presentStorageBlockedUI()
    }

    private func beginTransition(_ phase: AppLifecyclePhase) -> UInt {
        transitionGeneration &+= 1
        health.setLifecycle(phase)
        return transitionGeneration
    }

    private func isCurrent(_ generation: UInt) -> Bool {
        generation == transitionGeneration && health.lifecycle != .terminating
    }
}
