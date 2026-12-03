import AppKit
import SwiftUI

enum EdgePlanningStyle {
    static func accent(_ scheme: ColorScheme) -> Color { Color(hex: scheme == .dark ? "#69ADFF" : "#0062C8") }
}

struct EdgePlanningButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 10.5)).foregroundColor(.textPrimary).monospacedDigit().lineLimit(1)
            .padding(.horizontal, 7).frame(minHeight: 22)
            .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.borderColor, lineWidth: 0.5))
            .contentShape(Rectangle())
            .opacity(!isEnabled ? 0.5 : configuration.isPressed ? 0.7 : 1)
    }
}

/// The time beside Start. It works out a suggestion only while the row is hovered or focused.
struct EdgePlanControl: View {
    let task: TaskItem
    let session: EdgeSession?
    let now: Date
    let isActive: Bool
    let showsFullTime: Bool
    @ObservedObject var planning: EdgePlanningModel
    @Environment(\.colorScheme) private var colorScheme

    private var accent: Color { EdgePlanningStyle.accent(colorScheme) }

    var body: some View {
        if let session { planned(session) } else { suggested }
    }

    private func planned(_ session: EdgeSession) -> some View {
        let time = showsFullTime ? EdgeDeadlineRules.sessionTime(session.start, now: now)
            : EdgeDeadlineRules.sessionLabel(session.start, now: now)
        let detail = "Planned for \(LaterText.day(session.start, now: now)), " +
            LaterText.range(DateInterval(start: session.start, end: session.end))
        return Button {
            // This replaces the suggested time, so the second half of a double-click must not open it.
            if let event = NSApp.currentEvent, event.type == .leftMouseUp, event.clickCount > 1 { return }
            if let id = session.blockID { planning.showChoices(for: task.id, blockID: id) }
            else { planning.showNewSessionChoices(for: task.id) }
        } label: {
            Text("✓ \(time)").font(.system(size: 9.5)).monospacedDigit().lineLimit(1).fixedSize()
                .padding(.horizontal, 3).frame(height: 21).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundColor(accent)
        .help(session.blockID == nil ? "\(detail). Click to plan another session." : "\(detail). Click to change it.")
        .accessibilityLabel("\(task.title), \(detail)")
        .accessibilityHint(session.blockID == nil ? "Shows times for another session" : "Moves or removes this session")
        .accessibilityIdentifier("edge-planned-\(task.id)")
    }

    private var suggested: some View {
        let suggestion = isActive ? planning.suggestion(for: task.id) : nil
        return Button { choose(suggestion) } label: {
            Text(label(suggestion)).font(.system(size: 9.5, weight: .medium)).monospacedDigit().lineLimit(1).fixedSize()
                .foregroundColor(accent).padding(.horizontal, 6).frame(height: 20)
                .background(accent.opacity(colorScheme == .dark ? 0.22 : 0.12), in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(accent, lineWidth: 0.75))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(planning.checkingTaskID != nil || suggestion == .checking)
        .help(help(suggestion))
        .accessibilityLabel(accessibilityLabel(suggestion))
        .accessibilityIdentifier("edge-plan-\(task.id)")
        // Hidden until needed, but still available to the keyboard and VoiceOver.
        .frame(width: isActive ? nil : 1, alignment: .trailing).clipped()
        .opacity(isActive ? 1 : 0.001)
        .allowsHitTesting(isActive)
        .padding(.leading, isActive ? 0 : -6)
    }

    private func choose(_ suggestion: EdgePlanningModel.Suggestion?) {
        switch suggestion {
        case .time(let slot, _, _): Task { await planning.plan(slot, for: task.id) }
        case .checking: break
        case .unavailable, nil: planning.showChoices(for: task.id)
        }
    }

    private func label(_ suggestion: EdgePlanningModel.Suggestion?) -> String {
        switch suggestion {
        case .checking: return "Checking…"
        case .time(let slot, let isPartial, _):
            let time = EdgeDeadlineRules.sessionTime(slot.start, now: now)
            return isPartial ? "+ \(Int(slot.duration / 60)) min · \(time)" : "+ \(time)"
        case .unavailable, nil: return "Choose time…"
        }
    }

    private func help(_ suggestion: EdgePlanningModel.Suggestion?) -> String {
        switch suggestion {
        case .checking: return "Checking your calendar"
        case .time(let slot, _, let detail):
            return "Plan \(LaterText.day(slot.start, now: now)), \(LaterText.range(slot))" + (detail.map { ". \($0)" } ?? "")
        case .unavailable(let reason): return "\(reason) You can still choose a time."
        case nil: return "Choose a time"
        }
    }

    private func accessibilityLabel(_ suggestion: EdgePlanningModel.Suggestion?) -> String {
        guard let suggestion else { return "Choose a time for \(task.title)" }
        return "\(task.title). \(help(suggestion))"
    }
}

/// Replaces the summary after a change. Long errors grow upward instead of moving the rows.
struct EdgePlanningFooter: View {
    @ObservedObject var planning: EdgePlanningModel
    let now: Date
    let onRetry: () -> Void

    /// Calendar shows its own calendar errors.
    var showsCalendarStatus = true
    var usesUndoKey = false

    static func isNeeded(_ planning: EdgePlanningModel, showsCalendarStatus: Bool = true) -> Bool {
        planning.lastChange != nil || planning.message != nil || (showsCalendarStatus && planning.calendarFailed)
    }

    var body: some View {
        HStack(spacing: 5) {
            if let change = planning.lastChange {
                Text("✓ \(summary(change))").foregroundColor(.textPrimary).monospacedDigit().lineLimit(2)
                    .accessibilityIdentifier("edge-plan-result")
                Spacer(minLength: 2)
                // Only where nothing is typed, so ⌘Z never takes over a text field's undo.
                Button("Undo") { planning.undo() }.keyboardShortcut(usesUndoKey ? KeyboardShortcut("z", modifiers: .command) : nil)
                    .help(usesUndoKey ? "Undo · ⌘Z" : "Undo").accessibilityIdentifier("edge-plan-undo")
                if case .scheduled = change.action {
                    Button("Change") { planning.changeLast() }.accessibilityIdentifier("edge-plan-change")
                }
            } else if let message = planning.message {
                text(message)
                Spacer(minLength: 0)
            } else if showsCalendarStatus, planning.calendarFailed {
                text(.error("Your calendar couldn't be checked. You can still choose a time."))
                Spacer(minLength: 2)
                Button("Retry", action: onRetry).accessibilityIdentifier("edge-plan-retry")
            }
        }
        .font(.system(size: 10)).buttonStyle(EdgePlanningButtonStyle())
        .disabled(planning.checkingTaskID != nil)
        .padding(.leading, 12).padding(.trailing, 8).padding(.vertical, 4)
        .frame(maxWidth: .infinity, minHeight: EdgeDeadlineLayout.footerHeight)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func text(_ message: EdgePlanningModel.Message) -> some View {
        switch message {
        case .notice(let value): return Text(value).foregroundColor(.secondary).accessibilityIdentifier("edge-plan-message")
        case .error(let value): return Text(value).foregroundColor(.primaryRed).accessibilityIdentifier("edge-plan-message")
        }
    }

    private func summary(_ change: EdgePlanningModel.Change) -> String {
        switch change.action {
        case .scheduled(let value):
            return (value.original == nil ? "Planned " : "Moved to ") +
                "\(EdgeDeadlineRules.sessionTime(value.saved.startDate, now: now)) · \(value.saved.durationMinutes) min"
        case .addedIdea(_, let week): return "Added to \(week)"
        case .addedTask(_, let value):
            return "Added task · \(EdgeDeadlineRules.sessionTime(value.saved.startDate, now: now))"
        case .createdEvent(let event): return "Added event · \(EdgeDeadlineRules.sessionTime(event.startDate, now: now))"
        case .editedEvent(let original, let saved):
            return edited(DateInterval(start: saved.startDate, end: saved.endDate),
                          changedLength: saved.endDate.timeIntervalSince(saved.startDate) != original.endDate.timeIntervalSince(original.startDate))
        case .deletedEvent(let event, _): return "Deleted \(event.title.isEmpty ? "event" : event.title)"
        case .removed(let block): return "Removed \(EdgeDeadlineRules.sessionTime(block.startDate, now: now))"
        case .edited(let original, let saved):
            return edited(saved.interval, changedLength: saved.durationMinutes != original.durationMinutes)
        case .editedAnchor(let original, let saved):
            return edited(DateInterval(start: saved.startDate, end: saved.endDate),
                          changedLength: saved.endDate.timeIntervalSince(saved.startDate) != original.endDate.timeIntervalSince(original.startDate))
        }
    }

    private func edited(_ interval: DateInterval, changedLength: Bool) -> String {
        (changedLength ? "Changed to " : "Moved to ") +
            "\(EdgeDeadlineRules.sessionTime(interval.start, now: now)) · \(Int(interval.duration / 60)) min"
    }
}

/// Times shown inside the panel. A separate popover would count as leaving it.
struct EdgePlanChoicesView: View {
    let choices: EdgePlanningModel.Choices
    @ObservedObject var planning: EdgePlanningModel
    let now: Date
    @State private var customStart: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let request = planning.coordinator.request(forTaskID: choices.taskID, moving: choices.block) {
                content(request)
            } else {
                header("This task is no longer available.", detail: nil)
            }
            if case .error(let error)? = planning.message {
                Text(error).font(.system(size: 10)).foregroundColor(.primaryRed).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("edge-choices-error")
            }
        }
        .disabled(planning.checkingTaskID != nil)
        .buttonStyle(EdgePlanningButtonStyle())
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .top) { Divider() }
        .shadow(color: .black.opacity(0.12), radius: 10, y: -4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Choose a time")
        .accessibilityIdentifier("edge-choices")
    }

    @ViewBuilder private func content(_ request: LaterRequest) -> some View {
        let found = planning.suggestions(for: request)
        let slots = found.slots.filter { $0.start != choices.block?.startDate }
        let start = customStart ?? slots.first?.start ?? fallback
        let custom = DateInterval(start: start, duration: TimeInterval(request.minutes * 60))
        let review = planning.coordinator.review(custom, for: request, events: planning.events)
        let binding = Binding(get: { start }, set: { customStart = $0 })

        header(request.title, detail: detail(request))
        if slots.isEmpty {
            hint(planning.calendarFailed ? "Your calendar couldn't be checked, so conflicts may not appear here."
                : planning.suggestion(for: choices.taskID) == .checking ? "Checking your calendar…"
                : (choices.block == nil ? "No free time " : "No other free time ") +
                    (planning.coordinator.hasUpcomingDeadline(request) ? "before the deadline." : "in the next 7 days."))
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text(choices.block == nil ? "Free times" : "Move to another free time")
                    .font(.system(size: 10.5, weight: .medium))
                ForEach(Array(slots.enumerated()), id: \.element.start) { index, slot in
                    Button { save(slot, request, isSuggested: true) } label: {
                        HStack(spacing: 4) {
                            Text("\(LaterText.day(slot.start, now: now)), \(LaterText.range(slot))")
                            Spacer(minLength: 4)
                            Text("\(Int(slot.duration / 60)) min").foregroundColor(.textSecondary)
                        }
                    }.accessibilityIdentifier("edge-choice-\(index)")
                }
            }
        }
        Divider()
        VStack(alignment: .leading, spacing: 5) {
            Text("Choose a time").font(.system(size: 10.5)).foregroundColor(.textSecondary)
            HStack(spacing: 5) {
                CompactHoverDateWheel(date: binding, compactWidth: 78, accessibilityLabel: "Session date",
                    compactTitle: start.formatted(.dateTime.month(.abbreviated).day()), panelAlignment: .bottomLeading)
                CompactHoverTimeWheel(date: binding, compactWidth: 66, panelAlignment: .bottom,
                                      accessibilityLabel: "Session start time")
                Button("Use time") { save(custom, request, isSuggested: false) }
                    .disabled(review.error != nil).accessibilityIdentifier("edge-use-time")
            }
            if let text = review.error ?? review.warning { hint(text) }
        }
        .environment(\.hoverWheelFont, .system(size: 11, weight: .medium)).zIndex(20)
        if let block = choices.block {
            Divider()
            HStack(spacing: 5) {
                if let another = planning.coordinator.request(forTaskID: choices.taskID),
                   let slot = planning.suggestions(for: another).slots.first {
                    Button("Add another · \(EdgeDeadlineRules.sessionTime(slot.start, now: now))") {
                        save(slot, another, isSuggested: true)
                    }
                    .help("Keeps this session and plans another: \(LaterText.day(slot.start, now: now)), \(LaterText.range(slot)) (\(Int(slot.duration / 60)) min)")
                    .accessibilityIdentifier("edge-add-another")
                } else {
                    Button("Add another…") { planning.showNewSessionChoices(for: choices.taskID) }
                        .accessibilityIdentifier("edge-add-another")
                }
                Button("Remove") { planning.remove(block) }.accessibilityIdentifier("edge-remove")
            }
        }
    }

    private var fallback: Date {
        let quarter: TimeInterval = 15 * 60
        return Date(timeIntervalSinceReferenceDate: (now.addingTimeInterval(SmartLaterRules.minimumDelay)
            .timeIntervalSinceReferenceDate / quarter).rounded(.up) * quarter)
    }

    private func save(_ slot: DateInterval, _ request: LaterRequest, isSuggested: Bool) {
        Task { await planning.schedule(slot, for: request, isSuggested: isSuggested) }
    }

    private func detail(_ request: LaterRequest) -> String {
        let plan: String
        if let block = choices.block {
            plan = (block.state == .needsReplan ? "Missed: " : "Planned: ") +
                "\(LaterText.day(block.startDate, now: now)), \(LaterText.range(block.interval))"
        } else { plan = "\(request.minutes) min" }
        guard let deadline = request.deadline else { return "\(plan) · No deadline" }
        return "\(plan) · \(deadline < now ? "Was due" : "Due") \(EdgeDeadlineRules.deadlineLabel(deadline))"
    }

    private func header(_ title: String, detail: String?) -> some View {
        HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12.5, weight: .semibold)).lineLimit(2).help(title)
                if let detail { Text(detail).font(.system(size: 10)).foregroundColor(.secondary) }
            }.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button { planning.closeChoices() } label: { Image(systemName: "xmark").frame(width: 24, height: 24) }
                .buttonStyle(.plain).foregroundColor(.secondary)
                .help("Close · Escape").accessibilityLabel("Close times").accessibilityIdentifier("edge-choices-close")
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.system(size: 10)).foregroundColor(.textSecondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Other tasks and Ideas share one bar. Their lists open over the days, so the rows don't move.
struct EdgeBottomBar<Row: View>: View {
    private enum Tab { case late, other, ideas }

    let late: [TaskItem]
    let tasks: [TaskItem]
    @ObservedObject var planning: EdgePlanningModel
    @ObservedObject var ideas: EdgeIdeasModel
    let isPresented: Bool
    @ViewBuilder let row: (TaskItem) -> Row
    @State private var open: Tab?
    @State private var isInside = false
    /// Keyboard and VoiceOver users never enter with the pointer, so finishing an action mustn't close their list.
    @State private var leftWhileHeld = false
    @State private var work: DispatchWorkItem?

    /// Keep the clicked row in place until its result appears.
    private var holdsList: Bool { planning.checkingTaskID != nil || ideas.holdsOpen }

    var body: some View {
        VStack(spacing: 0) {
            if open == .late, !late.isEmpty {
                list(late).accessibilityIdentifier("edge-late-list")
            } else if open == .other, !tasks.isEmpty {
                list(tasks).accessibilityIdentifier("edge-other-list")
            } else if open == .ideas {
                EdgeIdeasListView(ideas: ideas)
            }
            Divider()
            HStack(spacing: 0) {
                if !late.isEmpty {
                    toggle(.late, "Late", late.count, "Late tasks that aren't in Today")
                    Divider()
                }
                if !tasks.isEmpty {
                    // All three names don't fit in the narrowest panel.
                    toggle(.other, late.isEmpty ? "Other tasks" : "Other", tasks.count, "Tasks with no deadline or one more than 6 days away")
                    Divider()
                }
                toggle(.ideas, "Ideas", ideas.count, "Things you'd like to do someday")
            }
            .frame(height: EdgeDeadlineLayout.otherBarHeight - 1)
        }
        .background(Color(nsColor: .windowBackgroundColor)
            .shadow(color: .black.opacity(open == nil ? 0 : 0.12), radius: 10, y: -4))
        .onHover { inside in
            isInside = inside
            leftWhileHeld = !inside && holdsList
            if inside { work?.cancel() } else { closeSoon() }
        }
        .onChange(of: isPresented) { shown in if !shown { work?.cancel(); open = nil; leftWhileHeld = false } }
        .onChange(of: holdsList) { holds in
            guard !holds, leftWhileHeld else { return }
            leftWhileHeld = false
            closeSoon()
        }
        .onDisappear { work?.cancel() }
    }

    private func list(_ tasks: [TaskItem]) -> some View {
        VStack(spacing: 0) {
            Divider()
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) { ForEach(tasks, id: \.id) { row($0) } }
            }
            .frame(height: min(CGFloat(tasks.count), 6) * EdgeDeadlineLayout.rowHeight)
        }
        .accessibilityElement(children: .contain)
    }

    private func toggle(_ tab: Tab, _ title: String, _ count: Int, _ help: String) -> some View {
        let id = tab == .late ? "edge-late-toggle" : tab == .other ? "edge-other-toggle" : "edge-ideas-toggle"
        return Button { work?.cancel(); open = open == tab ? nil : tab } label: {
            HStack(spacing: 4) {
                Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1).fixedSize()
                Spacer(minLength: 2)
                Text("\(count)").monospacedDigit().lineLimit(1).fixedSize()
                    .foregroundColor(tab == .late ? .primaryRed : .secondary)
                Image(systemName: open == tab ? "chevron.down" : "chevron.up").font(.system(size: 8)).foregroundColor(.secondary)
            }
            .font(.system(size: 10)).padding(.horizontal, late.isEmpty ? 12 : 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { openSoon(tab) } }
        .help(help)
        .accessibilityLabel("\(tab == .other ? "Other tasks" : title), \(count)")
        .accessibilityValue(open == tab ? "Expanded" : "Collapsed")
        .accessibilityIdentifier(id)
    }

    private func openSoon(_ tab: Tab) {
        work?.cancel()
        guard open != tab else { return }
        schedule(after: EdgeDeadlineLayout.otherHoverDelay) { if isInside, !holdsList { open = tab } }
    }

    private func closeSoon() {
        work?.cancel()
        guard open != nil else { return }
        schedule(after: EdgeDeadlineLayout.otherLeaveDelay) { if !isInside, !holdsList { open = nil } }
    }

    private func schedule(after delay: TimeInterval, _ action: @escaping () -> Void) {
        let item = DispatchWorkItem(block: action)
        work = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }
}
