import Foundation
import XCTest
@testable import TaskReminder

@MainActor
final class AppLifecycleCoordinatorTests: XCTestCase {
    func testSuccessfulLaunchUsesReadinessOrder() async {
        let recorder = LifecycleEventRecorder()
        let health = AppHealthState()
        let coordinator = AppLifecycleCoordinator(
            dependencies: makeDependencies(recorder: recorder),
            health: health
        )

        await coordinator.launch()

        XCTAssertEqual(recorder.events, [
            "backup", "prepare-storage", "prepare-external", "prepare-local", "install-callbacks",
            "start-local", "start-auto-sync", "reminders-initial", "restore-tasks",
            "start-task", "schedule-daily-plan", "calendar", "start-external",
            "resume-presentation"
        ])
        XCTAssertTrue(coordinator.isStorageReady)
        XCTAssertTrue(health.storage.isUsable)
        XCTAssertTrue(health.hasReminderSnapshot)
        XCTAssertTrue(health.calendar.isUsable)
        XCTAssertEqual(health.lifecycle, .running)
    }

    func testLaunchStartsBackgroundChecksWithoutDashboardOrActivation() async {
        let recorder = LifecycleEventRecorder()
        let health = AppHealthState()
        let coordinator = AppLifecycleCoordinator(
            dependencies: makeDependencies(recorder: recorder),
            health: health
        )

        // Deliberately do not call applicationDidBecomeActive or any window controller.
        await coordinator.launch()

        XCTAssertTrue(recorder.events.contains("start-auto-sync"))
        XCTAssertTrue(recorder.events.contains("start-task"))
        XCTAssertTrue(recorder.events.contains("resume-presentation"))
        XCTAssertFalse(recorder.events.contains("reminders-manual"))
        XCTAssertEqual(health.lifecycle, .running)
    }

    func testBackgroundSnapshotEvaluatesTasksWithoutDashboardOrActivation() async {
        let recorder = LifecycleEventRecorder()
        let health = AppHealthState()
        let coordinator = AppLifecycleCoordinator(
            dependencies: makeDependencies(recorder: recorder),
            health: health
        )
        await coordinator.launch()
        recorder.events.removeAll()

        coordinator.reminderSnapshotDidUpdate()

        XCTAssertEqual(recorder.events, ["evaluate-task-reminders"])
    }

    func testBackgroundSnapshotDoesNotPresentWhileSleeping() async {
        let recorder = LifecycleEventRecorder()
        let health = AppHealthState()
        let coordinator = AppLifecycleCoordinator(
            dependencies: makeDependencies(recorder: recorder),
            health: health
        )
        await coordinator.launch()
        coordinator.prepareForSleep()
        recorder.events.removeAll()

        coordinator.reminderSnapshotDidUpdate()

        XCTAssertTrue(recorder.events.isEmpty)
    }

    func testStorageFailureStopsBeforeAnyStoreConsumerStarts() async {
        let recorder = LifecycleEventRecorder()
        let health = AppHealthState()
        let coordinator = AppLifecycleCoordinator(
            dependencies: makeDependencies(
                recorder: recorder,
                storageError: LifecycleTestError.storeUnavailable
            ),
            health: health
        )

        await coordinator.launch()

        XCTAssertEqual(recorder.events, [
            "backup", "prepare-storage", "show-blocked-dashboard"
        ])
        XCTAssertFalse(coordinator.isStorageReady)
        XCTAssertFalse(health.storage.isUsable)
        XCTAssertFalse(health.canPresentAutomatically)
        XCTAssertEqual(health.lifecycle, .running)
    }

    func testReminderDenialStillStartsLocalSchedulersAndHabitTimer() async {
        let recorder = LifecycleEventRecorder()
        let health = AppHealthState()
        let coordinator = AppLifecycleCoordinator(
            dependencies: makeDependencies(
                recorder: recorder,
                reminderOutcome: .authorizationDenied
            ),
            health: health
        )

        await coordinator.launch()

        XCTAssertEqual(recorder.events, [
            "backup", "prepare-storage", "prepare-external", "prepare-local", "install-callbacks",
            "start-local", "start-auto-sync", "reminders-initial", "start-task",
            "calendar", "start-external", "resume-presentation"
        ])
        XCTAssertFalse(health.hasReminderSnapshot)
        XCTAssertTrue(health.canPresentAutomatically)
        guard case .blocked = health.reminders else {
            return XCTFail("A denied Reminders permission should be reported as blocked")
        }
    }

    func testWakeReconcilesBeforeRestartingPresentationAndAutoSync() async {
        let recorder = LifecycleEventRecorder()
        let health = AppHealthState()
        let coordinator = AppLifecycleCoordinator(
            dependencies: makeDependencies(recorder: recorder),
            health: health
        )
        await coordinator.launch()
        recorder.events.removeAll()

        coordinator.prepareForSleep()
        XCTAssertEqual(recorder.events, [
            "stop-task", "stop-local", "stop-auto-sync", "stop-external",
            "mini-sleep", "save-local"
        ])
        recorder.events.removeAll()

        await coordinator.resumeAfterWake()

        XCTAssertEqual(recorder.events, [
            "prepare-external", "prepare-wake", "reminders-wake", "restore-tasks", "mini-resume",
            "start-local", "start-task", "start-auto-sync", "schedule-daily-plan",
            "calendar", "start-external", "resume-presentation"
        ])
        XCTAssertEqual(health.lifecycle, .running)
    }

    func testBecomingActiveRetriesReminderThenCalendarAuthorizationWithoutRelaunch() async {
        let recorder = LifecycleEventRecorder()
        let health = AppHealthState()
        let coordinator = AppLifecycleCoordinator(
            dependencies: makeDependencies(recorder: recorder),
            health: health
        )
        await coordinator.launch()
        recorder.events.removeAll()

        await coordinator.applicationDidBecomeActive()

        XCTAssertEqual(recorder.events, [
            "retry-blocked-reminders", "reminders-manual", "restore-tasks",
            "schedule-daily-plan", "retry-blocked-calendar", "calendar",
            "resume-presentation"
        ])
    }

    func testUnlockRecoversBackgroundWorkWithoutOpeningDashboard() async {
        let recorder = LifecycleEventRecorder()
        let health = AppHealthState()
        let coordinator = AppLifecycleCoordinator(
            dependencies: makeDependencies(recorder: recorder), health: health
        )
        await coordinator.launch()
        coordinator.userSessionDidResignActive()
        XCTAssertFalse(health.canPresentAutomatically)
        recorder.events.removeAll()

        await coordinator.userSessionDidBecomeActive()

        XCTAssertEqual(recorder.events, [
            "retry-blocked-reminders", "reminders-manual", "restore-tasks",
            "schedule-daily-plan", "retry-blocked-calendar", "calendar",
            "resume-presentation", "restore-popups"
        ])
        XCTAssertTrue(health.canPresentAutomatically)
    }

    func testWakeWhileLockedDefersPresentationRecoveryUntilUnlock() async {
        let recorder = LifecycleEventRecorder()
        let health = AppHealthState()
        let coordinator = AppLifecycleCoordinator(
            dependencies: makeDependencies(recorder: recorder), health: health
        )
        await coordinator.launch()
        coordinator.userSessionDidResignActive()
        coordinator.prepareForSleep()
        await coordinator.resumeAfterWake()
        XCTAssertEqual(health.lifecycle, .running)
        XCTAssertFalse(health.canPresentAutomatically)
        XCTAssertFalse(recorder.events.contains("restore-popups"))
        recorder.events.removeAll()

        await coordinator.userSessionDidBecomeActive()

        XCTAssertTrue(health.canPresentAutomatically)
        XCTAssertTrue(recorder.events.contains("schedule-daily-plan"))
        XCTAssertEqual(recorder.events.last, "restore-popups")
    }

    func testUnlockDuringWakeWaitsForReconciliationAndDoesNotRestartIt() async {
        let recorder = LifecycleEventRecorder()
        let health = AppHealthState()
        var releaseCalendar: CheckedContinuation<Void, Never>?
        var delayCalendar = false
        let coordinator = AppLifecycleCoordinator(
            dependencies: AppLifecycleDependencies(
                reconcileCalendar: {
                    if delayCalendar {
                        await withCheckedContinuation { releaseCalendar = $0 }
                    }
                    return .synced
                },
                resumeAutomaticPresentation: { recorder.events.append("resume") },
                restorePendingPopups: { recorder.events.append("restore") }
            ), health: health
        )
        await coordinator.launch()
        coordinator.userSessionDidResignActive()
        coordinator.prepareForSleep()
        recorder.events.removeAll()
        delayCalendar = true
        let wake = Task { await coordinator.resumeAfterWake() }
        while releaseCalendar == nil { await Task.yield() }

        await coordinator.userSessionDidBecomeActive()
        XCTAssertTrue(recorder.events.isEmpty)
        XCTAssertFalse(health.canPresentAutomatically)
        releaseCalendar?.resume()
        await wake.value

        XCTAssertEqual(recorder.events, ["resume", "restore"])
        XCTAssertTrue(health.canPresentAutomatically)
    }

    func testWakeNotificationDoesNotRepeatRecoveryStartedByUnlock() async {
        let recorder = LifecycleEventRecorder()
        let health = AppHealthState()
        var releaseWake: CheckedContinuation<Void, Never>?
        let coordinator = AppLifecycleCoordinator(
            dependencies: AppLifecycleDependencies(
                reconcileReminders: { reason in
                    if reason == .wake {
                        recorder.events.append("reminders-wake")
                        if releaseWake == nil {
                            await withCheckedContinuation { releaseWake = $0 }
                        }
                    }
                    return .succeeded
                },
                restorePendingPopups: { recorder.events.append("restore-popups") },
                resumeMiniProgressAfterWake: { recorder.events.append("mini-resume") }
            ), health: health
        )
        await coordinator.launch()
        coordinator.userSessionDidResignActive()
        coordinator.prepareForSleep()

        let unlock = Task { await coordinator.userSessionDidBecomeActive() }
        while releaseWake == nil { await Task.yield() }

        // The system wake notification can arrive during or after the unlock's recovery.
        await coordinator.resumeAfterWake()
        XCTAssertEqual(health.lifecycle, .launching)
        XCTAssertEqual(recorder.events, ["reminders-wake"])

        releaseWake?.resume()
        await unlock.value
        await coordinator.resumeAfterWake()

        XCTAssertEqual(health.lifecycle, .running)
        XCTAssertEqual(recorder.events, ["reminders-wake", "mini-resume", "restore-popups"])

        // A new sleep still gets its own recovery.
        recorder.events.removeAll()
        coordinator.prepareForSleep()
        await coordinator.resumeAfterWake()
        XCTAssertEqual(recorder.events, ["reminders-wake", "mini-resume"])
    }

    private func makeDependencies(
        recorder: LifecycleEventRecorder,
        reminderOutcome: ReminderSyncOutcome = .succeeded,
        storageError: Error? = nil
    ) -> AppLifecycleDependencies {
        let fixedNow = Date(timeIntervalSince1970: 2_000_000_000)
        return AppLifecycleDependencies(
            now: { fixedNow },
            backupStoreIfNeeded: { recorder.events.append("backup") },
            prepareStorage: {
                recorder.events.append("prepare-storage")
                if let storageError { throw storageError }
            },
            prepareExternalSync: { recorder.events.append("prepare-external") },
            startExternalSync: { recorder.events.append("start-external") },
            stopExternalSync: { recorder.events.append("stop-external") },
            prepareLocalState: { recorder.events.append("prepare-local") },
            prepareWakeState: { recorder.events.append("prepare-wake") },
            installCallbacks: { recorder.events.append("install-callbacks") },
            startLocalSchedulers: { recorder.events.append("start-local") },
            stopLocalSchedulers: { recorder.events.append("stop-local") },
            startTaskScheduler: { recorder.events.append("start-task") },
            stopTaskScheduler: { recorder.events.append("stop-task") },
            startReminderAutoSync: { recorder.events.append("start-auto-sync") },
            stopReminderAutoSync: { recorder.events.append("stop-auto-sync") },
            retryBlockedReminderSync: {
                recorder.events.append("retry-blocked-reminders")
            },
            retryBlockedCalendarSync: {
                recorder.events.append("retry-blocked-calendar")
            },
            reconcileReminders: { reason in
                recorder.events.append("reminders-\(reason.rawValue)")
                return reminderOutcome
            },
            restoreTaskSchedulerState: { recorder.events.append("restore-tasks") },
            scheduleDailyPlan: { recorder.events.append("schedule-daily-plan") },
            reconcileCalendar: {
                recorder.events.append("calendar")
                return .synced
            },
            resumeAutomaticPresentation: {
                recorder.events.append("resume-presentation")
            },
            restorePendingPopups: { recorder.events.append("restore-popups") },
            evaluateTaskReminders: {
                recorder.events.append("evaluate-task-reminders")
            },
            prepareMiniProgressForSleep: { recorder.events.append("mini-sleep") },
            resumeMiniProgressAfterWake: { recorder.events.append("mini-resume") },
            saveLocalState: { recorder.events.append("save-local") },
            closePopups: { recorder.events.append("close-popups") },
            presentStorageBlockedUI: {
                recorder.events.append("show-blocked-dashboard")
            },
            handleDayChanged: { recorder.events.append("day-changed") }
        )
    }
}

@MainActor
private final class LifecycleEventRecorder {
    var events: [String] = []
}

private enum LifecycleTestError: LocalizedError {
    case storeUnavailable

    var errorDescription: String? { "Test store is unavailable." }
}
