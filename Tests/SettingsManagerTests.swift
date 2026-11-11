import Foundation
import XCTest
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
        let defaults = SettingsModel()
        let originalDays = manager.settings.daysBeforeDeadline
        defer { manager.settings.daysBeforeDeadline = originalDays; manager.save() }

        // Defaults are a model contract, independent of valid saved preferences.
        assert(defaults.daysBeforeDeadline == 3, "Default daysBeforeDeadline should be 3")
        assert(defaults.reminderIntervalMinutes == 60, "Default reminderInterval should be 60")
        assert(SettingsModel().snoozeDelayMinutes == 15, "Default snooze should be 15")
        assert(defaults.minPriority == .low, "Default minPriority should be low")
        assert(!defaults.onlyMustDo, "Default onlyMustDo should be false")
        assert(SettingsModel().activeTimeStartMinutes == 0, "Default active hours should start at midnight")
        assert(SettingsModel().activeTimeEndMinutes == 1439, "Default active hours should include the whole day")
        assert(defaults.soundVolume == 0.7, "Default volume should be 0.7")
        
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

final class SettingsDefaultMigrationTests: XCTestCase {
    func testActiveHoursDefaultMigrationPreservesCustomAndNewlyChosenHours() throws {
        let settings = SettingsModel()
        XCTAssertEqual(settings.activeTimeStartMinutes, 0)
        XCTAssertEqual(settings.activeTimeEndMinutes, 1439)

        for (start, end) in [(540, 1320), (540, 1439), (480, 1380), (1320, 420)] {
            settings.activeTimeStartMinutes = start
            settings.activeTimeEndMinutes = end
            let currentData = try JSONEncoder().encode(settings)
            let current = try JSONDecoder().decode(SettingsModel.self, from: currentData)
            XCTAssertEqual(current.activeTimeStartMinutes, start)
            XCTAssertEqual(current.activeTimeEndMinutes, end)

            var payload = try XCTUnwrap(
                JSONSerialization.jsonObject(with: currentData) as? [String: Any]
            )
            payload.removeValue(forKey: "activeHoursDefaultVersion")
            let legacyData = try JSONSerialization.data(withJSONObject: payload)
            let migrated = try JSONDecoder().decode(SettingsModel.self, from: legacyData)
            let wasOldDefault = start == 540 && (end == 1320 || end == 1439)
            XCTAssertEqual(migrated.activeTimeStartMinutes, wasOldDefault ? 0 : start)
            XCTAssertEqual(migrated.activeTimeEndMinutes, wasOldDefault ? 1439 : end)
        }
    }

    func testOldDefaultMigratesButNewlyChosenThirtyMinutesPersists() throws {
        let settings = SettingsModel()
        settings.snoozeDelayMinutes = 30
        let currentData = try JSONEncoder().encode(settings)
        XCTAssertEqual(
            try JSONDecoder().decode(SettingsModel.self, from: currentData).snoozeDelayMinutes,
            30
        )

        var oldPayload = try XCTUnwrap(
            JSONSerialization.jsonObject(with: currentData) as? [String: Any]
        )
        oldPayload.removeValue(forKey: "snoozeDefaultVersion")
        let oldData = try JSONSerialization.data(withJSONObject: oldPayload)
        XCTAssertEqual(
            try JSONDecoder().decode(SettingsModel.self, from: oldData).snoozeDelayMinutes,
            15
        )
    }
}
