import Foundation
import EventKit

class CalendarDetector {
    static let shared = CalendarDetector()
    private let eventStore = EKEventStore()
    
    func isWeekend(date: Date = Date()) -> Bool {
        Calendar.current.isDateInWeekend(date)
    }
    
    func isWithinActiveTime(date: Date = Date()) -> Bool {
        let settings = SettingsManager.shared.settings
        guard let startMin = settings.activeTimeStartMinutes,
              let endMin = settings.activeTimeEndMinutes else {
            return true
        }
        let calendar = Calendar.current
        let nowMin = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
        if startMin <= endMin {
            return nowMin >= startMin && nowMin <= endMin
        } else {
            return nowMin >= startMin || nowMin <= endMin
        }
    }
    
    func isInDNDPeriod(date: Date = Date()) -> Bool {
        let settings = SettingsManager.shared.settings
        let calendar = Calendar.current
        let weekday = calendar.component(.weekday, from: date)
        let previousWeekday = weekday == 1 ? 7 : weekday - 1
        let nowMin = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
        return settings.dndSlots.contains { slot in
            if slot.startMinutes <= slot.endMinutes {
                if let day = slot.dayOfWeek, day != weekday { return false }
                return nowMin >= slot.startMinutes && nowMin <= slot.endMinutes
            }

            if nowMin >= slot.startMinutes {
                return slot.dayOfWeek == nil || slot.dayOfWeek == weekday
            }
            if nowMin <= slot.endMinutes {
                return slot.dayOfWeek == nil || slot.dayOfWeek == previousWeekday
            }
            return false
        }
    }
    
    func isAnyHoliday(date: Date = Date()) -> Bool {
        let settings = SettingsManager.shared.settings
        if settings.detectHolidays, detectedHolidays().contains(where: { Calendar.current.isDate($0, inSameDayAs: date) }) {
            return true
        }
        if settings.manualHolidays.contains(where: { $0.contains(date) }) {
            return true
        }
        return false
    }
    
    func isFreePeriod(tasks: [TaskItem], date: Date = Date()) -> Bool {
        guard isWithinActiveTime(date: date) else { return false }
        guard !isInDNDPeriod(date: date) else { return false }
        let fourHoursFromNow = date.addingTimeInterval(4 * 3600)
        let urgentTasks = tasks.filter { task in
            guard let dueDate = task.dueDate, !task.isCompleted, task.category == .mustDo else { return false }
            return dueDate <= fourHoursFromNow
        }
        guard urgentTasks.isEmpty else { return false }
        guard !tasks.contains(where: {
            guard let dueDate = $0.dueDate else { return false }
            return dueDate < date && $0.priority == .high && !$0.isCompleted
        }) else { return false }
        return true
    }
    
    private func detectedHolidays() -> [Date] {
        let keywords = ["holiday", "vacation", "放假", "假期", "Holiday", "Christmas", "春节", "国庆"]
        let startDate = Calendar.current.date(byAdding: .year, value: -1, to: Date()) ?? Date()
        let endDate = Calendar.current.date(byAdding: .year, value: 1, to: Date()) ?? Date()
        let predicate = eventStore.predicateForEvents(withStart: startDate, end: endDate, calendars: nil)
        let events = eventStore.events(matching: predicate)
        return events.filter { event in
            keywords.contains { event.title?.localizedCaseInsensitiveContains($0) ?? false }
        }.flatMap { event -> [Date] in
            guard let eventStart = event.startDate, let eventEnd = event.endDate else { return [] }
            var dates: [Date] = []
            var current = eventStart
            while current <= eventEnd {
                dates.append(current)
                current = Calendar.current.date(byAdding: .day, value: 1, to: current) ?? eventEnd
            }
            return dates
        }
    }
}
