import XCTest
import CoreData
@testable import TaskReminder

final class PriorityAssessmentTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_900_000_000)

    func testPointRoundTripsAndLegacyTasksRemainUnassessed() throws {
        let assessment = PriorityAssessment(importance: 0.82, urgency: 0.19, assessedAt: now)
        let task = TaskItem(id: "point", priorityAssessment: assessment)
        let data = try JSONEncoder().encode(task)
        XCTAssertEqual(try JSONDecoder().decode(TaskItem.self, from: data).priorityAssessment, assessment)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy.removeValue(forKey: "priorityAssessment")
        let legacyData = try JSONSerialization.data(withJSONObject: legacy)
        XCTAssertNil(try JSONDecoder().decode(TaskItem.self, from: legacyData).priorityAssessment)
    }

    func testDeadlineCorrectionPreservesPointAndUnknownIsNotZeroRisk() throws {
        let ranker = TaskRanker.shared
        let point = PriorityAssessment(importance: 0.85, urgency: 0.1, assessedAt: now)
        var task = TaskItem(id: "deadline", priorityAssessment: point)
        XCTAssertNil(ranker.deadlineUrgency(for: task, at: now))
        XCTAssertEqual(ranker.effectiveUrgency(for: task, at: now), 0.1)
        task.dueDate = now.addingTimeInterval(2 * 3600)
        task.dueDateHasTime = true
        XCTAssertEqual(try XCTUnwrap(ranker.deadlineUrgency(for: task, at: now)), 0.95, accuracy: 0.00001)
        XCTAssertEqual(ranker.reminderTier(for: task, at: now), .critical)
        XCTAssertNotNil(ranker.deadlineCorrectionMessage(for: task, at: now))
        XCTAssertEqual(task.priorityAssessment, point)
        XCTAssertGreaterThan(ranker.effectiveUrgency(for: task, at: now.addingTimeInterval(3600)), 0.95)
    }

    func testPointImportanceIsNotPromotedByMustDoOrDifficulty() {
        let ranker = TaskRanker.shared
        let low = TaskItem(id: "low", category: .mustDo,
                           priorityAssessment: PriorityAssessment(importance: 0.1, urgency: 0.7), difficulty: 10)
        let high = TaskItem(id: "high", category: .wantTo,
                            priorityAssessment: PriorityAssessment(importance: 0.9, urgency: 0.7), difficulty: 1)
        XCTAssertEqual(ranker.normalizedTask(low).priority, .low)
        XCTAssertEqual(ranker.reminderTier(for: low, at: now), ranker.reminderTier(for: high, at: now))
        XCTAssertGreaterThan(ranker.score(task: high, at: now), ranker.score(task: low, at: now))
        XCTAssertEqual(ranker.prioritizingDeadlineTasks([high, low], at: now).map(\.id), ["high", "low"])
    }

    func testDateOnlyDeadlineUsesEndOfDayAndOverdueDoesNotBecomeCriticalLoop() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = calendar.startOfDay(for: now)
        let noon = start.addingTimeInterval(12 * 3600)
        var task = TaskItem(id: "date-only", dueDate: start,
                            priorityAssessment: PriorityAssessment(importance: 0.8, urgency: 0.1))
        let urgency = try XCTUnwrap(TaskRanker.shared.deadlineUrgency(for: task, at: noon, calendar: calendar))
        XCTAssertGreaterThan(urgency, 0.7)
        XCTAssertLessThan(urgency, 0.95)
        task.dueDate = noon.addingTimeInterval(-3600)
        task.dueDateHasTime = true
        XCTAssertEqual(TaskRanker.shared.reminderTier(for: task, at: noon), .focus)
        XCTAssertTrue(TaskRanker.shared.deadlineCorrectionMessage(for: task, at: noon)?.contains("overdue") == true)
    }

    @MainActor
    func testV4UpgradeKeepsLegacyMetadataAndDoesNotInventPoint() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("upgrade.sqlite")
        let old = CoreDataStack(configuration: .sqlite(at: url, modelVersion: .v4))
        try await old.prepare()
        let object = NSEntityDescription.insertNewObject(forEntityName: "ReminderMetadata", into: old.viewContext)
        object.setValue("legacy-point-upgrade", forKey: "reminderID")
        object.setValue("high", forKey: "customPriority")
        object.setValue("mustDo", forKey: "category")
        object.setValue(now, forKey: "createdAt")
        object.setValue(now, forKey: "lastModifiedAt")
        try old.viewContext.save()
        let coordinator = old.persistentContainer.persistentStoreCoordinator
        for store in coordinator.persistentStores { try coordinator.remove(store) }
        let backup = try PersistentStoreBackupManager().createVerifiedPreV5BackupIfNeeded(sourceURL: url, now: now)
        XCTAssertNotNil(backup)
        let current = CoreDataStack(configuration: .sqlite(at: url))
        try await current.prepare()
        let request = NSFetchRequest<NSManagedObject>(entityName: "ReminderMetadata")
        let migrated = try XCTUnwrap(current.viewContext.fetch(request).first)
        XCTAssertEqual(migrated.value(forKey: "customPriority") as? String, "high")
        XCTAssertNil(migrated.value(forKey: "priorityAssessmentData"))
        for store in current.persistentContainer.persistentStoreCoordinator.persistentStores {
            try current.persistentContainer.persistentStoreCoordinator.remove(store)
        }
    }
}
