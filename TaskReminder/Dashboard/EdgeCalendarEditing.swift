import AppKit
import SwiftUI

/// Time limits for creating, moving and resizing in the sidebar Calendar: within one day and never in the past.
/// Moving uses 15-minute steps, like the main Calendar. Creating and resizing use 5, so 10 minutes is possible.
enum EdgeCalendarEditRules {
    static let step: TimeInterval = 15 * 60
    static let fineStep: TimeInterval = 5 * 60

    static func nextFineStep(after now: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: ((now.timeIntervalSinceReferenceDate / fineStep).rounded(.down) + 1) * fineStep)
    }

    /// The box made by pressing at one time and dragging to another, in either direction.
    /// Nil on a past day, or when today has no room left.
    static func created(from press: Date, to pointer: Date, on day: Date, now: Date,
                        minimum: Int = DailyPlanRules.minimumMinutes,
                        calendar: Calendar = .autoupdatingCurrent) -> DateInterval? {
        let start = calendar.startOfDay(for: day), today = calendar.startOfDay(for: now)
        guard start >= today else { return nil }
        let earliest = start > today ? start : nextFineStep(after: now)
        let end = dayEnd(day, calendar: calendar), length = Double(minimum) * 60
        guard end.timeIntervalSince(earliest) >= length else { return nil }
        func snapped(_ date: Date) -> Date {
            Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / fineStep).rounded() * fineStep)
        }
        let anchor = snapped(press), point = snapped(pointer)
        var lower = min(anchor, point), upper = max(anchor, point)
        if upper.timeIntervalSince(lower) < length {
            if point >= anchor { upper = lower.addingTimeInterval(length) } else { lower = upper.addingTimeInterval(-length) }
        }
        lower = max(lower, earliest)
        upper = min(max(upper, lower.addingTimeInterval(length)), end)
        lower = min(lower, upper.addingTimeInterval(-length))
        return DateInterval(start: lower, end: upper)
    }

    static func nextQuarter(after now: Date) -> Date {
        // Every current time zone offset is a multiple of 15 minutes.
        Date(timeIntervalSinceReferenceDate: ((now.timeIntervalSinceReferenceDate / step).rounded(.down) + 1) * step)
    }

    /// The earliest start allowed on a day: the next quarter hour today, or nil for a past day.
    static func earliestStart(on day: Date, now: Date, calendar: Calendar = .autoupdatingCurrent) -> Date? {
        let start = calendar.startOfDay(for: day)
        let today = calendar.startOfDay(for: now)
        if start < today { return nil }
        return start > today ? start : nextQuarter(after: now)
    }

    static func dayEnd(_ date: Date, calendar: Calendar = .autoupdatingCurrent) -> Date {
        calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date))!
    }

    /// The closest allowed time with the same length, or nil when the day has no room left.
    static func moved(_ original: DateInterval, toStart proposed: Date, on day: Date, now: Date,
                      calendar: Calendar = .autoupdatingCurrent) -> DateInterval? {
        guard let earliest = earliestStart(on: day, now: now, calendar: calendar) else { return nil }
        let latest = dayEnd(day, calendar: calendar).addingTimeInterval(-original.duration)
        guard earliest <= latest else { return nil }
        return DateInterval(start: min(latest, max(earliest, proposed)), duration: original.duration)
    }

    /// A start that has passed can't change, and a session can't end in the past.
    static func resized(_ original: DateInterval, top: Bool, minutes: Double, minimum: Int, maximum: Int, now: Date,
                        calendar: Calendar = .autoupdatingCurrent) -> DateInterval {
        let delta = (minutes * 60 / fineStep).rounded() * fineStep
        let shortest = Double(minimum) * 60, longest = Double(maximum) * 60
        let value: DateInterval
        if top {
            let earliest = max(calendar.startOfDay(for: original.start), original.end.addingTimeInterval(-longest))
            value = DateInterval(start: min(original.end.addingTimeInterval(-shortest), max(earliest, original.start.addingTimeInterval(delta))),
                                 end: original.end)
        } else {
            let latest = min(dayEnd(original.start, calendar: calendar), original.start.addingTimeInterval(longest))
            value = DateInterval(start: original.start,
                                 end: min(latest, max(original.start.addingTimeInterval(shortest), original.end.addingTimeInterval(delta))))
        }
        if top {
            guard original.start > now else { return original }
            let earliest = original.start > now ? max(nextFineStep(after: now), calendar.startOfDay(for: original.start)) : original.start
            return value.start >= earliest ? value : DateInterval(start: min(earliest, original.start), end: original.end)
        }
        guard value.end <= now else { return value }
        let end = min(dayEnd(original.start, calendar: calendar), original.start.addingTimeInterval(Double(maximum) * 60),
                      max(nextFineStep(after: now), original.start.addingTimeInterval(Double(minimum) * 60)))
        return DateInterval(start: original.start, end: end)
    }

    /// Why a time can't be saved. A current session may keep the start it already had.
    static func problem(_ interval: DateInterval, original: DateInterval, minimum: Int, maximum: Int, now: Date,
                        calendar: Calendar = .autoupdatingCurrent) -> String? {
        let keepsCurrentStart = interval.start == original.start && interval.end > now
        if interval.start < now, !keepsCurrentStart { return "It can't start in the past." }
        if interval.end > dayEnd(interval.start, calendar: calendar) { return "Choose a time that ends the same day." }
        let minutes = Int((interval.duration / 60).rounded())
        if minutes < minimum || minutes > maximum {
            return maximum >= 1_440 ? "Choose at least \(minimum) minutes." : "Choose \(minimum) minutes to \(maximum / 60) hours."
        }
        return nil
    }

    /// The first item a moved session would cover, since the block being moved hides it.
    static func conflict(_ interval: DateInterval, in entries: [EdgeCalendarEntry], excluding id: String) -> String? {
        let hits = entries.filter {
            !$0.allDay && $0.id != id && !$0.isDeadline && $0.status != .finished && $0.start < interval.end && $0.end > interval.start
        }
        guard let first = hits.first else { return nil }
        return "Overlaps \(first.title)" + (hits.count > 1 ? " + \(hits.count - 1) more" : "")
    }

    /// The minimum, then every 15 minutes, plus the current length if it's between those.
    static func lengthOptions(minimum: Int, maximum: Int, including current: Int? = nil) -> [Int] {
        let first = Int((Double(minimum) / 15).rounded(.up)) * 15
        let values = [minimum] + Array(stride(from: first, through: min(maximum, 1_440), by: 15)) + [current].compactMap { $0 }
        return Set(values.filter { $0 >= minimum && $0 <= max(maximum, minimum) }).sorted()
    }
}

/// Follows a drag at the window level, so it survives the day pages being replaced.
/// The block follows the pointer, shows the snapped time and saves when dropped.
@MainActor
final class EdgeCalendarDragController: ObservableObject {
    enum Mode: Equatable { case move, top, bottom, create }

    /// The box drawn while creating. It isn't saved until the editor saves it.
    static func newEntry(_ interval: DateInterval) -> EdgeCalendarEntry {
        EdgeCalendarEntry(id: "new", title: "New", start: interval.start, end: interval.end, allDay: false,
                          colorHex: "#5B8DEF", source: .event, editable: true)
    }

    struct Drag: Equatable {
        var entry: EdgeCalendarEntry
        var mode: Mode
        var original: DateInterval
        var current: DateInterval
        /// Where the block was grabbed, in minutes from its start.
        var grabMinutes: Double
        var startY: CGFloat
        var startPoint: CGPoint
        var moved = false
        var noRoom = false
        var homeDay: Date
        var homePosition: CGFloat
        /// Where a new box was started.
        var press: Date?
    }

    @Published private(set) var drag: Drag?
    /// The day arrow the block is held over: -1, 1 or 0.
    @Published private(set) var arrow = 0

    weak var scrollView: NSScrollView?
    /// In the panel's SwiftUI global space.
    var scrollFrame: CGRect = .zero
    var arrowFrames: [Int: CGRect] = [:]
    var hourHeight: CGFloat = 56
    var calendar = Calendar.autoupdatingCurrent
    var day: () -> Date = { Date() }
    var now: () -> Date = { Date() }
    /// Changes the shown day. Returns false when that day can't be shown.
    var turn: (Int) -> Bool = { _ in false }
    var restore: (Date, CGFloat) -> Void = { _, _ in }
    var commit: (Drag) -> Void = { _ in }
    var noRoom: () -> Void = {}
    /// A new box was drawn. The editor decides what it becomes.
    var create: (DateInterval) -> Void = { _ in }
    var noRoomToCreate: () -> Void = {}

    private var monitor: Any?
    private var turnTimer: Timer?
    private var scrollTimer: Timer?
    private var edge = 0
    private var edgeSince = Date()
    private var point: CGPoint = .zero
    private var suppressUntil = Date.distantPast

    var isMoving: Bool { drag?.moved == true }

    /// The click that ends a drag must not also open details.
    func consumesClick() -> Bool { Date() < suppressUntil }

    func arm(_ entry: EdgeCalendarEntry, mode: Mode) {
        guard entry.editable else { return }
        if var current = drag {
            // The edge and the block both see the press. The edge wins.
            if !current.moved, current.entry.id == entry.id, current.mode == .move, mode != .move {
                current.mode = mode; drag = current
            }
            return
        }
        guard let scroll = scrollView, let window = scroll.window else { return }
        if let event = NSApp.currentEvent, event.window === window, [.leftMouseDown, .leftMouseDragged].contains(event.type) {
            point = event.locationInWindow
        } else {
            point = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        }
        let y = documentY(point, in: scroll)
        let shownDay = calendar.startOfDay(for: day())
        var entry = entry
        var press: Date?
        if mode == .create {
            let pressed = CalendarGridRules.date(on: shownDay, minute: minutes(y), snapping: false, calendar: calendar)
            guard let box = EdgeCalendarEditRules.created(from: pressed, to: pressed, on: shownDay, now: now(), calendar: calendar) else { return }
            press = pressed
            entry = Self.newEntry(box)
        }
        drag = Drag(entry: entry, mode: mode, original: DateInterval(start: entry.start, end: entry.end),
                    current: DateInterval(start: entry.start, end: entry.end),
                    grabMinutes: minutes(y) - entry.start.timeIntervalSince(shownDay) / 60,
                    startY: y, startPoint: point, homeDay: shownDay, homePosition: scroll.contentView.bounds.minY, press: press)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp, .keyDown]) { [weak self] event in
            let passes = MainActor.assumeIsolated { self?.handle(event) ?? true }
            return passes ? event : nil
        }
    }

    func cancel() {
        guard let current = drag else { return }
        stop()
        drag = nil
        if current.moved { restore(current.homeDay, current.homePosition) }
    }

    /// Returns false to keep the event from the rest of the app, such as keys during a drag.
    private func handle(_ event: NSEvent) -> Bool {
        guard var current = drag else { return true }
        switch event.type {
        case .leftMouseDragged:
            point = event.locationInWindow
            if !current.moved {
                guard hypot(point.x - current.startPoint.x, point.y - current.startPoint.y) >= 4 else { return true }
                current.moved = true; drag = current
            }
            update()
            return true
        case .leftMouseUp:
            finish()
            return true
        case .keyDown:
            if event.keyCode == 53 { cancel(); suppressUntil = Date().addingTimeInterval(0.3); return false }
            return !current.moved
        default:
            return true
        }
    }

    private func finish() {
        guard let current = drag else { return }
        stop()
        drag = nil
        guard current.moved else { return }
        suppressUntil = Date().addingTimeInterval(0.3)
        if current.mode == .create {
            // Open the editor after this release reaches SwiftUI. The editor stops presses on the timeline,
            // and a gesture that never sees its release ignores every later press.
            let box = current.current, noRoom = current.noRoom
            RunLoop.main.perform(inModes: [.common]) { [weak self] in
                MainActor.assumeIsolated { noRoom ? self?.noRoomToCreate() : self?.create(box) }
            }
        } else if current.noRoom {
            restore(current.homeDay, current.homePosition)
            noRoom()
        } else if current.current != current.original {
            commit(current)
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        turnTimer?.invalidate(); turnTimer = nil
        scrollTimer?.invalidate(); scrollTimer = nil
        edge = 0; arrow = 0
    }

    private func update() {
        guard var current = drag, current.moved, let scroll = scrollView else { return }
        let y = documentY(point, in: scroll)
        let viewportY = y - scroll.contentView.bounds.minY
        let shownDay = calendar.startOfDay(for: day())
        let global = CGPoint(x: scrollFrame.minX + point.x - scroll.convert(NSPoint.zero, to: nil).x, y: scrollFrame.minY + viewportY)
        let over = current.mode == .move ? (arrowFrames.first { $0.value.insetBy(dx: -3, dy: -4).contains(global) }?.key ?? 0) : 0
        if over != arrow {
            arrow = over
            turnTimer?.invalidate(); turnTimer = nil
            if over != 0 { scheduleTurn(after: 0.5) }
        }
        switch current.mode {
        case .move:
            let proposed: Date
            if viewportY < 0 {
                // Above the timeline, the session keeps its time of day.
                let parts = calendar.dateComponents([.hour, .minute], from: current.original.start)
                proposed = calendar.date(bySettingHour: parts.hour ?? 0, minute: parts.minute ?? 0, second: 0, of: shownDay) ?? shownDay
            } else {
                proposed = CalendarGridRules.date(on: shownDay, minute: minutes(y) - current.grabMinutes, calendar: calendar)
            }
            if let value = EdgeCalendarEditRules.moved(current.original, toStart: proposed, on: shownDay, now: now(), calendar: calendar) {
                current.current = value; current.noRoom = false
            } else {
                current.noRoom = true
                let offset = current.original.start.timeIntervalSince(calendar.startOfDay(for: current.original.start))
                current.current = DateInterval(start: shownDay.addingTimeInterval(offset), duration: current.original.duration)
            }
        case .create:
            let pointer = CalendarGridRules.date(on: shownDay, minute: minutes(y), snapping: false, calendar: calendar)
            if let press = current.press,
               let value = EdgeCalendarEditRules.created(from: press, to: pointer, on: shownDay, now: now(), calendar: calendar) {
                current.current = value; current.noRoom = false
            } else { current.noRoom = true }
        case .top, .bottom:
            current.current = EdgeCalendarEditRules.resized(current.original, top: current.mode == .top,
                minutes: Double((y - current.startY) / hourHeight * 60), minimum: current.entry.minimumMinutes,
                maximum: current.entry.maximumMinutes, now: now(), calendar: calendar)
        }
        drag = current
        // Holding near the top or bottom scrolls.
        let height = scroll.contentView.bounds.height
        let near = viewportY >= 0 && viewportY < 32 ? -1 : viewportY > height - 32 && viewportY < height + 20 ? 1 : 0
        if near != edge {
            edge = near; edgeSince = Date()
            scrollTimer?.invalidate(); scrollTimer = nil
            if near != 0 {
                let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.autoScroll() }
                }
                RunLoop.main.add(timer, forMode: .common)
                scrollTimer = timer
            }
        }
    }

    private func autoScroll() {
        guard edge != 0, Date().timeIntervalSince(edgeSince) >= 0.35, let scroll = scrollView else { return }
        let clip = scroll.contentView
        let limit = max(0, (scroll.documentView?.frame.height ?? 0) - clip.bounds.height)
        let target = min(limit, max(0, clip.bounds.minY + CGFloat(edge) * 6))
        guard target != clip.bounds.minY else { return }
        clip.scroll(to: NSPoint(x: 0, y: target))
        scroll.reflectScrolledClipView(clip)
        update()
    }

    /// Half a second on an arrow changes the day. Keep holding to go further.
    private func scheduleTurn(after delay: TimeInterval) {
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.arrow != 0, self.drag?.moved == true else { return }
                if self.turn(self.arrow) {
                    self.update()
                    self.scheduleTurn(after: 0.8)
                }
            }
        }
        // Common modes, so it also fires while the mouse button is held.
        RunLoop.main.add(timer, forMode: .common)
        turnTimer = timer
    }

    /// Timeline items start 5 points below the top of the document.
    private func minutes(_ y: CGFloat) -> Double { Double((y - 5) / hourHeight * 60) }

    private func documentY(_ point: CGPoint, in scroll: NSScrollView) -> CGFloat {
        guard let document = scroll.documentView else { return 0 }
        let local = document.convert(point, from: nil)
        return document.isFlipped ? local.y : document.frame.height - local.y
    }
}
