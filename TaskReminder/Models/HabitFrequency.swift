import Foundation

enum HabitFrequency: Codable, Equatable {
    case daily
    case weekdays
    case weekends
    case custom(days: Set<Int>)
    case weeklyCount(Int)
    
    func shouldRemind(on date: Date) -> Bool {
        let calendar = Calendar.current
        let weekday = calendar.component(.weekday, from: date)
        switch self {
        case .daily:
            return true
        case .weekdays:
            return weekday >= 2 && weekday <= 6
        case .weekends:
            return weekday == 1 || weekday == 7
        case .custom(let days):
            return days.contains(weekday)
        case .weeklyCount:
            return true
        }
    }
    
    var displayName: String {
        switch self {
        case .daily: return "Daily"
        case .weekdays: return "Weekdays"
        case .weekends: return "Weekends"
        case .custom: return "Custom Days"
        case .weeklyCount(let n): return "\(n)× per week"
        }
    }
    
    enum CodingKeys: String, CodingKey {
        case type, days, count
    }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "daily": self = .daily
        case "weekdays": self = .weekdays
        case "weekends": self = .weekends
        case "custom":
            let days = try container.decode(Set<Int>.self, forKey: .days)
            self = .custom(days: days)
        case "weeklyCount":
            let count = try container.decode(Int.self, forKey: .count)
            self = .weeklyCount(count)
        default: throw DecodingError.dataCorruptedError(forKey: .type, in: container, debugDescription: "Unknown type")
        }
    }
    
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .daily: try container.encode("daily", forKey: .type)
        case .weekdays: try container.encode("weekdays", forKey: .type)
        case .weekends: try container.encode("weekends", forKey: .type)
        case .custom(let days):
            try container.encode("custom", forKey: .type)
            try container.encode(days, forKey: .days)
        case .weeklyCount(let count):
            try container.encode("weeklyCount", forKey: .type)
            try container.encode(count, forKey: .count)
        }
    }
}
