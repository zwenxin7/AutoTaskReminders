import AppKit
import CoreData
import SwiftUI
import XCTest
@testable import TaskReminder

@MainActor
final class HabitPersistenceTests: XCTestCase {
    private func habits(in stack: CoreDataStack) throws -> [NSManagedObject] {
        try stack.viewContext.fetch(NSFetchRequest<NSManagedObject>(entityName: "HabitEntity"))
    }

    private func makeScheduler(_ stack: CoreDataStack, now: @escaping () -> Date = { Date() }) -> HabitScheduler {
        HabitScheduler(stateMode: .memoryOnly, nowProvider: now, coreDataStack: stack, celebrate: {})
    }

    func testEditingAnOpenHabitKeepsNewerCompletions() async throws {
        let stack = CoreDataStack(configuration: .inMemory()); try await stack.prepare()
        let scheduler = makeScheduler(stack)
        var form = HabitItem(name: "Read", frequency: .weekdays)
        XCTAssertTrue(scheduler.saveDetails(of: form, isNew: true))
        XCTAssertTrue(scheduler.completeHabit(id: form.id))

        form.name = "Read a chapter"
        form.durationMinutes = 45
        XCTAssertTrue(scheduler.saveDetails(of: form, isNew: false))

        let saved = try XCTUnwrap(try habits(in: stack).first)
        XCTAssertEqual(saved.value(forKey: "name") as? String, "Read a chapter")
        XCTAssertEqual(saved.value(forKey: "durationMinutes") as? Int, 45)
        XCTAssertEqual(saved.value(forKey: "totalCompletions") as? Int, 1)
        XCTAssertEqual(saved.value(forKey: "currentStreak") as? Int, 1)
        XCTAssertNotNil(saved.value(forKey: "lastCompletedDate") as? Date)
        let data = try XCTUnwrap(saved.value(forKey: "completions") as? Data)
        XCTAssertEqual(try JSONDecoder().decode([Date].self, from: data).count, 1)
    }

    func testCompletingKeepsNewerEditsAndCountsOncePerDay() async throws {
        let stack = CoreDataStack(configuration: .inMemory()); try await stack.prepare()
        var now = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 12))!
        let scheduler = makeScheduler(stack, now: { now })
        var habit = HabitItem(name: "Walk")
        XCTAssertTrue(scheduler.saveDetails(of: habit, isNew: true))
        habit.name = "Evening walk"
        XCTAssertTrue(scheduler.saveDetails(of: habit, isNew: false))

        XCTAssertTrue(scheduler.completeHabit(id: habit.id))
        XCTAssertTrue(scheduler.completeHabit(id: habit.id), "Reporting the same completion again still succeeds")
        var saved = try XCTUnwrap(try habits(in: stack).first)
        XCTAssertEqual(saved.value(forKey: "name") as? String, "Evening walk")
        XCTAssertEqual(saved.value(forKey: "totalCompletions") as? Int, 1)

        now = Calendar.current.date(byAdding: .day, value: 1, to: now)!
        XCTAssertTrue(scheduler.completeHabit(id: habit.id))
        saved = try XCTUnwrap(try habits(in: stack).first)
        XCTAssertEqual(saved.value(forKey: "totalCompletions") as? Int, 2)
    }

    func testEditingOrCompletingADeletedHabitDoesNotBringItBack() async throws {
        let stack = CoreDataStack(configuration: .inMemory()); try await stack.prepare()
        let scheduler = makeScheduler(stack)
        let habit = HabitItem(name: "Stretch")
        XCTAssertTrue(scheduler.saveDetails(of: habit, isNew: true))
        stack.viewContext.delete(try XCTUnwrap(try habits(in: stack).first))
        try stack.saveContextThrowing()

        XCTAssertFalse(scheduler.saveDetails(of: habit, isNew: false))
        XCTAssertFalse(scheduler.completeHabit(id: habit.id))
        XCTAssertTrue(try habits(in: stack).isEmpty)
    }

    func testAnotherHabitCannotOpenUntilTheFormCloses() async throws {
        let stack = CoreDataStack.shared; try await stack.prepare()
        let first = HabitItem(name: "First"), second = HabitItem(name: "Second")
        for habit in [first, second] { XCTAssertTrue(HabitScheduler.shared.saveDetails(of: habit, isNew: true)) }
        defer {
            for object in (try? habits(in: stack)) ?? [] where
                [first.id, second.id].contains(object.value(forKey: "id") as? UUID) {
                stack.viewContext.delete(object)
            }
            try? stack.saveContextThrowing()
        }
        _ = NSApplication.shared
        for attribute in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: true), with: attribute)
        }
        let window = NSWindow(contentRect: NSRect(x: 50, y: 50, width: 560, height: 900),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: HabitSettingsView())
        window.makeKeyAndOrderFront(nil)
        defer { window.close(); ForegroundApplication.handBack() }

        func nodes(_ root: Any) -> [AnyObject] {
            let object = root as AnyObject
            return [object] + (object.accessibilityChildren?() ?? []).flatMap { nodes($0) }
        }
        func node(_ match: (AnyObject) -> Bool) -> AnyObject? { nodes(window).first(where: match) }
        func edit(_ habit: HabitItem) throws -> AnyObject {
            try XCTUnwrap(node { $0.accessibilityIdentifier?() == "settings-habit-edit-\(habit.id.uuidString)" })
        }
        func settle() async { try? await Task.sleep(nanoseconds: 250_000_000) }
        func press(_ element: AnyObject) async { _ = element.accessibilityPerformPress?(); await settle() }
        func field() -> String? {
            node { $0.accessibilityIdentifier?() == TextInputIdentifier.habitName.rawValue }?
                .perform(NSSelectorFromString("accessibilityValue"))?.takeUnretainedValue() as? String
        }

        await settle()
        await press(try edit(first))
        XCTAssertEqual(field(), "First")
        XCTAssertEqual(try edit(second).isAccessibilityEnabled?(), false)
        XCTAssertNil(node { $0.accessibilityIdentifier?() == "settings-habit-add" })
        await press(try edit(second))
        XCTAssertEqual(field(), "First")

        await press(try XCTUnwrap(node { $0.accessibilityLabel?() == "Cancel" || $0.accessibilityTitle?() == "Cancel" }))
        XCTAssertNil(field())
        XCTAssertNotNil(node { $0.accessibilityIdentifier?() == "settings-habit-add" })
        await press(try edit(second))
        XCTAssertEqual(field(), "Second")
        await press(try XCTUnwrap(node { $0.accessibilityLabel?() == "Save" || $0.accessibilityTitle?() == "Save" }))
        XCTAssertNil(field())
        let names = try habits(in: stack).filter { [first.id, second.id].contains($0.value(forKey: "id") as? UUID) }
            .compactMap { $0.value(forKey: "name") as? String }
        XCTAssertEqual(Set(names), ["First", "Second"])
    }
}
