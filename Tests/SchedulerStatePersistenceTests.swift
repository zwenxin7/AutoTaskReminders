import XCTest
@testable import TaskReminder

final class SchedulerStatePersistenceTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    func testSnapshotRolloverClearsOnlyDayScopedState() throws {
        let dayOne = try date(year: 2026, month: 8, day: 20, hour: 14)
        let dayTwo = try date(year: 2026, month: 8, day: 21, hour: 9)
        let habitID = UUID()
        let popupTime = dayOne.addingTimeInterval(-600)
        let habitReminderTime = dayOne.addingTimeInterval(-300)
        let classificationDeadline = dayTwo.addingTimeInterval(3_600)
        var snapshot = SchedulerSnapshot(
            dailyStateDate: dayOne,
            taskSnoozeDeadlines: [
                "task-a": dayTwo,
                "task-b": dayTwo.addingTimeInterval(3_600)
            ],
            taskLastPopupTimes: ["task-a": popupTime],
            pendingClassificationTaskIDs: ["task-b", "task-a", "task-b", ""],
            classificationSnoozeDeadlines: ["task-b": classificationDeadline],
            habitLastReminderTimes: [habitID.uuidString.lowercased(): habitReminderTime],
            habitSkippedTodayIDs: [habitID.uuidString, habitID.uuidString.lowercased(), "bad-id"]
        )

        snapshot.normalize(for: dayTwo, calendar: calendar)

        XCTAssertEqual(
            snapshot.taskSnoozeDeadlines,
            ["task-b": dayTwo.addingTimeInterval(3_600)]
        )
        XCTAssertTrue(snapshot.habitSkippedTodayIDs.isEmpty)
        XCTAssertEqual(snapshot.taskLastPopupTimes, ["task-a": popupTime])
        XCTAssertEqual(snapshot.pendingClassificationTaskIDs, ["task-b", "task-a"])
        XCTAssertEqual(
            snapshot.classificationSnoozeDeadlines,
            ["task-b": classificationDeadline]
        )
        XCTAssertEqual(snapshot.habitLastReminderTimes, [habitID.uuidString: habitReminderTime])
        XCTAssertTrue(calendar.isDate(snapshot.dailyStateDate, inSameDayAs: dayTwo))
    }

    func testSnapshotDoesNotClearSameDayState() throws {
        let morning = try date(year: 2026, month: 8, day: 20, hour: 8)
        let evening = try date(year: 2026, month: 8, day: 20, hour: 20)
        let habitID = UUID()
        var snapshot = SchedulerSnapshot(
            dailyStateDate: morning,
            taskSnoozeDeadlines: ["task": evening.addingTimeInterval(60)],
            habitSkippedTodayIDs: [habitID.uuidString]
        )

        snapshot.normalize(for: evening, calendar: calendar)

        XCTAssertEqual(snapshot.taskSnoozeDeadlines, ["task": evening.addingTimeInterval(60)])
        XCTAssertEqual(snapshot.habitSkippedTodayIDs, [habitID.uuidString])
    }

    func testUserDefaultsStoreIgnoresCorruptAndUnknownPayloads() throws {
        let suiteName = "SchedulerStatePersistenceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let key = "scheduler-state"
        let store = UserDefaultsSchedulerStateStore(defaults: defaults, storageKey: key)

        defaults.set(Data([0x00, 0xFF, 0x01]), forKey: key)
        XCTAssertNil(store.load())

        let recovered = store.update { snapshot in
            snapshot.pendingClassificationTaskIDs = ["recovered"]
        }
        XCTAssertEqual(recovered.pendingClassificationTaskIDs, ["recovered"])
        XCTAssertEqual(store.load()?.pendingClassificationTaskIDs, ["recovered"])

        let futureSnapshot = SchedulerSnapshot(version: 99)
        defaults.set(try JSONEncoder().encode(futureSnapshot), forKey: key)
        XCTAssertNil(store.load())
    }

    func testLegacySnapshotWithoutClassificationSnoozeFieldStillDecodes() throws {
        let encoded = try JSONEncoder().encode(SchedulerSnapshot())
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        object.removeValue(forKey: "classificationSnoozeDeadlines")
        let legacyData = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(SchedulerSnapshot.self, from: legacyData)

        XCTAssertTrue(decoded.classificationSnoozeDeadlines.isEmpty)
    }

    func testStoreUpdatesPreserveFieldsOwnedByOtherSchedulers() throws {
        let day = try date(year: 2026, month: 8, day: 20, hour: 12)
        let habitID = UUID()
        let store = InMemorySchedulerStateStore()

        store.update { snapshot in
            snapshot.dailyStateDate = day
            snapshot.taskSnoozeDeadlines = ["task": day.addingTimeInterval(1_800)]
        }
        store.update { snapshot in
            snapshot.habitSkippedTodayIDs = [habitID.uuidString]
        }

        XCTAssertEqual(
            store.load()?.taskSnoozeDeadlines,
            ["task": day.addingTimeInterval(1_800)]
        )
        XCTAssertEqual(store.load()?.habitSkippedTodayIDs, [habitID.uuidString])
    }

    func testDailyPlanShownFlagBecomesFalseOnTheNextDay() throws {
        let suiteName = "DailyPlanManagerTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let clock = MutableSchedulerClock(
            now: try date(year: 2026, month: 9, day: 16, hour: 9)
        )
        let manager = DailyPlanManager(
            defaults: defaults,
            nowProvider: { clock.now },
            calendar: calendar
        )

        XCTAssertFalse(manager.hasShownPlanToday)
        manager.markPlanShown()
        XCTAssertTrue(manager.hasShownPlanToday)

        clock.now = try date(year: 2026, month: 9, day: 17, hour: 9)
        XCTAssertFalse(manager.hasShownPlanToday)
        XCTAssertTrue(manager.shouldShowPlanToday())
    }

    func testDailyPlanStartsAtSixAMLocalTimeAndWaitsAgainAfterMidnight() throws {
        let suiteName = "DailyPlanStartTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        var localCalendar = Calendar(identifier: .gregorian)
        localCalendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let sixAM = try XCTUnwrap(localCalendar.date(from: DateComponents(
            year: 2026, month: 10, day: 14, hour: 6
        )))
        let clock = MutableSchedulerClock(now: sixAM.addingTimeInterval(-1))
        let manager = DailyPlanManager(
            defaults: defaults, nowProvider: { clock.now }, calendar: localCalendar
        )

        XCTAssertFalse(manager.shouldShowPlanToday(), "No automatic plan at 5:59:59 AM")
        clock.now = sixAM
        XCTAssertTrue(manager.shouldShowPlanToday(), "The plan becomes eligible at 6 AM")
        manager.markPlanShown()
        XCTAssertFalse(manager.shouldShowPlanToday(), "Only once per day")

        clock.now = try XCTUnwrap(localCalendar.date(byAdding: .day, value: 1, to: sixAM))
        clock.now = localCalendar.startOfDay(for: clock.now)
        XCTAssertFalse(manager.hasShownPlanToday)
        XCTAssertFalse(manager.shouldShowPlanToday(), "Midnight does not trigger the next plan")
        clock.now = try XCTUnwrap(localCalendar.date(byAdding: .hour, value: 6, to: clock.now))
        XCTAssertTrue(manager.shouldShowPlanToday())
    }

    func testGlobalSnoozeSurvivesDailyResetUntilSelectedDeadline() throws {
        let suiteName = "GlobalSnoozeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let clock = MutableSchedulerClock(
            now: try date(year: 2026, month: 9, day: 16, hour: 23)
        )
        let manager = DailyPlanManager(
            defaults: defaults,
            nowProvider: { clock.now },
            calendar: calendar
        )
        let deadline = clock.now.addingTimeInterval(2 * 60 * 60)
        manager.globalSnoozeUntil = deadline

        clock.now = try date(year: 2026, month: 9, day: 17, hour: 0)
        manager.clearDailyState()
        XCTAssertEqual(manager.globalSnoozeUntil, deadline)
        XCTAssertFalse(manager.shouldShowPlanToday(), "Daily Plan waits until 6 AM")

        clock.now = deadline
        XCTAssertNil(manager.globalSnoozeUntil)
    }

    @MainActor
    func testDailyPlanRetryIntervalIsOneMinute() {
        XCTAssertEqual(TaskScheduler.dailyPlanRetryInterval, 60)
    }

    func testClassificationQueueRestoresOrderAndDeduplicatesIDs() {
        var queue = NewTaskClassificationQueue()
        let a = TaskItem(id: "a", title: "A")
        let b = TaskItem(id: "b", title: "B")
        let stale = TaskItem(id: "stale", title: "Stale")
        XCTAssertTrue(queue.enqueue(stale))

        queue.restore(
            taskIDs: ["b", "a", "b"],
            availableTasks: [a, b],
            preserveUnlistedTasks: false
        )

        XCTAssertEqual(queue.tasks, [b, a])
        XCTAssertFalse(queue.enqueue(b))
    }

    @MainActor
    func testTaskSchedulerRestoresStateAndPrunesMissingClassifications() throws {
        let now = try date(year: 2026, month: 8, day: 20, hour: 10)
        let futureSnooze = now.addingTimeInterval(1_800)
        let expiredSnooze = now.addingTimeInterval(-10)
        let popupTime = now.addingTimeInterval(-300)
        let store = InMemorySchedulerStateStore(snapshot: SchedulerSnapshot(
            dailyStateDate: now,
            taskSnoozeDeadlines: [
                "future": futureSnooze,
                "expired": expiredSnooze
            ],
            taskLastPopupTimes: ["future": popupTime],
            pendingClassificationTaskIDs: ["b", "missing", "a", "c", "b"]
        ))
        let scheduler = TaskScheduler(
            stateStore: store,
            stateMode: .restore,
            nowProvider: { now },
            calendar: calendar
        )

        XCTAssertEqual(scheduler.snoozeDeadline(for: "future"), futureSnooze)
        XCTAssertNil(scheduler.snoozeDeadline(for: "expired"))
        XCTAssertEqual(scheduler.lastPopupTime(for: "future"), popupTime)

        let a = TaskItem(id: "a", title: "A")
        let b = TaskItem(id: "b", title: "B")
        let c = TaskItem(id: "c", title: "C")
        scheduler.restoreState(availableTasks: [a, b, c])

        XCTAssertEqual(scheduler.queuedClassificationTaskIDs, ["b", "a", "c"])
        XCTAssertEqual(store.load()?.pendingClassificationTaskIDs, ["b", "a", "c"])
        XCTAssertEqual(store.load()?.taskSnoozeDeadlines, [:])
        XCTAssertEqual(store.load()?.taskLastPopupTimes, [:])
    }

    @MainActor
    func testTaskSchedulerUsesConfiguredSnoozeDelayForDeadline() throws {
        let now = try date(year: 2026, month: 8, day: 20, hour: 10)
        let scheduler = TaskScheduler(
            stateStore: InMemorySchedulerStateStore(),
            stateMode: .memoryOnly,
            nowProvider: { now },
            calendar: calendar,
            snoozeDelayMinutes: { 60 }
        )

        XCTAssertEqual(
            scheduler.configuredSnoozeDeadline(after: now),
            now.addingTimeInterval(60 * 60)
        )
        XCTAssertEqual(
            TaskScheduler.snoozeDeadline(after: now, minutes: 15),
            now.addingTimeInterval(15 * 60)
        )
        XCTAssertEqual(
            TaskScheduler.snoozeDeadline(after: now, minutes: 1_440),
            now.addingTimeInterval(24 * 60 * 60)
        )
    }

    @MainActor
    func testClassificationSkipPersistsForExactlyOneHourAcrossRestore() throws {
        let now = try date(year: 2026, month: 8, day: 20, hour: 10)
        let task = TaskItem(id: "classify-later", title: "Classify later")
        let store = InMemorySchedulerStateStore(snapshot: SchedulerSnapshot(
            dailyStateDate: now,
            pendingClassificationTaskIDs: [task.id]
        ))
        let scheduler = TaskScheduler(
            stateStore: store,
            stateMode: .restore,
            nowProvider: { now },
            calendar: calendar
        )
        scheduler.restoreState(availableTasks: [task])

        scheduler.skipNewTaskClassification(taskID: task.id)

        let deadline = now.addingTimeInterval(3_600)
        XCTAssertEqual(scheduler.classificationSnoozeDeadline(for: task.id), deadline)
        XCTAssertEqual(scheduler.queuedClassificationTaskIDs, [task.id])
        XCTAssertEqual(scheduler.eligibleClassificationTaskIDs(at: now), [])
        XCTAssertEqual(
            scheduler.eligibleClassificationTaskIDs(at: deadline),
            [task.id]
        )
        XCTAssertEqual(store.load()?.pendingClassificationTaskIDs, [task.id])
        XCTAssertEqual(
            store.load()?.classificationSnoozeDeadlines,
            [task.id: deadline]
        )

        let restoredHalfway = TaskScheduler(
            stateStore: store,
            stateMode: .restore,
            nowProvider: { now.addingTimeInterval(1_800) },
            calendar: calendar
        )
        restoredHalfway.restoreState(availableTasks: [task])
        XCTAssertEqual(
            restoredHalfway.eligibleClassificationTaskIDs(
                at: now.addingTimeInterval(1_800)
            ),
            []
        )
        XCTAssertEqual(
            restoredHalfway.classificationSnoozeDeadline(for: task.id),
            deadline
        )
    }

    /// Saving any detail creates a record for the task. That isn't a review.
    @MainActor
    func testSavingATaskBeforeItsReviewKeepsTheReviewAfterRestart() throws {
        let now = try date(year: 2026, month: 8, day: 20, hour: 10)
        let sync = ReminderSyncEngine.shared, savedTasks = sync.allTasks
        defer { sync.allTasks = savedTasks }
        for mode in [SchedulerStateExecutionMode.dualWrite, .restore] {
            let task = TaskItem(id: "saved-early-\(mode.rawValue)", title: "Saved early")
            let store = InMemorySchedulerStateStore()
            func launch() -> TaskScheduler {
                TaskScheduler(stateStore: store, stateMode: mode, nowProvider: { now }, calendar: calendar)
            }
            sync.allTasks = [task]
            launch().enqueueNewTask(task)
            XCTAssertEqual(store.load()?.pendingClassificationTaskIDs, [task.id])

            // Reminders isn't ready yet. Starting also saves, which must not erase the waiting review.
            sync.allTasks = []
            let restarted = launch()
            restarted.start()
            defer { restarted.stop() }
            XCTAssertTrue(restarted.isAwaitingReview(task.id), mode.rawValue)
            XCTAssertEqual(store.load()?.pendingClassificationTaskIDs, [task.id], mode.rawValue)

            sync.allTasks = [task]
            restarted.restoreState(availableTasks: [task])
            XCTAssertEqual(restarted.queuedClassificationTaskIDs, [task.id], mode.rawValue)

            // A finished review must not come back.
            restarted.removeFromReview(taskID: task.id)
            let again = launch()
            again.restoreState(availableTasks: [task])
            XCTAssertEqual(again.queuedClassificationTaskIDs, [], mode.rawValue)
            XCTAssertFalse(again.isAwaitingReview(task.id), mode.rawValue)
        }
    }

    @MainActor
    func testDualWriteRestoresOnlyWaitingReviewsAndKeepsThemIfASyncMissesTheTask() throws {
        let now = try date(year: 2026, month: 8, day: 20, hour: 10)
        let store = InMemorySchedulerStateStore(snapshot: SchedulerSnapshot(
            dailyStateDate: now,
            taskSnoozeDeadlines: ["a": now.addingTimeInterval(1_800)],
            taskLastPopupTimes: ["a": now],
            pendingClassificationTaskIDs: ["b", "a", "b"]
        ))
        let scheduler = TaskScheduler(stateStore: store, stateMode: .dualWrite, nowProvider: { now }, calendar: calendar)
        XCTAssertNil(scheduler.snoozeDeadline(for: "a"))
        XCTAssertNil(scheduler.lastPopupTime(for: "a"))
        scheduler.restoreState(availableTasks: [TaskItem(id: "a", title: "A")])
        XCTAssertEqual(scheduler.queuedClassificationTaskIDs, ["a"], "A task missing from a sync isn't shown.")
        scheduler.restoreState(availableTasks: [TaskItem(id: "a", title: "A"), TaskItem(id: "b", title: "B")])
        XCTAssertEqual(scheduler.queuedClassificationTaskIDs, ["b", "a"])

        let memoryOnly = TaskScheduler(stateStore: store, stateMode: .memoryOnly, nowProvider: { now }, calendar: calendar)
        memoryOnly.restoreState(availableTasks: [TaskItem(id: "a", title: "A")])
        XCTAssertEqual(memoryOnly.queuedClassificationTaskIDs, [])
    }

    @MainActor
    func testReviewOpensWithEditsMadeWhileItWaited() throws {
        let now = try date(year: 2026, month: 8, day: 20, hour: 10)
        let sync = ReminderSyncEngine.shared, savedTasks = sync.allTasks
        defer { sync.allTasks = savedTasks }
        let original = TaskItem(id: "edited-before-review", title: "Original")
        sync.allTasks = [original]
        let scheduler = TaskScheduler(stateStore: InMemorySchedulerStateStore(), stateMode: .memoryOnly,
                                      nowProvider: { now }, calendar: calendar)
        scheduler.enqueueNewTask(original)

        var edited = original
        edited.progress = 0.4
        edited.timeSegments = [ProgressSegment(timestamp: now, progress: 0.4, note: "Keep this note")]
        sync.allTasks = [edited]
        let review = try XCTUnwrap(scheduler.nextEligibleClassificationTask(at: now))
        XCTAssertEqual(review.progress, 0.4)
        XCTAssertEqual(review.progressNotes.map(\.note), ["Keep this note"])
    }

    func testHabitSchedulerRestoresAndRollsSkippedIDsAtMidnight() throws {
        let dayOne = try date(year: 2026, month: 8, day: 20, hour: 23)
        let dayTwo = try date(year: 2026, month: 8, day: 21, hour: 8)
        let oldHabitID = UUID()
        let newHabit = HabitItem(id: UUID(), name: "Stretch")
        let clock = MutableSchedulerClock(now: dayOne)
        let store = InMemorySchedulerStateStore(snapshot: SchedulerSnapshot(
            dailyStateDate: dayOne,
            habitLastReminderTimes: [oldHabitID.uuidString: dayOne.addingTimeInterval(-60)],
            habitSkippedTodayIDs: [oldHabitID.uuidString]
        ))
        let scheduler = HabitScheduler(
            stateStore: store,
            stateMode: .restore,
            nowProvider: { clock.now },
            calendar: calendar
        )

        XCTAssertTrue(scheduler.wasSkippedToday(habitID: oldHabitID))
        XCTAssertEqual(
            scheduler.lastReminderTime(for: oldHabitID),
            dayOne.addingTimeInterval(-60)
        )

        clock.now = dayTwo
        scheduler.skipHabitToday(newHabit)

        XCTAssertFalse(scheduler.wasSkippedToday(habitID: oldHabitID))
        XCTAssertTrue(scheduler.wasSkippedToday(habitID: newHabit.id))
        XCTAssertEqual(store.load()?.habitSkippedTodayIDs, [newHabit.id.uuidString])
        XCTAssertEqual(
            store.load()?.habitLastReminderTimes[oldHabitID.uuidString],
            dayOne.addingTimeInterval(-60)
        )
    }

    func testMemoryOnlyModeDoesNotReadOrWriteDurableHabitState() throws {
        let now = try date(year: 2026, month: 8, day: 20, hour: 12)
        let persistedID = UUID()
        let newHabit = HabitItem(id: UUID(), name: "Walk")
        let original = SchedulerSnapshot(
            dailyStateDate: now,
            habitSkippedTodayIDs: [persistedID.uuidString]
        )
        let store = InMemorySchedulerStateStore(snapshot: original)
        let scheduler = HabitScheduler(
            stateStore: store,
            stateMode: .memoryOnly,
            nowProvider: { now },
            calendar: calendar
        )

        XCTAssertFalse(scheduler.wasSkippedToday(habitID: persistedID))
        scheduler.skipHabitToday(newHabit)
        XCTAssertTrue(scheduler.wasSkippedToday(habitID: newHabit.id))
        XCTAssertEqual(store.load(), original)
    }

    func testDualWriteModeStartsFromMemoryAndBecomesRestorable() throws {
        let now = try date(year: 2026, month: 8, day: 20, hour: 12)
        let oldID = UUID()
        let newHabit = HabitItem(id: UUID(), name: "Read")
        let store = InMemorySchedulerStateStore(snapshot: SchedulerSnapshot(
            dailyStateDate: now,
            habitSkippedTodayIDs: [oldID.uuidString]
        ))
        let dualWriteScheduler = HabitScheduler(
            stateStore: store,
            stateMode: .dualWrite,
            nowProvider: { now },
            calendar: calendar
        )

        XCTAssertFalse(dualWriteScheduler.wasSkippedToday(habitID: oldID))
        dualWriteScheduler.skipHabitToday(newHabit)
        XCTAssertEqual(store.load()?.habitSkippedTodayIDs, [newHabit.id.uuidString])

        let restoredScheduler = HabitScheduler(
            stateStore: store,
            stateMode: .restore,
            nowProvider: { now },
            calendar: calendar
        )
        XCTAssertTrue(restoredScheduler.wasSkippedToday(habitID: newHabit.id))
        XCTAssertFalse(restoredScheduler.wasSkippedToday(habitID: oldID))
    }

    private func date(
        year: Int,
        month: Int,
        day: Int,
        hour: Int
    ) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(
            timeZone: calendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour
        )))
    }
}

private final class InMemorySchedulerStateStore: SchedulerStateStoring {
    private var snapshot: SchedulerSnapshot?

    init(snapshot: SchedulerSnapshot? = nil) {
        self.snapshot = snapshot
    }

    func load() -> SchedulerSnapshot? {
        snapshot
    }

    @discardableResult
    func update(
        _ mutation: (inout SchedulerSnapshot) -> Void
    ) -> SchedulerSnapshot {
        var updated = snapshot ?? SchedulerSnapshot()
        mutation(&updated)
        updated.version = SchedulerSnapshot.currentVersion
        snapshot = updated
        return updated
    }
}

private final class MutableSchedulerClock {
    var now: Date

    init(now: Date) {
        self.now = now
    }
}
