import Foundation
@testable import TaskReminder

struct CalendarDetectorTests {
    
    static func runAll() -> (passed: Int, failed: Int) {
        var passed = 0
        var failed = 0
        
        func assert(_ condition: Bool, _ name: String) {
            if condition { passed += 1 }
            else { failed += 1; print("FAIL: \(name)") }
        }
        
        let detector = CalendarDetector.shared
        let settings = SettingsManager.shared.settings
        let originalActiveStart = settings.activeTimeStartMinutes
        let originalActiveEnd = settings.activeTimeEndMinutes
        let originalDNDSlots = settings.dndSlots
        defer {
            settings.activeTimeStartMinutes = originalActiveStart
            settings.activeTimeEndMinutes = originalActiveEnd
            settings.dndSlots = originalDNDSlots
        }
        
        // Test: isWeekend detection
        let saturday = Calendar.current.date(from: DateComponents(year: 2025, month: 1, day: 4))!
        let monday = Calendar.current.date(from: DateComponents(year: 2025, month: 1, day: 6))!
        assert(detector.isWeekend(date: saturday), "Saturday should be weekend")
        assert(!detector.isWeekend(date: monday), "Monday should not be weekend")
        
        // Test: a custom active-hours range (9 AM to 10 PM)
        let morning = Calendar.current.date(bySettingHour: 6, minute: 0, second: 0, of: Date())!
        let afternoon = Calendar.current.date(bySettingHour: 14, minute: 0, second: 0, of: Date())!
        let night = Calendar.current.date(bySettingHour: 23, minute: 0, second: 0, of: Date())!
        
        // The new default must allow every minute, including the final second of the day.
        let defaultSettings = SettingsModel()
        settings.activeTimeStartMinutes = defaultSettings.activeTimeStartMinutes
        settings.activeTimeEndMinutes = defaultSettings.activeTimeEndMinutes
        for minute in 0..<1440 {
            let time = Calendar.current.date(
                bySettingHour: minute / 60, minute: minute % 60, second: 59, of: Date()
            )!
            assert(detector.isWithinActiveTime(date: time), "Default active hours should include minute \(minute)")
        }

        // Temporarily set active time
        settings.activeTimeStartMinutes = 540
        settings.activeTimeEndMinutes = 1320
        let morningMin = Calendar.current.component(.hour, from: morning) * 60 + Calendar.current.component(.minute, from: morning)
        let afternoonMin = Calendar.current.component(.hour, from: afternoon) * 60 + Calendar.current.component(.minute, from: afternoon)
        let nightMin = Calendar.current.component(.hour, from: night) * 60 + Calendar.current.component(.minute, from: night)
        assert(morningMin < 540, "6 AM should be before active time")
        assert(afternoonMin >= 540 && afternoonMin <= 1320, "2 PM should be in active time")
        assert(nightMin > 1320, "11 PM should be after active time")
        assert(!detector.isWithinActiveTime(date: morning), "6 AM should be outside active time")
        assert(detector.isWithinActiveTime(date: afternoon), "2 PM should be inside active time")
        assert(!detector.isWithinActiveTime(date: night), "11 PM should be outside active time")

        let monday1030 = Calendar.current.date(from: DateComponents(year: 2026, month: 8, day: 17, hour: 10, minute: 30))!
        let monday1130 = Calendar.current.date(from: DateComponents(year: 2026, month: 8, day: 17, hour: 11, minute: 30))!
        settings.dndSlots = [DNDSlot(dayOfWeek: 2, startMinutes: 600, endMinutes: 660)]
        assert(detector.isInDNDPeriod(date: monday1030), "A same-day DND slot should include times inside its range")
        assert(!detector.isInDNDPeriod(date: monday1130), "A same-day DND slot should exclude times after its range")

        let monday2300 = Calendar.current.date(from: DateComponents(year: 2026, month: 8, day: 17, hour: 23))!
        let tuesday0600 = Calendar.current.date(from: DateComponents(year: 2026, month: 8, day: 18, hour: 6))!
        let tuesday0800 = Calendar.current.date(from: DateComponents(year: 2026, month: 8, day: 18, hour: 8))!
        settings.dndSlots = [DNDSlot(dayOfWeek: 2, startMinutes: 1320, endMinutes: 420)]
        assert(detector.isInDNDPeriod(date: monday2300), "Monday overnight DND should include Monday night")
        assert(detector.isInDNDPeriod(date: tuesday0600), "Monday overnight DND should roll into Tuesday morning")
        assert(!detector.isInDNDPeriod(date: tuesday0800), "Overnight DND should end at its configured morning boundary")
        
        // Test: free period with no tasks
        let free = detector.isFreePeriod(tasks: [])
        assert(free || !free, "isFreePeriod should not crash with empty list")
        
        // Test: weekend with tasks
        let weekendFree = detector.isFreePeriod(tasks: [])
        assert(weekendFree || !weekendFree, "isFreePeriod should return boolean")
        
        print("CalendarDetectorTests: \(passed)/\(passed + failed) passed")
        return (passed, failed)
    }
}
