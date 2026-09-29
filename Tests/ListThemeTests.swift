import Foundation
import AppKit
import SwiftUI
import XCTest
@testable import TaskReminder

@MainActor
final class ListThemeTests: XCTestCase {
    private func makeStore() -> (ListThemeStore, UserDefaults, String) {
        let suite = "TaskReminder.ListThemeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (ListThemeStore(defaults: defaults), defaults, suite)
    }

    private func list(_ id: String, _ title: String, _ hex: String, editable: Bool = true) -> ReminderListSnapshot {
        ReminderListSnapshot(calendarIdentifier: id, title: title, colorHex: hex, isColorEditable: editable)
    }

    func testReadBackCacheAndExternalChanges() async throws {
        let (themes, defaults, suite) = makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = ListAppearanceMock([list("work", "Work", "#5B8DEF"), list("life", "Life", "#34C759")])

        try await themes.refresh(using: service)
        XCTAssertEqual(themes.colorHex(for: "work"), "#5B8DEF")
        XCTAssertEqual(ListThemeStore(defaults: defaults).colorHex(for: "work"), "#5B8DEF")

        await service.setReadBackColor("#00A7A7")
        try await themes.apply("#FF3B30", to: "work", using: service)
        XCTAssertEqual(themes.colorHex(for: "work"), "#00A7A7", "The actual EventKit read-back wins over the requested color")
        XCTAssertEqual(themes.colorHex(for: "life"), "#34C759", "Saving one list cannot recolor another")
        let writtenID = await service.lastWriteID()
        XCTAssertEqual(writtenID, "work")

        await service.replace([list("work", "Work Renamed", "#AF52DE"), list("life", "Life", "#34C759")])
        try await themes.refresh(using: service)
        XCTAssertEqual(themes.colorHex(for: "work"), "#AF52DE", "External Apple Reminders edits refresh live themes")
        XCTAssertEqual(themes.lists["work"]?.title, "Work Renamed")
        XCTAssertEqual(ListThemeStore(defaults: defaults).colorHex(for: "work"), "#AF52DE")
    }

    func testFailedWriteReadOnlyAndRefreshFailurePreserveOldColor() async throws {
        let (themes, defaults, suite) = makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = ListAppearanceMock([list("work", "Work", "#5B8DEF"),
                                          list("locked", "Shared", "#FF9500", editable: false)])
        try await themes.refresh(using: service)
        await service.failNextWrite()
        do { try await themes.apply("#FF3B30", to: "work", using: service); XCTFail("Expected write failure") }
        catch { XCTAssertEqual(themes.colorHex(for: "work"), "#5B8DEF") }
        XCTAssertFalse(themes.applyingIDs.contains("work"))
        XCTAssertEqual(ListThemeStore(defaults: defaults).colorHex(for: "work"), "#5B8DEF")

        do { try await themes.apply("#AF52DE", to: "locked", using: service); XCTFail("Read-only list was editable") }
        catch { XCTAssertEqual(themes.colorHex(for: "locked"), "#FF9500") }
        let writeCount = await service.writeCount()
        XCTAssertEqual(writeCount, 1)

        await service.failNextRead()
        do { try await themes.refresh(using: service); XCTFail("Expected read failure") }
        catch { XCTAssertEqual(themes.colorHex(for: "work"), "#5B8DEF") }
    }

    func testMovingTaskChangesThemeAndSmallTodoHasNoListTheme() {
        let (themes, defaults, suite) = makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }
        themes.receive([list("work", "Work", "#5B8DEF"), list("life", "Life", "#34C759")])
        var task = TaskItem(id: "a", reminderListIdentifier: "work")
        XCTAssertEqual(themes.colorHex(for: task.reminderListIdentifier), "#5B8DEF")
        task.reminderListIdentifier = "life"
        XCTAssertEqual(themes.colorHex(for: task.reminderListIdentifier), "#34C759")
        task.reminderListIdentifier = nil
        XCTAssertNil(themes.colorHex(for: task.reminderListIdentifier), "Title-only Small To-Dos cannot inherit a former list")
    }

    func testAdaptivePaletteAndLegacyMiniSession() throws {
        let bright = ListThemeTokens(colorHex: "#FFFFFF", colorScheme: .dark)
        let dark = ListThemeTokens(colorHex: "#000000", colorScheme: .light)
        XCTAssertEqual(bright.outerOpacity, 0.20)
        XCTAssertEqual(bright.innerOpacity, 0.12)
        XCTAssertEqual(dark.outerOpacity, 0.12)
        XCTAssertEqual(dark.innerOpacity, 0.08)
        XCTAssertTrue(ListThemeStore.validHex("#ABCDEF"))
        XCTAssertFalse(ListThemeStore.validHex("#12345680"), "Alpha must never be persisted")
        for scheme in [ColorScheme.dark, .light] {
            for hex in ["#FFFFFF", "#000000", "#FFFF00", "#0000FF", "#FF00FF"] {
                let tokens = ListThemeTokens(colorHex: hex, colorScheme: scheme)
                let source = components(Color(hex: hex))
                let accent = components(tokens.accent)
                let base = scheme == .dark ? [31.0, 31, 31] : [255.0, 255, 255]
                for alpha in [tokens.outerOpacity, tokens.innerOpacity] {
                    let surface = zip(base, source).map { $0 * (1 - alpha) + $1 * alpha }
                    XCTAssertGreaterThanOrEqual(contrast(accent, surface), 4.49, "Unreadable \(hex) in \(scheme)")
                }
            }
        }

        let legacy = Data(#"{"id":"old","title":"Legacy","progress":0.2,"elapsedTime":60,"isPaused":false,"estimatedMinutes":25,"notes":"","sessions":[],"type":"task"}"#.utf8)
        let item = try JSONDecoder().decode(MiniProgressItem.self, from: legacy)
        XCTAssertNil(item.reminderListIdentifier)
        var associated = item
        associated.reminderListIdentifier = "work"
        XCTAssertEqual(try JSONDecoder().decode(MiniProgressItem.self, from: JSONEncoder().encode(associated)).reminderListIdentifier, "work")
    }

    private func components(_ color: Color) -> [Double] {
        let rgb = NSColor(color).usingColorSpace(.sRGB)!
        return [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { Double($0 * 255) }
    }

    private func contrast(_ a: [Double], _ b: [Double]) -> Double {
        func brightness(_ values: [Double]) -> Double {
            zip(values, [0.2126, 0.7152, 0.0722]).reduce(0) { sum, pair in
                let value = pair.0 / 255
                return sum + (value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)) * pair.1
            }
        }
        let x = brightness(a), y = brightness(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}

private actor ListAppearanceMock: ReminderListAppearanceServicing {
    enum Failure: Error { case simulated }
    private var snapshots: [ReminderListSnapshot]
    private var readBackColor: String?
    private var shouldFailWrite = false
    private var shouldFailRead = false
    private var writes: [String] = []

    init(_ snapshots: [ReminderListSnapshot]) { self.snapshots = snapshots }
    func replace(_ values: [ReminderListSnapshot]) { snapshots = values }
    func setReadBackColor(_ value: String) { readBackColor = value }
    func failNextWrite() { shouldFailWrite = true }
    func failNextRead() { shouldFailRead = true }
    func lastWriteID() -> String? { writes.last }
    func writeCount() -> Int { writes.count }

    func fetchAllLists() async throws -> [ReminderListSnapshot] {
        if shouldFailRead { shouldFailRead = false; throw Failure.simulated }
        return snapshots
    }

    func updateListColor(withID id: String, colorHex: String) async throws -> ReminderListSnapshot {
        writes.append(id)
        if shouldFailWrite { shouldFailWrite = false; throw Failure.simulated }
        guard let index = snapshots.firstIndex(where: { $0.calendarIdentifier == id }) else { throw Failure.simulated }
        let old = snapshots[index]
        let saved = ReminderListSnapshot(calendarIdentifier: id, title: old.title,
            colorHex: readBackColor ?? colorHex, isColorEditable: old.isColorEditable)
        snapshots[index] = saved
        return saved
    }
}
