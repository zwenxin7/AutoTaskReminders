import XCTest
@testable import TaskReminder

final class TargetDateReviewTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        return value
    }

    func testTargetReviewBecomesDueEveryFourteenCalendarDays() throws {
        let created = date(2026, 9, 1)
        var plan = LongTermPlan(
            reminderID: "reminder",
            title: "Video",
            horizonKind: .targetDate,
            horizonDate: date(2027, 1, 31),
            createdAt: created
        )
        XCTAssertNil(TargetDateReviewRules.dueCycle(for: plan, now: date(2026, 9, 14), calendar: calendar))
        XCTAssertEqual(TargetDateReviewRules.dueCycle(for: plan, now: date(2026, 9, 15), calendar: calendar), 1)
        XCTAssertEqual(TargetDateReviewRules.dueCycle(for: plan, now: date(2026, 9, 28), calendar: calendar), 1)
        XCTAssertEqual(TargetDateReviewRules.dueCycle(for: plan, now: date(2026, 9, 29), calendar: calendar), 2)
        plan.horizonKind = .reviewDate
        XCTAssertNil(TargetDateReviewRules.dueCycle(for: plan, now: date(2026, 9, 29), calendar: calendar))
        plan.horizonKind = .targetDate
        plan.state = .paused
        XCTAssertNil(TargetDateReviewRules.dueCycle(for: plan, now: date(2026, 9, 29), calendar: calendar))
    }

    func testReportGroupsRecordedFocusDaysAndCalculatesProgressChange() {
        let plan = LongTermPlan(
            reminderID: "reminder",
            title: "Video",
            horizonKind: .targetDate,
            horizonDate: date(2027, 1, 31)
        )
        let task = TaskItem(id: "task", title: "Video", reminderID: "reminder", progress: 0.35)
        let events = [
            event(at: date(2026, 10, 10), progressBefore: 0.1, progressAfter: 0.2),
            event(at: date(2026, 10, 17), activeSeconds: 30 * 60),
            event(at: date(2026, 10, 17), activeSeconds: 15 * 60),
            event(at: date(2026, 10, 22), activeSeconds: 80 * 60),
            event(at: date(2026, 10, 27), activeSeconds: 30 * 60),
            event(at: date(2026, 10, 27), itemID: "other", activeSeconds: 2 * 60 * 60)
        ]
        let report = TargetDateReviewReport.make(
            plan: plan, task: task, events: events,
            now: date(2026, 10, 29), calendar: calendar
        )
        XCTAssertEqual(report.progressAtStart, 0.2)
        XCTAssertEqual(report.currentProgress, 0.35)
        XCTAssertEqual(report.totalFocusSeconds, 155 * 60)
        XCTAssertEqual(report.focusDays.map(\.seconds), [45 * 60, 80 * 60, 30 * 60])
    }

    func testReportDoesNotInventProgressHistory() {
        let plan = LongTermPlan(reminderID: "reminder", title: "Video", horizonDate: date(2027, 1, 31))
        let task = TaskItem(id: "task", title: "Video", reminderID: "reminder", progress: 0.35)
        let report = TargetDateReviewReport.make(
            plan: plan, task: task, events: [],
            now: date(2026, 10, 29), calendar: calendar
        )
        XCTAssertNil(report.progressAtStart)
        XCTAssertTrue(report.focusDays.isEmpty)
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    private func event(
        at date: Date,
        itemID: String = "task",
        progressBefore: Double? = nil,
        progressAfter: Double? = nil,
        activeSeconds: TimeInterval? = nil
    ) -> BehaviorEvent {
        BehaviorEvent(
            id: UUID(), type: .progress, occurredAt: date,
            itemID: itemID, itemKind: .task, title: "Video",
            difficulty: nil, priority: nil, category: nil, estimatedMinutes: nil,
            progressBefore: progressBefore, progressAfter: progressAfter,
            creditedProgress: 0, activeSeconds: activeSeconds,
            source: .app, dedupeKey: nil
        )
    }
}
