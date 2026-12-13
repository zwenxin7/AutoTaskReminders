import Combine
import SwiftUI

/// Keeps one up-to-date badge per task, so task rows elsewhere don't each rebuild the list.
@MainActor
final class CommitmentStatusStore: ObservableObject {
    static let shared = CommitmentStatusStore()
    @Published private(set) var badges: [String: CommitmentBadge] = [:]
    /// Unmarked tasks to suggest, under Must be done by. Also counted on the Plan sidebar item.
    @Published private(set) var suggestions: [PlanSuggestion] = []
    private var changes: AnyCancellable?
    private var clock: Timer?

    init() {
        let triggers: [AnyPublisher<Void, Never>] = [
            DailyPlanManager.shared.$calendarRevision.map { _ in () }.eraseToAnyPublisher(),
            LongTermStore.shared.$plans.map { _ in () }.eraseToAnyPublisher(),
            LongTermStore.shared.$anchors.map { _ in () }.eraseToAnyPublisher(),
            ReminderSyncEngine.shared.$allTasks.map { _ in () }.eraseToAnyPublisher(),
            CommitmentPreferencesStore.shared.$value.map { _ in () }.eraseToAnyPublisher(),
            SuggestionSettingsStore.shared.$value.map { _ in () }.eraseToAnyPublisher()
        ]
        changes = Publishers.MergeMany(triggers)
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] in self?.refresh() }
        clock = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        CommitmentPlanner.shared.migrateToMarkedOnly()
        refresh()
    }

    func refresh() {
        let planner = CommitmentPlanner.shared
        let tasks = ReminderSyncEngine.shared.topLevelTasks
        let commitments = planner.commitments(tasks: tasks)
        let sessions = planner.sessions
        let now = Date()
        let next = CommitmentBadge.badges(commitments: commitments, sessions: sessions, now: now)
        if next != badges { badges = next }
        let suggested = PlanSuggestionRules.suggestions(
            tasks: tasks, commitments: commitments, sessions: sessions,
            dismissed: CommitmentPreferencesStore.shared.value.dismissedSuggestions,
            settings: SuggestionSettingsStore.shared.value, now: now, calendar: .autoupdatingCurrent)
        if suggested != suggestions { suggestions = suggested }
        PlannerMigrationRunner.shared.runIfReady()
    }

    func badge(for task: TaskItem) -> CommitmentBadge? { badges[task.id] ?? badges[task.reminderID] }

    /// How many items are on the must-be-done-by list.
    var commitmentCount: Int { Set(badges.values.map(\.commitmentID)).count }
}

/// A small flag on a task that's on the must-be-done-by list, with "short by" when behind.
/// Clicking it opens the Plan window on that item.
struct CommitmentMarker: View {
    let task: TaskItem
    var compact = false
    @ObservedObject private var statuses = CommitmentStatusStore.shared

    var body: some View {
        if let badge = statuses.badge(for: task) {
            Button {
                PlanWindowController.shared.showWindow(focusing: badge.commitmentID)
            } label: {
                HStack(spacing: 3) {
                    Text("⚑").font(.system(size: compact ? 9 : 10))
                    if let label = badge.label {
                        Text(label).font(.system(size: compact ? 9 : 10, weight: .semibold)).monospacedDigit()
                            .lineLimit(1).fixedSize()
                    }
                }
                .foregroundColor(Color(hex: badge.label == nil ? PlanPalette.colorHex(for: badge.commitmentID)
                                       : PlanPalette.short.text))
                .padding(.horizontal, badge.label == nil ? 2 : 5).padding(.vertical, 1)
                .background(Capsule().fill(Color(hex: PlanPalette.short.fill)).opacity(badge.label == nil ? 0 : 1))
            }
            .buttonStyle(.plain)
            .help("Must be done by \(badge.mustBeDoneBy.formatted(date: .abbreviated, time: .omitted))"
                  + (badge.label.map { " · \($0)" } ?? " · on pace") + ". Click to open Plan.")
            .accessibilityLabel("Must be done by \(badge.mustBeDoneBy.formatted(date: .abbreviated, time: .omitted))"
                                + (badge.label.map { ", \($0)" } ?? ", on pace"))
            .accessibilityHint("Opens the Plan window on this item")
        }
    }
}


/// "Mark must be done by…" and "Unmark" for a task's context menu. Marking opens the Plan window
/// with the date and effort to confirm. Nothing is written to Reminders.
struct CommitmentMarkMenuItems: View {
    let task: TaskItem
    @ObservedObject private var statuses = CommitmentStatusStore.shared

    var body: some View {
        if let badge = statuses.badge(for: task) {
            Button("Show in Plan") { PlanWindowController.shared.showWindow(focusing: badge.commitmentID) }
            Button("Unmark must be done by") {
                let planner = CommitmentPlanner.shared
                let tasks = ReminderSyncEngine.shared.topLevelTasks
                if let commitment = planner.commitments(tasks: tasks).first(where: { $0.id == badge.commitmentID }) {
                    _ = planner.unmark(commitment, tasks: tasks)
                }
            }
        } else {
            Button("Mark must be done by…") { PlanWindowController.shared.showWindow(marking: task) }
        }
    }
}

/// Context menu for task rows: Choose time (in planning lists) and marking.
struct TaskRowContextMenu: ViewModifier {
    let task: TaskItem
    let onChooseTime: (() -> Void)?

    func body(content: Content) -> some View {
        content
            .modifier(AccessibleChooseTime(onChooseTime: onChooseTime))
            .contextMenu {
                if let onChooseTime { Button("Choose time…", action: onChooseTime) }
                CommitmentMarkMenuItems(task: task)
            }
    }

    private struct AccessibleChooseTime: ViewModifier {
        let onChooseTime: (() -> Void)?
        @ViewBuilder func body(content: Content) -> some View {
            if let onChooseTime { content.accessibilityAction(named: Text("Choose time"), onChooseTime) }
            else { content }
        }
    }
}
