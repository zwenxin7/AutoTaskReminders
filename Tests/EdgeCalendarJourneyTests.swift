import XCTest
import SwiftUI
@testable import TaskReminder

@MainActor
final class EdgeCalendarJourneyTests: XCTestCase {
    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.24)) }
    private func elements(_ root: Any) -> [AnyObject] {
        let object = root as AnyObject
        return [object] + (object.accessibilityChildren?() ?? []).flatMap { elements($0) }
    }
    private func find(_ id: String, in window: NSWindow) throws -> AnyObject {
        try XCTUnwrap(elements(window).first { $0.accessibilityIdentifier?() == id }, "Missing native control: \(id)")
    }
    private func press(_ id: String, in window: NSWindow) throws {
        XCTAssertTrue(try find(id, in: window).accessibilityPerformPress?() ?? false)
        settle()
    }
    private func host<V: View>(_ view: V, width: CGFloat = 320, scheme: ColorScheme = .light) -> NSWindow {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        for attribute in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: true), with: attribute)
        }
        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: width, height: 660),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view.preferredColorScheme(scheme))
        host.sizingOptions = []
        window.contentView = host
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.makeKeyAndOrderFront(nil)
        settle()
        return window
    }
    private func capture(_ window: NSWindow, name: String) throws {
        guard let output = ProcessInfo.processInfo.environment["TASKREMINDER_UI_OUTPUT"] else { return }
        let host = try XCTUnwrap(window.contentView)
        host.layoutSubtreeIfNeeded(); window.displayIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: output).appendingPathComponent(name + ".png"))
    }
    func testNativeTabsUseOnePanelAndDefaultToDeadlinesWithoutRequestingCalendarAccess() throws {
        let state = EdgeDeadlinePresentation()
        let window = host(EdgeDeadlinesView(presentation: state, onStart: { _ in }, onStartCalendar: { _ in }, onClose: {}), width: 248)
        defer { window.close() }
        XCTAssertEqual(state.tab, .deadlines)
        try press("edge-tab-calendar", in: window)
        XCTAssertEqual(state.tab, .calendar)
        _ = try find("edge-calendar-today", in: window)
        try press("edge-calendar-next", in: window)
        XCTAssertFalse(Calendar.current.isDateInToday(state.calendarDay))
        try press("edge-tab-deadlines", in: window)
        XCTAssertEqual(state.tab, .deadlines)
        try press("edge-tab-calendar", in: window)
        XCTAssertFalse(Calendar.current.isDateInToday(state.calendarDay), "Switching tabs retains the browsed date")
        try press("edge-calendar-today", in: window)
        XCTAssertTrue(Calendar.current.isDateInToday(state.calendarDay))
    }
    func testNativeDayNavigationDetailsAllDayOverflowAndDenseOverlapRemainReachable() throws {
        let state = EdgeDeadlinePresentation(); state.isPresented = true
        let day = state.calendarDay
        let entries = fixture(day)
        var started: String?
        let window = host(EdgeCalendarJourneyFixture(state: state, entries: entries, onStart: { started = $0.id }), width: 248)
        defer { window.close() }
        try press("edge-calendar-all-day-more", in: window)
        try press("edge-calendar-item-all-3", in: window)
        try press("edge-calendar-start", in: window)
        XCTAssertEqual(started, "all-3")
        try press("edge-calendar-detail-close", in: window)
        try press("edge-calendar-item-session", in: window)
        try press("edge-calendar-start", in: window)
        XCTAssertEqual(started, "session")
        try press("edge-calendar-detail-close", in: window)
        try press("edge-calendar-cluster-dense-0", in: window)
        try press("edge-calendar-overlap-dense-4", in: window)
        try press("edge-calendar-start", in: window)
        XCTAssertEqual(started, "dense-4")
        try press("edge-calendar-detail-close", in: window)
        try press("edge-calendar-next", in: window)
        _ = try find("edge-calendar-empty", in: window)
        try press("edge-calendar-previous", in: window)
        XCTAssertEqual(state.calendarDay, day)
        try press("edge-calendar-today", in: window)
        XCTAssertEqual(state.calendarPosition, 448, accuracy: 1)
    }
    func testDayRendersAtBothWidthsAndAppearancesAndRetainsScrollAcrossRecreation() throws {
        for width: CGFloat in [248, 320] {
            for scheme in [ColorScheme.light, .dark] {
                let state = EdgeDeadlinePresentation(); state.isPresented = true
                let entries = fixture(state.calendarDay)
                let window = host(EdgeCalendarJourneyFixture(state: state, entries: entries, onStart: { _ in }), width: width, scheme: scheme)
                try capture(window, name: "native-edge-day-\(Int(width))-\(scheme == .dark ? "dark" : "light")")
                let scroll = try XCTUnwrap(descendants(window.contentView!).compactMap { $0 as? EdgeCalendarNativeScrollView }.first)
                XCTAssertEqual(scroll.documentView?.frame.width ?? 0, scroll.contentSize.width, accuracy: 1)
                scroll.contentView.scroll(to: NSPoint(x: 0, y: 680)); scroll.reflectScrolledClipView(scroll.contentView); settle()
                XCTAssertEqual(state.calendarPosition, 680, accuracy: 1)
                window.close(); settle()
                let reopened = host(EdgeCalendarJourneyFixture(state: state, entries: entries, onStart: { _ in }), width: width, scheme: scheme)
                let restored = try XCTUnwrap(descendants(reopened.contentView!).compactMap { $0 as? EdgeCalendarNativeScrollView }.first)
                XCTAssertEqual(restored.contentView.bounds.minY, 680, accuracy: 1)
                try press("edge-calendar-today", in: reopened)
                XCTAssertEqual(restored.contentView.bounds.minY, 448, accuracy: 1)
                reopened.close()
            }
        }
    }
    func testIntegratedNativeSwipeFollowsThenChangesOneDayAndCancelsWhenClosed() throws {
        let state = EdgeDeadlinePresentation(); state.isPresented = true
        let day = state.calendarDay
        let window = host(EdgeCalendarJourneyFixture(state: state, entries: fixture(day), onStart: { _ in }))
        defer { window.close() }
        let scroll = try XCTUnwrap(descendants(window.contentView!).compactMap { $0 as? EdgeCalendarNativeScrollView }.first)
        let events = EdgeCalendarNativeGestureTests()
        let initialX = try find("edge-calendar-item-session", in: window).accessibilityFrame?().minX ?? 0
        scroll.scrollWheel(with: try events.wheel(dx: -20, phase: .began))
        settle()
        let followingX = try find("edge-calendar-item-session", in: window).accessibilityFrame?().minX ?? 0
        XCTAssertEqual(followingX, initialX - 20, accuracy: 1, "The native document must follow direct horizontal movement")
        XCTAssertEqual(state.calendarDay, day)
        scroll.scrollWheel(with: try events.wheel(dx: -80, phase: .changed))
        settle()
        XCTAssertEqual(state.calendarDay, Calendar.current.date(byAdding: .day, value: 1, to: day))
        scroll.scrollWheel(with: try events.wheel(dx: -300, momentum: .began))
        scroll.scrollWheel(with: try events.wheel(dx: -200, momentum: .changed))
        settle()
        XCTAssertEqual(state.calendarDay, Calendar.current.date(byAdding: .day, value: 1, to: day))
        let position = state.calendarPosition
        scroll.scrollWheel(with: try events.wheel(dx: 0, dy: -80, phase: .began))
        settle()
        XCTAssertGreaterThan(state.calendarPosition, position)
        scroll.scrollWheel(with: try events.wheel(dx: -90, phase: .began))
        state.isPresented = false
        settle()
        XCTAssertEqual(state.calendarDay, Calendar.current.date(byAdding: .day, value: 1, to: day), "A pending transition cannot change a closed panel's date")
    }
    func testNativeArrowKeysAndEscapeKeepInspectorAndPanelOwnership() throws {
        let state = EdgeDeadlinePresentation(); state.isPresented = true
        let day = state.calendarDay
        var closed = 0
        let window = host(EdgeCalendarJourneyFixture(state: state, entries: fixture(day), onStart: { _ in }, onClose: { closed += 1 }))
        defer { window.close() }
        func key(_ code: UInt16, _ characters: String) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: code))
            window.sendEvent(event); settle()
        }
        let scroll = try XCTUnwrap(descendants(window.contentView!).compactMap { $0 as? EdgeCalendarNativeScrollView }.first)
        window.makeFirstResponder(scroll.documentView)
        try key(124, "\u{F703}")
        XCTAssertEqual(state.calendarDay, Calendar.current.date(byAdding: .day, value: 1, to: day))
        window.makeFirstResponder(window.contentView)
        try key(123, "\u{F702}")
        XCTAssertEqual(state.calendarDay, day)
        try press("edge-calendar-item-session", in: window)
        try key(53, "\u{1B}")
        XCTAssertFalse(elements(window).contains { $0.accessibilityIdentifier?() == "edge-calendar-start" })
        XCTAssertEqual(closed, 0, "Escape closes the inspector before the panel")
        try key(53, "\u{1B}")
        XCTAssertEqual(closed, 1)
    }
    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    private func fixture(_ day: Date) -> [EdgeCalendarEntry] {
        func entry(_ id: String, _ title: String, hour: Double, length: Double = 1, allDay: Bool = false, deadline: Bool = false) -> EdgeCalendarEntry {
            .init(id: id, title: title, start: day.addingTimeInterval(hour * 3600), end: day.addingTimeInterval((hour + length) * 3600), allDay: allDay,
                  colorHex: id == "meeting" ? "#8E79A6" : "#5B8DEF", source: deadline ? .deadline(taskID: id) : .planned(taskID: id, blockID: id), canStart: true)
        }
        return (0..<4).map { entry("all-\($0)", "All-day deadline \($0 + 1)", hour: 0, allDay: true, deadline: true) }
            + [entry("session", "Review course notes", hour: 8.5), entry("meeting", "Discussion with the study group", hour: 9, length: 1.5),
               entry("due", "Submit assignment", hour: 11, length: 0, deadline: true)]
            + (0..<5).map { entry("dense-\($0)", "Overlapping task \($0 + 1)", hour: 12) }
    }
}

@MainActor
private struct EdgeCalendarJourneyFixture: View {
    @ObservedObject var state: EdgeDeadlinePresentation
    let entries: [EdgeCalendarEntry]
    let onStart: (EdgeCalendarEntry) -> Void
    var onClose: () -> Void = {}
    var body: some View {
        VStack(spacing: 0) {
            Text("Calendar").font(.system(size: 16, weight: .semibold)).frame(maxWidth: .infinity, alignment: .leading).padding(12)
            Divider()
            EdgeCalendarDayView(presentation: state, pages: (-1...1).map { offset in
                let day = Calendar.current.date(byAdding: .day, value: offset, to: state.calendarDay)!
                return .init(day: day, entries: entries.filter { Calendar.current.isDate($0.start, inSameDayAs: day) })
            }, onStart: onStart, onClose: onClose)
        }.background(.ultraThinMaterial)
    }
}
