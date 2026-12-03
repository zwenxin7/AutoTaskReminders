import SwiftUI

/// What the "Task or event" field offers.
enum EdgeCalendarNewItemRules {
    static let limit = 5

    /// Typing searches every unfinished task and step. An empty field suggests today's, then this week's, unscheduled tasks.
    static func matches(_ query: String, tasks: [TaskItem], suggested: [String]) -> [TaskItem] {
        let open = tasks.filter { !$0.isCompleted }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            let byID = Dictionary(open.map { ($0.id, $0) }) { first, _ in first }
            var seen = Set<String>()
            return Array(suggested.filter { seen.insert($0).inserted }.compactMap { byID[$0] }.prefix(limit))
        }
        var seen = Set<String>()
        let found = open.filter {
            ($0.title.localizedStandardContains(text) || $0.focusTitle.localizedStandardContains(text)) && seen.insert($0.id).inserted
        }
        // Titles that start with the text come first.
        let starts = found.filter { $0.title.lowercased().hasPrefix(text.lowercased()) }
        return Array((starts + found.filter { !$0.title.lowercased().hasPrefix(text.lowercased()) }).prefix(limit))
    }
}

/// Opens when a box is drawn on empty time. Pick a task to schedule it, or type a title for a new task or event.
@MainActor
struct EdgeCalendarNewItemView: View {
    @Binding var interval: DateInterval
    @ObservedObject var planning: EdgePlanningModel
    let tasks: [TaskItem]
    let suggested: [String]
    let entries: [EdgeCalendarEntry]
    let now: Date
    let onClose: () -> Void
    @State private var title = ""
    @State private var highlighted: Int?
    @FocusState private var titleFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    private var calendar: Calendar { .autoupdatingCurrent }

    private var matches: [TaskItem] { EdgeCalendarNewItemRules.matches(title, tasks: tasks, suggested: suggested) }
    private var chosen: TaskItem? { highlighted.flatMap { matches.indices.contains($0) ? matches[$0] : nil } }
    private var hasTitle: Bool { !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var problem: String? {
        // A box is new, so any start in the past is a problem.
        EdgeCalendarEditRules.problem(interval, original: DateInterval(start: .distantPast, duration: 1),
                                      minimum: DailyPlanRules.minimumMinutes, maximum: 1_440, now: now)
    }
    private var busy: Bool { planning.checkingTaskID != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(LaterText.range(interval)).font(.system(size: 12, weight: .medium)).monospacedDigit()
                    .accessibilityIdentifier("edge-new-time")
                Spacer()
                Button(action: onClose) { Image(systemName: "xmark").frame(width: 24, height: 24) }
                    .buttonStyle(.plain).foregroundColor(.secondary)
                    .help("Discard · Escape").accessibilityLabel("Discard").accessibilityIdentifier("edge-new-close")
            }
            times
            TextField("Task or event", text: $title)
                .textFieldStyle(.roundedBorder).font(.system(size: 12))
                .focused($titleFocused)
                .onSubmit(primary)
                .onChange(of: title) { _ in highlighted = nil }
                .modifier(FieldKeys(up: { move(-1) }, down: { move(1) }, commandReturn: { save(asEvent: true) }))
                .accessibilityIdentifier(TextInputIdentifier.calendarNewItem.rawValue)
            if !matches.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(matches.enumerated()), id: \.element.id) { index, task in
                        Button { Task { await schedule(task) } } label: { row(task, selected: index == highlighted) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Schedule \(task.focusTitle)")
                            .accessibilityIdentifier("edge-new-match-\(index)")
                    }
                }
            }
            if let problem { note(problem) }
            else if let conflict = EdgeCalendarEditRules.conflict(interval, in: entries, excluding: "new") { note(conflict) }
            if case .error(let error)? = planning.message { note(error).foregroundColor(.primaryRed) }
            HStack(spacing: 6) {
                Button("Event") { save(asEvent: true) }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!hasTitle || chosen != nil || problem != nil || busy)
                    .help("Saves an event that pops up when it starts · ⌘Return")
                    .accessibilityIdentifier("edge-new-event")
                Spacer()
                Button(chosen == nil ? "Add task" : "Schedule", action: primary)
                    .buttonStyle(.borderedProminent)
                    .disabled((chosen == nil && !hasTitle) || problem != nil || busy)
                    .help(chosen == nil ? "Adds a task to Apple Reminders and schedules it · Return" : "Schedules this task · Return")
                    .accessibilityIdentifier("edge-new-add-task")
            }
            .controlSize(.small)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
        .environment(\.hoverWheelFont, .system(size: 11, weight: .medium))
        .onExitCommand(perform: onClose)
        // The press left keyboard focus in the timeline, which is a separate view. Release it first,
        // or the field can't take focus and typing goes nowhere.
        .background(FocusHandoff { titleFocused = true })
        .accessibilityElement(children: .contain)
        .accessibilityLabel("New task or event")
        .accessibilityIdentifier("edge-new-item")
    }

    private var times: some View {
        HStack(spacing: 6) {
            CompactHoverDateWheel(date: Binding(get: { interval.start }, set: { day in
                let offset = interval.start.timeIntervalSince(calendar.startOfDay(for: interval.start))
                interval = DateInterval(start: calendar.startOfDay(for: day).addingTimeInterval(offset), duration: interval.duration)
            }), minimumDate: now, compactWidth: 70, accessibilityLabel: "Date",
                compactTitle: interval.start.formatted(.dateTime.month(.abbreviated).day()), panelAlignment: .bottomLeading)
            CompactHoverTimeWheel(date: Binding(get: { interval.start }, set: {
                interval = DateInterval(start: $0, duration: interval.duration)
            }), compactWidth: 64, minuteStep: 5, panelAlignment: .bottom, accessibilityLabel: "Start")
            let minutes = Int((interval.duration / 60).rounded())
            CompactHoverWheelPicker(selection: Binding(get: { minutes }, set: {
                interval = DateInterval(start: interval.start, duration: TimeInterval($0 * 60))
            }), options: EdgeCalendarEditRules.lengthOptions(minimum: DailyPlanRules.minimumMinutes, maximum: 1_440, including: minutes)
                .map { HoverWheelOption(value: $0, title: HoverWheelRules.durationTitle(minutes: $0)) },
                compactWidth: 64, accessibilityLabel: "Length", panelAlignment: .bottomTrailing)
        }
        .font(.system(size: 10.5)).zIndex(20)
    }

    private func row(_ task: TaskItem, selected: Bool) -> some View {
        HStack(spacing: 6) {
            Text(task.focusTitle).font(.system(size: 11)).lineLimit(1)
            Spacer(minLength: 4)
            if let due = task.dueDate {
                Text(due < calendar.startOfDay(for: now) ? "late" : "due \(EdgeDeadlineRules.sessionLabel(due, now: now))")
                    .font(.system(size: 9)).foregroundColor(.secondary).lineLimit(1).fixedSize()
            }
        }
        .padding(.horizontal, 6).frame(height: 24)
        .background(selected ? EdgePlanningStyle.accent(colorScheme).opacity(0.18) : Color.primary.opacity(0.04),
                    in: RoundedRectangle(cornerRadius: 4))
        .padding(.vertical, 1)
        .contentShape(Rectangle())
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 10)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func move(_ direction: Int) {
        guard !matches.isEmpty else { return }
        let next = (highlighted ?? (direction > 0 ? -1 : matches.count)) + direction
        highlighted = next < 0 || next >= matches.count ? nil : next
    }

    /// Return: schedule the highlighted task, or add a new one.
    private func primary() {
        if let chosen { Task { await schedule(chosen) } } else { save(asEvent: false) }
    }

    private func schedule(_ task: TaskItem) async {
        guard problem == nil, !busy else { return }
        if await planning.scheduleTask(task.id, at: interval) { onClose() }
    }

    private func save(asEvent: Bool) {
        guard hasTitle, problem == nil, !busy else { return }
        let name = title, slot = interval
        if asEvent {
            if planning.createEvent(name, at: slot) { onClose() }
        } else {
            Task { if await planning.addTaskAndSchedule(name, at: slot) { onClose() } }
        }
    }
}

/// Moves keyboard focus to the view holding the editor, then lets SwiftUI focus the field.
private struct FocusHandoff: NSViewRepresentable {
    let focus: () -> Void
    func makeNSView(context: Context) -> FocusHandoffView { FocusHandoffView(focus: focus) }
    func updateNSView(_ view: FocusHandoffView, context: Context) { view.focus = focus }
}

private final class FocusHandoffView: NSView {
    var focus: () -> Void
    init(focus: @escaping () -> Void) { self.focus = focus; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Closing the editor gives up the field's focus, so keys like Delete reach the Calendar again.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, let window, window.firstResponder is NSText { window.makeFirstResponder(nil) }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        // Wait for layout, then move focus. Run-loop scheduling also runs while the main queue is busy.
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let window = self.window else { return }
                if !(window.firstResponder is NSText) {
                    // The nearest hosting view above this one holds the editor's SwiftUI focus.
                    var host = self.superview
                    while let view = host, !String(describing: type(of: view)).hasPrefix("NSHostingView") { host = view.superview }
                    window.makeFirstResponder(host ?? window.contentView)
                }
                RunLoop.main.perform(inModes: [.common]) { [weak self] in MainActor.assumeIsolated { self?.focus() } }
            }
        }
    }
}

/// ↑ and ↓ choose a task while typing. ⌘Return saves an event; a button's shortcut doesn't reach a focused field.
private struct FieldKeys: ViewModifier {
    let up: () -> Void
    let down: () -> Void
    let commandReturn: () -> Void
    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content
                .onKeyPress(.upArrow) { up(); return .handled }
                .onKeyPress(.downArrow) { down(); return .handled }
                .onKeyPress(keys: [.return], phases: .down) { press in
                    guard press.modifiers.contains(.command) else { return .ignored }
                    commandReturn(); return .handled
                }
        } else {
            content
        }
    }
}
