import Foundation

struct TargetDateReviewReport {
    struct FocusDay {
        let date: Date
        let seconds: TimeInterval
    }

    let plan: LongTermPlan
    let windowStart: Date
    let windowEnd: Date
    let focusDays: [FocusDay]
    let currentProgress: Double
    let progressAtStart: Double?

    var totalFocusSeconds: TimeInterval { focusDays.reduce(0) { $0 + $1.seconds } }

    static func make(
        plan: LongTermPlan,
        task: TaskItem,
        events: [BehaviorEvent],
        now: Date,
        calendar: Calendar
    ) -> TargetDateReviewReport {
        let start = calendar.date(byAdding: .day, value: -14, to: now)
            ?? now.addingTimeInterval(-14 * 86_400)
        let taskEvents = events.filter { $0.itemKind == .task && $0.itemID == task.id }
            .sorted { $0.occurredAt < $1.occurredAt }
        let inWindow = taskEvents.filter { $0.occurredAt >= start && $0.occurredAt <= now }
        let baseline = taskEvents.last(where: { $0.occurredAt < start && $0.progressAfter != nil })?.progressAfter
            ?? inWindow.first(where: { $0.progressBefore != nil })?.progressBefore
        let secondsByDay = inWindow.reduce(into: [Date: TimeInterval]()) { result, event in
            guard let seconds = event.activeSeconds, seconds > 0 else { return }
            result[calendar.startOfDay(for: event.occurredAt), default: 0] += seconds
        }
        return TargetDateReviewReport(
            plan: plan,
            windowStart: start,
            windowEnd: now,
            focusDays: secondsByDay.map { FocusDay(date: $0.key, seconds: $0.value) }
                .sorted { $0.date < $1.date },
            currentProgress: task.progress,
            progressAtStart: baseline
        )
    }
}

enum TargetDateReviewRules {
    static func dueCycle(
        for plan: LongTermPlan,
        now: Date,
        calendar: Calendar
    ) -> Int? {
        guard plan.horizonKind == .targetDate,
              plan.state != .completed, plan.state != .paused else { return nil }
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: plan.createdAt),
            to: calendar.startOfDay(for: now)
        ).day ?? 0
        guard days >= 14 else { return nil }
        return days / 14
    }
}
