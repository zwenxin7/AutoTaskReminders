import XCTest
import CoreData
@testable import TaskReminder

final class ListFocusReportTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }

    private func date(_ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
    }

    private func event(
        _ when: Date, seconds: TimeInterval = 600, task: String = "task",
        list: String? = "work", name: String? = "Work"
    ) -> BehaviorEvent {
        BehaviorEvent(
            id: UUID(), type: .progress, occurredAt: when, itemID: task, itemKind: .task,
            title: "Task \(task)", difficulty: nil, priority: nil, category: nil,
            estimatedMinutes: 300, progressBefore: 0, progressAfter: 0.5,
            creditedProgress: 0.5, activeSeconds: seconds, source: .app, dedupeKey: nil,
            reminderListIdentifier: list, reminderListName: name
        )
    }

    func testThreeTimersAtOnceCountOneHourSplitAmongThem() {
        let saved = date(10, 13, 10)
        let report = ListFocusReport.make(events: [
            event(saved, seconds: 3_600, task: "a", list: "work", name: "Work"),
            event(saved.addingTimeInterval(30), seconds: 3_600, task: "b", list: "home", name: "Home"),
            event(saved.addingTimeInterval(-30), seconds: 3_600, task: "c", list: "work", name: "Work")
        ], now: date(10, 14, 18), calendar: calendar)
        XCTAssertEqual(report.totalSeconds, 3_600, accuracy: 120)
        XCTAssertEqual(report.periods.last?.seconds ?? 0, 3_600, accuracy: 120)
        XCTAssertEqual(report.tasks.map(\.seconds).max() ?? 0, 1_200, accuracy: 60)
        XCTAssertEqual(report.share(for: "list:work"), 2.0 / 3, accuracy: 0.02)
    }

    func testTimedRunsDecideWhatOverlaps() {
        // A was paused 9-10 while B ran alone, so A's estimate (10-11) would wrongly overlap B.
        let report = ListFocusReport.make(events: [
            event(date(10, 13, 11), seconds: 3_600, task: "a"),
            event(date(10, 13, 10), seconds: 3_600, task: "b")
        ], runs: [
            WorkRun(taskID: "a", title: "A", listID: "work", start: date(10, 13, 8), end: date(10, 13, 9), lastSeen: date(10, 13, 9)),
            WorkRun(taskID: "b", title: "B", listID: "work", start: date(10, 13, 9), end: date(10, 13, 10), lastSeen: date(10, 13, 10))
        ], now: date(10, 14, 18), calendar: calendar)
        XCTAssertEqual(report.totalSeconds, 7_200, accuracy: 1)
    }

    func testSameTaskSavedTwiceIsNotSplitWithItself() {
        let report = ListFocusReport.make(events: [
            event(date(10, 13, 10), seconds: 3_600),
            event(date(10, 13, 10).addingTimeInterval(60), seconds: 3_600)
        ], now: date(10, 14, 18), calendar: calendar)
        XCTAssertEqual(report.totalSeconds, 7_200, accuracy: 1)
    }

    func testWednesdayShowsPreviousWednesdayThroughTuesdayWithExactBoundaries() {
        let report = ListFocusReport.make(events: [
            event(date(10, 7).addingTimeInterval(-1)),
            event(date(10, 7)),
            event(date(10, 14).addingTimeInterval(-1), seconds: 1200),
            event(date(10, 14)),
            event(date(10, 15))
        ], now: date(10, 14, 18), calendar: calendar)
        XCTAssertEqual(report.start, date(10, 7))
        XCTAssertEqual(report.end, date(10, 14))
        XCTAssertEqual(report.periods.count, 7)
        XCTAssertEqual(report.periods.last?.date, date(10, 13))
        XCTAssertEqual(report.periods.map(\.seconds), [600, 0, 0, 0, 0, 0, 1200])
        XCTAssertEqual(report.totalSeconds, 1800)
        XCTAssertEqual(report.averageSeconds, 900, "Only the two days with focus count.")
        XCTAssertTrue(report.hasEarlierFocus)
    }

    func testWeeklyReportUsesCompleteCalendarWeeksAndKeepsZeroWeeks() {
        var sundayCalendar = calendar
        sundayCalendar.firstWeekday = 1 // Weeks must start on Monday anyway.
        let report = ListFocusReport.make(events: [
            event(date(9, 28).addingTimeInterval(-1)),
            event(date(9, 28), seconds: 300),
            event(date(11, 8).addingTimeInterval(-1), seconds: 600),
            event(date(11, 8), seconds: 900),
            event(date(11, 9), seconds: 1_200),
            event(date(11, 16), seconds: 2_400)
        ], granularity: .week, now: date(11, 17, 12), calendar: sundayCalendar)

        XCTAssertEqual(report.start, date(9, 28))
        XCTAssertEqual(report.end, date(11, 16))
        XCTAssertEqual(report.periods.map(\.seconds), [300, 0, 0, 0, 0, 1_500, 1_200])
        XCTAssertEqual(report.periods.last?.date, date(11, 9))
        XCTAssertEqual(report.periods.last?.lastDate, date(11, 15))
        XCTAssertEqual(report.totalSeconds, 3_000)
        XCTAssertEqual(report.averageSeconds, 1_000, "The four weeks without focus don't count.")
        XCTAssertEqual(report.dailyAverageSeconds, 750)
        XCTAssertEqual(report.periods.map(\.isCounted), [true, false, false, false, false, true, true])
        XCTAssertEqual(report.periods[5].focusedDays, [600, 900])
    }

    func testWeeksStartOnMondayWhateverTheMacSettingIncludingAcrossNewYear() {
        for firstWeekday in [1, 2, 7] {
            for minimumDays in [1, 4] {
                var setting = calendar
                setting.firstWeekday = firstWeekday
                setting.minimumDaysInFirstWeek = minimumDays
                // On Monday, November 30, the week that ended on Sunday is complete and includes Sunday.
                let report = ListFocusReport.make(events: [
                    event(date(11, 23).addingTimeInterval(-1), seconds: 300), event(date(11, 23), seconds: 600),
                    event(date(11, 29, 20), seconds: 6_960), event(date(11, 30), seconds: 900)
                ], granularity: .week, now: date(11, 30, 14), calendar: setting)
                XCTAssertEqual(report.periods.last?.date, date(11, 23))
                XCTAssertEqual(report.periods.last?.lastDate, date(11, 29))
                XCTAssertEqual(report.periods.suffix(2).map(\.seconds), [300, 7_560])
                XCTAssertEqual(report.periods.last?.focusedDays, [600, 6_960])

                let january = calendar.date(from: DateComponents(year: 2027, month: 1, day: 5))!
                let newYear = calendar.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 9))!
                let across = ListFocusReport.make(events: [event(date(12, 28)), event(newYear, seconds: 1_200)],
                                                  granularity: .week, now: january, calendar: setting)
                XCTAssertEqual(across.periods.last?.date, date(12, 28))
                XCTAssertEqual(across.periods.map(\.seconds), [0, 0, 0, 0, 0, 0, 1_800])
            }
        }
    }

    func testCalendarWindowSurvivesSpringAndAutumnDaylightSavingChanges() {
        for (month, day, expectedHours) in [(3, 11, 167.0), (11, 4, 169.0)] {
            let report = ListFocusReport.make(events: [], now: date(month, day, 12), calendar: calendar)
            XCTAssertEqual(report.periods.count, 7)
            XCTAssertEqual(report.end.timeIntervalSince(report.start) / 3600, expectedHours)
            XCTAssertTrue(report.periods.allSatisfy { calendar.component(.hour, from: $0.date) == 0 })
        }
    }

    func testListAndTaskTotalsSumRecordedDeltasWithoutCountingCompletionOrEstimates() {
        var completion = event(date(10, 12), seconds: 9000)
        completion.type = .taskCompleted
        var quick = event(date(10, 12), seconds: 9000)
        quick.itemKind = .quickTodo
        let report = ListFocusReport.make(events: [
            event(date(10, 12), seconds: 600),
            event(date(10, 12, 1), seconds: 300),
            event(date(10, 12, 2), seconds: 300, task: "other", list: "study", name: "Study"),
            completion, quick, event(date(10, 12), seconds: -.infinity),
            event(date(10, 12), seconds: .nan), event(date(10, 12), seconds: -60)
        ], now: date(10, 14), calendar: calendar)
        XCTAssertEqual(report.totalSeconds, 1200)
        XCTAssertEqual(report.lists.map(\.seconds), [900, 300])
        XCTAssertEqual(report.share(for: "list:work"), 0.75)
        XCTAssertEqual(report.share(for: "list:study"), 0.25)
        let day = report.periods.first { $0.date == date(10, 12) }!
        XCTAssertEqual(day.tasks.count, 2)
        XCTAssertEqual(day.tasks.first?.seconds, 900)
        XCTAssertEqual(day.seconds(for: "list:work"), 900)
    }

    func testSnapshotsPreserveOriginalListsAfterTaskMovesAndDeletion() {
        let moved = TaskItem(id: "task", reminderListIdentifier: "new", reminderListName: "New")
        let report = ListFocusReport.make(events: [
            event(date(10, 12), list: "original", name: "Original"),
            event(date(10, 12, 2), task: "deleted", list: "deleted-list", name: "Deleted list"),
            event(date(10, 12, 4), task: "unassigned", list: nil, name: "Unassigned")
        ], tasks: [moved], now: date(10, 14), calendar: calendar)
        XCTAssertEqual(Set(report.lists.map(\.id)), ["list:original", "list:deleted-list", "unassigned"])
        XCTAssertFalse(report.usesLegacyListAttribution)
        XCTAssertEqual(report.totalSeconds, 1800)
    }

    func testLegacyRecordsUseCurrentListAndKeepUnmatchedTimeUnassigned() {
        let task = TaskItem(id: "task", reminderListIdentifier: "work", reminderListName: "Work")
        let report = ListFocusReport.make(events: [
            event(date(10, 12), list: nil, name: nil),
            event(date(10, 12, 2), seconds: 300, task: "deleted", list: nil, name: nil)
        ], tasks: [task], now: date(10, 14), calendar: calendar)
        XCTAssertEqual(report.share(for: "list:work"), 2 / 3.0)
        XCTAssertEqual(report.share(for: "unassigned"), 1 / 3.0)
        XCTAssertTrue(report.usesLegacyListAttribution)
    }

    func testLegacyFocusCanResolveReminderIdentifierWhenLocalTaskIDDiffers() {
        let completed = TaskItem(
            id: "local-id", reminderID: "apple-id", isCompleted: true,
            reminderListIdentifier: "study", reminderListName: "Study"
        )
        let report = ListFocusReport.make(
            events: [event(date(10, 12), task: "apple-id", list: nil, name: nil)],
            tasks: [completed], now: date(10, 14), calendar: calendar
        )
        XCTAssertEqual(report.lists.first?.name, "Study")
        XCTAssertEqual(report.share(for: "list:study"), 1)
    }

    func testSameNamedListsStaySeparateAndRenamesUseCurrentDisplayNames() {
        let report = ListFocusReport.make(events: [
            event(date(10, 12), list: "one", name: "Work"),
            event(date(10, 12), list: "two", name: "Work")
        ], listNames: ["one": "Renamed"], now: date(10, 14), calendar: calendar)
        XCTAssertEqual(report.lists.count, 2)
        XCTAssertEqual(report.lists.first { $0.id == "list:one" }?.name, "Renamed")
        XCTAssertEqual(report.share(for: "list:one"), 0.5)
    }

    func testEmptyReportHasSevenZeroDaysAndSafeDurations() {
        let report = ListFocusReport.make(events: [], now: date(10, 14), calendar: calendar)
        XCTAssertEqual(report.periods.count, 7)
        XCTAssertTrue(report.periods.allSatisfy { $0.tasks.isEmpty && $0.seconds == 0 })
        XCTAssertEqual(report.totalSeconds, 0)
        XCTAssertEqual(report.share(for: "missing"), 0)
        XCTAssertNil(report.averageSeconds)
        XCTAssertNil(report.dailyAverageSeconds)
        XCTAssertFalse(report.hasEarlierFocus)
        XCTAssertEqual(report.axisHours, 1)
        XCTAssertEqual(ListFocusReport.duration(0), "0m")
        XCTAssertEqual(ListFocusReport.duration(10), "<1m")
        XCTAssertEqual(ListFocusReport.duration(3599), "1h")
        XCTAssertEqual(ListFocusReport.duration(5400), "1h 30m")
    }

    func testDaysShownAsLessThanAMinuteStayInTotalsButNotAverages() {
        // The user's week: three real days, plus one that shows as <1m.
        let report = ListFocusReport.make(events: [
            event(date(11, 23), seconds: 6_510), event(date(11, 24), seconds: 8_910),
            event(date(11, 25), seconds: 18), event(date(11, 29), seconds: 6_936)
        ], now: date(11, 30, 14), calendar: calendar)
        XCTAssertEqual(ListFocusReport.duration(report.totalSeconds), "6h 13m")
        XCTAssertEqual(report.countedPeriods.map(\.date), [date(11, 23), date(11, 24), date(11, 29)])
        XCTAssertEqual(report.averageSeconds.map(ListFocusReport.duration), "2h 4m")
        XCTAssertEqual(report.axisHours, 3)
    }

    func testADayCountsExactlyWhenItsLabelShowsAtLeastOneMinute() {
        for seconds in [0, 1, 29, 29.9, 30, 31, 59, 60, 90] as [TimeInterval] {
            XCTAssertEqual(ListFocusReport.countsTowardAverage(seconds),
                           !["0m", "<1m"].contains(ListFocusReport.duration(seconds)), "\(seconds)")
        }
        XCTAssertFalse(ListFocusReport.countsTowardAverage(.nan))
        XCTAssertFalse(ListFocusReport.countsTowardAverage(.infinity))
        // Several short sessions in one day are added together first.
        let report = ListFocusReport.make(events: [
            event(date(10, 12, 9), seconds: 20), event(date(10, 12, 15), seconds: 20)
        ], now: date(10, 14), calendar: calendar)
        XCTAssertEqual(report.averageSeconds, 40)
    }

    func testAWeekOfVeryShortDaysDoesNotCountEvenWhenItsTotalIsOverAMinute() {
        var sunday = calendar
        sunday.firstWeekday = 1
        let report = ListFocusReport.make(events: (2...6).map { event(date(11, $0), seconds: 20) }
            + [event(date(11, 10), seconds: 3_600), event(date(11, 12), seconds: 1_800)],
            granularity: .week, now: date(11, 17), calendar: sunday)
        XCTAssertEqual(report.totalSeconds, 5_500)
        XCTAssertEqual(report.countedPeriods.map(\.date), [date(11, 9)])
        XCTAssertEqual(report.averageSeconds, 5_400)
        XCTAssertEqual(report.dailyAverageSeconds, 2_700)
    }

    func testEarlierPagesMeetWithoutGapsOrOverlapAcrossDaylightSavingChanges() {
        var sunday = calendar
        sunday.firstWeekday = 1
        for granularity in ListFocusReport.Granularity.allCases {
            let pages = (0...8).map {
                ListFocusReport.make(events: [event(date(10, 30))], granularity: granularity, page: $0,
                                     now: date(11, 17, 12), calendar: sunday)
            }
            for (later, earlier) in zip(pages, pages.dropFirst()) {
                XCTAssertEqual(earlier.end, later.start)
                XCTAssertEqual(earlier.periods.count, 7)
                XCTAssertTrue(earlier.periods.allSatisfy { sunday.component(.hour, from: $0.date) == 0 })
            }
            XCTAssertEqual(pages.reduce(0) { $0 + $1.totalSeconds }, 600, "Each record belongs to exactly one page.")
            let page = pages.firstIndex { $0.totalSeconds > 0 }!
            XCTAssertTrue(pages[..<page].allSatisfy(\.hasEarlierFocus))
            XCTAssertTrue(pages[page...].allSatisfy { !$0.hasEarlierFocus })
        }
    }

    func testSelectedAndCombinedDetailsAddUpAndComparisonsNeedTwoAverages() {
        var renamed = event(date(10, 13), seconds: 300)
        renamed.title = "Renamed"
        let report = ListFocusReport.make(events: [
            event(date(10, 12), seconds: 600), renamed,
            event(date(10, 13, 2), seconds: 900, task: "other", list: "study", name: "Study")
        ], now: date(10, 14), calendar: calendar)
        XCTAssertEqual(report.tasks.map(\.seconds), [900, 900])
        XCTAssertTrue(report.tasks.contains { $0.title == "Renamed" && $0.seconds == 900 })
        XCTAssertEqual(report.lists(in: report.periods[5]).map(\.id), ["list:work"])
        XCTAssertEqual(report.lists(in: report.periods[6]).map(\.seconds), [900, 300])
        XCTAssertTrue(report.lists(in: report.periods[0]).isEmpty)
        XCTAssertEqual(report.lists(in: nil).reduce(0) { $0 + $1.seconds }, report.totalSeconds)

        XCTAssertEqual(ListFocusReport.percentChange(to: 108, from: 100), 8)
        XCTAssertEqual(ListFocusReport.percentChange(to: 50, from: 100), -50)
        XCTAssertNil(ListFocusReport.percentChange(to: nil, from: 100))
        XCTAssertNil(ListFocusReport.percentChange(to: 100, from: nil))
    }

    @MainActor
    func testV5MigrationBacksUpAndPreservesFocusBeforeAddingOptionalListSnapshots() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("focus.sqlite")
        let old = CoreDataStack(configuration: .sqlite(at: url, modelVersion: .v5))
        try await old.prepare()
        let object = NSEntityDescription.insertNewObject(forEntityName: "BehaviorEventEntity", into: old.viewContext)
        let id = UUID()
        object.setValue(id, forKey: "id")
        object.setValue("progress", forKey: "typeRaw")
        object.setValue(date(10, 12), forKey: "occurredAt")
        object.setValue("task", forKey: "itemID")
        object.setValue("task", forKey: "itemKindRaw")
        object.setValue("Legacy task", forKey: "title")
        object.setValue("app", forKey: "sourceRaw")
        object.setValue(1200.0, forKey: "activeSeconds")
        try old.viewContext.save()
        for store in old.persistentContainer.persistentStoreCoordinator.persistentStores {
            try old.persistentContainer.persistentStoreCoordinator.remove(store)
        }
        let manager = PersistentStoreBackupManager()
        let backup = try XCTUnwrap(manager.createVerifiedPreV6BackupIfNeeded(sourceURL: url))
        XCTAssertTrue(backup.lastPathComponent.hasPrefix("TaskReminder-pre-v6-"))
        let current = CoreDataStack(configuration: .sqlite(at: url, modelVersion: .v6))
        try await current.prepare()
        let migrated = try XCTUnwrap(current.viewContext.fetch(NSFetchRequest<NSManagedObject>(entityName: "BehaviorEventEntity")).first)
        XCTAssertEqual(migrated.value(forKey: "id") as? UUID, id)
        XCTAssertEqual(migrated.value(forKey: "activeSeconds") as? Double, 1200)
        XCTAssertNil(migrated.value(forKey: "reminderListIdentifier"))
        migrated.setValue("work", forKey: "reminderListIdentifier")
        migrated.setValue("Work", forKey: "reminderListName")
        try current.viewContext.save()
        XCTAssertNil(try manager.createVerifiedPreV6BackupIfNeeded(sourceURL: url))
        for store in current.persistentContainer.persistentStoreCoordinator.persistentStores {
            try current.persistentContainer.persistentStoreCoordinator.remove(store)
        }
        let reopened = CoreDataStack(configuration: .sqlite(at: url, modelVersion: .v6))
        try await reopened.prepare()
        let saved = try XCTUnwrap(reopened.viewContext.fetch(NSFetchRequest<NSManagedObject>(entityName: "BehaviorEventEntity")).first)
        XCTAssertEqual(saved.value(forKey: "reminderListName") as? String, "Work")
        for store in reopened.persistentContainer.persistentStoreCoordinator.persistentStores {
            try reopened.persistentContainer.persistentStoreCoordinator.remove(store)
        }
    }
}
