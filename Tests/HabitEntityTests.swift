import Foundation
@testable import TaskReminder

struct HabitEntityTests {
    
    static func runAll() -> (passed: Int, failed: Int) {
        var passed = 0
        var failed = 0
        
        func assert(_ condition: Bool, _ name: String) {
            if condition { passed += 1 }
            else { failed += 1; print("FAIL: \(name)") }
        }
        
        // Test: HabitFrequency.shouldRemind
        let monday = Calendar.current.date(from: DateComponents(year: 2025, month: 1, day: 6))!
        let saturday = Calendar.current.date(from: DateComponents(year: 2025, month: 1, day: 4))!
        
        assert(HabitFrequency.daily.shouldRemind(on: monday), "Daily should remind on Monday")
        assert(HabitFrequency.daily.shouldRemind(on: saturday), "Daily should remind on Saturday")
        assert(HabitFrequency.weekdays.shouldRemind(on: monday), "Weekdays should remind on Monday")
        assert(!HabitFrequency.weekdays.shouldRemind(on: saturday), "Weekdays should NOT remind on Saturday")
        assert(HabitFrequency.weekends.shouldRemind(on: saturday), "Weekends should remind on Saturday")
        assert(!HabitFrequency.weekends.shouldRemind(on: monday), "Weekends should NOT remind on Monday")
        assert(HabitFrequency.custom(days: [2, 4]).shouldRemind(on: monday), "Custom days should remind on Monday (weekday 2)")
        assert(!HabitFrequency.custom(days: [2, 4]).shouldRemind(on: saturday), "Custom days should NOT remind if day not in set")
        
        // Test: Codable roundtrip for HabitFrequency
        do {
            let freq = HabitFrequency.custom(days: [1, 3, 5])
            let data = try JSONEncoder().encode(freq)
            let decoded = try JSONDecoder().decode(HabitFrequency.self, from: data)
            assert(!decoded.shouldRemind(on: saturday), "Custom(1,3,5) should not remind on Saturday (weekday 7)")
        } catch {
            failed += 1
            print("FAIL: HabitFrequency Codable roundtrip: \(error)")
        }
        
        // Test: HabitItem default values
        let habit = HabitItem()
        assert(habit.name == "", "Default habit name should be empty")
        assert(habit.category == .other, "Default habit category should be other")
        assert(habit.durationMinutes == 30, "Default habit duration should be 30")
        assert(habit.currentStreak == 0, "Default streak should be 0")
        assert(habit.completions.isEmpty, "Default completions should be empty")
        
        print("HabitEntityTests: \(passed)/\(passed + failed) passed")
        return (passed, failed)
    }
}
