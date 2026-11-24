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
        XCTAssertEqual(report.averageSeconds, 1800 / 7.0)
    }

    func testWeeklyReportUsesCompleteCalendarWeeksAndKeepsZeroWeeks() {
        var mondayCalendar = calendar
        mondayCalendar.firstWeekday = 2
        let report = ListFocusReport.make(events: [
            event(date(9, 28).addingTimeInterval(-1)),
            event(date(9, 28), seconds: 300),
            event(date(11, 8).addingTimeInterval(-1), seconds: 600),
            event(date(11, 8), seconds: 900),
            event(date(11, 9), seconds: 1_200),
            event(date(11, 16), seconds: 2_400)
        ], granularity: .week, now: date(11, 17, 12), calendar: mondayCalendar)

        XCTAssertEqual(report.start, date(9, 28))
        XCTAssertEqual(report.end, date(11, 16))
        XCTAssertEqual(report.periods.map(\.seconds), [300, 0, 0, 0, 0, 1_500, 1_200])
        XCTAssertEqual(report.periods.last?.date, date(11, 9))
        XCTAssertEqual(report.periods.last?.lastDate, date(11, 15))
        XCTAssertEqual(report.totalSeconds, 3_000)
        XCTAssertEqual(report.averageSeconds, 3_000 / 7.0)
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
            event(date(10, 12), task: "deleted", list: "deleted-list", name: "Deleted list"),
            event(date(10, 12), task: "unassigned", list: nil, name: "Unassigned")
        ], tasks: [moved], now: date(10, 14), calendar: calendar)
        XCTAssertEqual(Set(report.lists.map(\.id)), ["list:original", "list:deleted-list", "unassigned"])
        XCTAssertFalse(report.usesLegacyListAttribution)
        XCTAssertEqual(report.totalSeconds, 1800)
    }

    func testLegacyRecordsUseCurrentListAndKeepUnmatchedTimeUnassigned() {
        let task = TaskItem(id: "task", reminderListIdentifier: "work", reminderListName: "Work")
        let report = ListFocusReport.make(events: [
            event(date(10, 12), list: nil, name: nil),
            event(date(10, 12), seconds: 300, task: "deleted", list: nil, name: nil)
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
        XCTAssertEqual(ListFocusReport.duration(0), "0m")
        XCTAssertEqual(ListFocusReport.duration(10), "<1m")
        XCTAssertEqual(ListFocusReport.duration(3599), "1h")
        XCTAssertEqual(ListFocusReport.duration(5400), "1h 30m")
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
