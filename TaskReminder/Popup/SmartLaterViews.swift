import EventKit
import SwiftUI

/// Adds Later to a reminder. Popups without it keep Snooze.
@MainActor
struct ReminderLater {
    var movingBlock: DailyPlanBlock?
    var isMissed = false
    let coordinator: SmartLaterCoordinator
    /// Saves the edits and time together. Returns an error when nothing changed.
    let schedule: (_ slot: DateInterval, _ request: LaterRequest, _ edits: [TaskItem], _ fromKeyboard: Bool) -> String?

    var missedBlock: DailyPlanBlock? { isMissed ? movingBlock : nil }
}

enum LaterText {
    static func day(_ date: Date, now: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: date)).day ?? 0
        if days == 0 { return "Today" }
        if days == 1 { return "Tomorrow" }
        return date.formatted(days < 7 ? .dateTime.weekday(.abbreviated) : .dateTime.month(.abbreviated).day())
    }

    static func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

    static func range(_ slot: DateInterval) -> String { (slot.start..<slot.end).formatted(date: .omitted, time: .shortened) }

    static func button(_ suggestions: LaterSuggestions, now: Date) -> String {
        guard let slot = suggestions.slots.first else { return "Later…" }
        let day = day(slot.start, now: now)
        let when = (day == "Today" ? "" : day + " ") + time(slot.start)
        guard suggestions.isPartial else { return "Later · \(when)" }
        return "Later · \(Int(slot.duration / 60)) min\(day == "Today" ? " at" : ",") \(when)"
    }
}

@MainActor
final class SmartLaterModel: ObservableObject {
    enum CalendarState { case loading, ready([CalendarEventSnapshot]), failed }

    @Published private(set) var calendarState = CalendarState.loading
    @Published private(set) var isConfirming = false
    private var generation = 0

    var events: [CalendarEventSnapshot] {
        if case .ready(let events) = calendarState { return events }
        return []
    }

    func refresh(_ coordinator: SmartLaterCoordinator) async {
        generation += 1
        let request = generation
        let result = await Self.load(coordinator)
        guard request == generation, !Task.isCancelled else { return }
        calendarState = result
    }

    /// Unknown calendar data never counts as free time.
    func suggestions(for request: LaterRequest, _ coordinator: SmartLaterCoordinator) -> LaterSuggestions {
        guard case .ready(let events) = calendarState else { return LaterSuggestions() }
        return coordinator.suggestions(for: request, events: events)
    }

    func notice(for request: LaterRequest, _ suggestions: LaterSuggestions, _ coordinator: SmartLaterCoordinator) -> String? {
        let scope = coordinator.hasUpcomingDeadline(request) ? "before the deadline" : "in the next 7 days"
        switch calendarState {
        case .loading: return nil
        case .failed: return "Your calendar couldn't be checked. You can still choose a time under Later."
        case .ready:
            guard let slot = suggestions.slots.first else {
                return "No free time \(scope). Start now, or choose another option under Later."
            }
            if suggestions.isPartial {
                return "Only \(Int(slot.duration / 60)) of \(request.minutes) minutes fits \(scope)."
            }
            return request.isCapped ? "Sessions can be up to 4 hours, so this schedules part of the task." : nil
        }
    }

    /// Reads the calendar again before accepting a suggested time.
    func confirm(_ slot: DateInterval, for request: LaterRequest, _ coordinator: SmartLaterCoordinator,
                 save: () -> String?) async -> String? {
        guard !isConfirming else { return nil }
        isConfirming = true
        defer { isConfirming = false }
        generation += 1
        calendarState = await Self.load(coordinator)
        guard case .ready(let events) = calendarState else {
            return "Your calendar couldn't be checked, so nothing was scheduled. Try again, or choose a time yourself."
        }
        guard coordinator.isStillFree(slot, for: request, events: events) else {
            return "That time is no longer available, so nothing was scheduled. Check the updated times and choose again."
        }
        return save()
    }

    private static func load(_ coordinator: SmartLaterCoordinator) async -> CalendarState {
        do { return .ready(try await coordinator.upcomingEvents()) } catch { return .failed }
    }
}

struct LaterButton: View {
    @ObservedObject var model: SmartLaterModel
    let later: ReminderLater
    let request: LaterRequest
    let suggestions: LaterSuggestions
    let now: Date
    @Binding var message: String?
    let edits: () -> [TaskItem]
    /// Returns an error, or nil once the short delay is saved.
    let onRemind: (Int) -> String?
    @State private var showsOptions = false
    @Environment(\.colorScheme) private var colorScheme

    private var accent: Color { Color(hex: colorScheme == .dark ? "#69ADFF" : "#0062C8") }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                if let slot = suggestions.slots.first { schedule(slot, isSuggested: true) }
                else { showsOptions = true }
            } label: {
                Text(LaterText.button(suggestions, now: now)).fontWeight(.medium).monospacedDigit()
                    .lineLimit(1).fixedSize().padding(.horizontal, 10).frame(height: 30).contentShape(Rectangle())
            }
            .accessibilityHint(suggestions.slots.isEmpty ? "Shows other options"
                : request.movingBlock == nil ? "Schedules this task and closes the reminder" : "Moves this session and closes the reminder")
            .accessibilityIdentifier("reminder-later")
            if !suggestions.slots.isEmpty {
                accent.opacity(0.7).frame(width: 1, height: 30).accessibilityHidden(true)
                Button { showsOptions.toggle() } label: {
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                        .frame(width: 28, height: 30).contentShape(Rectangle())
                }
                .help("Other times").accessibilityLabel("Other times").accessibilityIdentifier("reminder-later-options")
            }
        }
        .buttonStyle(.plain).foregroundColor(.textPrimary)
        .background(accent.opacity(colorScheme == .dark ? 0.22 : 0.12), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(accent, lineWidth: 1).allowsHitTesting(false))
        .popover(isPresented: $showsOptions, arrowEdge: .bottom) {
            LaterOptionsView(request: request, slots: Array(suggestions.slots.dropFirst()),
                             review: { later.coordinator.review($0, for: request, events: model.events) }, now: now,
                             onSelect: { slot, isSuggested in
                                 showsOptions = false
                                 schedule(slot, isSuggested: isSuggested)
                             },
                             onRemind: { minutes in
                                 let error = onRemind(minutes)
                                 if error == nil { showsOptions = false }
                                 return error
                             })
                .padding(14).frame(width: 340)
        }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged).receive(on: RunLoop.main)) { _ in
            Task { await model.refresh(later.coordinator) }
        }
        .onReceive(DailyPlanManager.shared.$calendarRevision.dropFirst()) { _ in
            DispatchQueue.main.async { model.objectWillChange.send() }
        }
    }

    private func schedule(_ slot: DateInterval, isSuggested: Bool) {
        let fromKeyboard = NSApp.currentEvent?.type == .keyDown
        let request = request
        let save = { later.schedule(slot, request, edits(), fromKeyboard) }
        guard isSuggested else { message = save(); return }
        Task { @MainActor in
            message = await model.confirm(slot, for: request, later.coordinator, save: save)
        }
    }
}

/// The choices shown under Later and after Change. Manual times may overlap other plans.
struct LaterOptionsView: View {
    let request: LaterRequest
    let slots: [DateInterval]
    let slotsTitle: String
    let review: (DateInterval) -> (error: String?, warning: String?)
    let now: Date
    let onSelect: (_ slot: DateInterval, _ isSuggested: Bool) -> Void
    var onRemind: ((Int) -> String?)?
    @State private var customStart: Date
    @State private var delayMinutes = SettingsManager.shared.settings.snoozeDelayMinutes
    @State private var delayError: String?

    init(request: LaterRequest, slots: [DateInterval], slotsTitle: String = "Other free times",
         review: @escaping (DateInterval) -> (error: String?, warning: String?), now: Date,
         onSelect: @escaping (DateInterval, Bool) -> Void, onRemind: ((Int) -> String?)? = nil) {
        self.request = request; self.slots = slots; self.slotsTitle = slotsTitle; self.review = review; self.now = now
        self.onSelect = onSelect; self.onRemind = onRemind
        let quarter: TimeInterval = 15 * 60
        let fallback = (now.addingTimeInterval(SmartLaterRules.minimumDelay).timeIntervalSinceReferenceDate / quarter)
            .rounded(.up) * quarter
        _customStart = State(initialValue: slots.first?.start ?? Date(timeIntervalSinceReferenceDate: fallback))
    }

    var body: some View {
        let custom = DateInterval(start: customStart, duration: TimeInterval(request.minutes * 60))
        let result = review(custom)
        VStack(alignment: .leading, spacing: 10) {
            if !slots.isEmpty {
                Text(slotsTitle).font(.system(size: 12, weight: .semibold))
                VStack(spacing: 4) {
                    ForEach(slots, id: \.start) { slot in
                        Button { onSelect(slot, true) } label: {
                            HStack {
                                Text("\(LaterText.day(slot.start, now: now)), \(LaterText.range(slot))")
                                Spacer(minLength: 8)
                                Text("\(Int(slot.duration / 60)) min").foregroundColor(.textSecondary)
                            }.monospacedDigit().contentShape(Rectangle())
                        }.buttonStyle(ReminderAlertButtonStyle())
                    }
                }
                Divider()
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Choose a time").font(.system(size: 12)).foregroundColor(.textSecondary)
                HStack(spacing: 6) {
                    CompactHoverDateWheel(date: $customStart, compactWidth: 104, accessibilityLabel: "Session date",
                        compactTitle: customStart.formatted(date: .abbreviated, time: .omitted), panelAlignment: .bottomLeading)
                    CompactHoverTimeWheel(date: $customStart, compactWidth: 72, panelAlignment: .bottom,
                                          accessibilityLabel: "Session start time")
                    Button("Use time") { onSelect(custom, false) }
                        .buttonStyle(ReminderAlertButtonStyle()).disabled(result.error != nil)
                        .accessibilityIdentifier("later-use-time")
                }
                if let text = result.error ?? result.warning { hint(text) }
            }.zIndex(20)
            if let onRemind {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("Remind me again soon").font(.system(size: 12)).foregroundColor(.textSecondary)
                    HStack(spacing: 6) {
                        Text("In")
                        CompactHoverDurationWheel(totalMinutes: $delayMinutes, minimumMinutes: 1, maximumMinutes: 1_440,
                            compactWidth: 76, labelStyle: .duration, accessibilityLabel: "Reminder delay",
                            panelAlignment: .bottomLeading)
                        Button("Remind me") { delayError = onRemind(delayMinutes) }
                            .buttonStyle(ReminderAlertButtonStyle()).accessibilityIdentifier("later-remind-me")
                    }
                    if let delayError { hint(delayError) }
                }.zIndex(10)
            }
        }
        .font(.system(size: 13)).environment(\.hoverWheelFont, .system(size: 13, weight: .medium))
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundColor(.textSecondary).fixedSize(horizontal: false, vertical: true)
    }
}
