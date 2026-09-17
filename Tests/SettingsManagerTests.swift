import Foundation
@testable import TaskReminder

struct SettingsManagerTests {
    
    static func runAll() -> (passed: Int, failed: Int) {
        var passed = 0
        var failed = 0
        
        func assert(_ condition: Bool, _ name: String) {
            if condition { passed += 1 }
            else { failed += 1; print("FAIL: \(name)") }
        }
        
        let manager = SettingsManager.shared
        
        // Test: default values are sensible
        assert(manager.settings.daysBeforeDeadline == 3, "Default daysBeforeDeadline should be 3")
        assert(manager.settings.reminderIntervalMinutes == 60, "Default reminderInterval should be 60")
        assert(manager.settings.snoozeDelayMinutes == 30, "Default snooze should be 30")
        assert(manager.settings.minPriority == .low, "Default minPriority should be low")
        assert(!manager.settings.onlyMustDo, "Default onlyMustDo should be false")
        assert(manager.settings.activeTimeStartMinutes == 540, "Default start should be 540 (9 AM)")
        assert(manager.settings.activeTimeEndMinutes == 1320, "Default end should be 1320 (10 PM)")
        assert(manager.settings.soundVolume == 0.7, "Default volume should be 0.7")
        
        // Test: modify and persist
        manager.settings.daysBeforeDeadline = 7
        manager.save()
        assert(manager.settings.daysBeforeDeadline == 7, "Setting should update")
        manager.settings.daysBeforeDeadline = 3
        manager.save()
        assert(manager.settings.daysBeforeDeadline == 3, "Setting should reset")
        
        print("SettingsManagerTests: \(passed)/\(passed + failed) passed")
        return (passed, failed)
    }
}
