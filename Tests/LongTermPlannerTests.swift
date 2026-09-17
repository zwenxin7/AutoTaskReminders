import XCTest
import CoreData
@testable import TaskReminder

@MainActor
final class LongTermPlannerTests: XCTestCase {
    func testWeeklyAllocationFillsFiveAndRejectsMoreThanSeven() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let first = makePlan(title: "Thesis", desired: 2, horizon: now.addingTimeInterval(30 * 86_400))
        let second = makePlan(title: "Language", desired: 1, horizon: now.addingTimeInterval(60 * 86_400))
        let allocation = try LongTermPlanningRules.weeklyAllocations(for: [first, second])
        XCTAssertEqual(allocation.values.reduce(0, +), 5)
        XCTAssertGreaterThanOrEqual(allocation[first.id] ?? 0, 2)

        let overloaded = [
            makePlan(title: "A", desired: 3, horizon: now),
            makePlan(title: "B", desired: 3, horizon: now),
            makePlan(title: "C", desired: 2, horizon: now)
        ]
        XCTAssertThrowsError(try LongTermPlanningRules.weeklyAllocations(for: overloaded)) {
            XCTAssertEqual($0 as? LongTermPlanningError, .weeklyAnchorLimitExceeded(8))
        }
    }

    func testRecommendationCapsThreeAndPrioritizesDueMissedAndWaiting() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let due = makePlan(title: "Due", desired: 2, horizon: now.addingTimeInterval(-1))
        var missed = makePlan(title: "Missed", desired: 2, horizon: now.addingTimeInterval(100_000))
        missed.waitingSince = now
        var waiting = makePlan(title: "Waiting", desired: 2, horizon: now.addingTimeInterval(200_000))
        waiting.waitingSince = now.addingTimeInterval(-500_000)
        var fourth = makePlan(title: "Fourth", desired: 2, horizon: now.addingTimeInterval(300_000))
        fourth.waitingSince = now.addingTimeInterval(100_000)
        let selected = LongTermPlanningRules.recommendedActivePlans(
            from: [fourth, waiting, missed, due],
            unfulfilledPlanIDs: [missed.id],
            now: now
        )
        XCTAssertEqual(selected.count, 3)
        XCTAssertEqual(selected.first?.id, due.id)
        XCTAssertEqual(selected.dropFirst().first?.id, missed.id)
        XCTAssertTrue(selected.contains { $0.id == waiting.id })
    }

    func testAvailabilityMergesOverlapAndRequiresThirtyFiveMinutes() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let range = DateInterval(start: start, duration: 4 * 3600)
        let busy = [
            CalendarBusyInterval(startDate: start.addingTimeInterval(30 * 60), endDate: start.addingTimeInterval(75 * 60), sourceID: "class"),
            CalendarBusyInterval(startDate: start.addingTimeInterval(60 * 60), endDate: start.addingTimeInterval(120 * 60), sourceID: "meeting"),
            CalendarBusyInterval(startDate: start.addingTimeInterval(150 * 60), endDate: start.addingTimeInterval(175 * 60), sourceID: "short")
        ]
        let merged = CalendarAvailabilityCalculator.mergedBusyIntervals(busy, within: range)
        XCTAssertEqual(merged.count, 2)
        let gaps = CalendarAvailabilityCalculator.candidateGaps(activeRange: range, busy: busy)
        XCTAssertEqual(gaps.count, 1)
        XCTAssertEqual(gaps[0].start, start.addingTimeInterval(175 * 60))
        XCTAssertEqual(gaps[0].duration, 65 * 60, accuracy: 0.1)
    }

    func testTaskTypeAvailabilityRecurrenceUnionAndBoundaries() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let monday = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 9, day: 14, hour: 9))
        )
        let school = AvailabilityBlock(
            startDate: monday,
            endDate: monday.addingTimeInterval(3 * 3600),
            taskTypeListIDs: ["school"],
            recurrence: .weekly,
            weekdays: [.monday, .tuesday]
        )
        let work = AvailabilityBlock(
            startDate: monday.addingTimeInterval(3600),
            endDate: monday.addingTimeInterval(4 * 3600),
            taskTypeListIDs: ["work"],
            recurrence: .daily
        )
        let overlap = monday.addingTimeInterval(90 * 60)
        XCTAssertEqual(
            AvailabilityRules.eligibleTaskTypeIDs(
                at: overlap,
                blocks: [school, work],
                calendar: calendar
            ),
            ["school", "work"]
        )
        XCTAssertTrue(
            AvailabilityRules.isEligible(
                taskTypeListID: "school",
                at: overlap,
                blocks: [school, work],
                calendar: calendar
            )
        )
        XCTAssertFalse(
            AvailabilityRules.isEligible(
                taskTypeListID: "life",
                at: overlap,
                blocks: [school, work],
                calendar: calendar
            )
        )
        XCTAssertFalse(
            AvailabilityRules.isEligible(
                taskTypeListID: "school",
                at: monday.addingTimeInterval(3 * 3600),
                blocks: [school],
                calendar: calendar
            ),
            "The end boundary is exclusive"
        )
        let tuesday = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: overlap))
        XCTAssertTrue(
            AvailabilityRules.isEligible(
                taskTypeListID: "school",
                at: tuesday,
                blocks: [school],
                calendar: calendar
            )
        )
    }

    func testAvailabilitySubtractsCalendarConflicts() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 9, day: 14, hour: 9))
        )
        let block = AvailabilityBlock(
            startDate: start,
            endDate: start.addingTimeInterval(3 * 3600),
            taskTypeListIDs: ["school"]
        )
        let gaps = AvailabilityRules.availableIntervals(
            for: "school",
            on: start,
            blocks: [block],
            busy: [
                CalendarBusyInterval(
                    startDate: start.addingTimeInterval(3600),
                    endDate: start.addingTimeInterval(2 * 3600),
                    sourceID: "class"
                )
            ],
            minimumMinutes: 30,
            calendar: calendar
        )
        XCTAssertEqual(gaps.count, 2)
        XCTAssertEqual(gaps[0], DateInterval(start: start, duration: 3600))
        XCTAssertEqual(
            gaps[1],
            DateInterval(
                start: start.addingTimeInterval(2 * 3600),
                duration: 3600
            )
        )
    }

    func testManualAnchorPlacementRequiresTypeBlockActiveHoursAndNoConflict() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 9, day: 14, hour: 9))
        )
        let interval = DateInterval(start: start.addingTimeInterval(30 * 60), duration: 30 * 60)
        let block = AvailabilityBlock(
            startDate: start,
            endDate: start.addingTimeInterval(2 * 3600),
            taskTypeListIDs: ["school"]
        )
        let active = DateInterval(start: start, duration: 8 * 3600)
        XCTAssertTrue(AvailabilityRules.canPlaceAnchor(
            interval,
            taskTypeListID: "school",
            blocks: [block],
            activeRange: active,
            busy: [],
            calendar: calendar
        ))
        XCTAssertFalse(AvailabilityRules.canPlaceAnchor(
            interval,
            taskTypeListID: "work",
            blocks: [block],
            activeRange: active,
            busy: [],
            calendar: calendar
        ))
        XCTAssertFalse(AvailabilityRules.canPlaceAnchor(
            interval,
            taskTypeListID: "school",
            blocks: [block],
            activeRange: active,
            busy: [CalendarBusyInterval(
                startDate: interval.start,
                endDate: interval.end,
                sourceID: "class"
            )],
            calendar: calendar
        ))
    }

    func testDeletingAvailabilityMarksFutureAnchorNeedsReplan() async throws {
        let stack = CoreDataStack(configuration: .inMemory(modelVersion: .v4))
        try await stack.prepare()
        let store = LongTermStore(coreDataStack: stack)
        try store.reload()
        let start = Date(timeIntervalSince1970: 1_950_000_000)
        let block = AvailabilityBlock(
            startDate: start,
            endDate: start.addingTimeInterval(2 * 3600),
            taskTypeListIDs: ["school"]
        )
        XCTAssertTrue(store.saveAvailabilityBlock(block))
        let draft = LongTermPlanDraft(horizonDate: start.addingTimeInterval(30 * 86_400))
        _ = try LongTermStore.stagePlan(
            in: stack.viewContext,
            reminderID: "typed-long-term",
            title: "Thesis",
            taskTypeListIdentifier: "school",
            taskTypeListName: "School",
            draft: draft
        )
        try stack.saveContextThrowing()
        try store.reload()
        let plan = try XCTUnwrap(store.plans.first)
        let week = LongTermWeekCommitment(
            id: UUID(),
            planID: plan.id,
            weekStart: LongTermPlanningRules.mondayStart(for: start),
            isActive: true,
            allocatedAnchorCount: 1,
            progressBaseline: 0,
            outcomeMode: .milestone,
            isConfirmed: true,
            createdAt: start,
            updatedAt: start
        )
        let anchor = LongTermAnchor(
            planID: plan.id,
            weekCommitmentID: week.id,
            reminderID: plan.reminderID,
            title: plan.title,
            startDate: start.addingTimeInterval(10 * 60),
            endDate: start.addingTimeInterval(70 * 60)
        )
        XCTAssertTrue(store.saveWeek(commitments: [week], anchors: [anchor]))
        XCTAssertTrue(store.deleteAvailabilityBlock(id: block.id))
        XCTAssertEqual(store.anchors.first?.state, .needsReplan)
    }

    func testV3StoreMigratesToV4WithoutCreatingAvailability() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TaskReminder-V4Migration-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("TaskReminder.sqlite")
        let v3 = CoreDataStack(configuration: .sqlite(at: url, modelVersion: .v3))
        try await v3.prepare()
        let operation = try SyncOperationStore(context: v3.viewContext).enqueue(
            coalescingKey: SyncOperationKey.reminderState("v4-migration"),
            targetID: "v4-migration",
            payload: .reminderState(ReminderStateSyncPayload(reminderID: "v4-migration"))
        )
        try v3.saveContextThrowing()
        try close(v3)

        let v4 = CoreDataStack(configuration: .sqlite(at: url, modelVersion: .v4))
        try await v4.prepare()
        XCTAssertEqual(
            try SyncOperationStore(context: v4.viewContext).fetch(id: operation.id),
            operation
        )
        XCTAssertEqual(
            try v4.viewContext.count(
                for: NSFetchRequest(entityName: "AvailabilityBlockEntity")
            ),
            0
        )
        try close(v4)
    }

    func testScheduleProjectionAndDeleteShareAtomicOutboxBoundary() async throws {
        let stack = CoreDataStack(configuration: .inMemory(modelVersion: .v3))
        try await stack.prepare()
        let store = LongTermStore(coreDataStack: stack)
        try store.reload()
        let start = Date(timeIntervalSince1970: 1_900_000_000)
        let event = ScheduleEvent(
            title: "Weekly seminar",
            startDate: start,
            endDate: start.addingTimeInterval(3600),
            recurrence: .weekly,
            weekdays: [.monday, .wednesday],
            alertOffsetMinutes: 10
        )
        XCTAssertTrue(store.saveScheduleEvent(event))
        let operationStore = SyncOperationStore(context: stack.viewContext)
        let projection = try XCTUnwrap(
            operationStore.fetch(coalescingKey: SyncOperationKey.scheduleCalendar(event.id))
        )
        guard case .scheduleEventProjection(let payload) = projection.payload else {
            return XCTFail("Expected schedule projection")
        }
        XCTAssertEqual(payload.event.id, event.id)
        XCTAssertEqual(payload.event.title, event.title)
        XCTAssertEqual(payload.event.weekdays, event.weekdays)
        XCTAssertTrue(store.deleteScheduleEvent(id: event.id))
        let deletion = try XCTUnwrap(
            operationStore.fetch(coalescingKey: SyncOperationKey.scheduleCalendar(event.id))
        )
        guard case .scheduleEventDelete = deletion.payload else {
            return XCTFail("Delete must supersede projection")
        }
        XCTAssertTrue(store.scheduleEvents.isEmpty)
    }

    func testRecurringDeleteScopesRemainAvailableWithoutCalendarProjectionID() async throws {
        let stack = CoreDataStack(configuration: .inMemory(modelVersion: .v3))
        try await stack.prepare()
        let store = LongTermStore(coreDataStack: stack)
        try store.reload()
        let start = Date(timeIntervalSince1970: 1_900_000_000)
        let event = ScheduleEvent(
            title: "Local recurring event",
            startDate: start,
            endDate: start.addingTimeInterval(3600),
            recurrence: .weekly,
            weekdays: [.monday]
        )
        XCTAssertNil(event.calendarEventID)
        XCTAssertTrue(store.saveScheduleEvent(event))

        XCTAssertTrue(store.deleteScheduleEvent(
            id: event.id,
            scope: .thisAndFutureEvents,
            occurrenceStartDate: start
        ))

        XCTAssertEqual(store.scheduleEvents.map(\.id), [event.id])
        let exception = try XCTUnwrap(store.scheduleExceptions.last)
        XCTAssertEqual(exception.kind, .cancelledFuture)
        XCTAssertTrue(exception.appliesToOccurrenceAndFuture)
        XCTAssertTrue(exception.cancelsOccurrence)

        XCTAssertTrue(store.deleteScheduleEvent(id: event.id, scope: .allEvents))
        XCTAssertTrue(store.scheduleEvents.isEmpty)
        XCTAssertTrue(store.scheduleExceptions.isEmpty)
    }

    func testLegacyFutureDeleteExceptionStillCancelsOccurrences() {
        let exception = ScheduleEventException(
            id: UUID(),
            scheduleEventID: UUID(),
            originalStartDate: Date(),
            kind: .futureSeriesSplit,
            replacementStartDate: nil,
            replacementEndDate: nil,
            replacementTitle: nil,
            createdAt: Date()
        )

        XCTAssertTrue(exception.appliesToOccurrenceAndFuture)
        XCTAssertTrue(exception.cancelsOccurrence)
    }

    func testLongTermClassificationDraftStagesInSameContext() async throws {
        let stack = CoreDataStack(configuration: .inMemory(modelVersion: .v3))
        try await stack.prepare()
        let draft = LongTermPlanDraft(
            horizonKind: .targetDate,
            horizonDate: Date(timeIntervalSince1970: 1_950_000_000),
            desiredAnchorsPerWeek: 3,
            minimumFocusMinutes: 25,
            outcomeMode: .percentage
        )
        _ = try LongTermStore.stagePlan(
            in: stack.viewContext,
            reminderID: "long-reminder",
            title: "Learn distributed systems",
            draft: draft
        )
        XCTAssertTrue(stack.viewContext.hasChanges)
        try stack.saveContextThrowing()
        let request = NSFetchRequest<NSManagedObject>(entityName: "LongTermPlanEntity")
        let entity = try XCTUnwrap(stack.viewContext.fetch(request).first)
        XCTAssertEqual(entity.value(forKey: "reminderID") as? String, "long-reminder")
        XCTAssertEqual((entity.value(forKey: "desiredAnchorsPerWeek") as? NSNumber)?.intValue, 3)
    }

    func testV2StoreMigratesToV3AndPreservesOutbox() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TaskReminder-V3Migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("TaskReminder.sqlite")
        let v2 = CoreDataStack(configuration: .sqlite(at: url, modelVersion: .v2))
        try await v2.prepare()
        let operation = try SyncOperationStore(context: v2.viewContext).enqueue(
            coalescingKey: SyncOperationKey.reminderState("migration-reminder"),
            targetID: "migration-reminder",
            payload: .reminderState(ReminderStateSyncPayload(reminderID: "migration-reminder"))
        )
        try v2.saveContextThrowing()
        try close(v2)

        let v3 = CoreDataStack(configuration: .sqlite(at: url, modelVersion: .v3))
        try await v3.prepare()
        XCTAssertEqual(try SyncOperationStore(context: v3.viewContext).fetch(id: operation.id), operation)
        for entityName in ["ScheduleEventEntity", "LongTermPlanEntity", "LongTermAnchorEntity"] {
            XCTAssertEqual(try v3.viewContext.count(for: NSFetchRequest(entityName: entityName)), 0)
        }
        try close(v3)
    }

    func testLegacyMiniProgressJSONDecodesWithoutAnchorID() throws {
        let data = Data(#"{"id":"task","title":"Legacy","progress":0.2,"elapsedTime":60,"isPaused":false,"estimatedMinutes":25,"notes":"","sessions":[],"type":"task"}"#.utf8)
        let decoded = try JSONDecoder().decode(MiniProgressItem.self, from: data)
        XCTAssertNil(decoded.longTermAnchorID)
    }

    func testWeeklyCalendarSplitLayoutClampsAndRestoresUsableSizes() {
        XCTAssertEqual(
            WeeklyCalendarSplitLayout.sidebarWidth(proposed: 100, availableWidth: 1_400),
            WeeklyCalendarSplitLayout.minimumSidebarWidth
        )
        XCTAssertEqual(
            WeeklyCalendarSplitLayout.sidebarWidth(proposed: 900, availableWidth: 1_400),
            WeeklyCalendarSplitLayout.maximumSidebarWidth
        )
        XCTAssertEqual(
            WeeklyCalendarSplitLayout.sidebarWidth(proposed: 500, availableWidth: 1_100),
            380
        )
        XCTAssertEqual(
            WeeklyCalendarSplitLayout.allDayHeight(proposed: 12),
            WeeklyCalendarSplitLayout.minimumAllDayHeight
        )
        XCTAssertEqual(
            WeeklyCalendarSplitLayout.allDayHeight(proposed: 500),
            WeeklyCalendarSplitLayout.maximumAllDayHeight
        )
        XCTAssertEqual(
            WeeklyCalendarSplitLayout.allDayHeight(proposed: WeeklyCalendarSplitLayout.defaultAllDayHeight),
            WeeklyCalendarSplitLayout.defaultAllDayHeight
        )
    }

    private func makePlan(title: String, desired: Int, horizon: Date) -> LongTermPlan {
        LongTermPlan(
            reminderID: UUID().uuidString,
            title: title,
            horizonDate: horizon,
            desiredAnchorsPerWeek: desired
        )
    }

    private func close(_ stack: CoreDataStack) throws {
        let coordinator = stack.persistentContainer.persistentStoreCoordinator
        for store in coordinator.persistentStores { try coordinator.remove(store) }
    }
}
