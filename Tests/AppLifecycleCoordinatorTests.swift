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
