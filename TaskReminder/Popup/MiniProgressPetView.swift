import SwiftUI
import AppKit

final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct MiniProgressPetTaskSummary: Identifiable, Equatable {
    let id: String
    let title: String
    let progress: Double
    let elapsedTime: TimeInterval
    let isPaused: Bool
    let estimatedMinutes: Int
    let type: MiniItemType
    let reminderListIdentifier: String?
    let focusTimer: FocusTimerState?

    init(item: MiniProgressItem) {
        id = item.id
        title = item.title
        progress = min(max(item.progress, 0), 1)
        elapsedTime = max(0, item.elapsedTime)
        isPaused = item.isPaused
        estimatedMinutes = item.estimatedMinutes
        type = item.type
        reminderListIdentifier = item.reminderListIdentifier
        focusTimer = item.focusTimer
    }

    var timerDescription: String {
        if let clock = focusTimer {
            return "\(isPaused ? "Paused" : clock.phase.title) · \(MiniProgressPetState.formatTime(clock.remaining)) remaining"
        }
        let estimate = TimeInterval(estimatedMinutes * 60)
        let remaining = estimate - elapsedTime
        let suffix = estimatedMinutes > 0
            ? " · \(remaining >= 0 ? "estimate remaining" : "over estimate") \(MiniProgressPetState.formatTime(abs(remaining)))" : ""
        return "\(MiniProgressPetState.formatTime(elapsedTime)) elapsed" + suffix
    }

    var ringProgress: Double { focusTimer?.phaseProgress ?? progress }

    var isOvertime: Bool {
        focusTimer == nil && estimatedMinutes > 0 && elapsedTime > TimeInterval(estimatedMinutes * 60)
    }
}

struct MiniProgressPetState: Equatable {
    var tasks: [MiniProgressPetTaskSummary]

    static let empty = MiniProgressPetState(tasks: [])

    init(items: [MiniProgressItem]) {
        tasks = Array(items.prefix(3)).map(MiniProgressPetTaskSummary.init)
    }

    init(tasks: [MiniProgressPetTaskSummary]) {
        self.tasks = Array(tasks.prefix(3))
    }

    var timerAlertID: UUID? { tasks.compactMap { $0.focusTimer?.alertID }.first }
    var isOnBreak: Bool { tasks.contains { $0.focusTimer?.phase == .rest && !$0.isPaused } }
    var taskCount: Int { tasks.count }
    var hasRunningTask: Bool { tasks.contains { !$0.isPaused && ($0.focusTimer?.phase.isRunning ?? true) } }
    var allTasksPaused: Bool { !tasks.isEmpty && tasks.allSatisfy(\.isPaused) }
    var hasOvertimeTask: Bool { tasks.contains { $0.isOvertime } }

    var accessibilitySummary: String {
        guard !tasks.isEmpty else { return "No active tasks" }
        return tasks.map { task in
            let status = task.isPaused ? "paused" : "running"
            return "\(task.title), \(task.timerDescription), \(Int(task.progress * 100)) percent, \(status)"
        }.joined(separator: "\n")
    }

    static func formatTime(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval))
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let remainder = seconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remainder)
        }
        return String(format: "%02d:%02d", minutes, remainder)
    }
}

final class MiniProgressPetViewModel: ObservableObject {
    @Published var state: MiniProgressPetState = .empty
    @Published var isSelectorVisible = false
    @Published var isHoverVisible = false
    @Published var appearanceGeneration: UInt = 0

    func announceAppearance() {
        appearanceGeneration &+= 1
    }
}

struct MiniProgressPetView: View {
    @ObservedObject var model: MiniProgressPetViewModel
    @ObservedObject private var listThemes = ListThemeStore.shared
    @Environment(\.colorScheme) private var colorScheme
    let onShowSelector: () -> Void
    let onHideSelector: () -> Void
    let onSelectTask: (String) -> Void
    var onHoverChanged: (Bool) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var petScale: CGFloat = 1
    @State private var petOpacity: Double = 1
    @State private var isBreathing = false
    @FocusState private var focusedTaskID: String?

    var body: some View {
        Group {
            if model.isSelectorVisible {
                selector
                    .transition(.scale(scale: reduceMotion ? 1 : 0.94, anchor: .bottomTrailing).combined(with: .opacity))
            } else {
                VStack(alignment: .trailing, spacing: 8) {
                    if model.isHoverVisible { hoverSummary }
                    petButton.padding(10)
                }
                    .transition(.scale(scale: reduceMotion ? 1 : 0.85).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .onHover(perform: onHoverChanged)
        .onAppear {
            updateBreathing(
                for: model.state.hasRunningTask,
                overtime: model.state.hasOvertimeTask
            )
        }
        .onChange(of: model.state.hasRunningTask) { running in
            updateBreathing(for: running, overtime: model.state.hasOvertimeTask)
        }
        .onChange(of: model.state.hasOvertimeTask) { overtime in
            updateBreathing(for: model.state.hasRunningTask, overtime: overtime)
        }
        .onChange(of: model.appearanceGeneration) { _ in
            animateAppearance()
        }
        .onChange(of: model.isSelectorVisible) { visible in
            guard visible else {
                focusedTaskID = nil
                return
            }
            DispatchQueue.main.async {
                focusedTaskID = model.state.tasks.first?.id
            }
        }
        .onExitCommand(perform: onHideSelector)
    }

    private var petButton: some View {
        Button(action: onShowSelector) {
            ZStack {
                segmentedProgressRing
                Circle()
                    .fill(Color.cardBackground)
                    .frame(width: 42, height: 42)
                    .overlay(
                        Image(systemName: model.state.allTasksPaused ? "bell.slash.fill" : "bell.badge.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundColor(centerColor)
                            .modifier(TimerBellShake(alertID: model.state.timerAlertID))
                            .scaleEffect(shouldBreathe && isBreathing ? 1.06 : 0.98)
                    )
                    .overlay(Circle().stroke(Color.borderColor, lineWidth: 1))
            }
            .frame(width: MiniProgressLayout.petIconSize.width, height: MiniProgressLayout.petIconSize.height)
            .overlay(alignment: .topTrailing) {
                if model.state.taskCount > 1 {
                    Text("\(model.state.taskCount)")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .frame(width: 18, height: 18)
                        .background(Color.primaryBlue)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Color.cardBackground, lineWidth: 1.5))
                        .offset(x: 2, y: -2)
                }
            }
            .scaleEffect(model.state.timerAlertID != nil && !reduceMotion ? 1.28 : 1)
            .contentShape(Circle())
        }
        .buttonStyle(PetPressButtonStyle(reduceMotion: reduceMotion))
        .accessibilityHint("Hover for remaining time; click to open the session")
        .accessibilityLabel("TaskReminder active task companion")
        .accessibilityValue(model.state.accessibilitySummary)
        .scaleEffect(petScale)
        .opacity(petOpacity)
        .shadow(color: .black.opacity(0.20), radius: 8, x: 0, y: 4)
    }

    private var segmentedProgressRing: some View {
        ZStack {
            ForEach(Array(model.state.tasks.enumerated()), id: \.element.id) { index, task in
                let count = max(model.state.tasks.count, 1)
                let segmentLength = 1.0 / Double(count)
                let gap = min(0.018, segmentLength * 0.10)
                let start = Double(index) * segmentLength + gap
                let available = max(0, segmentLength - gap * 2)

                Circle()
                    .trim(from: start, to: start + available)
                    .stroke(Color.borderColor.opacity(0.45), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                Circle()
                    .trim(from: start, to: start + available * task.ringProgress)
                    .stroke(color(for: task), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .animation(reduceMotion ? .linear(duration: 0.1) : .easeInOut(duration: 0.25), value: task.ringProgress)
            }
        }
        .frame(width: 54, height: 54)
        .rotationEffect(.degrees(-90))
    }

    private var selector: some View {
        VStack(spacing: Spacing.sm) {
            HStack {
                Label("Active Tasks", systemImage: "bell.badge.fill")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button(action: onHideSelector) {
                    Image(systemName: "chevron.down")
                }
                .buttonStyle(.plain)
                .help("Collapse to companion")
                .accessibilityLabel("Collapse active task selector")
            }

            ForEach(model.state.tasks) { task in
                Button(action: { onSelectTask(task.id) }) {
                    HStack(spacing: Spacing.sm) {
                        Image(systemName: task.isPaused ? "pause.circle.fill" : "timer.circle.fill")
                            .font(.system(size: 18))
                            .foregroundColor(color(for: task))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(task.title)
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                            Text(task.timerDescription)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundColor(.textSecondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.textSecondary)
                    }
                    .padding(.horizontal, Spacing.sm)
                    .frame(height: MiniProgressLayout.petSelectorRowHeight)
                    .listThemeSurface(.inner, radius: CornerRadius.button)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focused($focusedTaskID, equals: task.id)
                .accessibilityLabel("Open \(task.title)")
                .accessibilityValue("\(MiniProgressPetState.formatTime(task.elapsedTime)), \(Int(task.progress * 100)) percent")
                .listTheme(task.type == .task ? task.reminderListIdentifier : nil)
            }
        }
        .padding(Spacing.md)
        .frame(width: MiniProgressLayout.petSelectorWidth)
        .solidPanelStyle(cornerRadius: CornerRadius.card, borderWidth: 1.5)
    }

    private var hoverSummary: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(model.state.tasks) { task in
                VStack(alignment: .leading, spacing: 2) {
                    Text(task.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text(task.timerDescription).font(.system(size: 11, design: .monospaced)).lineLimit(1)
                    Text(task.focusTimer.map { "Cycle \($0.completedCycles + 1) · \(Int(task.progress * 100))% task complete" }
                         ?? "\(Int(task.progress * 100))% task complete")
                        .font(.system(size: 10)).foregroundColor(.textSecondary)
                }
            }
        }
        .padding(8).frame(width: 280, alignment: .leading)
        .solidPanelStyle(cornerRadius: 10, borderWidth: 1)
        .accessibilityElement(children: .combine)
    }

    private var shouldBreathe: Bool {
        model.state.hasRunningTask && !reduceMotion
    }

    private var centerColor: Color {
        if model.state.timerAlertID != nil || model.state.hasOvertimeTask { return .primaryRed }
        if model.state.allTasksPaused { return .primaryOrange }
        if model.state.isOnBreak { return .primaryGreen }
        return .primaryBlue
    }

    private func color(for task: MiniProgressPetTaskSummary) -> Color {
        if task.focusTimer?.alertID != nil || task.isOvertime { return .primaryRed }
        if task.focusTimer?.phase == .rest && !task.isPaused { return .primaryGreen }
        if task.isPaused { return .primaryOrange }
        guard task.type == .task else { return .primaryGreen }
        return listThemes.colorHex(for: task.reminderListIdentifier)
            .map { ListThemeTokens(colorHex: $0, colorScheme: colorScheme).accent } ?? .primaryBlue
    }

    private func updateBreathing(for running: Bool, overtime: Bool) {
        guard running, !reduceMotion else {
            withAnimation(.easeOut(duration: 0.12)) { isBreathing = false }
            return
        }
        isBreathing = false
        DispatchQueue.main.async {
            let duration = overtime ? 2.4 : 1.6
            withAnimation(.easeInOut(duration: duration).repeatForever(autoreverses: true)) {
                isBreathing = true
            }
        }
    }

    private func animateAppearance() {
        petScale = reduceMotion ? 1 : 0.85
        petOpacity = 0
        let animation: Animation = reduceMotion
            ? .linear(duration: 0.1)
            : .interpolatingSpring(stiffness: 260, damping: 20)
        withAnimation(animation) {
            petScale = 1
            petOpacity = 1
        }
    }
}

private struct PetPressButtonStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1)
            .animation(.easeOut(duration: reduceMotion ? 0.1 : 0.07), value: configuration.isPressed)
    }
}

/// A short, cancellable shake shared by the collapsed bell and the expanded phase alert.
struct TimerBellShake: ViewModifier {
    let alertID: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rotation: Double = 0
    @State private var generation = UUID()

    func body(content: Content) -> some View {
        content.rotationEffect(.degrees(rotation), anchor: .top)
            .onAppear(perform: animate)
            .onChange(of: alertID) { _ in animate() }
            .onChange(of: reduceMotion) { _ in animate() }
            .onDisappear { generation = UUID(); rotation = 0 }
    }

    private func animate() {
        generation = UUID()
        let current = generation
        rotation = 0
        guard alertID != nil, !reduceMotion else { return }
        for step in 0..<12 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(step) * 0.15) {
                guard current == generation else { return }
                withAnimation(.easeInOut(duration: 0.12)) {
                    rotation = step == 11 ? 0 : (step.isMultiple(of: 2) ? -16 : 16)
                }
            }
        }
    }
}
