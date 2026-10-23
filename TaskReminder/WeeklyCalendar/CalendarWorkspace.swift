import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum CalendarDisplayMode: String, CaseIterable {
    case day = "Day", week = "Week"
}

/// Build all sidebar sections together; never regroup or sort from inside a per-task filter.
struct CalendarTaskSections {
    var overdue: [TaskItem] = []
    var upcoming: [TaskItem] = []
    var later: [TaskItem] = []

    init(tasks: [TaskItem], search: String, now: Date, cutoff: Date, calendar: Calendar = .autoupdatingCurrent) {
        let dated = tasks.filter { task in
            !task.isCompleted && (search.isEmpty || task.title.localizedCaseInsensitiveContains(search) ||
                task.steps.contains { $0.title.localizedCaseInsensitiveContains(search) })
        }.map { task in
            (task, ([task] + task.steps.filter { !$0.isCompleted }).compactMap {
                DeadlineColumnRules.deadline(for: $0, calendar: calendar)
            }.min())
        }.sorted {
            let lhs = $0.1 ?? .distantFuture, rhs = $1.1 ?? .distantFuture
            return lhs == rhs ? $0.0.id < $1.0.id : lhs < rhs
        }
        for (task, deadline) in dated {
            if let deadline, deadline < now { overdue.append(task) }
            else if let deadline, deadline <= cutoff { upcoming.append(task) }
            else { later.append(task) }
        }
    }
}

@MainActor
final class CalendarNavigation: ObservableObject {
    static let shared = CalendarNavigation()
    @Published var selectedDate: Date
    @Published var mode: CalendarDisplayMode
    @Published var showsTasks = true
    @Published var selection: String?
    @Published private(set) var scrollRequest = 0
    let calendar: Calendar

    init(date: Date = Date(), mode: CalendarDisplayMode = .week, calendar: Calendar = .autoupdatingCurrent) {
        selectedDate = date; self.mode = mode; self.calendar = calendar
    }

    var weekStart: Date { LongTermPlanningRules.mondayStart(for: selectedDate, calendar: calendar) }
    var weekDates: [Date] { (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: weekStart) } }
    var visibleDates: [Date] { mode == .day ? [calendar.startOfDay(for: selectedDate)] : weekDates }
    func goToToday(_ date: Date = Date()) { selectedDate = date; scrollRequest += 1 }
    func move(_ direction: Int) {
        selectedDate = calendar.date(byAdding: .day, value: direction * (mode == .day ? 1 : 7), to: selectedDate) ?? selectedDate
    }
    func open(on date: Date? = nil, mode: CalendarDisplayMode? = nil, showTasks: Bool? = nil) {
        if let date { selectedDate = date }
        if let mode { self.mode = mode }
        if let showTasks { showsTasks = showTasks }
    }
}

/// The visible week belongs to the window; it never overwrites the reminder scheduler's snapshots.
@MainActor
final class CalendarBrowseState: ObservableObject {
    @Published private(set) var events: [CalendarEventSnapshot] = []
    @Published private(set) var health: QuickTodoCalendarSyncStatus = .idle
    private var generation = 0

    func load(week: Date, fetch: (Date) async throws -> [CalendarEventSnapshot]) async {
        generation += 1
        let request = generation
        events = []; health = .syncing
        do {
            let result = try await fetch(week)
            guard request == generation, !Task.isCancelled else { return }
            events = result.filter { !$0.isOwnedSchedule && !$0.isOwnedAnchor }
            health = .synced
        } catch {
            guard request == generation, !Task.isCancelled else { return }
            health = .failed(error.localizedDescription)
        }
    }
}

@MainActor
final class CalendarEditHistory: ObservableObject {
    @Published var error: String?

    func record(_ name: String, in undoManager: UndoManager?, inverse: @escaping () -> Void) {
        undoManager?.registerUndo(withTarget: self) { _ in inverse() }
        undoManager?.setActionName(name)
    }

    @discardableResult
    func editTask(_ replacement: DailyPlanBlock?, replacing original: DailyPlanBlock?, manager: DailyPlanManager,
                  tasks: @escaping () -> [TaskItem], undoManager: UndoManager?) -> Bool {
        error = manager.editCalendarBlock(replacement, replacing: original, tasks: tasks())
        guard error == nil else { return false }
        // Capture the normalized stored version, never a pre-validation notification state.
        let saved = replacement.flatMap { value in manager.calendarBlocks(on: value.startDate).first { $0.taskID == value.taskID } }
        record("Plan Task", in: undoManager) { [weak self, weak undoManager] in
            _ = self?.editTask(original, replacing: saved, manager: manager, tasks: tasks, undoManager: undoManager)
        }
        return true
    }
}

enum CalendarGridRules {
    static func columns(_ intervals: [(String, DateInterval)]) -> [String: (Int, Int)] {
        var result: [String: (Int, Int)] = [:]
        var group: [(String, Int)] = []
        var ends: [Date] = []
        func finish() { for (id, column) in group { result[id] = (column, ends.count) } }
        for (id, interval) in intervals.sorted(by: { $0.1.start == $1.1.start ? $0.0 < $1.0 : $0.1.start < $1.1.start }) {
            if let end = ends.max(), interval.start >= end { finish(); group = []; ends = [] }
            let index = ends.firstIndex(where: { $0 <= interval.start }) ?? ends.count
            if index == ends.count { ends.append(interval.end) } else { ends[index] = interval.end }
            group.append((id, index))
        }
        finish()
        return result
    }
    static func minute(_ date: Date, calendar: Calendar = .autoupdatingCurrent) -> Double {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return Double((parts.hour ?? 0) * 60 + (parts.minute ?? 0))
    }

    static func date(on day: Date, minute: Double, snapping: Bool = true, calendar: Calendar = .autoupdatingCurrent) -> Date {
        let value = snapping ? Double(min(1425, max(0, DailyPlanRules.snappedMinutes(minute)))) : min(1439.99, max(0, minute))
        let seconds = Int(value * 60)
        return calendar.date(bySettingHour: seconds / 3600, minute: seconds / 60 % 60, second: seconds % 60, of: day) ?? calendar.startOfDay(for: day)
    }

    static func moved(_ interval: DateInterval, days: Int, minutes: Double, calendar: Calendar = .autoupdatingCurrent) -> DateInterval {
        let day = calendar.date(byAdding: .day, value: days, to: interval.start) ?? interval.start
        let durationMinutes = interval.duration / 60
        let minute = min(max(0, 1440 - durationMinutes), max(0, self.minute(interval.start, calendar: calendar) + minutes))
        let start = date(on: day, minute: minute, calendar: calendar)
        return DateInterval(start: start, duration: interval.duration)
    }

    static func resized(_ interval: DateInterval, top: Bool, minutes: Double, maximumMinutes: Double = 1440, minimumMinutes: Double = 15, calendar: Calendar = .autoupdatingCurrent) -> DateInterval {
        let delta = Double(DailyPlanRules.snappedMinutes(minutes)) * 60
        if top {
            let earliest = max(calendar.startOfDay(for: interval.start), interval.end.addingTimeInterval(-maximumMinutes * 60))
            let start = min(interval.end.addingTimeInterval(-minimumMinutes * 60), max(earliest, interval.start.addingTimeInterval(delta)))
            return DateInterval(start: start, end: interval.end)
        }
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: interval.start))!
        let end = min(dayEnd, interval.start.addingTimeInterval(maximumMinutes * 60), max(interval.start.addingTimeInterval(minimumMinutes * 60), interval.end.addingTimeInterval(delta)))
        return DateInterval(start: interval.start, end: end)
    }
}

struct CalendarTaskDropDelegate: DropDelegate {
    let day: Date
    let hourHeight: CGFloat
    let onPlace: (String, Date) -> Void
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool {
        let start = CalendarGridRules.date(on: day, minute: Double(info.location.y / hourHeight * 60))
        guard let provider = info.itemProviders(for: [UTType.text]).first else { return false }
        _ = provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let text = object as? String, text.hasPrefix("taskreminder-plan:") else { return }
            let id = String(text.dropFirst("taskreminder-plan:".count))
            DispatchQueue.main.async { onPlace(id, start) }
        }
        return true
    }
}

/// One gesture policy for tasks, events, availability, and anchors.
struct CalendarBlockInteraction: ViewModifier {
    let interval: DateInterval
    let dayWidth: CGFloat
    let dayOffsets: ClosedRange<Int>
    var hourHeight: CGFloat = 64
    var maximumMinutes: Double = 1440
    var minimumMinutes: Double = 15
    var editable = true
    var headerOnly = false
    var visibleInterval: DateInterval? = nil
    let onSelect: () -> Void
    let onEdit: () -> Void
    let onCommit: (DateInterval) -> Void
    @GestureState private var movement: CGSize = .zero
    @GestureState private var topDelta: CGFloat = 0
    @GestureState private var bottomDelta: CGFloat = 0
    @State private var isHovering = false
    @State private var cancelled = false
    @State private var cancellationRevision = 0

    private var topPreview: CGFloat {
        min(CGFloat((interval.duration - minimumMinutes * 60) / 3600) * hourHeight,
            max(CGFloat((interval.duration / 60 - maximumMinutes) / 60) * hourHeight, topDelta))
    }
    private var bottomPreview: CGFloat {
        max(CGFloat((minimumMinutes * 60 - interval.duration) / 3600) * hourHeight,
            min(CGFloat((maximumMinutes * 60 - interval.duration) / 3600) * hourHeight, bottomDelta))
    }

    func body(content: Content) -> some View {
        content
            .frame(height: max(17, CGFloat((visibleInterval ?? interval).duration / 3600) * hourHeight + (cancelled ? 0 : bottomPreview - topPreview)), alignment: .topLeading)
            .clipped()
            .overlay(alignment: .top) { if editable && (visibleInterval?.start ?? interval.start) == interval.start { edge(top: true) } }
            .overlay(alignment: .bottom) { if editable && (visibleInterval?.end ?? interval.end) == interval.end { edge(top: false) } }
            .contentShape(CalendarBlockHitShape(headerOnly: headerOnly))
            .focusable()
            .onTapGesture(count: 2, perform: onEdit)
            .onTapGesture(perform: onSelect)
            .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
                .updating($movement) { value, state, transaction in
                    transaction.animation = nil
                    if editable { state = value.translation }
                }.onChanged { _ in cancelled = false }
                .onEnded { value in
                    guard editable, !cancelled else { return }
                    let days = min(dayOffsets.upperBound, max(dayOffsets.lowerBound, Int((value.translation.width / max(1, dayWidth)).rounded())))
                    let changed = CalendarGridRules.moved(interval, days: days, minutes: Double(value.translation.height / hourHeight * 60))
                    if changed != interval { onCommit(changed) }
                })
            .offset(x: cancelled || dayOffsets == 0...0 ? 0 : movement.width,
                    y: cancelled ? 0 : movement.height + topPreview)
            .zIndex(movement == .zero && topDelta == 0 && bottomDelta == 0 ? 3 : 30)
            .onHover { isHovering = $0 }
            .onExitCommand { cancelled = true; cancellationRevision += 1 }
            .transaction { $0.animation = nil }
            .id(cancellationRevision)
    }

    private func edge(top: Bool) -> some View {
        Capsule().fill(Color.white.opacity(isHovering ? 0.8 : 0.15)).frame(width: 22, height: 2)
            .frame(width: 44, height: 8).contentShape(Rectangle())
            .onHover { if $0 { NSCursor.resizeUpDown.set() } else { NSCursor.arrow.set() } }
            .highPriorityGesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .updating(top ? $topDelta : $bottomDelta) { value, delta, transaction in
                    transaction.animation = nil; delta = value.translation.height
                }.onChanged { _ in cancelled = false }
                .onEnded { value in
                    guard !cancelled else { return }
                    let changed = CalendarGridRules.resized(interval, top: top, minutes: Double(value.translation.height / hourHeight * 60), maximumMinutes: maximumMinutes, minimumMinutes: minimumMinutes)
                    if changed != interval { onCommit(changed) }
                })
    }
}

private struct CalendarBlockHitShape: Shape {
    var headerOnly: Bool
    func path(in rect: CGRect) -> Path {
        var path = Path()
        if headerOnly {
            path.addRect(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: min(16, rect.height)))
            path.addRect(CGRect(x: rect.minX, y: rect.maxY - 8, width: rect.width, height: 8))
        } else { path.addRect(rect) }
        return path
    }
}
