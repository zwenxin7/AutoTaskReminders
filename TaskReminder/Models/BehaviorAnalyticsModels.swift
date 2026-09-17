import Foundation

enum BehaviorEventType: String, Codable {
    case snoozed
    case progress
    case taskCompleted
    case quickTodoCompleted
    case quickTodoReopened
}

enum BehaviorItemKind: String, Codable {
    case task
    case quickTodo
}

enum BehaviorEventSource: String, Codable {
    case app
    case appleReminders
    case backfill
}

struct BehaviorEvent: Identifiable, Equatable {
    var id: UUID
    var type: BehaviorEventType
    var occurredAt: Date
    var itemID: String
    var itemKind: BehaviorItemKind
    var title: String
    var difficulty: Int?
    var priority: TaskPriority?
    var category: TaskCategory?
    var estimatedMinutes: Int?
    var progressBefore: Double?
    var progressAfter: Double?
    var creditedProgress: Double
    var activeSeconds: TimeInterval?
    var source: BehaviorEventSource
    var dedupeKey: String?
    var completionCorrelationID: UUID? = nil
}

struct BehaviorReportPeriod: Equatable {
    var start: Date
    var end: Date

    static func lastSevenCompleteDays(
        before now: Date = Date(),
        calendar: Calendar = .current
    ) -> BehaviorReportPeriod {
        let end = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -7, to: end) ?? end.addingTimeInterval(-7 * 86400)
        return BehaviorReportPeriod(start: start, end: end)
    }

    func contains(_ date: Date) -> Bool {
        date >= start && date < end
    }
}

struct SnoozeDifficultyPoint: Identifiable, Equatable {
    var difficulty: Int
    var count: Int
    var id: Int { difficulty }
}

struct EfficiencyPoint: Identifiable, Equatable {
    var difficulty: Int
    var priority: TaskPriority
    var projectedCompletionMinutes: Double
    var minutesPerTenPercent: Double
    var estimatedCompletionMinutes: Double
    var sampleCount: Int

    var id: String { "\(difficulty)-\(priority.rawValue)" }

    var estimateDifferencePercent: Double? {
        guard estimatedCompletionMinutes > 0 else { return nil }
        return (projectedCompletionMinutes - estimatedCompletionMinutes) / estimatedCompletionMinutes * 100
    }
}

struct DailyCompletionPoint: Identifiable, Equatable {
    var date: Date
    var weekdayLabel: String
    var mainProgressPercent: Double
    var quickTodoCount: Int
    var id: Date { date }
}

struct HourlyCompletionPoint: Identifiable, Equatable {
    var hour: Int
    var averageMainProgressPercent: Double
    var averageQuickTodoCount: Double
    var id: Int { hour }

    var hourLabel: String {
        String(format: "%02d:00", hour)
    }
}

struct BehaviorReport: Equatable {
    var period: BehaviorReportPeriod
    var snoozes: [SnoozeDifficultyPoint]
    var efficiency: [EfficiencyPoint]
    var dailyCompletion: [DailyCompletionPoint]
    var hourlyCompletion: [HourlyCompletionPoint]
    var eventCount: Int

    var hasActivity: Bool {
        eventCount > 0 || dailyCompletion.contains { $0.mainProgressPercent > 0 || $0.quickTodoCount > 0 }
    }
}
