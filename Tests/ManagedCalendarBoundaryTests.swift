import EventKit
import XCTest
@testable import TaskReminder

final class ManagedCalendarBoundaryTests: XCTestCase {
    func testUnverifiedLegacyCalendarCannotReceiveWritesOrDeletes() async throws {
        let suite = "TaskReminder.CalendarBoundary.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UnavailableDedicatedCalendarStore()
        let service = QuickTodoCalendarSyncService(eventStore: store, defaults: defaults, accessOverride: { true })
        defaults.set(store.unrelated.calendarIdentifier, forKey: "quickTodoCalendarIdentifier")
        var item = QuickTodoItem(title: "Private title")
        item.calendarEventID = "unverified-legacy-link"

        do {
            _ = try await service.upsertEvent(for: item)
            XCTFail("Missing dedicated destination must leave the operation pending")
        } catch QuickTodoCalendarSyncError.noWritableCalendar {}

        do {
            try await service.deleteEvent(for: item)
            XCTFail("A legacy link must not authorize deletion")
        } catch QuickTodoCalendarSyncError.unverifiedCalendarEvent {}

        XCTAssertFalse(store.inspectedLegacyCalendars)
        XCTAssertFalse(store.attemptedEventWrite)
    }

    func testCalendarIDAccountAndCompleteEventIdentityMustAllMatch() throws {
        let binding = ManagedCalendarBinding(calendarID: "dedicated", sourceID: "account")
        let identity = "taskreminder://small-todo/\(UUID())"
        let expectedURL = try XCTUnwrap(URL(string: identity))
        XCTAssertTrue(binding.matchesEvent(calendarID: "dedicated", sourceID: "account",
                                           eventURL: expectedURL, stableIdentity: identity))
        XCTAssertFalse(binding.matchesEvent(calendarID: "other", sourceID: "account",
                                            eventURL: expectedURL, stableIdentity: identity))
        XCTAssertFalse(binding.matchesEvent(calendarID: "dedicated", sourceID: "other",
                                            eventURL: expectedURL, stableIdentity: identity))
        XCTAssertFalse(binding.matchesEvent(calendarID: "dedicated", sourceID: "account",
                                            eventURL: nil, stableIdentity: identity))
        XCTAssertFalse(binding.matchesEvent(calendarID: "dedicated", sourceID: "account",
                                            eventURL: URL(string: identity + "/copy"), stableIdentity: identity))
    }
}

private final class UnavailableDedicatedCalendarStore: EKEventStore {
    lazy var unrelated: EKCalendar = {
        let calendar = EKCalendar(for: .event, eventStore: self)
        calendar.title = "TaskReminder Small To-Dos"
        return calendar
    }()
    var inspectedLegacyCalendars = false
    var attemptedEventWrite = false

    override var defaultCalendarForNewEvents: EKCalendar? { unrelated }
    override var sources: [EKSource] { [] }

    override func calendars(for entityType: EKEntityType) -> [EKCalendar] {
        inspectedLegacyCalendars = true
        return [unrelated]
    }
    override func calendar(withIdentifier identifier: String) -> EKCalendar? {
        inspectedLegacyCalendars = true
        return unrelated
    }
    override func save(_ event: EKEvent, span: EKSpan, commit: Bool) throws {
        attemptedEventWrite = true
    }
    override func remove(_ event: EKEvent, span: EKSpan, commit: Bool) throws {
        attemptedEventWrite = true
    }
}
