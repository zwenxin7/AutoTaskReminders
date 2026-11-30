import XCTest
import CoreData
@testable import TaskReminder

@MainActor
final class CalendarPersistenceIntegrationTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/New_York")!; return c
    }
    private func date(_ offset: Int = 0, hour: Int = 9) -> Date {
        let base = calendar.date(from: DateComponents(year: 2026, month: 10, day: 22, hour: hour))!
        return calendar.date(byAdding: .day, value: offset, to: base)!
    }
    func testV6BackupMigrationPreservesAnchorAndManualFlagSurvivesReload() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("CalendarV7-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Calendar.sqlite")
        let old = CoreDataStack(configuration: .sqlite(at: url, modelVersion: .v6))
        try await old.prepare()
        let original = LongTermAnchor(planID: UUID(), weekCommitmentID: UUID(), reminderID: "test", title: "Preserved focus block",
            startDate: date(3), endDate: date(3, hour: 10))
        XCTAssertTrue(LongTermStore(coreDataStack: old).saveAnchor(original, projectToCalendar: false))
        try close(old)
        let backup = try XCTUnwrap(PersistentStoreBackupManager().createVerifiedPreV7BackupIfNeeded(sourceURL: url))
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path))
        let upgraded = CoreDataStack(configuration: .sqlite(at: url, modelVersion: .v7))
        try await upgraded.prepare()
        let store = LongTermStore(coreDataStack: upgraded); try store.reload()
        var anchor = try XCTUnwrap(store.anchors.first)
        XCTAssertEqual(anchor.id, original.id)
        XCTAssertEqual(anchor.startDate, original.startDate)
        XCTAssertNil(anchor.isManuallyScheduled)
        anchor.isManuallyScheduled = true
        XCTAssertTrue(store.saveAnchor(anchor, projectToCalendar: false))
        try store.reload()
        XCTAssertEqual(store.anchors.first?.isManuallyScheduled, true)
        XCTAssertNil(try PersistentStoreBackupManager().createVerifiedPreV7BackupIfNeeded(sourceURL: url))
        try close(upgraded)
    }
    func testAvailabilityChangesDoNotInvalidateManualFocusBlock() async throws {
        let stack = CoreDataStack(configuration: .inMemory()); try await stack.prepare()
        let store = LongTermStore(coreDataStack: stack)
        let start = Date().addingTimeInterval(3 * 86400)
        let anchor = LongTermAnchor(planID: UUID(), weekCommitmentID: UUID(), reminderID: "test", title: "Manual",
            startDate: start, endDate: start.addingTimeInterval(3600), isManuallyScheduled: true)
        XCTAssertTrue(store.saveAnchor(anchor, projectToCalendar: false))
        let availability = AvailabilityBlock(startDate: start, endDate: start.addingTimeInterval(3600), taskTypeListIDs: ["study"])
        XCTAssertTrue(store.saveAvailabilityBlock(availability))
        XCTAssertTrue(store.deleteAvailabilityBlock(id: availability.id))
        XCTAssertEqual(store.anchors.first?.state, .planned)
        XCTAssertEqual(store.anchors.first?.startDate, start)
        var legacy = anchor; legacy.isManuallyScheduled = nil
        let decoded = try JSONDecoder().decode(LongTermAnchor.self, from: JSONEncoder().encode(legacy))
        XCTAssertNil(decoded.isManuallyScheduled)
    }
    func testBrowsingFutureWeekLeavesSchedulerSnapshotIntact() async throws {
        let stack = CoreDataStack(configuration: .inMemory()); try await stack.prepare()
        let store = LongTermStore(coreDataStack: stack)
        let current = snapshot("current", start: date()), future = snapshot("future", start: date(14))
        store.setExternalCalendarEvents([current])
        let coordinator = LongTermCoordinator(store: store, calendarService: CalendarFixtureService(events: [future]), nowProvider: { self.date() }, calendar: calendar)
        let result = try await coordinator.calendarEvents(for: date(14))
        XCTAssertEqual(result.map(\.id), ["future"])
        XCTAssertEqual(store.externalCalendarEvents, [current])
    }
    func testWeeklySuggestionsUseSelectedWeekAndItsCalendarContext() async throws {
        let stack = CoreDataStack(configuration: .inMemory()); try await stack.prepare()
        let store = LongTermStore(coreDataStack: stack)
        _ = try store.stagePlan(reminderID: "long", title: "Research", taskTypeListIdentifier: "study",
            draft: LongTermPlanDraft(horizonDate: date(60)), now: date())
        try stack.saveContextThrowing(); try store.reload()
        let future = date(14), week = LongTermPlanningRules.mondayStart(for: future, calendar: calendar)
        let availability = AvailabilityBlock(startDate: calendar.startOfDay(for: week),
            endDate: calendar.date(bySettingHour: 23, minute: 45, second: 0, of: week)!, taskTypeListIDs: ["study"], recurrence: .daily)
        XCTAssertTrue(store.saveAvailabilityBlock(availability))
        let coordinator = LongTermCoordinator(store: store, calendarService: CalendarFixtureService(events: []), nowProvider: { self.date() }, calendar: calendar)
        let proposal = try coordinator.prepareWeek(containing: future, snapshots: [])
        XCTAssertEqual(proposal.weekStart, week)
        XCTAssertEqual(proposal.anchors.count, 5)
        let end = calendar.date(byAdding: .day, value: 7, to: week)!
        XCTAssertTrue(proposal.anchors.allSatisfy { $0.startDate >= week && $0.endDate < end })
        XCTAssertTrue(store.anchors.isEmpty, "Suggestions must remain a preview until applied")
        XCTAssertTrue(coordinator.confirmWeek(proposal))
        XCTAssertEqual(store.plans.first?.state, .backlog, "Future confirmation must not replace the current active pool")
        XCTAssertEqual(store.anchors.count, 5)
        coordinator.discardProposal()
        XCTAssertNil(coordinator.currentProposal)
    }
    func testPlannedWeekCannotBeAppliedAgain() async throws {
        let stack = CoreDataStack(configuration: .inMemory()); try await stack.prepare()
        let store = LongTermStore(coreDataStack: stack)
        _ = try store.stagePlan(reminderID: "long", title: "Research", taskTypeListIdentifier: "study",
            draft: LongTermPlanDraft(horizonDate: date(60)), now: date())
        try stack.saveContextThrowing(); try store.reload()
        let week = LongTermPlanningRules.mondayStart(for: date(14), calendar: calendar)
        XCTAssertTrue(store.saveAvailabilityBlock(AvailabilityBlock(startDate: calendar.startOfDay(for: week),
            endDate: calendar.date(bySettingHour: 23, minute: 45, second: 0, of: week)!, taskTypeListIDs: ["study"], recurrence: .daily)))
        let coordinator = LongTermCoordinator(store: store, calendarService: CalendarFixtureService(events: []), nowProvider: { self.date() }, calendar: calendar)
        let first = try coordinator.prepareWeek(containing: date(14), snapshots: [])
        let other = try coordinator.prepareWeek(containing: date(14), snapshots: [])
        XCTAssertTrue(coordinator.confirmWeek(first))
        var finished = try XCTUnwrap(store.anchors.first { $0.id == first.anchors[0].id })
        finished.state = .valid
        XCTAssertTrue(store.saveAnchor(finished, projectToCalendar: false))
        let saved = Set(store.anchors.map(\.id))

        XCTAssertFalse(coordinator.confirmWeek(first), "Applying the same suggestions must not reset results")
        XCTAssertFalse(coordinator.confirmWeek(other), "Older suggestions must not add a second set")
        XCTAssertThrowsError(try coordinator.prepareWeek(containing: date(14), snapshots: [])) {
            XCTAssertEqual($0 as? LongTermPlanningError, .weekAlreadyPlanned)
        }
        try store.reload()
        XCTAssertEqual(Set(store.anchors.map(\.id)), saved)
        XCTAssertEqual(store.anchors.first { $0.id == finished.id }?.state, .valid)
        XCTAssertEqual(store.weeks.count, 1)

        // The same Monday after a time-zone change is still planned; the next week isn't.
        XCTAssertTrue(LongTermPlanningRules.isWeekPlanned(starting: week.addingTimeInterval(13 * 3600), in: store.weeks))
        XCTAssertNoThrow(try coordinator.prepareWeek(containing: date(21), snapshots: []))
    }
    func testDeletingCalendarEventKeepsFinishedAnchorResults() async throws {
        let stack = CoreDataStack(configuration: .inMemory()); try await stack.prepare()
        let store = LongTermStore(coreDataStack: stack)
        let expected: [LongTermAnchorState: LongTermAnchorState] = [.valid: .valid, .completed: .completed, .missed: .missed,
            .planned: .needsReplan, .started: .needsReplan, .needsReplan: .needsReplan]
        for (state, result) in expected {
            let anchor = LongTermAnchor(planID: UUID(), weekCommitmentID: UUID(), reminderID: "test", title: state.rawValue,
                startDate: date(), endDate: date(hour: 10), state: state, calendarEventID: "deleted", activeSeconds: 1_800)
            XCTAssertTrue(store.saveAnchor(anchor, projectToCalendar: false))
            for _ in 0..<2 { store.importExternalAnchorChange(id: anchor.id, snapshot: nil) }
            let saved = try XCTUnwrap(store.anchors.first { $0.id == anchor.id })
            XCTAssertEqual(saved.state, result, state.rawValue)
            XCTAssertNil(saved.calendarEventID)
            XCTAssertEqual(saved.activeSeconds, 1_800)
        }
    }
    func testRepeatedOccurrenceEditsAndUndoKeepOneAuthoritativeException() async throws {
        let stack = CoreDataStack(configuration: .inMemory()); try await stack.prepare()
        let store = LongTermStore(coreDataStack: stack)
        let original = date(7)
        let event = ScheduleEvent(title: "Class", startDate: original, endDate: original.addingTimeInterval(3600), recurrence: .weekly, weekdays: [.thursday])
        XCTAssertTrue(store.saveScheduleEvent(event))
        var moved = event; moved.startDate = date(8); moved.endDate = date(8).addingTimeInterval(3600)
        XCTAssertTrue(store.saveScheduleEvent(moved, scope: .thisEvent, occurrenceStartDate: original))
        let firstMove = try XCTUnwrap(CalendarScheduleRules.occurrences(events: store.scheduleEvents, exceptions: store.scheduleExceptions, on: date(8), calendar: calendar).first)
        XCTAssertEqual(firstMove.recurrenceIdentity, original)
        moved.startDate = date(9); moved.endDate = date(9).addingTimeInterval(3600)
        XCTAssertTrue(store.saveScheduleEvent(moved, scope: .thisEvent, occurrenceStartDate: firstMove.recurrenceIdentity))
        XCTAssertEqual(store.scheduleExceptions.count, 1)
        XCTAssertTrue(CalendarScheduleRules.occurrences(events: store.scheduleEvents, exceptions: store.scheduleExceptions, on: date(8), calendar: calendar).isEmpty)
        let secondMove = try XCTUnwrap(CalendarScheduleRules.occurrences(events: store.scheduleEvents, exceptions: store.scheduleExceptions, on: date(9), calendar: calendar).first)
        XCTAssertEqual(secondMove.recurrenceIdentity, original)
        XCTAssertTrue(store.saveScheduleEvent(event, scope: .thisEvent, occurrenceStartDate: secondMove.recurrenceIdentity))
        XCTAssertEqual(store.scheduleExceptions.count, 1)
        XCTAssertTrue(CalendarScheduleRules.occurrences(events: store.scheduleEvents, exceptions: store.scheduleExceptions, on: date(8), calendar: calendar).isEmpty)
        XCTAssertEqual(CalendarScheduleRules.occurrences(events: store.scheduleEvents, exceptions: store.scheduleExceptions, on: original, calendar: calendar).first?.startDate, original)
        XCTAssertTrue(store.deleteScheduleEvent(id: event.id, scope: .thisEvent, occurrenceStartDate: original))
        XCTAssertEqual(store.scheduleExceptions.count, 1)
        XCTAssertTrue(CalendarScheduleRules.occurrences(events: store.scheduleEvents, exceptions: store.scheduleExceptions, on: original, calendar: calendar).isEmpty)
    }
    private func snapshot(_ id: String, start: Date) -> CalendarEventSnapshot {
        CalendarEventSnapshot(eventID: id, calendarID: "test", calendarTitle: "Test", calendarColorHex: "#123456", title: id, location: nil, notes: nil,
            startDate: start, endDate: start.addingTimeInterval(3600), isAllDay: false, isFree: false, isOwnedSchedule: false, isOwnedAnchor: false, stableIdentity: nil)
    }
    private func close(_ stack: CoreDataStack) throws {
        let coordinator = stack.persistentContainer.persistentStoreCoordinator
        for store in coordinator.persistentStores { try coordinator.remove(store) }
    }
}

private struct CalendarFixtureService: CalendarAvailabilityServicing {
    let events: [CalendarEventSnapshot]
    func listEventCalendars(selectedIDs: Set<String>) async throws -> [CalendarListSnapshot] { [] }
    func fetchCalendarEvents(in range: DateInterval, selectedCalendarIDs: Set<String>) async throws -> [CalendarEventSnapshot] { events }
}
